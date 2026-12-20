import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:dio/dio.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_my_comments_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';

final class _AvatarFixturePaths extends PathProviderPlatform {
  _AvatarFixturePaths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

final class _AvatarDiskFile implements package_file.File {
  _AvatarDiskFile(this.source);
  final package_file.File source;
  int dartReadBytes = 0;

  @override
  String get path => source.path;

  @override
  package_file.FileSystem get fileSystem => source.fileSystem;

  @override
  Future<Uint8List> readAsBytes() async {
    final bytes = await source.readAsBytes();
    dartReadBytes += bytes.length;
    return bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CommentAvatarFiles extends BaseCacheManager {
  _CommentAvatarFiles(this.first, this.newer);
  final _AvatarDiskFile first;
  final _AvatarDiskFile newer;
  final requests = <String>[];
  final releaseRefresh = Completer<void>();

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    requests.add(url);
    final refresh = url.endsWith('/0.jpg');
    yield FileInfo(
      first,
      FileSource.Cache,
      DateTime.utc(refresh ? 2000 : 2045),
      url,
    );
    if (refresh) {
      await releaseRefresh.future;
      yield FileInfo(newer, FileSource.Online, DateTime.utc(2045), url);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _avatarJpeg({required bool fresh}) {
  const width = 512;
  const height = 768;
  final random = math.Random(456212);
  final bytes = Uint8List(width * height * 3);
  for (var i = 0; i < bytes.length; i += 3) {
    bytes[i] = fresh ? random.nextInt(105) : 150 + random.nextInt(105);
    bytes[i + 1] = fresh ? 150 + random.nextInt(105) : random.nextInt(105);
    bytes[i + 2] = random.nextInt(256);
  }
  return img.encodeJpg(
    img.Image.fromBytes(
      width: width,
      height: height,
      bytes: bytes.buffer,
      order: img.ChannelOrder.rgb,
    ),
    quality: 87,
  );
}

class _NativeSelection extends ActiveProvider {
  @override
  AnimeWitcherProvider? build() =>
      AnimeWitcherNativeProvider(Dio(), SettingsRepository(StorageService()));
}

class _FakeAccountService extends AnimeWitcherAccountService {
  _FakeAccountService({required this.comments})
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );

  final List<AnimeWitcherComment> comments;

  Completer<void>? publishing;
  final posts = <({String text, bool spoiler})>[];
  @override
  Future<void> publishComment(
    AnimeWitcherCommentTarget target,
    String rawComment, {
    bool spoiler = false,
  }) async {
    posts.add((text: rawComment, spoiler: spoiler));
    await publishing?.future;
  }

  final edits = <({String path, String text, bool spoiler})>[];

  @override
  Future<AnimeWitcherComment> updateOwnComment(
    AnimeWitcherComment comment,
    String rawText, {
    required bool spoiler,
  }) async {
    edits.add((path: comment.path, text: rawText, spoiler: spoiler));
    return comment.copyWith(text: rawText, spoiler: spoiler);
  }

  @override
  bool get isSignedIn => true;

  @override
  AnimeWitcherAccountSnapshot get snapshot => const AnimeWitcherAccountSnapshot(
    profile: AnimeWitcherProfile(
      documentId: 'me',
      uid: 'me',
      signInMethod: AnimeWitcherSignInMethod.email,
      userName: 'Me',
    ),
  );

  @override
  bool ownsComment(AnimeWitcherComment comment) => comment.userId == 'me';

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    return AnimeWitcherCommentPage(
      items: comments,
      cursor: null,
      hasMore: false,
    );
  }

  @override
  Future<AnimeWitcherCommentPage> loadMyComments({
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    return AnimeWitcherCommentPage(
      items: comments,
      cursor: null,
      hasMore: false,
    );
  }
}

class _FixedAccountController extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async {
    return ref.read(animeWitcherAccountServiceProvider).snapshot;
  }
}

AnimeWitcherComment _comment({
  required String id,
  required String text,
  bool spoiler = false,
}) {
  return AnimeWitcherComment(
    id: id,
    path: 'anime_list/jigokuraku/comments/$id',
    text: text,
    userId: 'me',
    userName: 'فايز',
    likes: 1,
    replies: 0,
    spoiler: spoiler,
    date: DateTime.now().subtract(const Duration(hours: 2)),
  );
}

const _target = AnimeWitcherCommentTarget(
  collectionPath: 'anime_list/jigokuraku/comments',
  sourceDocumentPath: 'anime_list/jigokuraku',
  title: 'Jigokuraku',
);

Widget _app({
  required _FakeAccountService service,
  required Widget home,
  Locale locale = const Locale('ar'),
}) {
  return ProviderScope(
    overrides: [
      activeProviderProvider.overrideWith(_NativeSelection.new),
      animeWitcherAccountServiceProvider.overrideWithValue(service),
      animeWitcherAccountControllerProvider.overrideWith(
        _FixedAccountController.new,
      ),
    ],
    child: MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFEEC60A),
          surface: Color(0xFF000000),
          onSurface: Color(0xFFE5E7EB),
        ),
      ),
      home: home,
    ),
  );
}

