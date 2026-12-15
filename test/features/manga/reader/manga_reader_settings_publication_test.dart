import 'dart:async';

import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalSettings extends SettingsRepository {
  _LocalSettings(MangaReaderSettings seed)
    : persisted = seed.toJson(),
      super(StorageService());
  Map<String, dynamic> persisted;
  final publications = <MangaReaderSettings>[];
  Future<void> Function(int)? hold;

  @override
  Map<String, dynamic> getMangaReaderSettings() => Map.of(persisted);

  @override
  Future<void> saveMangaReaderSettings(Map<String, dynamic> value) async {
    publications.add(MangaReaderSettings.fromJson(value));
    await hold?.call(publications.length);
    persisted = Map.of(value);
  }
}

ProviderContainer _session(_LocalSettings settings) {
  final scope = ProviderContainer(
    overrides: [settingsRepositoryProvider.overrideWithValue(settings)],
  );
  addTearDown(scope.dispose);
  return scope;
}

const _seed = MangaReaderSettings(
  customBrightness: true,
  brightness: -40,
  defaultMode: MangaReaderMode.pagedRtl,
  showReadingMode: false,
  fullScreen: false,
  keepScreenOn: false,
);

Future<void> _turn() => Future<void>.delayed(Duration.zero);

void main() {
  test('reader C839: applying the current settings object is not a storage mutation', () async {
    final store = _LocalSettings(_seed);
    final scope = _session(store);
    final notifier = scope.read(mangaReaderSettingsProvider.notifier);
    final original = scope.read(mangaReaderSettingsProvider);
    await notifier.update((settings) => settings);
    expect(scope.read(mangaReaderSettingsProvider), same(original));
    expect(store.publications, isEmpty);
  });

  testWidgets(
    'reader C840: a real brightness drag previews immediately but saves only the freshest queued sample',
    (t) async {
      final hold = Completer<void>();
      final store = _LocalSettings(_seed)
        ..hold = (ordinal) async {
          if (ordinal == 1) await hold.future;
        };
      addTearDown(() {
        if (!hold.isCompleted) hold.complete();
      });
      final scope = _session(store);
      final work = <Future<void>>[];
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  final current = ref.watch(mangaReaderSettingsProvider);
                  return MangaReaderSettingsPanel(
                    settings: current,
                    mode: current.defaultMode,
                    doublePage: false,
                    initialTab: MangaReaderPanelTab.filter,
                    onMode: (_) {},
                    onDoublePage: (_) {},
                    onUpdate: (change) => work.add(
                      ref
                          .read(mangaReaderSettingsProvider.notifier)
                          .update(change),
                    ),
                    onOpenAllSettings: () {},
                  );
                },
              ),
            ),
          ),
        ),
      );
      final brightness = find.byKey(
        const ValueKey('manga-reader-slider-brightness'),
      );
      await t.pump();
      expect(brightness, findsOneWidget);
      final area = t.getRect(brightness);
      final gesture = await t.startGesture(area.center);
      for (var i = 1; i <= 18; i++) {
        await gesture.moveTo(
          Offset(area.center.dx + area.width * .4 * i / 18, area.center.dy),
        );
        await t.pump(const Duration(milliseconds: 12));
      }
      await gesture.up();
      await t.pump();
      final selected = scope.read(mangaReaderSettingsProvider).brightness;
      expect(selected, isNot(-40));
      expect(work.length, greaterThan(8));
      expect(t.widget<Slider>(brightness).value, selected);
      final concurrent = store.publications.length;
      final events = work.length;
      hold.complete();
      await t.pump();
      await Future.wait(work);
      final committed = store.publications.length;
      debugPrint(
        'READER_SETTINGS_SLIDER events=$events inFlight=$concurrent committed=$committed',
      );
      expect(
        MangaReaderSettings.fromJson(store.persisted).brightness,
        selected,
      );
      expect(concurrent, 1);
      expect(store.publications, hasLength(2));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  test('reader C841: an earlier settings write failure cannot prevent a later user preference from persisting', () async {
    final hold = Completer<void>();
    final store = _LocalSettings(_seed)
      ..hold = (ordinal) async {
        if (ordinal == 1) await hold.future;
      };
    final scope = _session(store);
    final notifier = scope.read(mangaReaderSettingsProvider.notifier);
    final first = expectLater(
      notifier.update((current) => current.copyWith(brightness: -25)),
      throwsStateError,
    );
    await _turn();
    final second = notifier.update(
      (current) => current.copyWith(brightness: -9),
    );
    hold.completeError(StateError('synthetic unavailable settings store'));
    await first;
    await second;
    expect(scope.read(mangaReaderSettingsProvider).brightness, -9);
    expect(MangaReaderSettings.fromJson(store.persisted).brightness, -9);
  });

  test('reader C842: a completed settings write survives provider recreation with global and per-book choices intact', () async {
    final store = _LocalSettings(_seed);
    final scope = _session(store);
    await scope
        .read(mangaReaderSettingsProvider.notifier)
        .update(
          (settings) => settings
              .copyWith(defaultMode: MangaReaderMode.vertical)
              .withMangaMode('first', MangaReaderMode.webtoon)
              .withMangaDoublePage('first', false),
        );
    final fresh = _session(store).read(mangaReaderSettingsProvider);
    expect(fresh.modeForManga('first'), MangaReaderMode.webtoon);
    expect(fresh.modeForManga('second'), MangaReaderMode.vertical);
    expect(fresh.personalDoublePage['first'], isFalse);
    expect(fresh.personalDoublePage.containsKey('second'), isFalse);
  });

  test('reader C843: a later reader settings action must not claim durability before the pending predecessor is settled', () async {
    final hold = Completer<void>();
    final store = _LocalSettings(_seed)
      ..hold = (ordinal) async {
        if (ordinal == 1) await hold.future;
      };
    final scope = _session(store);
    final notifier = scope.read(mangaReaderSettingsProvider.notifier);
    final first = notifier.update(
      (current) => current.copyWith(brightness: -20),
    );
    await _turn();
    var secondReported = false;
    final second = notifier
        .update((current) => current.copyWith(invertedColors: true))
        .then((_) => secondReported = true);
    await _turn();
    final returnedBeforeDurableOrder = secondReported;
    hold.complete();
    await first;
    await second;
    expect(returnedBeforeDurableOrder, isFalse);
    expect(MangaReaderSettings.fromJson(store.persisted).brightness, -20);
    expect(
      MangaReaderSettings.fromJson(store.persisted).invertedColors,
      isTrue,
    );
  });

  test(
    'reader C846: Reset cannot be overwritten by previously queued adjustments',
    () async {
      final hold = Completer<void>();
      final store = _LocalSettings(_seed)
        ..hold = (ordinal) async {
          if (ordinal == 1) await hold.future;
        };
      final scope = _session(store);
      final notifier = scope.read(mangaReaderSettingsProvider.notifier);
      final first = notifier.update(
        (current) => current.copyWith(brightness: -75),
      );
      await _turn();
      final intermediate = notifier.update(
        (current) => current.withMangaMode('changed', MangaReaderMode.webtoon),
      );
      final reset = notifier.reset();
      expect(
        scope.read(mangaReaderSettingsProvider).toJson(),
        const MangaReaderSettings().toJson(),
      );
      hold.complete();
      await Future.wait([first, intermediate, reset]);
      expect(store.persisted, const MangaReaderSettings().toJson());
    },
  );
}
