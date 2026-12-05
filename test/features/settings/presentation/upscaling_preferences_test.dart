import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/player/data/upscaling_runtime.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/features/settings/presentation/widgets/upscaling_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

Future<void> _pump(WidgetTester tester, _Storage storage, Widget entry) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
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
        expect(settings.cunnyPreset, CunnyPreset.ultraPerformance);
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
    await settings.setUpscalingEngine(UpscalingEngine.cunny);
    await settings.setCunnyPreset(CunnyPreset.quality);
    await settings.setShowPip(false);
    expect(
      first.read(playerSettingsProvider).requireValue.anime4kEnabled,
      isFalse,
    );
    first.dispose();

    final second = _container(storage);
    var restored = await second.read(playerSettingsProvider.future);
    expect(restored.upscalingEngine, UpscalingEngine.cunny);
    expect(restored.cunnyPreset, CunnyPreset.quality);
    final setter = second.read(playerSettingsProvider.notifier);
    await setter.setUpscalingEngine(UpscalingEngine.off);
    await setter.setAnime4kEnabled(true); // Old onboarding/settings action.
    restored = second.read(playerSettingsProvider).requireValue;
    expect(restored.upscalingEngine, UpscalingEngine.anime4k);
    expect(restored.anime4kMode, Anime4kMode.c);
    expect(restored.anime4kQuality, Anime4kQuality.l);
    expect(restored.cunnyPreset, CunnyPreset.quality);
    second.dispose();
  });

  testWidgets(
    'actual Settings page selects CuNNy or Off without touching saved Anime4K',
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
      expect(find.byType(CunnyComparisonDialog), findsNothing);
      expect(find.byKey(const ValueKey('cunny-preset-balanced')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('upscaling-engine-cunny')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cunny-preset-balanced')));
      await tester.pumpAndSettle();
      expect(storage.settings[UpscalingEngine.storageKey], 'cunny');
      expect(storage.settings[CunnyPreset.storageKey], 'balanced');
      await tester.tap(find.byKey(const ValueKey('upscaling-engine-off')));
      await tester.pumpAndSettle();
      expect(storage.settings[UpscalingEngine.storageKey], 'off');
      expect(storage.settings['player_anime4k_mode'], 'b');
      expect(storage.settings['player_anime4k_enabled'], isFalse);
      expect(storage.settings[CunnyPreset.storageKey], 'balanced');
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
      await tester.tap(find.byKey(const ValueKey('upscaling-engine-cunny')));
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
    'comparison loads a matched pair on demand; slider does not rebuild images or select an engine',
    (tester) async {
      final storage = _Storage();
      await _pump(
        tester,
        storage,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showUpscalingSettings(context),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(storage.writes, isEmpty);
      await tester.tap(find.byKey(const ValueKey('open-cunny-comparison')));
      await tester.pumpAndSettle();
      final finder = find.descendant(
        of: find.byType(CunnyComparisonDialog),
        matching: find.byType(RawImage),
      );
      await pumpUntil(
        tester,
        () =>
            finder.evaluate().length == 2 &&
            tester.widgetList<RawImage>(finder).every((w) => w.image != null),
        'both 256x256 benchmark crops decoded',
      );
      final layers = find.descendant(
        of: find.byType(CunnyComparisonDialog),
        matching: find.byType(Image),
      );
      final before = tester.widgetList<Image>(layers).toList();
      for (final (name, hash) in const [
        (
          'off',
          '7c305440bab21eff429ce58fc7f94c5d5bbc93b3718fb3a7bd64d9bfbd82e85d',
        ),
        (
          'cunny',
          'bbf7a9742abe2c0ee2199b0e01c5f7d4ddf70ed1e5477681418d6faaae4007bb',
        ),
      ]) {
        final digest = await tester.runAsync(() async {
          final bytes = await rootBundle.load(
            'docs/cunny/benchmarks/visual/$name.png',
          );
          return sha256
              .convert(
                bytes.buffer.asUint8List(
                  bytes.offsetInBytes,
                  bytes.lengthInBytes,
                ),
              )
              .toString();
        });
        expect(digest, hash);
      }
      for (final img in tester.widgetList<RawImage>(finder)) {
        expect((img.image!.width, img.image!.height), (256, 256));
      }
      for (final (control, value) in [
        ('cunny-compare-original', 1.0),
        ('cunny-compare-processed', 0.0),
      ]) {
        final target = find.byKey(ValueKey(control));
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pump();
        expect(tester.widget<Slider>(find.byType(Slider)).value, value);
        final after = tester.widgetList<Image>(layers).toList();
        expect(
          identical(before.first, after.first) &&
              identical(before.last, after.last),
          isTrue,
        );
      }
      final config = createLocalImageConfiguration(
        tester.element(layers.first),
      );
      final keys = await Future.wait(
        before.map((w) => w.image.obtainKey(config)),
      );
      final cache = PaintingBinding.instance.imageCache;
      expect(keys.every((key) => cache.statusForKey(key).live), isTrue);
      final alternative = find.byKey(const ValueKey('cunny-baseline-anime4k'));
      await tester.ensureVisible(alternative);
      await tester.tap(alternative);
      await tester.pumpAndSettle();
      await pumpUntil(
        tester,
        () =>
            tester.widgetList<RawImage>(finder).length == 2 &&
            tester.widgetList<RawImage>(finder).every((w) => w.image != null),
        'optional matched Anime4K reference',
      );
      final models = tester
          .widgetList<Image>(layers)
          .map((w) => (w.image as AssetImage).assetName)
          .toList();
      expect(
        models,
        containsAll([
          'docs/cunny/benchmarks/visual/cunny.png',
          'docs/cunny/benchmarks/visual/anime4k.png',
        ]),
      );
      final anime4kKey = await tester
          .widgetList<Image>(layers)
          .last
          .image
          .obtainKey(config);
      final allKeys = [...keys, anime4kKey];
      Navigator.of(tester.element(layers.first)).pop();
      await tester.pumpAndSettle();
      await pumpUntil(
        tester,
        () => allKeys.every((key) => cache.statusForKey(key).untracked),
        'only the route-specific decoded preview keys released',
      );
      expect(storage.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'actual backend status is distinct from the requested preference and model attribution is offline',
    (tester) async {
      final status = ValueNotifier(CunnyPlaybackStatus.checking);
      addTearDown(status.dispose);
      final storage = _Storage()
        ..settings[UpscalingEngine.storageKey] = 'cunny';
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
      expect(find.textContaining('لا يمكن تطبيق CuNNy'), findsOneWidget);
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('upscaling-engine-cunny')),
            )
            .selected,
        isTrue,
      );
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
      expect(text, contains('Copyright (c) 2024 funnyplanter'));
      expect(text, contains('GNU LESSER GENERAL PUBLIC LICENSE'));
      expect(text, contains('GNU GENERAL PUBLIC LICENSE'));
      expect(storage.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
