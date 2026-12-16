import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/anime4k_download.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
import 'package:animewitcher/features/player/presentation/widgets/anime4k_sample_preview.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/anime4k_dialog.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../../support/memory_storage_service.dart';
import '../../../support/widget_completion.dart';
import 'settings_navigation.dart';

const _surface = ValueKey('anime4k-capture');
const _size = Size(390, 844);
const _dpr = 3.0;

class _Storage extends MemoryStorageService {
  bool failWrites = false;

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    if (failWrites) throw StateError('test settings are read-only');
    settings[key] = value;
  }
}

class _UnavailableRenderer implements UpscalingPreviewRenderer {
  const _UnavailableRenderer();

  @override
  Future<UpscalingPreviewResult> render(
    UpscalingPreviewRequest request, {
    bool Function()? isCancelled,
  }) async => const UpscalingPreviewResult.unavailable(
    UpscalingPreviewUnavailable.unsupported,
  );
}

Finder _line(AdaptiveLines level) =>
    find.byKey(ValueKey('adaptive-lines-${level.name}'));

Future<void> _tap(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await tester.pump(const Duration(milliseconds: 350));
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _openFromSettings(WidgetTester tester) async {
  await openSettingsSection(tester, SettingsSection.player);
  final entry = find.byKey(const ValueKey('anime4k-settings'));
  await tester.scrollUntilVisible(entry, 350, maxScrolls: 50);
  final tile = tester.widget<SettingsTile>(entry);
  expect(tile.title, 'Anime4K');
  // Invoke the same route as the app row while avoiding the unrelated
  // SettingsScreen sliver app bar's hit-test mask in the test surface.
  tile.onTap!();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Widget _app(
  _Storage storage,
  Widget home, {
  double scale = 1,
  UpscalingPreviewRenderer? renderer,
}) => ProviderScope(
  overrides: [
    storageServiceProvider.overrideWithValue(storage),
    upscalingPreviewRendererProvider.overrideWithValue(
      renderer ?? const _UnavailableRenderer(),
    ),
    deviceProfileProvider.overrideWith((ref) async => const DeviceProfile()),
    appVersionProvider.overrideWith((ref) async => ''),
  ],
  child: RepaintBoundary(
    key: _surface,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.darkThemeFor(AppThemeStyle.amoled, null),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: home,
    ),
  ),
);

Future<void> _capture(
  WidgetTester tester,
  Directory output,
  String name,
) async {
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_surface),
    );
    final image = await boundary.toImage(pixelRatio: _dpr);
    try {
      expect(image.width, (_size.width * _dpr).toInt());
      expect(image.height, (_size.height * _dpr).toInt());
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File(p.join(output.path, '$name.png')).writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

void _expectFullArabicLabel(WidgetTester tester, Finder choice) {
  final label = find.descendant(of: choice, matching: find.text('قوي جدًا'));
  expect(label, findsOneWidget);
  expect(tester.widget<Text>(label).style?.fontFamily, AppTheme.appFontFamily);
  final box = tester.renderObject<RenderParagraph>(label);
  final painter = TextPainter(
    text: box.text,
    textDirection: TextDirection.rtl,
    textScaler: MediaQuery.textScalerOf(tester.element(label)),
  )..layout();
  expect(box.didExceedMaxLines, isFalse);
  expect(box.size.width, greaterThanOrEqualTo(painter.width - 1));
  final chipRect = tester.getRect(choice);
  final textRect = tester.getRect(label);
  expect(chipRect.left, lessThanOrEqualTo(textRect.left));
  expect(chipRect.right, greaterThanOrEqualTo(textRect.right));
  expect(chipRect.top, lessThanOrEqualTo(textRect.top));
  expect(chipRect.bottom, greaterThanOrEqualTo(textRect.bottom));
  expect(label.hitTestable(), findsOneWidget);
  painter.dispose();
}

void main() {
  testWidgets('keeps the previous settings entry and no engine picker', (
    tester,
  ) async {
    final storage = _Storage();
    await tester.pumpWidget(_app(storage, const SettingsScreen()));
    await tester.pumpAndSettle();
    await _openFromSettings(tester);
    final dialog = find.byType(Anime4kDialog);
    expect(dialog, findsOneWidget);
    expect(find.text('مجلد الشيدرات'), findsOneWidget);
    expect(find.text('تحسين الصورة'), findsOneWidget);
    expect(find.byType(Anime4kSamplePreview), findsNothing);
    expect(find.text('Hybrid'), findsNothing);
    expect(find.textContaining('CuNNy'), findsNothing);
  });

  testWidgets(
    'all five strengths work when Anime4K is off; long Arabic label stays whole',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final storage = _Storage()
        ..settings['player_anime4k_enabled'] = false
        ..settings['player_anime4k_mode'] = 'aa'
        ..settings['player_anime4k_quality'] = 'm';
      await tester.pumpWidget(
        _app(storage, const Anime4kDialog(), scale: 1.65),
      );
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(find.byType(Anime4kDialog))),
        TextDirection.rtl,
      );
      for (final option in AdaptiveLines.values) {
        expect(_line(option), findsOneWidget);
      }
      final strong = _line(AdaptiveLines.veryStrong);
      await tester.ensureVisible(strong);
      await tester.pumpAndSettle();
      _expectFullArabicLabel(tester, strong);
      expect(tester.widget<ChoiceChip>(strong).selected, isFalse);
      await _tap(tester, strong);
      await tester.ensureVisible(strong);
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.widget<ChoiceChip>(strong).selected, isTrue);
      expect(storage.settings[AdaptiveLines.storageKey], 'veryStrong');
      expect(storage.settings['player_anime4k_mode'], 'aa');
      expect(storage.settings['player_anime4k_enabled'], isFalse);
      expect(find.byType(RadioListTile<Anime4kMode>), findsNothing);
      _expectFullArabicLabel(tester, strong);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'cannot save selection displays a localized message and preserves Off',
    (tester) async {
      final storage = _Storage()..failWrites = true;
      await tester.pumpWidget(_app(storage, const Anime4kDialog()));
      await tester.pumpAndSettle();
      await _tap(tester, _line(AdaptiveLines.strong));
      expect(find.text('تعذّر حفظ اختيارك.'), findsOneWidget);
      expect(
        tester.widget<ChoiceChip>(_line(AdaptiveLines.off)).selected,
        isTrue,
      );
    },
  );

  final outputPath = Platform.environment['ANIMEWITCHER_CAPTURE_ANIME4K_DIR'];
  testWidgets(
    'capture restored settings and real Anime4K preview in Arabic',
    (tester) async {
      final output = Directory(outputPath!);
      final library = Platform.environment['ANIMEWITCHER_TEST_PREVIEW_MPV'];
      late Directory scratch;
      late String shaderDirectory;
      await tester.runAsync(() async {
        await output.create(recursive: true);
        scratch = await output.createTemp('assets-');
        final fonts = FontLoader(AppTheme.appFontFamily);
        for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
          fonts.addFont(
            rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
          );
        }
        await fonts.load();
        await (FontLoader(
          'MaterialIcons',
        )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
        final archive = await rootBundle.load(
          'assets/anime4k-preview/Anime4K_v4.0.zip',
        );
        final installed = await Anime4kDownloader.installVerifiedArchive(
          archive.buffer.asUint8List(
            archive.offsetInBytes,
            archive.lengthInBytes,
          ),
          target: Directory(p.join(scratch.path, 'anime4k_shaders')),
        );
        shaderDirectory = installed.directory;
      });
      addTearDown(() async {
        await scratch.delete(recursive: true);
      });
      tester.view.devicePixelRatio = _dpr;
      tester.view.physicalSize = _size * _dpr;
      const safeArea = FakeViewPadding(top: 47 * _dpr, bottom: 34 * _dpr);
      tester.view.padding = safeArea;
      tester.view.viewPadding = safeArea;
      addTearDown(tester.view.reset);
      final storage = _Storage()
        ..settings.addAll({
          'player_anime4k_enabled': true,
          'player_anime4k_mode': 'aa',
          'player_anime4k_quality': 'm',
          'player_anime4k_shader_dir': shaderDirectory,
        });
      await tester.pumpWidget(
        _app(
          storage,
          const SettingsScreen(),
          renderer: library == null
              ? null
              : DefaultUpscalingPreviewRenderer(
                  mpvLibrary: () => library,
                  tempRoot: scratch,
                ),
        ),
      );
      await tester.pumpAndSettle();
      await _openFromSettings(tester);
      expect(find.byType(Anime4kDialog), findsOneWidget);
      final strong = _line(AdaptiveLines.veryStrong);
      await _tap(tester, strong);
      final dialog = find.byType(Anime4kDialog);
      final scroll = find
          .descendant(of: dialog, matching: find.byType(Scrollable))
          .first;
      await Scrollable.ensureVisible(tester.element(strong), alignment: 0.5);
      await tester.pump(const Duration(milliseconds: 350));
      // Leave the actual shader folder installed, but scroll its local
      // fixture path completely out of the screenshot before publishing.
      final viewport = tester.getRect(scroll);
      final folder = find.text(shaderDirectory);
      final bottom = tester.getRect(folder).bottom;
      if (bottom > viewport.top) {
        final position = tester.state<ScrollableState>(scroll).position;
        position.jumpTo(
          (position.pixels + bottom - viewport.top + 6).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          ),
        );
        await tester.pump();
      }
      expect(tester.getRect(folder).bottom, lessThan(viewport.top));
      _expectFullArabicLabel(tester, strong);
      await _capture(tester, output, 'Anime4K-Arabic-Very-Strong');
      if (library != null) {
        final preview = find.byType(Anime4kSamplePreview);
        await tester.ensureVisible(preview);
        await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('shader-preview-state-enhanced'))
              .evaluate()
              .isNotEmpty,
          'actual Anime4K preview',
          timeout: const Duration(minutes: 4),
        );
        await tester.pumpAndSettle();
        await _capture(tester, output, 'Anime4K-Arabic-Shader-Preview');
      }
      expect(tester.takeException(), isNull);
    },
    skip: outputPath == null,
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
