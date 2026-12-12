import 'dart:async';

import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _LanguageStorage extends StorageService {
  _LanguageStorage([this.language]);

  String? language;
  final writes = <String>[];
  Completer<void>? hold;
  bool failNext = false;

  @override
  String getLanguage() => language ?? 'ar';

  @override
  Future<void> setLanguage(String value) async {
    writes.add(value);
    if (hold case final pending?) {
      hold = null;
      await pending.future;
    }
    if (failNext) {
      failNext = false;
      throw StateError('synthetic language save failure');
    }
    language = value;
  }
}

ProviderContainer _container(_LanguageStorage storage) => ProviderContainer(
  overrides: [storageServiceProvider.overrideWithValue(storage)],
);

const _label = ValueKey<String>('localized-probe');

Future<void> _pumpLocale(WidgetTester tester, _LanguageStorage storage) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [storageServiceProvider.overrideWithValue(storage)],
      child: Consumer(
        builder: (context, ref, _) => MaterialApp(
          locale: ref.watch(localeProvider).localeOverride,
          localeListResolutionCallback: resolveAppLocale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Builder(
            builder: (context) => Column(
              children: [
                Text(AppLocalizations.of(context)!.home, key: _label),
                Text(
                  appText(
                    context,
                    english: 'Settings detail',
                    arabic: 'تفصيل الإعدادات',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _verifyBody(WidgetTester tester, Locale locale, TextDirection direction) {
  final context = tester.element(find.byKey(_label));
  expect(Localizations.localeOf(context), locale);
  expect(Directionality.of(context), direction);
}

void main() {
  test('Locale policy: defaults to Arabic without rewriting an unreadable or unknown preference', () {
    for (final raw in [null, '', 'fr', 'ar', 'ar-EG']) {
      final storage = _LanguageStorage(raw);
      final container = _container(storage);
      expect(container.read(localeProvider), AppLanguage.arabic);
      expect(storage.language, raw);
      expect(storage.writes, isEmpty);
      container.dispose();
    }
    expect(
      readAppLanguage(() => throw StateError('unavailable store')),
      AppLanguage.arabic,
    );
    expect(
      AppLocalizations.supportedLocales,
      unorderedEquals([const Locale('ar'), const Locale('en')]),
    );
  });

  test('Locale policy: saved regional English survives launch and the stored selection persists', () async {
    final storage = _LanguageStorage('en_GB');
    final first = _container(storage);
    expect(first.read(localeProvider), AppLanguage.english);
    expect(storage.writes, isEmpty);
    await first.read(localeProvider.notifier).select(AppLanguage.system);
    await first.read(localeProvider.notifier).select(AppLanguage.system);
    expect(storage.writes, ['system']);
    first.dispose();

    final restarted = _container(storage);
    addTearDown(restarted.dispose);
    expect(restarted.read(localeProvider), AppLanguage.system);
    expect(restarted.read(localeProvider).localeOverride, isNull);
  });

  test('Locale policy: ordered saves preserve the most recent choice while the first write is pending', () async {
    final block = Completer<void>();
    final storage = _LanguageStorage('ar')..hold = block;
    final container = _container(storage);
    addTearDown(container.dispose);
    final locale = container.read(localeProvider.notifier);
    final first = locale.select(AppLanguage.english);
    final second = locale.select(AppLanguage.arabic);
    await Future<void>.delayed(Duration.zero);
    expect(storage.writes, ['en']);
    expect(container.read(localeProvider), AppLanguage.arabic);
    block.complete();
    await Future.wait([first, second]);

    expect(storage.writes, ['en', 'ar']);
    expect(storage.language, 'ar');
    expect(container.read(localeProvider), AppLanguage.arabic);
  });

  test('Locale policy: a failed save keeps the committed choice and does not break the next save', () async {
    final storage = _LanguageStorage('ar')..failNext = true;
    final container = _container(storage);
    addTearDown(container.dispose);
    final locale = container.read(localeProvider.notifier);
    await expectLater(locale.select(AppLanguage.english), throwsStateError);
    expect(container.read(localeProvider), AppLanguage.arabic);
    expect(storage.language, 'ar');
    await locale.select(AppLanguage.english);
    expect(container.read(localeProvider), AppLanguage.english);
    expect(storage.language, 'en');
  });

  testWidgets(
    'Locale policy: a fresh install remains Arabic RTL on an English device',
    (tester) async {
      tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      final storage = _LanguageStorage();
      await _pumpLocale(tester, storage);
      _verifyBody(tester, const Locale('ar'), TextDirection.rtl);
      expect(find.text('الرئيسية'), findsOneWidget);
      expect(find.text('تفصيل الإعدادات'), findsOneWidget);
      expect(storage.writes, isEmpty);
    },
  );

  testWidgets(
    'Locale policy: device mode reacts to English, Arabic, fallback, and language order',
    (tester) async {
      tester.platformDispatcher.localesTestValue = [const Locale('en', 'GB')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      final storage = _LanguageStorage('system');
      await _pumpLocale(tester, storage);
      _verifyBody(tester, const Locale('en'), TextDirection.ltr);
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Settings detail'), findsOneWidget);

      tester.platformDispatcher.localesTestValue = [const Locale('ar', 'EG')];
      await tester.pumpAndSettle();
      _verifyBody(tester, const Locale('ar'), TextDirection.rtl);
      expect(find.text('الرئيسية'), findsOneWidget);

      tester.platformDispatcher.localesTestValue = [const Locale('fr', 'FR')];
      await tester.pumpAndSettle();
      _verifyBody(tester, const Locale('ar'), TextDirection.rtl);

      tester.platformDispatcher.localesTestValue = [
        const Locale('fr', 'FR'),
        const Locale('en', 'AU'),
        const Locale('ar', 'SA'),
      ];
      await tester.pumpAndSettle();
      _verifyBody(tester, const Locale('en'), TextDirection.ltr);
      expect(storage.language, 'system');
      expect(storage.writes, isEmpty);
    },
  );

  test(
    'Locale policy: English retains episode/plural placeholders and user text',
    () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final ar = await AppLocalizations.delegate.load(const Locale('ar'));
      expect(en.episodesCount(1, 0), '1 episode • 0 complete');
      expect(en.episodesCount(3, 2), '3 episodes • 2 complete');
      expect(en.mangaChapterCount(1), '1 chapter');
      expect(en.mangaChapterCount(2), '2 chapters');
      expect(en.seasonWithEpisodes('2B', 1), 'Season 2B (1 episode)');
      expect(en.resumesAutomatically(1), 'Resumes automatically in one second');
      expect(en.resumesAutomatically(3), 'Resumes automatically in 3 seconds');
      expect(en.errorPrefix('x < y'), 'Error: x < y');
      expect(en.playEpisode('Play', '2B', 12), 'Play S2B E12');
      expect(ar.mangaChapterCount(2), 'فصلان');
    },
  );
}
