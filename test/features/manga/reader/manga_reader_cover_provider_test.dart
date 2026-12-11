import 'dart:async';

import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_cover_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final class _FakeCoverSettingsRepository extends SettingsRepository {
  _FakeCoverSettingsRepository() : super(StorageService());

  final writes = <Map<String, String>>[];
  Future<void> Function(int)? beforePublication;
  Map<String, String> covers = <String, String>{
    'https://animewitcher.com/manga/old': 'file:///old.webp',
  };

  @override
  Map<String, String> getMangaReaderCustomCovers() =>
      Map<String, String>.from(covers);

  @override
  Future<void> saveMangaReaderCustomCovers(Map<String, String> value) async {
    writes.add(Map<String, String>.of(value));
    await beforePublication?.call(writes.length);
    covers = Map<String, String>.from(value);
  }
}

MangaReaderCustomCoversNotifier _notifier(
  _FakeCoverSettingsRepository store, {
  void Function(ProviderContainer)? bind,
}) {
  final container = ProviderContainer(
    overrides: [settingsRepositoryProvider.overrideWithValue(store)],
  );
  addTearDown(container.dispose);
  bind?.call(container);
  return container.read(mangaReaderCustomCoversProvider.notifier);
}

void main() {
  test('reader C818: delayed cover metadata publications cannot overwrite a newer independent title', () async {
    final store = _FakeCoverSettingsRepository();
    final pending = Completer<void>();
    store.beforePublication = (number) async {
      if (number == 1) await pending.future;
    };
    addTearDown(() {
      if (!pending.isCompleted) pending.complete();
    });
    final notifier = _notifier(store);
    final first = notifier.setCover('fixture:book/A', 'file:///new-A.gif');
    await Future<void>.delayed(Duration.zero);
    final second = notifier.setCover('fixture:book/B', 'file:///new-B.gif');
    await Future<void>.delayed(Duration.zero);
    expect(
      store.writes,
      hasLength(1),
      reason: 'replacement metadata must wait on its predecessor',
    );
    pending.complete();
    await Future.wait([first, second]);
    expect(store.covers['fixture:book/A'], 'file:///new-A.gif');
    expect(store.covers['fixture:book/B'], 'file:///new-B.gif');
  });

  test('reader C819: cover publication failure does not leave a phantom in the visible local setting', () async {
    final store = _FakeCoverSettingsRepository();
    late ProviderContainer container;
    final notifier = _notifier(store, bind: (value) => container = value);
    store.beforePublication = (_) async =>
        throw StateError('synthetic save failure');
    const key = 'https://animewitcher.com/manga/old';
    await expectLater(
      notifier.setCover(key, 'file:///phantom.gif'),
      throwsStateError,
    );
    expect(store.covers[key], 'file:///old.webp');
    expect(
      container.read(mangaReaderCustomCoversProvider)[key],
      'file:///old.webp',
    );
  });

  test('reader C829: equivalent trimmed cover identities stay canonical and blank arguments cannot persist', () async {
    final store = _FakeCoverSettingsRepository();
    final notifier = _notifier(store);
    const key = 'fixture:book:canonical';
    await notifier.setCover('  $key ', '  file:///new.gif ');
    await notifier.setCover(key, 'file:///replacement.gif');
    await notifier.setCover('   ', 'file:///ignored.png');
    await notifier.setCover(key, '  ');
    expect(store.covers[key], 'file:///replacement.gif');
    expect(store.covers.keys.where((value) => value.trim() == key), [key]);
    expect(store.writes, hasLength(2));
  });

  test('reader C830: one failed queued cover write cannot poison a later independent update', () async {
    final store = _FakeCoverSettingsRepository();
    final pending = Completer<void>();
    store.beforePublication = (number) =>
        number == 1 ? pending.future : Future.value();
    final notifier = _notifier(store);
    final failure = expectLater(
      notifier.setCover('fixture:failed', 'file:///must-not-publish.png'),
      throwsStateError,
    );
    await Future<void>.delayed(Duration.zero);
    final success = notifier.setCover(
      'fixture:successful',
      'file:///published.png',
    );
    pending.completeError(StateError('synthetic first failure'));
    await failure;
    await success;
    expect(store.covers.containsKey('fixture:failed'), isFalse);
    expect(store.covers['fixture:successful'], 'file:///published.png');
  });

  test(
    'reader custom cover persists per Manga without touching cloud item',
    () async {
      final repository = _FakeCoverSettingsRepository();
      final container = ProviderContainer(
        overrides: [settingsRepositoryProvider.overrideWithValue(repository)],
      );
      addTearDown(container.dispose);

      expect(
        container.read(
          mangaReaderCustomCoversProvider,
        )['https://animewitcher.com/manga/old'],
        'file:///old.webp',
      );

      await container
          .read(mangaReaderCustomCoversProvider.notifier)
          .setCover(
            'https://animewitcher.com/manga/m1',
            'file:///covers/m1.webp',
          );

      expect(
        repository.covers['https://animewitcher.com/manga/m1'],
        'file:///covers/m1.webp',
      );
      expect(
        container.read(
          mangaReaderCustomCoversProvider,
        )['https://animewitcher.com/manga/m1'],
        'file:///covers/m1.webp',
      );
    },
  );
}
