import 'dart:convert';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/witanime_account_models.dart';
import 'package:animewitcher/core/account/witanime_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/storage/witanime_library_service.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_screen.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/widgets/bookmarks_tab.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/underline_segment_tabs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('AW_WITANIME_BADGE_STOCK');

const _owner = 'fixture-badge-owner';
const _other = 'fixture-other-owner';
String _key(String owner) =>
    'witanime_lib_v1:${base64Url.encode(utf8.encode(owner))}';

final class _Storage extends MemoryStorageService {
  final badgeReads = <String>[];
  int cardReads = 0;
  bool recording = false;

  @override
  String getSelectedLibraryCategory() => 'watching';

  @override
  List<MultimediaItem> getLibraryItems({String? category}) =>
      category != null && category != 'watching'
      ? const []
      : [
          MultimediaItem(
            title: 'Native manga',
            url: 'https://fixture.invalid/manga',
            posterUrl: '',
            contentType: MultimediaContentType.manga,
          ),
        ];

  @override
  String? getString(String key) {
    if (recording && key.startsWith('witanime_lib_v1:')) {
      final trace = StackTrace.current.toString();
      if (trace.contains('Library._countProjection') &&
          trace.contains('WitanimeLibraryService._readEntries')) {
        badgeReads.add(key);
      } else if (trace.contains('Library._visibleItems')) {
        cardReads++;
      }
    }
    return super.getString(key);
  }
}

final class _Tokens extends SecureTokenStorage {
  _Tokens(super.legacy);
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

final class _AccountOffline extends Fake implements WitanimeAccountBackend {
  @override
  Future<WitanimeProfile?> fetchProfile(String sessionCookie) async =>
      WitanimeProfile(
        accountId: sessionCookie == 'fixture-cookie-a' ? _owner : _other,
        displayName: 'حساب محلي للاختبار',
      );
}

final class _LibraryOffline extends Fake implements WitanimeLibraryBackend {
  int refreshes = 0;
  int favoriteWrites = 0;
  int denials = 0;

  @override
  Future<List<WitanimeStoredLibraryEntry>> fetchLists({
    required String sessionCookie,
  }) async {
    refreshes++;
    throw const WitanimeTransientSyncException('fixture has no remote network');
  }

  @override
  Future<void> setFavorite({
    required String sessionCookie,
    required String workUrl,
    required bool favorite,
  }) async {
    expect(sessionCookie, 'fixture-cookie-a');
    if (workUrl == _item(6).url) {
      denials++;
      throw const WitanimePermanentRejectionException(
        'fixture denied',
        statusCode: 403,
      );
    }
    expect(workUrl, _item(3).url);
    expect(favorite, isTrue);
    favoriteWrites++;
  }
}

// Observe real public service returns without replacing any decode or item
// sorting behavior. Visible card reads have a different stack and are excluded.
final class _ObservedLibrary extends WitanimeLibraryService {
  _ObservedLibrary({
    required _Storage storage,
    required super.accountService,
    required super.backend,
  }) : _storage = storage,
       super(storage: storage);

  final _Storage _storage;
  final orderedBadgeLists = <LibraryCategory, List<MultimediaItem>>{};

  @override
  List<MultimediaItem> itemsForCategory(LibraryCategory category) {
    final items = super.itemsForCategory(category);
    if (_storage.recording &&
        StackTrace.current.toString().contains('Library._countProjection')) {
      expect(orderedBadgeLists.containsKey(category), isFalse);
      orderedBadgeLists[category] = items;
    }
    return items;
  }
}

final class _EmptyHistory extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
  @override
  Future<void> refreshFromServer() async {}
}

MultimediaItem _item(int index) => MultimediaItem(
  title: 'عنوان القائمة $index',
  url: 'https://witanime.site/anime/fixture-$index',
  posterUrl: '',
  provider: WitanimeProvider.id,
);

