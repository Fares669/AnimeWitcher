import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/library_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/anime_quick_preview.dart';
import 'package:animewitcher/features/library/domain/custom_library_list.dart';
import 'package:animewitcher/features/library/presentation/custom_lists_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/inert_account_sections.dart';
import '../../../support/memory_storage_service.dart';
import '../../home/presentation/discovery/phone_render.dart';

const _frame = ValueKey('preview-lists-frame');
final _favorite = find.byKey(const ValueKey('anime-preview-favorite'));
final _chooseList = find.byKey(const ValueKey('anime-preview-choose-list'));
final _inlineLists = find.byKey(const ValueKey('anime-preview-inline-lists'));
const _initial = (category: LibraryCategory.watching, favorite: true);
const _empty = (category: null, favorite: false);
const _captureBanner = 'https://artwork.fixture.invalid/preview-list-banner.jpg';

class _CapturePaths extends PathProviderPlatform {
  _CapturePaths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

MultimediaItem _anime({ShowStatus status = ShowStatus.completed}) =>
    MultimediaItem(
      title: 'رحلة إلى النجوم',
      url: 'https://animewitcher.com/watch/preview-list-fixture',
      provider: animeWitcherNativeProviderId,
      posterUrl: '',
      description: 'حكاية عن الصداقة والمغامرات في عالم الخيال.',
      contentType: MultimediaContentType.anime,
      year: 2026,
      status: status,
    );

class _Account extends AnimeWitcherAccountService {
  _Account(MemoryStorageService storage, {required this.signedIn})
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  bool signedIn;
  String owner = 'test-owner';
  int generation = 0;
  LibraryMembership? remoteMembership = _initial;
  int reads = 0;
  int cloudWrites = 0;

  @override
  bool get isSignedIn => signedIn;
  @override
  String? get accountUid => signedIn ? owner : null;
  @override
  Object? get animeLibrarySessionIdentity => signedIn ? (owner, generation) : null;
  @override
  AnimeWitcherAccountSnapshot get snapshot => AnimeWitcherAccountSnapshot(
    profile: signedIn
        ? AnimeWitcherProfile(
            documentId: owner,
            uid: owner,
            userName: 'قارئ الأنمي',
            signInMethod: AnimeWitcherSignInMethod.email,
          )
        : null,
  );

  @override
  LibraryMembership? peekAnimeLibraryMembership(String url) => remoteMembership;
  @override
  AnimeLibraryRead startAnimeLibraryRead(String url) {
    reads++;
    final current = remoteMembership;
    return (
      category: Future.value(current == null ? null : (category: current.category)),
      membership: Future.value(current),
    );
  }

  @override
  Future<void> saveLibraryField(
    MultimediaItem item,
    LibraryMembership membership, {
    required bool changeFavorite,
  }) async {
    cloudWrites++;
  }
}

class _Controller extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;
}

class _Library extends Library {
  final edits = <({LibraryMembership previous, LibraryMembership next})>[];
  Future<void> Function()? operation;

  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.watching, LibraryMediaKind.anime);

  @override
  Future<void> editNativeAnimePreviewMembership(
    MultimediaItem item, {
    required LibraryMembership previous,
    required LibraryMembership next,
    required bool Function() isCurrent,
  }) async {
    expect(isCurrent(), isTrue);
    edits.add((previous: previous, next: next));
    await operation?.call();
  }
}

class _CustomRemote implements CustomListsRemote {
  _CustomRemote(MultimediaItem item)
    : lists = [
        CustomLibraryList(
          id: 'weekend',
          name: 'عطلة نهاية الأسبوع',
          description: '',
        ),
        CustomLibraryList(
          id: 'adventure',
          name: 'عالم المغامرات',
          description: '',
          items: [customListTitleSnapshot(item)!],
        ),
      ];

  final List<CustomLibraryList> lists;
  final changes = <String>[];

  @override
  Future<List<CustomLibraryList>> loadLists() async => lists;
  @override
  Future<void> addAnime(String id, MultimediaItem item) async {
    changes.add('add:$id');
  }
  @override
  Future<void> removeAnime(String id, String animeId, {bool resetCoverToDefault = false}) async {
    changes.add('remove:$id');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected custom list write.');
}

class _Fixture {
  _Fixture({
    required this.account,
    required this.library,
    required this.remote,
    required this.notifications,
    required this.container,
  });

