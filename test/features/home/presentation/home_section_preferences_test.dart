import 'dart:async';

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/home_section_preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  final writes = <(String, String?)>[];
  Completer<void>? gate;

  @override
  Future<void> setString(String key, String? value) async {
    writes.add((key, value));
    final wait = gate;
    if (wait != null) {
      gate = null;
      await wait.future;
    }
    await super.setString(key, value);
  }
}

ProviderContainer _container(_Storage storage) {
  final container = ProviderContainer(
    overrides: [storageServiceProvider.overrideWithValue(storage)],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  test('default respects catalog order; read does not initialize storage', () {
    final storage = _Storage();
    final prefs = _container(storage).read(homeSectionPreferencesProvider);
    expect(prefs.arrange(['news', 'recent'], (id) => id), ['news', 'recent']);
    expect(storage.writes, isEmpty);
  });

  test('new upcoming shelf fits legacy saved order without changing edits', () async {
    final storage = _Storage()
      ..settings['home_section_preferences'] =
          '{"order":["featured","continue_watching","news","recent"],"hidden":[]}';
    final container = _container(storage);
    final prefs = container.read(homeSectionPreferencesProvider);
    const id = upcomingEpisodesHomeSectionId;
    const available = ['featured', 'continue_watching', id, 'recent', 'news'];
    expect(prefs.arrange(available, (id) => id), [
      'featured', 'continue_watching', id, 'news', 'recent',
    ]);
    expect(storage.writes, isEmpty);
    await container.read(homeSectionPreferencesProvider.notifier).save(
      order: [id, 'featured', 'continue_watching', 'news', 'recent'],
      hidden: {id},
    );
    final revised = container.read(homeSectionPreferencesProvider);
    expect(revised.arrange(available, (id) => id),
        ['featured', 'continue_watching', 'news', 'recent']);
    expect(revised.arrange(available, (id) => id, includeHidden: true).first, id);
  });

  test(
    'one persisted draft reorders and hides sections without phantom rows',
    () async {
      final storage = _Storage();
      final container = _container(storage);
      final editor = container.read(homeSectionPreferencesProvider.notifier);
      await editor.save(
        order: ['news', 'recent', 'recent', 'continue_watching'],
        hidden: {'recent', 'not_an_editable_section'},
      );
      expect(storage.writes, hasLength(1));

      final restarted = _container(storage)
          .read(homeSectionPreferencesProvider);
      const available = ['recent', 'featured_new', 'news', 'news'];
      expect(restarted.arrange(available, (id) => id), [
        'news',
        'featured_new',
      ]);
      expect(restarted.arrange(available, (id) => id, includeHidden: true), [
        'news',
        'recent',
        'featured_new',
      ]);
      expect(restarted.hidden, {'recent'});
      expect(() => restarted.hidden.clear(), throwsUnsupportedError);
      expect(() => restarted.order.clear(), throwsUnsupportedError);
    },
  );

  test(
    'an absent section keeps its order slot and hidden state until reset',
    () async {
      final storage = _Storage();
      final container = _container(storage);
      final editor = container.read(homeSectionPreferencesProvider.notifier);
      await editor.save(order: ['news', 'manga', 'recent'], hidden: {'manga'});
      await editor.save(order: ['recent', 'news'], hidden: {'news'});
      final saved = container.read(homeSectionPreferencesProvider);
      expect(saved.order, ['recent', 'manga', 'news']);
      expect(saved.hidden, {'manga', 'news'});

      await editor.reset();
      final reset = _container(storage).read(homeSectionPreferencesProvider);
      expect(reset.order, isEmpty);
      expect(reset.hidden, isEmpty);
      expect(storage.writes.last.$2, isNull);
    },
  );

  test(
    'restore plus new edit drops unavailable preferences in the same write',
    () async {
      final storage = _Storage();
      final container = _container(storage);
      final editor = container.read(homeSectionPreferencesProvider.notifier);
      await editor.save(order: ['old', 'news'], hidden: {'old'});
      await editor.save(
        order: ['news', 'recent'],
        hidden: {'recent'},
        restoreDefaults: true,
      );
      final saved = container.read(homeSectionPreferencesProvider);
      expect(saved.order, ['news', 'recent']);
      expect(saved.hidden, {'recent'});
      expect(storage.writes, hasLength(2));
    },
  );

  test('invalid disk data falls back without rewriting it', () {
    final storage = _Storage()
      ..settings['home_section_preferences'] = '{"order":42,"hidden":false}';
    final prefs = _container(storage).read(homeSectionPreferencesProvider);
    expect(prefs.order, isEmpty);
    expect(prefs.hidden, isEmpty);
    expect(storage.writes, isEmpty);
  });

  test(
    'a failed write does not publish; a queued second draft still saves',
    () async {
      final waiting = Completer<void>();
      final storage = _Storage()..gate = waiting;
      final container = _container(storage);
      final editor = container.read(homeSectionPreferencesProvider.notifier);
      final first = editor.save(order: ['recent', 'news'], hidden: {'news'});
      final firstFailed = expectLater(first, throwsStateError);
      final second = editor.save(
        order: ['news', 'recent'],
        hidden: {'news', 'recent'},
      );
      final before = container.read(homeSectionPreferencesProvider);
      expect(before.order, isEmpty);
      waiting.completeError(StateError('test disk write failure'));
      await firstFailed;
      await second;
      expect(storage.writes, hasLength(2));
      final after = container.read(homeSectionPreferencesProvider);
      expect(after.order, ['news', 'recent']);
      expect(after.arrange(['recent', 'news'], (id) => id), isEmpty);
    },
  );
}
