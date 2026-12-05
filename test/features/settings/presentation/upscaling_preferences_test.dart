import 'dart:io';

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/anime4k_download.dart';
import 'package:animewitcher/features/player/data/anime4k_shader_library.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
import 'package:animewitcher/features/player/data/upscaling_runtime.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/features/settings/presentation/widgets/upscaling_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/widget_completion.dart';

class _Storage extends MemoryStorageService {
  final writes = <String>[];
  bool failWrites = false;

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    if (failWrites) throw StateError('read-only test storage');
    writes.add(key);
    settings[key] = value;
  }
}

ProviderContainer _container(_Storage storage) => ProviderContainer(
  overrides: [storageServiceProvider.overrideWithValue(storage)],
);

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

class _FixtureDownloader extends Anime4kDownloader {
  _FixtureDownloader() : super(Dio());

  @override
  Future<Anime4kDownloadResult> download({
    Directory? into,
    void Function(double? progress)? onProgress,
  }) async =>
      const Anime4kDownloadResult(directory: '/fixture/installed', written: 3);
}

class _FixtureShaderLibrary extends Anime4kShaderLibrary {
  const _FixtureShaderLibrary();

  @override
  Future<Anime4kPipeline> pipeline({
    required Anime4kMode mode,
    required Anime4kQuality quality,
    required String directory,
  }) async => const Anime4kPipeline.none();
}