  final _Account account;
  final _Library library;
  final _CustomRemote remote;
  final NotificationService notifications;
  final ProviderContainer container;
}

Future<_Fixture> _open(
  WidgetTester t, {
  bool signedIn = true,
  ShowStatus status = ShowStatus.completed,
  LibraryMembership? membership = _initial,
  bool captureArtwork = false,
}) async {
  t.view.physicalSize = const Size(430, 932);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final card = _anime(status: status);
  final item = captureArtwork
      ? card.copyWith(bannerUrl: _captureBanner)
      : card;
  final storage = MemoryStorageService();
  final account = _Account(storage, signedIn: signedIn)
    ..remoteMembership = membership;
  final library = _Library();
  final custom = _CustomRemote(item);
  final scope = CustomLibraryScope.native(
    uid: account.owner,
    stillCurrent: () => account.signedIn && account.owner == 'test-owner',
    remote: custom,
  );
  final notifications = NotificationService();
  addTearDown(notifications.dispose);
  final container = ProviderContainer(
    overrides: [
      ...inertAccountSections(includeNative: false),
      storageServiceProvider.overrideWithValue(storage),
      animeWitcherAccountServiceProvider.overrideWithValue(account),
      animeWitcherAccountControllerProvider.overrideWith(_Controller.new),
      libraryProvider.overrideWith(() => library),
      customListScopeProvider.overrideWithValue(scope),
      customLibraryListStoreProvider.overrideWithValue(
        CustomLibraryListStore(
          readText: storage.getString,
          writeText: storage.setString,
        ),
      ),
      notificationServiceProvider.overrideWithValue(notifications),
      nativeQuickPreviewSeedProvider(item).overrideWith((ref) => item),
    ],
  );
  addTearDown(container.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
        builder: (_, child) => RepaintBoundary(key: _frame, child: child!),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => unawaited(
                  showAnimeQuickPreview(context, item).then<void>((_) {}),
                ),
                child: const Text('Open preview'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('Open preview'));
  await t.pumpAndSettle();
  return _Fixture(
    account: account,
    library: library,
    remote: custom,
    notifications: notifications,
    container: container,
  );
}

Future<void> _pick(WidgetTester t, String label) async {
  if (_inlineLists.evaluate().isEmpty) {
    await t.ensureVisible(_chooseList);
    await t.tap(_chooseList);
    await t.pumpAndSettle();
  }
  // The inline group shares the category labels with Details. Match its rows,
  // not a title action (which also shows the existing category).
  final choice = find.descendant(
    of: _inlineLists,
    matching: find.text(label),
  );
  await t.ensureVisible(choice);
  await t.tap(choice);
  await t.pumpAndSettle();
}

class _HeldStorage extends MemoryStorageService {
  final gate = Completer<void>();

  @override
  Future<void> addToLibrary(
    MultimediaItem item, {
    String? category,
    bool replaceCategory = false,
    bool? favorite,
    int? updatedAt,
    String? syncedAccountUid,
    int? syncedAt,
  }) => gate.future;
  @override
  bool isLibraryItemFavorite(String url) => false;
}

void main() {
  testWidgets('quick preview changes and removes native membership fields independently', (t) async {
    final fixture = await _open(t);
    expect(fixture.library.edits, isEmpty);
    expect(fixture.remote.changes, isEmpty);
    expect(fixture.account.reads, 1);
    await t.tap(_favorite);
    await t.pumpAndSettle();
    expect(
      fixture.library.edits.single,
      (previous: _initial, next: (category: LibraryCategory.watching, favorite: false)),
    );
    await _pick(t, 'تمت مشاهدته');
    await _pick(t, 'إزالة من القائمة');
    expect(
      fixture.library.edits.map((edit) => edit.next),
      [
        (category: LibraryCategory.watching, favorite: false),
        (category: LibraryCategory.completed, favorite: false),
        _empty,
      ],
    );
  });

  testWidgets('custom named lists use the existing scoped add/remove mutations', (t) async {
    final fixture = await _open(t);
    await _pick(t, 'عطلة نهاية الأسبوع');
    await _pick(t, 'عالم المغامرات');
    expect(fixture.remote.changes, ['add:weekend', 'remove:adventure']);
    expect(fixture.library.edits, isEmpty);
    expect(fixture.account.cloudWrites, 0);
  });

  testWidgets('a stale chooser cannot update the replacement account', (t) async {
    final fixture = await _open(t);
    await t.tap(_chooseList);
    await t.pumpAndSettle();
    fixture.account.owner = 'replacement';
    fixture.account.generation++;
    fixture.container.read(accountDataRevisionProvider.notifier).bump();
    await t.pumpAndSettle();
    expect(find.text('تغيّر الحساب. أطوِ القائمة وافتحها مجددًا.'), findsOneWidget);
    expect(find.text('عالم المغامرات'), findsNothing);
    await t.ensureVisible(_chooseList);
    await t.tap(_chooseList);
    await t.pumpAndSettle();
    expect(_inlineLists, findsNothing);
    expect(fixture.library.edits, isEmpty);
    expect(fixture.remote.changes, isEmpty);
  });

  testWidgets('unavailable membership retries without guessing or toggling', (t) async {
    final fixture = await _open(t, membership: null);
    expect(find.text('تعذّر تحميل قوائمك. اضغط لإعادة المحاولة.'), findsOneWidget);
    await t.tap(_favorite);
    await t.pumpAndSettle();
    expect(fixture.account.reads, 2);
    expect(fixture.library.edits, isEmpty);
  });

  testWidgets('failed optimistic write restores the favorite label', (t) async {
    final fixture = await _open(t);
    fixture.library.operation = () async => throw StateError('fixture failed');
    await t.tap(_favorite);
    await t.pumpAndSettle();
    expect(find.text('إزالة من المفضلة'), findsOneWidget);
    expect(fixture.notifications.toasts.single.type, ToastType.error);
    fixture.notifications.clearToasts();
  });

  testWidgets('guest is prompted to sign in, without any mutation', (t) async {
    final fixture = await _open(t, signedIn: false);
    await t.tap(_favorite);
    await t.pumpAndSettle();
    expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
    expect(fixture.library.edits, isEmpty);
    expect(fixture.remote.changes, isEmpty);
    Navigator.of(t.element(find.byType(AnimeWitcherAccountScreen))).pop();
    await t.pumpAndSettle();
    expect(fixture.library.edits, isEmpty);
    fixture.notifications.clearToasts();
  });

  testWidgets('upcoming anime cannot be assigned an unavailable watched category', (t) async {
    final fixture = await _open(t, status: ShowStatus.upcoming, membership: _empty);
    await t.tap(_chooseList);
    await t.pumpAndSettle();
    expect(find.text('أشاهده حاليًا'), findsNothing);
    expect(find.text('تمت مشاهدته'), findsNothing);
    expect(find.text('أرغب بمشاهدته'), findsOneWidget);
    await t.ensureVisible(_chooseList);
    await t.tap(_chooseList);
    await t.pumpAndSettle();
    expect(fixture.library.edits, isEmpty);
  });

  testWidgets('list choices expand under the preview actions without a new dialog', (t) async {
    final fixture = await _open(t);
    expect(_inlineLists, findsNothing);
    await t.tap(_chooseList);
    await t.pumpAndSettle();
    expect(_inlineLists, findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byKey(const ValueKey('quick-preview-summary')), findsOneWidget);
    expect(t.getTopLeft(_inlineLists).dy, greaterThanOrEqualTo(t.getBottomLeft(_chooseList).dy));
    final current = find.descendant(
      of: _inlineLists,
      matching: find.widgetWithText(ListTile, 'أشاهده حاليًا'),
    );
    expect(t.widget<ListTile>(current).selected, isTrue);
    await t.ensureVisible(_chooseList);
    await t.tap(_chooseList);
    await t.pumpAndSettle();
    expect(_inlineLists, findsNothing);
    expect(fixture.library.edits, isEmpty);
    expect(fixture.remote.changes, isEmpty);
  });

  test('native add guard never sends a delayed local edit as a new account', () async {
    final storage = _HeldStorage();
    final account = _Account(storage, signedIn: true);
    final repo = LibraryRepository(storage, account);
    final owner = account.animeLibrarySessionIdentity;
    final edit = repo.addToLibrary(
      _anime(),
      category: LibraryCategory.planToWatch,
      membership: _initial,
      isCurrent: () => account.animeLibrarySessionIdentity == owner,
    );
    account.owner = 'replacement';
    account.generation++;
    storage.gate.complete();
    await edit;
    expect(account.cloudWrites, 0);
  });

  final captureDir = Platform.environment['AW_INSTANT_CAPTURE_DIR'];
  testWidgets(
    'capture production preview with inline expanded lists using a synthetic account',
    (t) async {
      await useDiscoveryFonts(t);
      final oldPaths = PathProviderPlatform.instance;
      final artDirectory = (await t.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('preview-list-art-');
        PathProviderPlatform.instance = _CapturePaths(dir.path);
        await posterCacheManager.config.repo.open();
        await posterCacheManager.config.repo.close();
        await posterCacheManager.config.fileSystem.createFile('initialization');
        await posterCacheManager.putFile(
          _captureBanner,
          await File('assets/images/anime4k_sample.jpg').readAsBytes(),
          fileExtension: 'jpg',
          maxAge: const Duration(hours: 1),
        );
        return dir;
      }))!;
      addTearDown(() async {
        await posterCacheManager.dispose();
        PathProviderPlatform.instance = oldPaths;
        await artDirectory.delete(recursive: true);
      });
      final fixture = await _open(t, captureArtwork: true);
      await t.tap(_chooseList);
      await t.pumpAndSettle();
      expect(_inlineLists, findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      final banner = find.byElementPredicate((element) {
        final widget = element.widget;
        return widget is RawImage &&
            widget.image != null &&
            element.findAncestorWidgetOfExactType<FallbackPosterImage>()?.imageUrl ==
                _captureBanner;
      });
      for (var i = 0; i < 160 && banner.evaluate().isEmpty; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump(const Duration(milliseconds: 25));
      }
      expect(banner, findsWidgets);
      await t.pumpAndSettle();
      expect(find.text('قوائمي المخصصة'), findsOneWidget);
      expect(fixture.library.edits, isEmpty);
      expect(fixture.remote.changes, isEmpty);
      final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
      await t.runAsync(() async {
        final dir = Directory(captureDir!)..createSync(recursive: true);
        final image = await boundary.toImage(pixelRatio: 2);
        try {
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          await File('${dir.path}/instant-list-picker.png').writeAsBytes(
            png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
          );
        } finally {
          image.dispose();
        }
      });
    },
    skip: captureDir == null,
  );
}
