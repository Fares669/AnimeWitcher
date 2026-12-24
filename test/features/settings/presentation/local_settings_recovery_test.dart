import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/services/download_concurrency.dart';
import 'package:animewitcher/core/services/download_parallel.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_dialogs.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/custom_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart' show Box;

import '../../../support/arabic_surface_capture.dart';

class _OfflineRegistry extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

// No real Hive directory, provider sign-in, downloader or network. This
// isolates the production settings box contract, not the settings readers.
class _PrefsBox extends Fake implements Box<dynamic> {
  _PrefsBox(Map<String, Object?> initial) : entriesByKey = {...initial};
  final Map<String, Object?> entriesByKey;
  final List<String> writes = [];

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      entriesByKey.containsKey(key) ? entriesByKey[key] : defaultValue;

  @override
  Future<void> put(dynamic key, dynamic value) async {
    writes.add(key as String);
    entriesByKey[key] = value;
  }
}

ProviderContainer _container(_PrefsBox box) {
  final store = StorageService()..debugBindSettingsBox(box);
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(store),
      extensionManagerProvider.overrideWith(_OfflineRegistry.new),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<ProviderContainer> _open(
  WidgetTester t,
  _PrefsBox box,
  SettingsSection section,
) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final container = _container(box);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: SingleChildScrollView(
              child: SettingsScreen.buildSection(context, ref, section),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return container;
}

Future<void> _openTile(WidgetTester t, String label) async {
  final title = find.text(label);
  await t.ensureVisible(title);
  await t.pumpAndSettle();
  await t.tap(title.hitTestable());
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'Unreadable queue cap still opens the sequential-download picker without a write',
    (t) async {
      final box = _PrefsBox({
        kDownloadConcurrencyStorageKey: double.nan,
        kDownloadPartsSettingKey: '8',
      });
      final container = await _open(t, box, SettingsSection.downloads);
      expect(t.takeException(), isNull);
      expect(
        find.text(downloadConcurrencySubtitle(kDownloadConcurrencyDefault)),
        findsOneWidget,
      );
      expect(container.read(generalSettingsProvider).downloadParallelParts, 8);
      await _openTile(t, downloadConcurrencyTitle());
      expect(t.widget<CustomSlider>(find.byType(CustomSlider)).value, 1);
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(box.writes, isEmpty);
      expect(box.entriesByKey[kDownloadConcurrencyStorageKey], isNaN);
    },
  );

  testWidgets(
    'Unreadable transfer width can be repaired from the manual default without changing the episode limit',
    (t) async {
      final box = _PrefsBox({
        kDownloadConcurrencyStorageKey: 3,
        kDownloadPartsSettingKey: double.infinity,
      });
      final container = await _open(t, box, SettingsSection.downloads);
      expect(t.takeException(), isNull);
      expect(
        find.text(downloadPartsSubtitle(kDownloadPartsDefault)),
        findsOneWidget,
      );
      await _openTile(t, downloadPartsTitle());
      final slider = t.widget<CustomSlider>(find.byType(CustomSlider));
      expect(slider.value, 2);
      slider.onChanged!(5);
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(CustomButton, 'حفظ'));
      await t.pumpAndSettle();
      expect(box.writes, [kDownloadPartsSettingKey]);
      expect(box.entriesByKey[kDownloadPartsSettingKey], 32);
      expect(container.read(generalSettingsProvider).downloadConcurrency, 3);
      expect(find.text(downloadPartsSubtitle(32)), findsOneWidget);
    },
  );

  testWidgets(
    'A damaged auto-source flag does not lock the viewer out of General',
    (t) async {
      const key = 'stream_source_auto_select';
      final box = _PrefsBox({
        key: 'false',
        'stream_source_quality_priority': ['720p', '1080p'],
      });
      final container = await _open(t, box, SettingsSection.sources);
      expect(t.takeException(), isNull);
      final settings = container.read(generalSettingsProvider);
      expect(settings.autoSelectStreamSource, isFalse);
      expect(box.writes, isEmpty);
      expect(
        find.byKey(const ValueKey('settings-quality-priority')),
        findsNothing,
      );
      await _openTile(t, 'الاختيار التلقائي للسيرفر');
      expect(box.writes, [key]);
      expect(box.entriesByKey[key], isTrue);
      expect(box.entriesByKey['stream_source_quality_priority'], [
        '720p',
        '1080p',
      ]);
      expect(
        find.byKey(const ValueKey('settings-quality-priority')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'A stale seek type falls back without hiding another saved player choice',
    (t) async {
      final box = _PrefsBox({
        'player_seek_duration': 'old',
        'player_hw_dec': false,
        'player_default_resize': 'Zoom',
      });
      final container = await _open(t, box, SettingsSection.player);
      final settings = await container.read(playerSettingsProvider.future);
      expect(settings.seekDuration, 10);
      expect(settings.defaultResizeMode, 'Zoom');
      expect(settings.hardwareDecoding, isFalse);
      final row = find.widgetWithText(SettingsTile, 'فك ترميز العتاد');
      final toggle = find.descendant(of: row, matching: find.byType(Switch));
      expect(t.widget<Switch>(toggle).value, isFalse);
      expect(box.writes, isEmpty);
      expect(box.entriesByKey['player_seek_duration'], 'old');
    },
  );

  test('An incompatible intro flag still consults the legacy intro-only preference', () async {
    final box = _PrefsBox({
      'player_auto_skip_segments': true,
      'player_auto_skip_intro': 0,
    });
    final settings = await _container(box).read(playerSettingsProvider.future);
    expect(settings.autoSkipIntro, isTrue);
    expect(settings.autoSkipCredits, isFalse);
    expect(box.writes, isEmpty);
  });

  test('An explicitly cleared preferred player stays cleared rather than reviving a fallback', () {
    final box = _PrefsBox({'player_preferred': null});
    final store = _container(box).read(storageServiceProvider);
    expect(
      store.getPlayerSetting<String>('player_preferred', defaultValue: 'vlc'),
      isNull,
    );
    expect(
      store.getPlayerSetting<String>('missing', defaultValue: 'vlc'),
      'vlc',
    );
    expect(box.writes, isEmpty);
  });

  test(
    'Non-scalar source ordering and untyped engine values pass through intact',
    () {
      const priorities = ['نص', '720p'];
      final box = _PrefsBox({
        'stream_source_server_priority': priorities,
        'engine': 1,
      });
      final store = _container(box).read(storageServiceProvider);
      expect(
        store.getPlayerSetting<dynamic>('stream_source_server_priority'),
        same(priorities),
      );
      expect(store.getPlayerSetting<Object>('engine'), 1);
      expect(box.writes, isEmpty);
    },
  );
}
