import 'dart:io';

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/anime4k_download.dart';
import 'package:animewitcher/features/player/data/anime4k_shader_library.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
import 'package:animewitcher/features/player/data/upscaling_runtime.dart';
import 'package:animewitcher/features/player/presentation/widgets/anime4k_sample_preview.dart';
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

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, Finder choice) async {
  await tester.ensureVisible(choice);
  await tester.pumpAndSettle();
  expect(choice.hitTestable(), findsOneWidget);
  await tester.tap(choice);
  await tester.pumpAndSettle();
}

bool _selected(WidgetTester tester, UpscalingEngine engine) =>
    tester
        .widget<Semantics>(_key('upscaling-engine-${engine.name}'))
        .properties
        .selected ==
    true;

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
      expect(_key('open-cunny-comparison'), findsNothing);
      expect(find.byKey(const ValueKey('cunny-preset-balanced')), findsNothing);
      await _tap(tester, _key('upscaling-engine-hybrid'));
      await _tap(tester, _key('cunny-preset-balanced'));
      expect(storage.settings[UpscalingEngine.storageKey], 'hybrid');
      expect(storage.settings[CunnyPreset.nvlStorageKey], 'balanced');
      await _tap(tester, _key('upscaling-engine-off'));
      expect(storage.settings[UpscalingEngine.storageKey], 'off');
      expect(storage.settings['player_anime4k_mode'], 'b');
      expect(storage.settings['player_anime4k_enabled'], isFalse);
      expect(storage.settings[CunnyPreset.nvlStorageKey], 'balanced');
      final dialog = find.byType(UpscalingSettingsDialog);
      await _tap(
        tester,
        find.descendant(of: dialog, matching: find.text('إغلاق')),
      );
      expect(dialog, findsNothing);
      await Scrollable.ensureVisible(tester.element(title), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(title.hitTestable());
      await tester.pumpAndSettle();
      expect(
        tester.widget<Switch>(_key('upscaling-engine-off')).value,
        isFalse,
      );
      await _tap(tester, _key('upscaling-engine-off'));
      expect(_selected(tester, UpscalingEngine.hybrid), isTrue);
      expect(storage.settings[UpscalingEngine.storageKey], 'hybrid');
      expect(storage.settings[CunnyPreset.nvlStorageKey], 'balanced');
      expect(find.byType(Anime4kSamplePreview), findsNothing);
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
      await _tap(tester, _key('upscaling-engine-hybrid'));
      expect(
        tester.widget<Switch>(_key('upscaling-engine-off')).value,
        isFalse,
      );
      expect(_selected(tester, UpscalingEngine.hybrid), isFalse);
      expect(find.text('تعذّر حفظ الإعداد. حاول مرة أخرى.'), findsOneWidget);
      expect(storage.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  for (final viewport in [
    const Size(320, 568), // Small phone, Arabic controls must wrap.
    const Size(844, 390), // Player settings in landscape.
    const Size(1024, 768),
  ]) {
    testWidgets(
      'one expandable shader preview serves both engines in RTL at $viewport',
      (tester) async {
        await tester.binding.setSurfaceSize(viewport);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final storage = _Storage()
          ..settings.addAll({
            UpscalingEngine.storageKey: 'cunnyDs',
            'player_anime4k_mode': 'b',
            'player_anime4k_quality': 's',
            CunnyPreset.nvlStorageKey: 'balanced',
          });
        await _pump(
          tester,
          storage,
          const Scaffold(body: UpscalingSettingsDialog()),
        );
        final preview = find.byType(Anime4kSamplePreview);
        final trigger = _key('open-shader-preview');
        final off = _key('upscaling-engine-off');
        expect(Directionality.of(tester.element(off)), TextDirection.rtl);
        expect(tester.widget<Switch>(off).value, isFalse);
        expect(preview, findsNothing);
        expect(_key('upscaling-engine-cunnyDs'), findsNothing);
        expect(_key('open-cunny-comparison'), findsNothing);
        expect(_key('open-cunny-license'), findsNothing);
        expect(_key('component-licenses-settings'), findsNothing);
        expect(_key('component-licenses-dialog'), findsNothing);
        expect(find.text('CuNNy DS'), findsNothing);
        expect(find.text('مقارنة الصورة'), findsNothing);
        expect(find.textContaining('التراخيص'), findsNothing);
        expect(storage.writes, isEmpty);

        await _tap(tester, _key('upscaling-engine-anime4k'));
        expect(_selected(tester, UpscalingEngine.anime4k), isTrue);
        expect(_selected(tester, UpscalingEngine.hybrid), isFalse);
        expect(trigger, findsOneWidget);
        expect(
          preview,
          findsNothing,
          reason: 'Opening settings alone must not render',
        );
        final initialWrites = List.of(storage.writes);
        await _tap(tester, trigger);
        Anime4kSamplePreview activePreview() => tester.widget(preview);
        expect(activePreview().engine, UpscalingEngine.anime4k);
        expect(activePreview().mode, Anime4kMode.b);
        expect(activePreview().quality, Anime4kQuality.s);
        expect(storage.writes, initialWrites);
        await _tap(tester, _key('anime4k-mode-a'));
        expect(activePreview().mode, Anime4kMode.a);
        await _tap(tester, _key('upscaling-engine-hybrid'));
        expect(_selected(tester, UpscalingEngine.hybrid), isTrue);
        expect(_selected(tester, UpscalingEngine.anime4k), isFalse);
        expect(preview, findsOneWidget);
        expect(trigger, findsOneWidget);
        expect(activePreview().engine, UpscalingEngine.hybrid);
        expect(activePreview().nvlPreset, CunnyPreset.balanced);
        for (final preset in CunnyPreset.values) {
          expect(_key('cunny-preset-${preset.name}'), findsOneWidget);
        }
        await _tap(tester, _key('cunny-preset-quality'));
        expect(storage.settings[CunnyPreset.nvlStorageKey], 'quality');
        expect(activePreview().nvlPreset, CunnyPreset.quality);
        expect(_key('cunny-ds-sharpness-strong'), findsNothing);
        expect(_key('open-cunny-license'), findsNothing);
        expect(_key('component-licenses-settings'), findsNothing);
        expect(_key('component-licenses-dialog'), findsNothing);
        expect(_key('open-cunny-comparison'), findsNothing);
        await _tap(tester, trigger);
        expect(preview, findsNothing);
        await _tap(tester, trigger);
        expect(activePreview().engine, UpscalingEngine.hybrid);
        await _tap(tester, off);
        expect(tester.widget<Switch>(off).value, isFalse);
        expect(preview, findsNothing);
        expect(storage.settings[UpscalingEngine.storageKey], 'off');
        expect(storage.settings['player_anime4k_mode'], 'a');
        expect(storage.settings[CunnyPreset.nvlStorageKey], 'quality');
        await _tap(tester, off);
        expect(_selected(tester, UpscalingEngine.hybrid), isTrue);
        expect(storage.settings[UpscalingEngine.storageKey], 'hybrid');
        expect(
          preview,
          findsNothing,
          reason: 'resuming a session must not restart its preview',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Anime4K redownload refreshes the shared shader preview for an unchanged path',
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

      await tap(_key('open-shader-preview'));
      Anime4kSamplePreview preview() =>
          tester.widget(find.byType(Anime4kSamplePreview));
      expect(preview().shaderDirectory, '/fixture/custom');
      expect(preview().shaderRevision, 0);
      final download = find.text('إعادة التنزيل');
      await tap(download);
      expect(preview().shaderDirectory, '/fixture/installed');
      expect(preview().shaderRevision, 0);
      expect(
        reapplied,
        0,
        reason: 'The changed path already notifies playback.',
      );
      await tap(download);
      expect(preview().shaderDirectory, '/fixture/installed');
      expect(preview().shaderRevision, 1);
      expect(reapplied, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Picture panel offers Hybrid grades without the retired DS controls',
    (tester) async {
      final storage = _Storage();
      const label = 'هجين (Hybrid)';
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
      expect(find.text('قوة الحدة'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Hybrid playback status and native-size preview are distinct from the saved engine',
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
      final trigger = _key('open-shader-preview');
      await _tap(tester, trigger);
      final preview = tester.widget<Anime4kSamplePreview>(
        find.byType(Anime4kSamplePreview),
      );
      expect(preview.engine, UpscalingEngine.hybrid);
      expect(preview.nativeSize, isTrue);
      expect(storage.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