Future<void> _pump(
  WidgetTester tester,
  _Storage storage,
  Widget entry, {
  Anime4kDownloader? downloader,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        upscalingPreviewRendererProvider.overrideWithValue(
          const _UnavailableRenderer(),
        ),
        if (downloader != null) ...[
          anime4kDownloaderProvider.overrideWithValue(downloader),
          anime4kShaderLibraryProvider.overrideWithValue(
            const _FixtureShaderLibrary(),
          ),
        ],
        appVersionProvider.overrideWith((ref) async => 'test'),
        deviceProfileProvider.overrideWith(
          (ref) async => const DeviceProfile(),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: entry,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test(
    'clean install and unknown stored engine are off, without writes',
    () async {
      for (final value in <Object?>[
        null,
        '',
        'futureEngine',
        'cUnNy',
        7,
        false,
      ]) {
        final storage = _Storage();
        if (value != null) {
          storage.settings[UpscalingEngine.storageKey] = value;
          storage.settings['player_anime4k_enabled'] = true;
        }
        final container = _container(storage);
        final settings = await container.read(playerSettingsProvider.future);
        expect(settings.upscalingEngine, UpscalingEngine.off);
        expect(settings.cunnyNvlPreset, CunnyPreset.ultraPerformance);
        expect(settings.anime4kEnabled, isFalse);
        expect(storage.writes, isEmpty);
        container.dispose();
      }
    },
  );

  test(
    'legacy Anime4K enable/mode/quality/folder survive without a write',
    () async {
      for (final (flag, mode, enabled) in <(bool?, String, bool)>[
        (null, 'b', true),
        (true, 'off', true),
        (false, 'c', false),
      ]) {
        final storage = _Storage()
          ..settings.addAll({
            if (flag != null) 'player_anime4k_enabled': flag,
            'player_anime4k_mode': mode,
            'player_anime4k_quality': 'l',
            'player_anime4k_shader_dir': '/fixture/Anime4K',
          });
        final container = _container(storage);
        final settings = await container.read(playerSettingsProvider.future);
        expect(settings.anime4kEnabled, enabled);
        expect(
          settings.upscalingEngine,
          enabled ? UpscalingEngine.anime4k : UpscalingEngine.off,
        );
        expect(settings.anime4kMode.name, mode);
        expect(settings.anime4kQuality, Anime4kQuality.l);
        expect(settings.anime4kShaderDirectory, '/fixture/Anime4K');
        expect(storage.writes, isEmpty);
        container.dispose();
      }
    },
  );

  test('engine and preset persist independently; ordinary writes never re-enable Anime4K', () async {
    final storage = _Storage()
      ..settings.addAll({
        'player_anime4k_enabled': true,
        'player_anime4k_mode': 'c',
        'player_anime4k_quality': 'l',
      });
    final first = _container(storage);
    await first.read(playerSettingsProvider.future);
    final settings = first.read(playerSettingsProvider.notifier);
    await settings.setUpscalingEngine(UpscalingEngine.hybrid);
    await settings.setCunnyNvlPreset(CunnyPreset.quality);
    await settings.setShowPip(false);
    expect(
      first.read(playerSettingsProvider).requireValue.anime4kEnabled,
      isFalse,
    );
    first.dispose();

    final second = _container(storage);
    var restored = await second.read(playerSettingsProvider.future);
    expect(restored.upscalingEngine, UpscalingEngine.hybrid);
    expect(restored.cunnyNvlPreset, CunnyPreset.quality);
    final setter = second.read(playerSettingsProvider.notifier);
    await setter.setUpscalingEngine(UpscalingEngine.off);
    await setter.setAnime4kEnabled(true); // Old onboarding/settings action.
    restored = second.read(playerSettingsProvider).requireValue;
    expect(restored.upscalingEngine, UpscalingEngine.anime4k);
    expect(restored.anime4kMode, Anime4kMode.c);
    expect(restored.anime4kQuality, Anime4kQuality.l);
    expect(restored.cunnyNvlPreset, CunnyPreset.quality);
    second.dispose();
  });

  testWidgets(
    'actual Settings page selects Hybrid or Off without touching saved Anime4K',
    (tester) async {
      final storage = _Storage()
        ..settings.addAll({
          'player_anime4k_mode': 'b',
          'player_anime4k_enabled': false,
        });
      await _pump(tester, storage, const SettingsScreen());
      final tile = find.byWidgetPredicate(
        (w) => w is SettingsTile && w.title == 'تكبير الفيديو',
      );
      await tester.scrollUntilVisible(
        tile,
        250,
        scrollable: find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first,
        maxScrolls: 50,
      );
      final title = find.descendant(
        of: tile,
        matching: find.text('تكبير الفيديو'),
      );
      await Scrollable.ensureVisible(tester.element(title), alignment: 0.5);
      await tester.pump();
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(find.byType(UpscalingSettingsDialog), findsOneWidget);
      expect(find.byType(UpscalingComparisonDialog), findsNothing);
      expect(find.byKey(const ValueKey('cunny-preset-balanced')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('upscaling-engine-hybrid')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cunny-preset-balanced')));
      await tester.pumpAndSettle();
      expect(storage.settings[UpscalingEngine.storageKey], 'hybrid');
      expect(storage.settings[CunnyPreset.nvlStorageKey], 'balanced');
      await tester.tap(find.byKey(const ValueKey('upscaling-engine-off')));
      await tester.pumpAndSettle();
      expect(storage.settings[UpscalingEngine.storageKey], 'off');
      expect(storage.settings['player_anime4k_mode'], 'b');
      expect(storage.settings['player_anime4k_enabled'], isFalse);
      expect(storage.settings[CunnyPreset.nvlStorageKey], 'balanced');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'picture panel offers the picker even with no engine and preserves selection on write failure',
    (tester) async {
      final storage = _Storage()..failWrites = true;
      await _pump(
        tester,
        storage,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: PlayerSettingsPanel(
                showAnime4k: false,
                anime4kMode: Anime4kMode.off,
                onAnime4kMode: (_) {},
                upscalingLabel: 'إيقاف',
                onOpenUpscaling: () => showUpscalingSettings(context),
                showResize: false,
                resizeIndex: 0,
                resizeLabels: const [],
                onResize: (_) {},
                showSpeed: false,
                speed: 1,
                maxSpeed: 2,
                onSpeed: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('تكبير الفيديو'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('upscaling-engine-hybrid')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('upscaling-engine-off')),
            )
            .selected,
        isTrue,
      );
      expect(find.text('تعذّر حفظ الإعداد. حاول مرة أخرى.'), findsOneWidget);
      expect(storage.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'separate DS and Hybrid settings remember their presets; preview is local',
    (tester) async {
      final storage = _Storage();
      await _pump(
        tester,
        storage,
        const Scaffold(body: UpscalingSettingsDialog()),
      );
      Future<void> tapKey(String key) async {
        final choice = find.byKey(ValueKey(key));
        await tester.ensureVisible(choice);
        await tester.tap(choice);
        await tester.pumpAndSettle();
      }

      await tapKey('upscaling-engine-hybrid');
      await tapKey('cunny-preset-balanced');
      await tapKey('upscaling-engine-cunnyDs');
      await tapKey('cunny-preset-quality');
      expect(find.text('CuNNy-4x12-DS'), findsOneWidget);
      expect(storage.settings[UpscalingEngine.storageKey], 'cunnyDs');
      expect(storage.settings[CunnyPreset.nvlStorageKey], 'balanced');
      expect(storage.settings[CunnyPreset.dsStorageKey], 'quality');
      final writes = List<String>.of(storage.writes);
      await tapKey('open-cunny-comparison');
      await tapKey('preview-engine-anime4k');
      expect(storage.writes, writes);
      expect(storage.settings[UpscalingEngine.storageKey], 'cunnyDs');
      await tapKey('upscaling-engine-hybrid');
      expect(
        find.text('Anime4K Restore CNN S → CuNNy2 fast NVL'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DS sharpness is independent of the model, preview, and other engines',
    (tester) async {
      final storage = _Storage()
        ..settings[UpscalingEngine.storageKey] = 'cunnyDs'
        ..settings[CunnyPreset.dsStorageKey] = 'quality';
      await _pump(
        tester,
        storage,
        const Scaffold(body: UpscalingSettingsDialog()),
      );
      Finder strength(CunnyDsSharpness option) =>
          find.byKey(ValueKey('cunny-ds-sharpness-${option.name}'));
      Finder engine(UpscalingEngine option) =>
          find.byKey(ValueKey('upscaling-engine-${option.name}'));
      Future<void> tap(Finder choice) async {
        await tester.ensureVisible(choice);
        await tester.pump();
        await tester.tap(choice);
        await tester.pumpAndSettle();
      }

      final original = strength(CunnyDsSharpness.original);
      final veryStrong = strength(CunnyDsSharpness.veryStrong);
      expect(find.text('قوة الحدة'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(original).selected, isTrue);
      expect(storage.writes, isEmpty);
      for (final (option, label) in const [
        (CunnyDsSharpness.original, 'بدون'),
        (CunnyDsSharpness.light, 'خفيفة'),
        (CunnyDsSharpness.medium, 'متوسطة'),
        (CunnyDsSharpness.strong, 'قوية'),
        (CunnyDsSharpness.veryStrong, 'قوية جدًا'),
      ]) {
        final choice = strength(option);
        expect((tester.widget<ChoiceChip>(choice).label as Text).data, label);
        if (option == CunnyDsSharpness.original) continue;
        await tap(choice);
        expect(storage.settings[CunnyDsSharpness.storageKey], option.name);
        expect(tester.widget<ChoiceChip>(choice).selected, isTrue);
      }
      expect(storage.settings[CunnyPreset.dsStorageKey], 'quality');
      expect(storage.writes, List.filled(4, CunnyDsSharpness.storageKey));

      final writes = List<String>.of(storage.writes);
      expect(find.byType(UpscalingComparisonDialog), findsNothing);
      await tap(find.byKey(const ValueKey('open-cunny-comparison')));
      final previewVeryStrong = find.byKey(
        const ValueKey('preview-sharpness-veryStrong'),
      );
      final previewStrong = find.byKey(
        const ValueKey('preview-sharpness-strong'),
      );
      expect(tester.widget<ChoiceChip>(previewVeryStrong).selected, isTrue);
      await tap(previewStrong);
      expect(tester.widget<ChoiceChip>(previewStrong).selected, isTrue);
      expect(tester.widget<ChoiceChip>(veryStrong).selected, isTrue);
      expect(storage.settings[CunnyDsSharpness.storageKey], 'veryStrong');
      await tap(find.byKey(const ValueKey('preview-engine-hybrid')));
      expect(previewStrong, findsNothing);
      expect(storage.writes, writes);
      await tap(engine(UpscalingEngine.hybrid));
      expect(find.text('قوة الحدة'), findsNothing);
      expect(veryStrong, findsNothing);
      expect(storage.settings[CunnyDsSharpness.storageKey], 'veryStrong');
      await tap(engine(UpscalingEngine.cunnyDs));
      expect(tester.widget<ChoiceChip>(veryStrong).selected, isTrue);

      storage.failWrites = true;
      await tap(original);
      expect(storage.settings[CunnyDsSharpness.storageKey], 'veryStrong');
      expect(tester.widget<ChoiceChip>(veryStrong).selected, isTrue);
      final error = find.text('تعذّر حفظ الإعداد. حاول مرة أخرى.');
      expect(error, findsOneWidget);
      await tester.ensureVisible(error);
      await tester.pumpAndSettle();
      storage.failWrites = false;
      await tap(original);
      expect(error, findsNothing);
      expect(storage.settings[CunnyDsSharpness.storageKey], 'original');
      expect(storage.settings[UpscalingEngine.storageKey], 'cunnyDs');
      expect(tester.widget<ChoiceChip>(original).selected, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Hybrid is the only NVL choice and exposes five grades; DS stays independent',
    (tester) async {
      final storage = _Storage()
        ..settings[UpscalingEngine.storageKey] = 'cunnyDs'
        ..settings[CunnyPreset.dsStorageKey] = 'quality'
        ..settings[CunnyDsSharpness.storageKey] = 'strong'
        ..settings[CunnyPreset.storageKey] = 'balanced';
      await _pump(
        tester,
        storage,
        const Scaffold(body: UpscalingSettingsDialog()),
      );
      Finder byKey(String key) => find.byKey(ValueKey(key));
      bool selected(String key) =>
          tester.widget<ChoiceChip>(byKey(key)).selected;
      Future<void> tap(String key) async {
        final target = byKey(key);
        await tester.ensureVisible(target);
        await tester.pump();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      expect(byKey('upscaling-engine-cunny'), findsNothing);
      expect(byKey('upscaling-engine-cunny2'), findsNothing);
      await tap('upscaling-engine-hybrid');
      expect(storage.settings[UpscalingEngine.storageKey], 'hybrid');
      expect(
        find.text('Anime4K Restore CNN S → CuNNy2 veryfast NVL'),
        findsOneWidget,
      );
      for (final preset in CunnyPreset.values) {
        expect(byKey('cunny-preset-${preset.name}'), findsOneWidget);
      }
      expect(selected('cunny-preset-ultraPerformance'), isTrue);
      expect(byKey('cunny-ds-sharpness-strong'), findsNothing);
      expect(find.byType(UpscalingComparisonDialog), findsNothing);

      await tap('cunny-preset-quality');
      expect(
        find.text('Anime4K Restore CNN S → CuNNy2 4×12 NVL'),
        findsOneWidget,
      );
      expect(selected('cunny-preset-quality'), isTrue);
      const nvlKey = CunnyPreset.nvlStorageKey;
      expect(storage.writes.last, nvlKey);
      expect(storage.settings[nvlKey], 'quality');

      await tap('open-cunny-comparison');
      expect(selected('preview-engine-hybrid'), isTrue);
      expect(selected('preview-preset-quality'), isTrue);
      expect(byKey('preview-1x'), findsOneWidget);
      expect(byKey('preview-engine-cunny'), findsNothing);
      expect(byKey('preview-engine-cunny2'), findsNothing);
      expect(byKey('preview-sharpness-strong'), findsNothing);
      final beforePreview = List<String>.of(storage.writes);
      await tap('preview-preset-balanced');
      expect(selected('preview-preset-balanced'), isTrue);
      expect(selected('cunny-preset-quality'), isTrue);
      await tap('preview-engine-cunnyDs');
      expect(storage.writes, beforePreview);

      await tap('upscaling-engine-cunnyDs');
      expect(selected('cunny-preset-quality'), isTrue);
      expect(selected('cunny-ds-sharpness-strong'), isTrue);
      await tap('upscaling-engine-hybrid');
      expect(selected('cunny-preset-quality'), isTrue);
      expect(byKey('cunny-ds-sharpness-strong'), findsNothing);
      expect(storage.settings[CunnyPreset.dsStorageKey], 'quality');
      expect(storage.settings[CunnyDsSharpness.storageKey], 'strong');
      expect(storage.settings[CunnyPreset.storageKey], 'balanced');
      expect(storage.settings[nvlKey], 'quality');

      final restarted = _container(storage);
      final loaded = await restarted.read(playerSettingsProvider.future);
      restarted.dispose();
      expect(loaded.cunnyNvlPreset, CunnyPreset.quality);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Anime4K redownload refreshes the comparison for an unchanged path',
    (tester) async {
      var reapplied = 0;
      final storage = _Storage()
        ..settings[UpscalingEngine.storageKey] = 'anime4k'
        ..settings['player_anime4k_shader_dir'] = '/fixture/custom';
      await _pump(
        tester,
        storage,
        Scaffold(
          body: UpscalingSettingsDialog(
            onAnime4kShadersReplaced: () async {
              reapplied++;
            },
          ),
        ),
        downloader: _FixtureDownloader(),
      );
      Future<void> tap(Finder choice) async {
        await tester.ensureVisible(choice);
        await tester.pump();
        await tester.tap(choice);
        await tester.pumpAndSettle();
      }

      await tap(find.byKey(const ValueKey('open-cunny-comparison')));
      UpscalingComparisonDialog preview() =>
          tester.widget(find.byType(UpscalingComparisonDialog));
      expect(preview().anime4kShaderDirectory, '/fixture/custom');
      expect(preview().anime4kShaderRevision, 0);
      final download = find.text('إعادة التنزيل');
      await tap(download);
      expect(preview().anime4kShaderDirectory, '/fixture/installed');
      expect(preview().anime4kShaderRevision, 0);
      expect(
        reapplied,
        0,
        reason: 'The changed path already notifies playback.',
      );
      await tap(download);
      expect(preview().anime4kShaderDirectory, '/fixture/installed');
      expect(preview().anime4kShaderRevision, 1);
      expect(reapplied, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Picture panel offers quality controls for every CuNNy family', (
    tester,
  ) async {
    final storage = _Storage();
    for (final label in ['CuNNy DS', 'هجين (Hybrid)']) {
      final changes = <CunnyPreset?>[];
      await _pump(
        tester,
        storage,
        Scaffold(
          body: Center(
            child: PlayerSettingsPanel(
              upscalingLabel: label,
              onOpenUpscaling: () {},
              cunnyPreset: CunnyPreset.balanced,
              onCunnyPreset: changes.add,
              showAnime4k: false,
              anime4kMode: Anime4kMode.off,
              onAnime4kMode: (_) {},
              showResize: false,
              resizeIndex: 0,
              resizeLabels: const [],
              onResize: (_) {},
              showSpeed: false,
              speed: 1,
              maxSpeed: 2,
              onSpeed: (_) {},
            ),
          ),
        ),
      );
      expect(find.text(label), findsOneWidget);
      await tester.tap(find.text('أقصى جودة'));
      await tester.tap(find.text('إيقاف'));
      expect(changes, [CunnyPreset.ultraQuality, null]);
      expect(find.text('A + A'), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'actual backend status is distinct from the requested preference and model attribution is offline',
    (tester) async {
      final status = ValueNotifier(CunnyPlaybackStatus.checking);
      addTearDown(status.dispose);
      final storage = _Storage()
        ..settings[UpscalingEngine.storageKey] = 'hybrid';
      await _pump(
        tester,
        storage,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  showUpscalingSettings(context, playbackStatus: status),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('جارٍ التحقق من دعم المحرك…'), findsOneWidget);
      status.value = CunnyPlaybackStatus.unsupported;
      await tester.pump();
      expect(find.textContaining('لا يدعم المحرك المحدد'), findsOneWidget);
      status.value = CunnyPlaybackStatus.active;
      await tester.pump();
      expect(find.textContaining('والتكبير بـ CuNNy2 نشطان'), findsOneWidget);
      status.value = CunnyPlaybackStatus.activeNativeSize;
      await tester.pump();
      expect(find.textContaining('لا حاجة إلى تكبير CuNNy2'), findsOneWidget);
      final hybridCompare = find.byKey(const ValueKey('open-cunny-comparison'));
      await tester.ensureVisible(hybridCompare);
      await tester.tap(hybridCompare);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<UpscalingComparisonDialog>(
              find.byType(UpscalingComparisonDialog),
            )
            .initialNativeSize,
        isTrue,
      );
      await tester.ensureVisible(hybridCompare);
      await tester.tap(hybridCompare);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('upscaling-engine-hybrid')),
            )
            .selected,
        isTrue,
      );
      final selectDs = find.byKey(const ValueKey('upscaling-engine-cunnyDs'));
      await tester.ensureVisible(selectDs);
      await tester.tap(selectDs);
      await tester.pumpAndSettle();
      status.value = CunnyPlaybackStatus.activeNativeSize;
      await tester.pump();
      expect(
        find.text('CuNNy DS نشط بالدقة الأصلية، دون تكبير.'),
        findsOneWidget,
      );
      final preview = find.byType(UpscalingComparisonDialog);
      expect(preview, findsNothing);
      final compare = find.byKey(const ValueKey('open-cunny-comparison'));
      await tester.ensureVisible(compare);
      await tester.pump();
      await tester.tap(compare);
      await tester.pumpAndSettle();
      expect(
        tester.widget<UpscalingComparisonDialog>(preview).initialNativeSize,
        isTrue,
      );
      await tester.ensureVisible(compare);
      await tester.pump();
      await tester.tap(compare);
      await tester.pumpAndSettle();
      final hybrid = find.byKey(const ValueKey('upscaling-engine-hybrid'));
      await tester.ensureVisible(hybrid);
      await tester.tap(hybrid);
      await tester.pumpAndSettle();
      final license = find.byKey(const ValueKey('open-cunny-license'));
      await tester.ensureVisible(license);
      await tester.tap(license);
      await tester.pumpAndSettle();
      final body = find.byType(SelectableText);
      await pumpUntil(
        tester,
        () => body.evaluate().length == 1,
        'bundled license and notice',
      );
      final text = tester.widget<SelectableText>(body).data!;
      expect(text, contains('MIT License'));
      expect(text, contains('Copyright (c) 2019-2021 bloc97'));
      expect(text, contains('Copyright (c) 2024 funnyplanter'));
      expect(text, contains('GNU LESSER GENERAL PUBLIC LICENSE'));
      expect(text, contains('GNU GENERAL PUBLIC LICENSE'));
      expect(storage.writes, [
        UpscalingEngine.storageKey,
        UpscalingEngine.storageKey,
      ]);
      expect(tester.takeException(), isNull);
    },
  );
}