String _rows(int count) {
  const categories = [
    LibraryCategory.watching,
    LibraryCategory.planToWatch,
    LibraryCategory.completed,
  ];
  return jsonEncode({
    for (var index = 0; index < count; index++)
      _item(index).url:
          WitanimeStoredLibraryEntry(
              item: _item(index),
              category: categories[index % categories.length],
              favorite: index % 4 == 0,
              confirmedFavorite: index % 4 == 0,
              updatedAtMillis: index + 1,
            ).toJson()
            ..['category'] = index == 1
                ? 'pin'
                : categories[index % categories.length].storageKey,
    // Same exact decoder must keep ignoring invalid or incomplete stored rows.
    'invalid-row': const {'item': 7, 'favorite': true},
  });
}

void main() {
  testWidgets(
    'signed-in Arabic Library tallies Witanime badges without materializing unused sorted lists',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final storage = _Storage();
      final tokens = _Tokens(storage);
      await storage.setString(_key(_owner), _rows(240));
      await storage.setString(_key(_other), _rows(12));
      final account = WitanimeAccountService(
        tokenStorage: tokens,
        backend: _AccountOffline(),
      );
      final offline = _LibraryOffline();
      final library = _ObservedLibrary(
        storage: storage,
        accountService: account,
        backend: offline,
      );
      addTearDown(account.dispose);
      addTearDown(library.dispose);
      await account.completeBrowserAuth(sessionCookie: 'fixture-cookie-a');
      expect(account.accountId, _owner);
      final catalog = WitanimeProvider(
        (_, {cancelToken}) async => throw StateError('real catalog forbidden'),
      );
      storage.recording = true;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeProviderProvider.overrideWithValue(catalog),
            storageServiceProvider.overrideWithValue(storage),
            secureTokenStorageProvider.overrideWithValue(tokens),
            witanimeAccountServiceProvider.overrideWithValue(account),
            witanimeLibraryServiceProvider.overrideWithValue(library),
            watchHistoryProvider.overrideWith(_EmptyHistory.new),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const LibraryScreen(),
          ),
        ),
      );
      storage.recording = false;
      // Strict first Android frame only: post-frame refresh may publish secondary
      // state, but it does not build a second badge projection in this frame.
      expect(
        storage.badgeReads,
        List<String>.filled(_stock ? 4 : 1, _key(_owner)),
      );
      expect(storage.cardReads, greaterThan(0));
      final firstReadCount = storage.badgeReads.length;
      final outputs = library.orderedBadgeLists;
      if (_stock) {
        expect(outputs.keys, orderedEquals(LibraryCategory.witanimeValues));
        expect(outputs.values.map((items) => items.length), [60, 80, 80, 80]);
        final favorites = outputs[LibraryCategory.favorite]!;
        final watching = outputs[LibraryCategory.watching]!;
        expect(
          favorites.map((item) => item.url),
          orderedEquals([
            for (var index = 236; index >= 0; index -= 4) _item(index).url,
          ]),
        );
        expect(
          watching.map((item) => item.url),
          orderedEquals([
            for (var index = 237; index >= 0; index -= 3) _item(index).url,
          ]),
        );
        expect(favorites.last.url, watching.last.url);
        expect(favorites.last, isNot(same(watching.last)));
        expect(outputs[LibraryCategory.planToWatch]!.last.url, _item(1).url);
      } else {
        expect(outputs, isEmpty);
      }
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(find.byType(LibraryScreen))),
        TextDirection.rtl,
      );
      FilterStyleTab tab(LibraryCategory category) =>
          tester.widget<FilterStyleTab>(
            find.byKey(ValueKey('library-list-tab-${category.storageKey}')),
          );
      expect(tab(LibraryCategory.favorite).label, 'المفضلة 60');
      expect(tab(LibraryCategory.watching).label, endsWith(' 80'));
      expect(tab(LibraryCategory.planToWatch).label, endsWith(' 80'));
      expect(tab(LibraryCategory.completed).label, endsWith(' 80'));
      final grid = find.byKey(
        const ValueKey<String>('library-grid-anime-watching'),
      );
      final visible = tester.widget<LibraryItemsGrid>(grid);
      expect(visible.items, hasLength(30));
      expect(visible.loadFailed, isTrue);
      expect(visible.loadingMore, isFalse);
      expect(
        visible.items.map((item) => item.url),
        orderedEquals([
          for (var index = 237; index >= 150; index -= 3) _item(index).url,
        ]),
      );
      expect(
        tester.widget<LibraryItemsGrid>(grid).items.first.url,
        _item(237).url,
      );
      expect(offline.refreshes, 1);
      debugPrint(
        'WITANIME_BADGE_PAIR stock=$_stock source_reads=$firstReadCount '
        'active_scope=true badges=60,80,80,80 visible=30 sorted_lists=${outputs.length} '
        'output_models=${outputs.values.fold(0, (sum, items) => sum + items.length)}',
      );

      await library.setFavorite(_item(3), true);
      await tester.pumpAndSettle();
      expect(tab(LibraryCategory.favorite).label, 'المفضلة 61');
      expect(tab(LibraryCategory.watching).label, endsWith(' 80'));
      expect(offline.favoriteWrites, 1);
      await expectLater(
        library.setFavorite(_item(6), true),
        throwsA(isA<WitanimePermanentRejectionException>()),
      );
      await tester.pumpAndSettle();
      expect(offline.denials, 1);
      expect(tab(LibraryCategory.favorite).label, 'المفضلة 61');

      final container = ProviderScope.containerOf(
        tester.element(find.byType(LibraryScreen)),
      );
      await account.signOut(notifyRemote: false);
      container.read(accountDataRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect(tab(LibraryCategory.favorite).label, 'المفضلة 0');
      await account.completeBrowserAuth(sessionCookie: 'fixture-cookie-b');
      expect(account.accountId, _other);
      // A small live account has the exact same bounded badge work and no
      // reads from the retired first owner, even after reauthentication.
      storage.badgeReads.clear();
      outputs.clear();
      storage.recording = true;
      container.read(accountDataRevisionProvider.notifier).bump();
      await tester.pump();
      storage.recording = false;
      expect(
        storage.badgeReads,
        List<String>.filled(_stock ? 4 : 1, _key(_other)),
      );
      expect(outputs.length, _stock ? 4 : 0);
      debugPrint(
        'WITANIME_BADGE_SMALL stock=$_stock reads=${storage.badgeReads.length} '
        'sorted_lists=${outputs.length} account_isolated=true',
      );
      await tester.pumpAndSettle();
      expect(tab(LibraryCategory.favorite).label, 'المفضلة 3');
      expect(tab(LibraryCategory.watching).label, endsWith(' 4'));
      expect(tab(LibraryCategory.planToWatch).label, endsWith(' 4'));
      expect(tab(LibraryCategory.completed).label, endsWith(' 4'));
      expect(
        tester.widget<LibraryItemsGrid>(grid).items.map((item) => item.url),
        orderedEquals([
          for (var index = 9; index >= 0; index -= 3) _item(index).url,
        ]),
      );
      expect(
        container.read(libraryProvider.notifier).categoryCountsFor(
          LibraryMediaKind.manga,
          [LibraryCategory.watching, LibraryCategory.favorite],
        ),
        {LibraryCategory.watching: 1, LibraryCategory.favorite: 0},
      );
      await account.signOut(notifyRemote: false);
      await storage.setString(_key(_owner), '{malformed');
      await account.completeBrowserAuth(sessionCookie: 'fixture-cookie-a');
      container.read(accountDataRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect(tab(LibraryCategory.favorite).label, 'المفضلة 0');
      expect(tab(LibraryCategory.watching).label, endsWith(' 0'));
      expect(tab(LibraryCategory.planToWatch).label, endsWith(' 0'));
      expect(tab(LibraryCategory.completed).label, endsWith(' 0'));
      expect(tester.takeException(), isNull);
      debugPrint(
        'WITANIME_BADGE_PAIR_CONTROLS favorite_write=1 permanent_denial=1 signed_out=0 second_owner=3,4,4,4 reauth_malformed=0 native_manga=1',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