Future<void> _openOwnEditor(WidgetTester tester) async {
  await tester.tap(find.byTooltip('إدارة التعليق'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('تعديل'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory avatarCacheRoot;
  setUpAll(() async {
    avatarCacheRoot = await Directory.systemTemp.createTemp('aw-avatar-cache');
    final beforePaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _AvatarFixturePaths(avatarCacheRoot.path);
    try {
      await CachedNetworkImageProvider.defaultCacheManager.getFileFromCache(
        'aw-avatar-cache-setup',
      );
    } finally {
      PathProviderPlatform.instance = beforePaths;
    }
  });
  tearDownAll(() => avatarCacheRoot.delete(recursive: true));

  testWidgets('English comment controls retain the original author and text', (
    tester,
  ) async {
    final service = _FakeAccountService(
      comments: [_comment(id: 'original', text: 'تعليق أصلي من المستخدم')],
    );
    await tester.pumpWidget(
      _app(
        service: service,
        locale: const Locale('en'),
        home: const AnimeWitcherCommentsScreen(target: _target),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Comments'), findsOneWidget);
    expect(find.text('Write a comment…'), findsOneWidget);
    expect(find.text('تعليق أصلي من المستخدم'), findsOneWidget);
    expect(find.text('فايز'), findsOneWidget);
    expect(find.text('2 hours ago'), findsOneWidget);
    await tester.tap(find.byTooltip('Manage comment'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit comment'), findsOneWidget);
    expect(find.text('Contains spoilers'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final variant in [TargetPlatform.linux, TargetPlatform.windows]) {
    testWidgets(
      'file-backed avatars preserve refresh pixels on ${variant.name}',
      (tester) async {
        const stock = bool.fromEnvironment('STOCK_COMMENT_AVATAR_FILE');
        const fs = LocalFileSystem();
        final temp = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('aw-comment-avatars'),
        ))!;
        final files = (await tester.runAsync(() async {
          final first = fs.file('${temp.path}/first.jpg');
          final newer = fs.file('${temp.path}/newer.jpg');
          await first.writeAsBytes(_avatarJpeg(fresh: false), flush: true);
          await newer.writeAsBytes(_avatarJpeg(fresh: true), flush: true);
          return _CommentAvatarFiles(
            _AvatarDiskFile(first),
            _AvatarDiskFile(newer),
          );
        }))!;
        final original = CachedNetworkImageProvider.defaultCacheManager;
        final cache = PaintingBinding.instance.imageCache;
        cache
          ..clear()
          ..clearLiveImages();
        CachedNetworkImageProvider.defaultCacheManager = files;
        tester.view.physicalSize = const Size(780, 2400);
        tester.view.devicePixelRatio = 2;
        addTearDown(() async {
          if (!files.releaseRefresh.isCompleted)
            files.releaseRefresh.complete();
          tester.view.reset();
          CachedNetworkImageProvider.defaultCacheManager = original;
          cache
            ..clear()
            ..clearLiveImages();
          await temp.delete(recursive: true);
        });
        final boundary = GlobalKey();
        const base = 'https://comment-avatar.fixture.invalid/';
        final rows = [
          for (var i = 0; i < 6; i++)
            AnimeWitcherComment(
              id: 'avatar-$i',
              path: 'anime_list/jigokuraku/comments/avatar-$i',
              text: 'تعليق ${i + 1}',
              userId: 'other-$i',
              userName: 'قارئ ${i + 1}',
              userPhotoUrl: '$base$i.jpg',
              likes: 0,
              replies: 0,
              spoiler: false,
              date: DateTime.utc(2025, 1, 1),
            ),
        ];
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: _app(
              service: _FakeAccountService(comments: rows),
              home: const AnimeWitcherCommentsScreen(target: _target),
            ),
          ),
        );
        final avatars = find.byWidgetPredicate(
          (w) => w is CircleAvatar && w.backgroundImage != null,
        );
        Future<void> waitFor(bool Function() ready) async {
          for (var i = 0; i < 180 && !ready(); i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 8)),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(ready(), isTrue);
        }

        await waitFor(() => avatars.evaluate().length == rows.length);
        final owners = avatars.evaluate().toList();
        final providers = [
          for (final owner in owners)
            (owner.widget as CircleAvatar).backgroundImage!,
        ];
        final keys = [
          for (var i = 0; i < owners.length; i++)
            await providers[i].obtainKey(
              createLocalImageConfiguration(owners[i]),
            ),
        ];
        await waitFor(
          () => keys.every((key) => cache.statusForKey(key).keepAlive),
        );
        await tester.pumpAndSettle();
        final initialBytes = files.first.dartReadBytes;
        final copy = stock || variant == TargetPlatform.windows;
        expect(
          initialBytes,
          copy ? rows.length * files.first.source.lengthSync() : 0,
        );
        expect(
          files.requests,
          unorderedEquals(rows.map((row) => row.userPhotoUrl)),
        );
        final decoded = <(int, int)>[];
        final observed = providers.first.resolve(
          createLocalImageConfiguration(owners.first),
        );
        final listener = ImageStreamListener((info, _) {
          decoded.add((info.image.width, info.image.height));
          info.dispose();
        });
        observed.addListener(listener);
        addTearDown(() => observed.removeListener(listener));
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        Future<String> viewportDigest() async =>
            (await tester.runAsync(() async {
              final image = await render.toImage();
              try {
                return sha256
                    .convert(Uint8List.sublistView((await image.toByteData())!))
                    .toString();
              } finally {
                image.dispose();
              }
            }))!;
        expect(decoded, [(80, 120)]);
        final initialPixels = await viewportDigest();
        files.releaseRefresh.complete();
        await waitFor(() => decoded.length == 2);
        await tester.pumpAndSettle();
        expect(decoded, [(80, 120), (80, 120)]);
        final refreshedPixels = await viewportDigest();
        expect(refreshedPixels, isNot(initialPixels));
        expect(files.requests, hasLength(rows.length));
        final refreshedBytes = files.newer.dartReadBytes;
        expect(refreshedBytes, copy ? files.newer.source.lengthSync() : 0);
        debugPrint(
          'ARTWORK10_BYTES ${variant.name} initial=$initialBytes '
          'refreshed=$refreshedBytes source=${files.first.source.lengthSync()} '
          'new_source=${files.newer.source.lengthSync()}',
        );
        debugPrint(
          'ARTWORK10_PIXELS ${variant.name} $initialPixels $refreshedPixels',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(variant),
    );
  }

  for (final fromMyComments in [false, true]) {
    testWidgets(
      'manga tag opens native manga details (my list: $fromMyComments)',
      (tester) async {
        final comment = AnimeWitcherComment.fromDocument(
          const FirestoreDocument(
            id: 'c',
            path: 'manga_list/Sample %20/comments/c',
            fields: {
              'manga_id': 'Sample %20',
              'manga_name': 'عنوان المانجا',
              'comment': 'تعليق تجريبي',
              'user_id': 'me',
            },
          ),
        );
        MultimediaItem? opened;
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => fromMyComments
                  ? const AnimeWitcherMyCommentsScreen()
                  : const AnimeWitcherCommentsScreen(target: _target),
            ),
            GoRoute(
              path: '/manga-details',
              builder: (_, state) {
                opened = (state.extra as MangaDetailsRouteExtra).item;
                return const Scaffold(body: Text('وجهة الوسم'));
              },
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              activeProviderProvider.overrideWith(_NativeSelection.new),
              animeWitcherAccountServiceProvider.overrideWithValue(
                _FakeAccountService(comments: [comment]),
              ),
              animeWitcherAccountControllerProvider.overrideWith(
                _FixedAccountController.new,
              ),
            ],
            child: MaterialApp.router(
              routerConfig: router,
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('عنوان المانجا'));
        await tester.pumpAndSettle();
        expect(find.text('وجهة الوسم'), findsOneWidget);
        expect(opened?.provider, animeWitcherNativeProviderId);
        expect(opened?.contentType, MultimediaContentType.manga);
        expect(opened?.url, 'https://animewitcher.com/manga/Sample%20%2520');
        expect(opened?.title, 'عنوان المانجا');
      },
    );
  }

  Future<void> startOwn(
    WidgetTester tester,
    _FakeAccountService service,
  ) async {
    await tester.pumpWidget(
      _app(
        service: service,
        home: const AnimeWitcherCommentsScreen(target: _target),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'C018 empty edit has no enabled save action; valid text restores it',
    (tester) async {
      await startOwn(
        tester,
        _FakeAccountService(
          comments: [_comment(id: 'c1', text: 'نص موجود')],
        ),
      );
      await _openOwnEditor(tester);
      final field = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      final save = find.widgetWithText(FilledButton, 'حفظ');
      await tester.enterText(field, '  ');
      await tester.pump();
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.enterText(field, 'تحديث');
      await tester.pump();
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    },
  );

  testWidgets(
    'C019 editing in landscape with keyboard keeps actions reachable',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(640, 420);
      addTearDown(tester.view.reset);
      await startOwn(
        tester,
        _FakeAccountService(
          comments: [_comment(id: 'c1', text: 'تعديل النص')],
        ),
      );
      await _openOwnEditor(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 165);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('حفظ').hitTestable(), findsOneWidget);
      await tester.tap(find.text('إلغاء'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets('C020 spoiler button announces its current setting', (
    tester,
  ) async {
    await startOwn(tester, _FakeAccountService(comments: []));
    final flame = find.byTooltip('يحتوي على حرق');
    expect(
      tester.getSemantics(flame).flagsCollection.isToggled,
      ui.Tristate.isFalse,
    );
    await tester.tap(flame);
    await tester.pump();
    expect(
      tester.getSemantics(flame).flagsCollection.isToggled,
      ui.Tristate.isTrue,
    );
  });

  testWidgets('C021 comment can be drafted while the previous post finishes', (
    tester,
  ) async {
    final service = _FakeAccountService(comments: [])
      ..publishing = Completer<void>();
    await startOwn(tester, service);
    final field = find.byType(TextField);
    final flame = find.byTooltip('يحتوي على حرق');
    await tester.enterText(field, 'أول تعليق');
    await tester.tap(find.byTooltip('نشر'));
    await tester.pump();
    await tester.enterText(field, 'مسودة ثانية');
    await tester.tap(flame);
    service.publishing!.complete();
    await tester.pumpAndSettle();
    expect(service.posts, [(text: 'أول تعليق', spoiler: false)]);
    expect(tester.widget<TextField>(field).controller!.text, 'مسودة ثانية');
    await tester.tap(find.byTooltip('نشر'));
    await tester.pumpAndSettle();
    expect(service.posts.last, (text: 'مسودة ثانية', spoiler: true));
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('comments composer uses a flame for spoiler next to send', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        service: _FakeAccountService(comments: const <AnimeWitcherComment>[]),
        home: const AnimeWitcherCommentsScreen(target: _target),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('التعليقات'), findsOneWidget);
    expect(find.byTooltip('نشر'), findsOneWidget);
    expect(find.byTooltip('يحتوي على حرق'), findsOneWidget);
    expect(find.byIcon(Icons.local_fire_department_rounded), findsOneWidget);
    expect(find.byIcon(Icons.visibility_outlined), findsNothing);
  });

  testWidgets('hidden spoiler comment uses the same flame icon', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        service: _FakeAccountService(
          comments: <AnimeWitcherComment>[
            _comment(id: 'spoiler', text: 'حرق', spoiler: true),
          ],
        ),
        home: const AnimeWitcherCommentsScreen(target: _target),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('تعليق يحتوي على حرق — إظهار'), findsOneWidget);
    expect(find.byIcon(Icons.local_fire_department_rounded), findsNWidgets(2));
    expect(find.byIcon(Icons.visibility_off_rounded), findsNothing);
  });

  testWidgets('comment edit dialog keeps تعديل التعليق and spoiler checkbox', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        service: _FakeAccountService(
          comments: <AnimeWitcherComment>[
            _comment(id: 'c1', text: 'تعليقي', spoiler: true),
          ],
        ),
        home: const AnimeWitcherCommentsScreen(target: _target),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await _openOwnEditor(tester);

    expect(find.text('تعديل التعليق'), findsOneWidget);
    expect(find.text('تعديل المراجعة'), findsNothing);
    expect(find.text('يحتوي على حرق'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsOneWidget);
  });

  testWidgets('my comments edit dialog keeps spoiler checkbox', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        service: _FakeAccountService(
          comments: <AnimeWitcherComment>[_comment(id: 'c1', text: 'تعليقي')],
        ),
        home: const AnimeWitcherMyCommentsScreen(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('تعليقاتي'), findsOneWidget);
    await _openOwnEditor(tester);

    expect(find.text('تعديل التعليق'), findsOneWidget);
    expect(find.text('يحتوي على حرق'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsOneWidget);
  });

  testWidgets('saving comment edit keeps the field alive through route pop', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final comment = _comment(id: 'c1', text: 'نص قبل التحرير', spoiler: true);
    final service = _FakeAccountService(comments: [comment]);
    await tester.pumpWidget(
      _app(
        service: service,
        home: const AnimeWitcherCommentsScreen(target: _target),
      ),
    );
    await tester.pumpAndSettle();
    await _openOwnEditor(tester);
    final dialog = find.byType(AlertDialog);
    final field = find.descendant(of: dialog, matching: find.byType(TextField));
    final editor = tester.widget<EditableText>(
      find.descendant(of: dialog, matching: find.byType(EditableText)),
    );
    expect(editor.controller.text, comment.text);
    expect(editor.focusNode.hasFocus, isTrue);
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      isTrue,
    );

    await tester.tap(find.byType(CheckboxListTile));
    await tester.enterText(field, '  تعديل محلي  ');
    await tester.tap(find.text('حفظ'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(dialog, findsOneWidget, reason: 'reverse animation is still active');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(dialog, findsNothing);
    expect(service.edits, [
      (path: comment.path, text: 'تعديل محلي', spoiler: false),
    ]);
    expect(find.text('تعديل محلي').hitTestable(), findsOneWidget);
    expect(find.text('نص قبل التحرير'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('empty comment stays open; cancel and Back do not save', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final comment = _comment(id: 'c1', text: 'نص محفوظ');
    final service = _FakeAccountService(comments: [comment]);
    await tester.pumpWidget(
      _app(
        service: service,
        home: const AnimeWitcherCommentsScreen(target: _target),
      ),
    );
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    final field = find.descendant(of: dialog, matching: find.byType(TextField));

    await _openOwnEditor(tester);
    await tester.enterText(field, '   ');
    await tester.tap(find.text('حفظ'));
    await tester.pumpAndSettle();
    expect(dialog, findsOneWidget);
    expect(service.edits, isEmpty);

    await tester.enterText(field, 'ملغى');
    await tester.tap(find.text('إلغاء'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(dialog, findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(dialog, findsNothing);

    await _openOwnEditor(tester);
    expect(tester.widget<TextField>(field).controller!.text, comment.text);
    await tester.enterText(field, 'غير محفوظ');
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(dialog, findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(dialog, findsNothing);
    expect(service.edits, isEmpty);
    expect(find.text(comment.text).hitTestable(), findsOneWidget);
  });
}
