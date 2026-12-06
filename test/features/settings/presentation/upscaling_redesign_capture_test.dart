import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/anime4k_download.dart';
import 'package:animewitcher/features/player/data/anime4k_shader_library.dart';
import 'package:animewitcher/features/player/data/hybrid_mpv_shader.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
import 'package:animewitcher/features/player/presentation/widgets/anime4k_sample_preview.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/upscaling_dialog.dart';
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

// Optional reproducible screenshots of the production route (not a mockup).
// ANIMEWITCHER_CAPTURE_UPSCALING_DIR: write phone-sized PNGs outside the app.
// ANIMEWITCHER_TEST_PREVIEW_MPV: additionally expand the inspector and require
// actual Linux EGL/libmpv shader readback for BOTH engines before capturing it.
const _surface = ValueKey('capture-app-surface');
const _size = Size(390, 844);
const _dpr = 3.0;

final class _Storage extends MemoryStorageService {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async =>
      settings[key] = value;
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await tester.pump();
  await tester.tap(target.hitTestable());
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

// Show the dialog as it opens. The taps used by a hit-test scroll helper can
// otherwise leave its header above the viewport in a perfectly valid render.
Future<void> _top(WidgetTester tester) async {
  final scrollables = tester.stateList<ScrollableState>(
    find.descendant(
      of: find.byType(UpscalingSettingsDialog),
      matching: find.byType(Scrollable),
    ),
  );
  for (final scrollable in scrollables) {
    final position = scrollable.position;
    if (position.axis == Axis.vertical && position.hasContentDimensions) {
      position.jumpTo(position.minScrollExtent);
    }
  }
  await tester.pump();
}

Future<void> _save(WidgetTester tester, Directory? output, String name) async {
  if (output == null) return;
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

Future<void> _capturePreview(
  WidgetTester tester,
  UpscalingEngine engine,
  Directory? output,
) async {
  final preview = find.byType(Anime4kSamplePreview);
  await _tap(tester, _key('open-shader-preview'));
  // The actual renderer verifies changed pixels, dimensions and the Hybrid
  // shader passes before the widget may enter its enhanced state. A displayed
  // source image by itself is not evidence that the effect executed.
  final ready = _key('shader-preview-state-enhanced');
  await pumpUntil(
    tester,
    () =>
        ready.evaluate().isNotEmpty ||
        _key('shader-preview-state-original').evaluate().isNotEmpty ||
        _key('shader-preview-state-unavailable').evaluate().isNotEmpty,
    '${engine.name} native render',
    timeout: const Duration(minutes: 4),
  );
  expect(ready, findsOneWidget, reason: 'No ${engine.name} shader output');
  await pumpUntil(tester, () {
    final images = tester.widgetList<RawImage>(
      find.descendant(of: preview, matching: find.byType(RawImage)),
    );
    return _key('shader-preview-enhanced').evaluate().isNotEmpty &&
        images.where((image) => image.image != null).length >= 2;
  }, '${engine.name} before/after textures decoded');
  await _top(tester);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
  await _save(tester, output, '${engine.name}-preview');
  await _tap(tester, _key('open-shader-preview'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final outputPath = Platform.environment['ANIMEWITCHER_CAPTURE_UPSCALING_DIR'];
  final output = outputPath == null ? null : Directory(outputPath);
  final library = Platform.environment['ANIMEWITCHER_TEST_PREVIEW_MPV'];
  Directory? scratch;
  String? shaderDirectory;
  UpscalingPreviewRenderer? native;

  setUpAll(() async {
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
    await output?.create(recursive: true);
    if (library == null || !Platform.isLinux || output == null) return;
    scratch = await Directory.systemTemp.createTemp('aw-upscaling-screen-');
    final archive = await rootBundle.load(
      'assets/anime4k-preview/Anime4K_v4.0.zip',
    );
    final installed = await Anime4kDownloader.installVerifiedArchive(
      archive.buffer.asUint8List(archive.offsetInBytes, archive.lengthInBytes),
      target: Directory(p.join(scratch!.path, 'anime4k_shaders')),
    );
    // A real, complete mode A/S installation, not an injected success state.
    final pipeline = await const Anime4kShaderLibrary().pipeline(
      mode: Anime4kMode.a,
      quality: Anime4kQuality.s,
      directory: installed.directory,
    );
    expect(pipeline.isEmpty, isFalse);
    expect(pipeline.missing, isEmpty);
    shaderDirectory = installed.directory;
    native = DefaultUpscalingPreviewRenderer(
      hybridAssets: HybridShaderAssets(cache: () async => scratch!),
      bundledAnime4kDirectory: () async => installed.directory,
      mpvLibrary: () => library,
      tempRoot: scratch,
    );
  });

  tearDownAll(() async => scratch?.delete(recursive: true));

  testWidgets(
    'Arabic iPhone-size settings surface presents both enhancement engines',
    (tester) async {
      tester.view.devicePixelRatio = _dpr;
      tester.view.physicalSize = _size * _dpr;
      const safeArea = FakeViewPadding(top: 47 * _dpr, bottom: 34 * _dpr);
      tester.view.padding = safeArea;
      tester.view.viewPadding = safeArea;
      addTearDown(tester.view.reset);
      final storage = _Storage()
        ..settings.addAll({
          UpscalingEngine.storageKey: UpscalingEngine.hybrid.name,
          CunnyPreset.nvlStorageKey: CunnyPreset.balanced.name,
          'player_anime4k_mode': 'a',
          'player_anime4k_quality': 's',
          if (shaderDirectory != null)
            'player_anime4k_shader_dir': shaderDirectory,
        });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            deviceProfileProvider.overrideWith(
              (ref) async => const DeviceProfile(),
            ),
            appVersionProvider.overrideWith((ref) async => ''),
            if (native != null)
              upscalingPreviewRendererProvider.overrideWithValue(native!),
          ],
          child: RepaintBoundary(
            key: _surface,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.darkThemeFor(AppThemeStyle.amoled, null),
              home: const SettingsScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final entry = _key('video-upscaling-settings');
      await tester.scrollUntilVisible(
        entry,
        350,
        scrollable: find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first,
        maxScrolls: 50,
      );
      await _tap(tester, entry);
      await tester.pumpAndSettle();
      final dialog = find.byType(UpscalingSettingsDialog);
      expect(Directionality.of(tester.element(dialog)), TextDirection.rtl);
      for (final engine in [UpscalingEngine.hybrid, UpscalingEngine.anime4k]) {
        final choice = _key('upscaling-engine-${engine.name}');
        if (engine == UpscalingEngine.anime4k) {
          await _tap(tester, choice);
          if (shaderDirectory != null) {
            await pumpUntil(
              tester,
              () => find.textContaining('تم العثور على').evaluate().isNotEmpty,
              'installed Anime4K shaders found',
              timeout: const Duration(minutes: 1),
            );
          }
        }
        await tester.pumpAndSettle();
        expect(storage.settings[UpscalingEngine.storageKey], engine.name);
        expect(choice, findsOneWidget);
        expect(_key('open-shader-preview'), findsOneWidget);
        expect(find.byType(Anime4kSamplePreview), findsNothing);
        expect(tester.takeException(), isNull);
        await _top(tester);
        await _save(tester, output, '${engine.name}-settings');
        if (native != null) {
          await _capturePreview(tester, engine, output);
        }
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
