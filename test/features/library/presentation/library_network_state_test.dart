import 'dart:io';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/recoverable_network_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/memory_storage_service.dart';

const _selectedCategory = LibraryCategory.completed;
const _retryText = 'إعادة المحاولة';
const _downloadsText = 'التنزيلات';
const _downloadsDestination = ValueKey<String>('downloads-destination');

class _Storage extends MemoryStorageService {
  _Storage() {
    settings['library_media_kind'] = 'manga';
  }

  @override
  String getSelectedLibraryCategory() => _selectedCategory.storageKey;

  @override
  List<MultimediaItem> getLibraryItems({String? category}) => const [];
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];

  @override
  Future<void> refreshFromServer() async {}
}

class _Account extends AnimeWitcherAccountService {
  _Account(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  bool offline = true;
  List<MultimediaItem> items = const [];
  final requests = <({LibraryCategory category, bool manga, bool nextPage})>[];

  @override
  bool get isSignedIn => true;
  @override
  String get accountUid => 'offline-library-fixture';

  @override
  Future<Map<LibraryCategory, int>> fetchLibraryCounts({
    bool manga = false,
  }) async => {_selectedCategory: items.length};

  @override
  Future<AnimeWitcherLibraryPage> fetchLibraryPage({
    required LibraryCategory category,
    bool manga = false,
    AnimeWitcherLibraryCursor? cursor,
  }) async {
    requests.add((category: category, manga: manga, nextPage: cursor != null));
    if (offline) throw const SocketException('Test network unavailable');
    return AnimeWitcherLibraryPage(
      items: items,
      total: items.length,
      nextCursor: null,
    );
  }
}

Future<ProviderContainer> _openLibrary(
  WidgetTester tester,
  Size size,
  _Storage storage,
  _Account account,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const LibraryScreen()),
      GoRoute(
        path: '/downloads',
        builder: (_, _) => const Scaffold(key: _downloadsDestination),
      ),
    ],
  );
  addTearDown(router.dispose);
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      animeWitcherAccountServiceProvider.overrideWithValue(account),
      deviceProfileProvider.overrideWith((ref) async => const DeviceProfile()),
      watchHistoryProvider.overrideWith(_History.new),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  const selectedPage = (
    category: _selectedCategory,
    manga: true,
    nextPage: false,
  );
  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    testWidgets('failed Library offers recovery without asserting connectivity at width ${size.width}', (
      tester,
    ) async {
      final storage = _Storage();
      final account = _Account(storage);
      final container = await _openLibrary(tester, size, storage, account);
      final panel = find.byType(RecoverableNetworkState).hitTestable();
      expect(panel, findsOneWidget);
      expect(
        find.descendant(
          of: panel,
          matching: find.byIcon(Icons.sync_problem_rounded),
        ),
        findsOneWidget,
      );
      expect(find.text('تعذّر تحميل المحتوى'), findsOneWidget);
      expect(
        find.text(
          'أعد المحاولة أو افتح التنزيلات لمتابعة ما حفظته.',
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          size.width == 390
              ? const ValueKey<String>('library-list-pager')
              : const ValueKey<String>('library-pane-title'),
        ),
        findsOneWidget,
      );
      if (size.width == 390) {
        expect(
          find.byKey(const ValueKey<String>('library-search')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('library-list-tab-completed')),
          findsOneWidget,
        );
      }
      expect(account.requests, [selectedPage]);

      account.offline = false;
      await tester.tap(find.text(_retryText));
      await tester.pumpAndSettle();
      expect(account.requests, [selectedPage, selectedPage]);
      expect(panel, findsNothing);
      expect(
        find.text('لا توجد مانجا في هذه القائمة بعد').hitTestable(),
        findsOneWidget,
      );

      account.offline = true;
      await container.read(libraryProvider.notifier).refreshVisibleFromServer();
      await tester.pumpAndSettle();
      // An explicitly empty last result must not hide a new connection error.
      expect(panel, findsOneWidget);
      await tester.tap(find.text(_downloadsText));
      await tester.pumpAndSettle();
      expect(find.byKey(_downloadsDestination), findsOneWidget);
    });
  }

  testWidgets('a failed refresh does not hide cached shelf cards', (
    tester,
  ) async {
    final storage = _Storage();
    final item = MultimediaItem(
      title: 'Previously loaded manga',
      url: 'fixture-manga',
      posterUrl: '',
      contentType: MultimediaContentType.manga,
    );
    final account = _Account(storage)
      ..offline = false
      ..items = [item];
    final container = await _openLibrary(
      tester,
      const Size(390, 844),
      storage,
      account,
    );
    final card = find.byKey(ValueKey(item.url));
    expect(card, findsOneWidget);
    account.offline = true;
    await container.read(libraryProvider.notifier).refreshVisibleFromServer();
    await tester.pumpAndSettle();
    expect(account.requests, [selectedPage, selectedPage]);
    expect(card, findsOneWidget);
    expect(find.byType(RecoverableNetworkState), findsNothing);
  });
}
