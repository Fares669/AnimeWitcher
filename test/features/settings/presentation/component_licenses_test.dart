import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _directory = 'assets/cunny/licenses/';
const _names = [
  'NOTICE.txt',
  'Anime4K-Restore-MIT.txt',
  'COPYING.LESSER',
  'COPYING',
];

class _ObservedBundle extends CachingAssetBundle {
  final reads = <String>[];
  bool rejectNotices = false;

  @override
  Future<ByteData> load(String key) => rootBundle.load(key);

  @override
  Future<String> loadString(String key, {bool cache = true}) {
    if (key.startsWith(_directory)) {
      reads.add(key);
      if (rejectNotices) return Future.error(StateError('asset unavailable'));
    }
    return rootBundle.loadString(key, cache: cache);
  }
}

void main() {
  testWidgets(
    'About opens all four bundled notices on demand and handles unreadable assets',
    (tester) async {
      final bundle = _ObservedBundle();
      final paths = [for (final name in _names) '$_directory$name'];
      final expected = await tester.runAsync(
        () async =>
            (await Future.wait(paths.map(rootBundle.loadString))).join('\n\n'),
      );
      expect(expected, contains('LGPL-3.0-or-later'));
      expect(expected, contains('Copyright (c) 2019-2021 bloc97'));
      expect(expected, contains('GNU LESSER GENERAL PUBLIC LICENSE'));
      expect(expected, contains('GNU GENERAL PUBLIC LICENSE'));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
            appVersionProvider.overrideWith((ref) async => 'test'),
            deviceProfileProvider.overrideWith(
              (ref) async => const DeviceProfile(),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: DefaultAssetBundle(
              bundle: bundle,
              child: const SettingsScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final tile = find.byKey(const ValueKey('component-licenses-settings'));
      final scroller = find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        tile,
        300,
        scrollable: scroller,
        maxScrolls: 60,
      );
      await Scrollable.ensureVisible(tester.element(tile), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: tile, matching: find.text('تراخيص المكوّنات')),
        findsOneWidget,
      );
      expect(bundle.reads, isEmpty);

      final dialog = find.byKey(const ValueKey('component-licenses-dialog'));
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);
      expect(bundle.reads, orderedEquals(paths));
      final text = find.descendant(
        of: dialog,
        matching: find.byType(SelectableText),
      );
      expect(tester.widget<SelectableText>(text).data, expected);
      final close = find.descendant(of: dialog, matching: find.text('إغلاق'));
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);

      bundle.rejectNotices = true;
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.text('تعذّر فتح نص الترخيص.'), findsOneWidget);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
