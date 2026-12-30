import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/animewitcher_episode_rating.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_replies_screen.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_reaction_button.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/download_launcher.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_rating_row.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_startup_artwork.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_watch_page.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:octo_image/octo_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderOpacity, RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/arabic_surface_capture.dart';
import '../../../../support/card_flight_samples.dart';
import '../../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      settings[key] as T? ?? defaultValue;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }

  @override
  List<Map<String, dynamic>> getWatchHistory() => const [];

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;

  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
}

class _Files extends DownloadedFiles {
  @override
  Map<String, File?> build() => {};

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => [];
}

class _DownloadLauncher extends DownloadLauncher {
  _DownloadLauncher(super.ref);

  Episode? single;
  List<Episode>? batch;

  @override
  Future<void> launch(
    BuildContext context,
    MultimediaItem item, {
    String? episodeUrl,
    Episode? episode,
  }) async {
    single = episode;
  }

  @override
  Future<void> launchBatch(
    BuildContext context,
    MultimediaItem item,
    List<Episode> selectedEpisodes,
  ) async {
    batch = selectedEpisodes;
  }
}

class _RouteObserver extends NavigatorObserver {
  Route<dynamic>? lastPushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    lastPushed = route;
  }
}

/// Real episode cards and catalogue, but no network or renderer.
class _MotionDetails extends DetailsController {
  @override
  DetailsState build(String itemUrl) => const DetailsState();

  int opens = 0;
  Object? inPlaceOrigin;

  @override
  Future<void> handlePlayPress(
    BuildContext context,
    MultimediaItem details, {
    Episode? specificEpisode,
    String? overrideUrl,
  }) async {
    opens++;
    // A real source may resolve asynchronously after tapping the row.
    await Future<void>.value();
    if (!context.mounted) return;
    final page = CardFlight.route<void>(
      builder: (_) => EpisodeWatchPage(
        item: details,
        episodes: details.episodes!,
        current: specificEpisode!,
        expanded: false,
        player: const ColoredBox(
          key: ValueKey('motion-video'),
          color: Color(0xff171625),
          child: Center(
            child: Icon(
              Icons.play_arrow_rounded,
              size: 50,
              color: Colors.white,
            ),
          ),
        ),
        onPlay: (_) => inPlaceOrigin = CardFlight.take() ?? 'in-place',
      ),
    );
    await Navigator.of(context).push(page);
  }
}

class _RatingAccount extends AnimeWitcherAccountService {
  _RatingAccount(_Storage store)
    : super(storage: store, secureStorage: SecureTokenStorage(store));

  Object? owner = 'first';
  final reads = <(String, Object)>[];
  final writes = <(String, Object, int?)>[];
  Completer<EpisodeRating>? pendingRead;
  Completer<void>? pendingWrite;
  bool failRead = false;
  bool failWrite = false;
  int? selected;

  @override
  Object? get animeLibrarySessionIdentity => owner;

  @override
  Future<EpisodeRating> loadEpisodeRating(
    EpisodeRatingTarget target, {
    required Object owner,
    CancelToken? cancelToken,
  }) async {
    reads.add((target.path, owner));
    if (failRead) throw StateError('read failed');
    if (pendingRead case final pending?) return pending.future;
    return EpisodeRating.fromServer({
      'star1': 2,
      'star2': 4,
      'star3': 8,
      'star4': 25,
      'star5': 60,
    }, selected);
  }

  @override
  Future<void> saveEpisodeRating(
    EpisodeRatingTarget target, {
    required Object owner,
    required int? rating,
  }) async {
    writes.add((target.path, owner, rating));
    if (failWrite) throw StateError('write failed');
    await pendingWrite?.future;
  }
}

const _shot = ValueKey('watch-rating-capture');

Future<ProviderContainer> _showRatingPage(
  WidgetTester tester,
  _RatingAccount account,
  ValueNotifier<Episode> current, {
  Size size = const Size(428, 926),
  double scale = 1,
  String language = 'ar',
  ValueListenable<Locale>? locale,
  String? englishTitle,
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final item = MultimediaItem(
    title: 'مدينة النجوم',
    url: 'https://animewitcher.com/watch/series',
    provider: 'AnimeWitcher',
    posterUrl: '',
    contentType: MultimediaContentType.anime,
    syncData: englishTitle == null ? null : {'awEnglishTitle': englishTitle},
  );
  final episodes = [
    current.value,
    Episode(episode: 13, name: 'الرحلة', url: 'series|ep13'),
    Episode(episode: 14, name: 'الأفق', url: 'series|ep14'),
  ];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(_Storage()),
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        downloadsProvider.overrideWith(_Downloads.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        watchHistoryProvider.overrideWith(_History.new),
        downloadLauncherProvider.overrideWith(_DownloadLauncher.new),
      ],
      child: RepaintBoundary(
        key: _shot,
        child: ValueListenableBuilder<Locale>(
          valueListenable: locale ?? AlwaysStoppedAnimation(Locale(language)),
          builder: (_, currentLocale, page) => MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
            locale: currentLocale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: page,
          ),
          child: MediaQuery(
            data: MediaQueryData(
              size: size,
              viewPadding: size.width == 428
                  ? const EdgeInsets.only(top: 47, bottom: 34)
                  : EdgeInsets.zero,
              padding: size.width == 428
                  ? const EdgeInsets.only(top: 47, bottom: 34)
                  : EdgeInsets.zero,
              textScaler: TextScaler.linear(scale),
            ),
            child: ValueListenableBuilder<Episode>(
              valueListenable: current,
              builder: (_, episode, _) => EpisodeWatchPage(
                item: item,
                current: episode,
                episodes: episodes,
                expanded: false,
                onPlay: (episode) => current.value = episode,
                player: const ColoredBox(
                  color: Color(0xff0a1422),
                  child: Center(
                    child: Icon(Icons.play_arrow_rounded, size: 44),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byKey(_shot)));
}

const _postEpisodePath = 'anime_list/series/episodes/ep7/comments';
const _postCapture = ValueKey('watch-comments-send-capture');
const _postPlayer = ValueKey('watch-comments-fixture-video');

final class _CommentPostAccount extends _RatingAccount {
  _CommentPostAccount(super.store, {required this.english});

  final bool english;
  final posts = <({String path, String owner, String text, bool spoiler})>[];
  final completions = <Completer<void>>[];
  final commentsReads = <String>[];
  final repliesReads = <String>[];

  late final parent = AnimeWitcherComment(
    id: 'existing',
    path: '$_postEpisodePath/existing',
    text: english ? 'That station looks familiar.' : 'هذه المحطة تبدو مألوفة.',
    userId: 'other-viewer',
    userName: english ? 'Nour' : 'نور',
    likes: 3,
    replies: 1,
    spoiler: false,
    date: DateTime(2020),
  );

  late final reply = AnimeWitcherComment(
    id: 'answer',
    path: '${parent.path}/replies/answer',
    text: english ? 'We saw it in episode six.' : 'شاهدناها في الحلقة السادسة.',
    userId: 'answer-viewer',
    userName: english ? 'Rami' : 'رامي',
    likes: 2,
    replies: 0,
    spoiler: false,
    date: DateTime(2020),
  );

  @override
  bool get isSignedIn => true;

  @override
  AnimeWitcherAccountSnapshot get snapshot => const AnimeWitcherAccountSnapshot(
    profile: AnimeWitcherProfile(
      documentId: 'fixture-viewer',
      uid: 'fixture-user',
      signInMethod: AnimeWitcherSignInMethod.email,
      userName: 'Fixture Viewer',
    ),
  );

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    commentsReads.add(target.collectionPath);
    return AnimeWitcherCommentPage(
      items: [parent],
      hasMore: false,
      cursor: null,
    );
  }

  @override
  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parentComment, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.oldest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    repliesReads.add(parentComment.path);
    return AnimeWitcherCommentPage(
      items: [reply],
      hasMore: false,
      cursor: null,
    );
  }

  @override
  Future<void> publishComment(
    AnimeWitcherCommentTarget target,
    String rawComment, {
    bool spoiler = false,
  }) {
    posts.add((
      path: target.collectionPath,
      owner: snapshot.profile!.documentId,
      text: rawComment,
      spoiler: spoiler,
    ));
    final pending = Completer<void>();
    completions.add(pending);
    return pending.future;
  }
}

final class _CommentPostAccountController
    extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;
}

Future<void> _mountNativeEpisodeComments(
  WidgetTester tester, {
  required _Storage storage,
  required _CommentPostAccount account,
  required NotificationService notifications,
  required String language,
  required ValueChanged<Episode> onPlay,
}) async {
  final english = language == 'en';
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  await tester.runAsync(loadArabicSurfaceFonts);
  final episode = Episode(
    episode: 7,
    season: 2,
    name: english ? 'The Night Station' : 'محطة الليل',
    url: 'series|ep7',
  );
  final item = MultimediaItem(
    title: english ? 'City of Stars' : 'مدينة النجوم',
    url: 'https://animewitcher.com/watch/series',
    provider: 'AnimeWitcher',
    posterUrl: '',
    episodes: [episode],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        animeWitcherAccountControllerProvider.overrideWith(
          _CommentPostAccountController.new,
        ),
        downloadsProvider.overrideWith(_Downloads.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        watchHistoryProvider.overrideWith(_History.new),
        downloadLauncherProvider.overrideWith(_DownloadLauncher.new),
        notificationServiceProvider.overrideWithValue(notifications),
      ],
      child: RepaintBoundary(
        key: _postCapture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          locale: Locale(language),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => M3ToastOverlay(child: child!),
          home: EpisodeWatchPage(
            item: item,
            episodes: [episode],
            current: episode,
            expanded: false,
            onPlay: onPlay,
            player: const ColoredBox(key: _postPlayer, color: Colors.black),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final class _CommentLikeAccount extends _CommentPostAccount {
  _CommentLikeAccount(
    super.store, {
    required super.english,
    required this.hydratedLike,
  });

  final bool hydratedLike;
  final loads =
      <
        ({
          String collection,
          AnimeWitcherCommentSort sort,
          FirestoreDocument? cursor,
          int limit,
        })
      >[];
  final likeInputs = <AnimeWitcherComment>[];
  final likeResponses = <Completer<void>>[];

  late final peer = AnimeWitcherComment(
    id: 'peer',
    path: '$_postEpisodePath/peer',
    text: english
        ? 'The next train arrives at dawn.'
        : 'يصل القطار التالي عند الفجر.',
    userId: 'peer-viewer',
    userName: english ? 'Kareem' : 'كريم',
    likes: 12,
    replies: 2,
    spoiler: false,
    likedByMe: true,
    date: DateTime(2019),
  );
  late final fresh = parent.copyWith(
    text: english
        ? 'The station opens after midnight.'
        : 'المحطة تفتح بعد منتصف الليل.',
    likes: hydratedLike ? 7 : 6,
    replies: 4,
    likedByMe: hydratedLike,
    repliesClosed: true,
  );

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    loads.add((
      collection: target.collectionPath,
      sort: sort,
      cursor: cursor,
      limit: limit,
    ));
    return AnimeWitcherCommentPage(
      items: sort == AnimeWitcherCommentSort.oldest
          ? [peer, fresh]
          : [parent, peer],
      hasMore: false,
      cursor: null,
    );
  }

  @override
  Future<AnimeWitcherComment> toggleCommentLike(
    AnimeWitcherComment comment,
  ) async {
    likeInputs.add(comment);
    final gate = Completer<void>();
    likeResponses.add(gate);
    await gate.future;
    // Match the native service: a successful write returns the *captured*
    // row with just the viewer's new marker and its local count delta.
    return comment.copyWith(
      likedByMe: !comment.likedByMe,
      likes: comment.likedByMe
          ? (comment.likes - 1).clamp(0, 1 << 31).toInt()
          : comment.likes + 1,
    );
  }
}

final class _ReplyCountAccount extends _CommentPostAccount {
  _ReplyCountAccount(
    super.store, {
    required super.english,
    required this.holdChildReload,
  });

  final bool holdChildReload;
  final childReload = Completer<void>();

  late final target = parent.copyWith(replies: 0);
  late final peer = AnimeWitcherComment(
    id: 'peer',
    path: '$_postEpisodePath/peer',
    text: english
        ? 'The next train arrives at dawn.'
        : 'يصل القطار التالي عند الفجر.',
    userId: 'peer-viewer',
    userName: english ? 'Kareem' : 'كريم',
    likes: 12,
    replies: 2,
    spoiler: false,
    likedByMe: true,
    date: DateTime(2019),
  );
  late final newest = target.copyWith(
    text: english ? 'A newer comment snapshot' : 'نص التعليق الأحدث',
    likes: 8,
    likedByMe: true,
    replies: 6,
  );
  final parentCountReads = <String>[];
  final replyWrites = <(String, String, String?)>[];
  final replyResponses = <Completer<void>>[];
  final countResponse = Completer<int?>();
  final commentSorts = <AnimeWitcherCommentSort>[];
  AnimeWitcherComment? savedReply;

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget targetCollection, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    commentsReads.add(targetCollection.collectionPath);
    commentSorts.add(sort);
    final extras = [
      for (var i = 0; i < 4; i++)
        AnimeWitcherComment(
          id: 'earlier-$i',
          path: '$_postEpisodePath/earlier-$i',
          text: english ? 'Another thought $i' : 'ملاحظة أخرى $i',
          userId: 'earlier-$i',
          userName: english ? 'Viewer $i' : 'مشاهد $i',
          likes: 1,
          replies: 0,
          spoiler: false,
        ),
    ];
    return AnimeWitcherCommentPage(
      items: sort == AnimeWitcherCommentSort.oldest
          ? [newest, peer, ...extras]
          : [...extras, peer, target],
      hasMore: false,
      cursor: null,
    );
  }

  @override
  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parentComment, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.oldest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    repliesReads.add(parentComment.path);
    final child = parentComment.path == target.path ? savedReply : null;
    if (child != null && holdChildReload) await childReload.future;
    return AnimeWitcherCommentPage(
      items: [?child],
      hasMore: false,
      cursor: null,
    );
  }

  @override
  Future<void> publishReply(
    AnimeWitcherComment parentComment,
    String rawReply, {
    String? userTagId,
  }) async {
    replyWrites.add((parentComment.repliesCollectionPath, rawReply, userTagId));
    final ack = Completer<void>();
    replyResponses.add(ack);
    await ack.future;
    savedReply = AnimeWitcherComment(
      id: 'saved-reply',
      path: '${parentComment.repliesCollectionPath}/saved-reply',
      text: rawReply,
      userId: snapshot.profile!.documentId,
      userName: english ? 'Salma' : 'سلمى',
      likes: 0,
      replies: 0,
      spoiler: false,
      date: DateTime(2020),
    );
  }

  @override
  Future<int?> loadCommentReplyCount(AnimeWitcherComment parentComment) {
    parentCountReads.add(parentComment.path);
    return countResponse.future;
  }
}

const _authoredBodies = <(String, TextDirection?)>[
  ('That station looks familiar.', TextDirection.ltr),
  ('١٢: “Episode 7” ممتاز، @Nour?', TextDirection.ltr),
  ('١٢: «محطة الليل» (Episode 7) جميلة؟', TextDirection.rtl),
  ('١٢:٣٠ …', null),
];

final class _AuthoredDirectionAccount extends _CommentPostAccount {
  _AuthoredDirectionAccount(super.store, {required super.english});

  final countReads = <String>[];

  List<AnimeWitcherComment> _rows(String collection) => [
    for (final (index, (body, _)) in _authoredBodies.indexed)
      AnimeWitcherComment(
        id: 'authored-$index',
        path: '$collection/authored-$index',
        text: body,
        userId: 'other-$index',
        userName: switch (index) {
          0 => 'نور',
          1 => 'Samir',
          2 => 'ليلى',
          _ => 'Maya',
        },
        likes: index + 2,
        replies: index + 1,
        spoiler: false,
        date: DateTime(2020),
      ),
  ];

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    commentsReads.add(target.collectionPath);
    return AnimeWitcherCommentPage(
      items: _rows(target.collectionPath),
      hasMore: false,
      cursor: null,
    );
  }

  @override
  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parentComment, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.oldest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    repliesReads.add(parentComment.path);
    return AnimeWitcherCommentPage(
      items: _rows(parentComment.repliesCollectionPath),
      hasMore: false,
      cursor: null,
    );
  }

  @override
  Future<int?> loadCommentReplyCount(AnimeWitcherComment parent) async {
    countReads.add(parent.path);
    return null;
  }
}

(List<TextDirection>, List<bool>) _visibleAuthoredBodies(
  WidgetTester tester,
  Finder page,
) {
  final directions = <TextDirection>[];
  final punctuationOnRight = <bool>[];
  for (final (text, direction) in _authoredBodies) {
    final body = find.descendant(of: page, matching: find.text(text));
    expect(body.hitTestable(), findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(body);
    expect(paragraph.text.toPlainText(), text);
    directions.add(paragraph.textDirection);
    if (direction == null) continue;
    final penultimate = paragraph
        .getBoxesForSelection(
          TextSelection(
            baseOffset: text.length - 2,
            extentOffset: text.length - 1,
          ),
        )
        .single;
    final punctuation = paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: text.length - 1, extentOffset: text.length),
        )
        .single;
    expect(punctuation.top, lessThan(penultimate.bottom));
    expect(penultimate.top, lessThan(punctuation.bottom));
    punctuationOnRight.add(
      (punctuation.left + punctuation.right) >
          (penultimate.left + penultimate.right),
    );
  }
  return (directions, punctuationOnRight);
}

void main() {
  for (final language in ['ar', 'en']) {
    testWidgets(
      'Episode authored comment punctuation follows its text ($language)',
      (tester) async {
        final english = language == 'en';
        final notifications = NotificationService();
        addTearDown(notifications.dispose);
        final storage = _Storage();
        final account = _AuthoredDirectionAccount(storage, english: english);
        var plays = 0;
        await _mountNativeEpisodeComments(
          tester,
          storage: storage,
          account: account,
          notifications: notifications,
          language: language,
          onPlay: (_) => plays++,
        );
        final player = tester.element(find.byKey(_postPlayer));
        await tester.tap(
          find
              .descendant(
                of: find.byKey(const ValueKey('watch-episode-heading')),
                matching: find.byTooltip(
                  english ? 'Episode comments' : 'تعليقات الحلقة',
                ),
              )
              .hitTestable(),
        );
        await tester.pumpAndSettle();
        final comments = find.byType(AnimeWitcherCommentsScreen);
        final replies = find.byType(AnimeWitcherRepliesScreen);
        final commentsRoute = tester.element(comments);
        final ambient = english ? TextDirection.ltr : TextDirection.rtl;
        expect(Directionality.of(commentsRoute), ambient);
        expect(MediaQuery.textScalerOf(commentsRoute).scale(16), 16);
        expect(find.text(english ? 'Comments' : 'التعليقات'), findsOneWidget);
        await captureArabicSurface(
          tester,
          _postCapture,
          'episode-comment-content-direction-$language',
        );
        final commentLayout = _visibleAuthoredBodies(tester, comments);
        final input = find.descendant(
          of: comments,
          matching: find.byType(TextField),
        );
        const draft = 'راجع @Nour ١٢ / 7…';
        await tester.enterText(input, draft);
        final controller = tester.widget<TextField>(input).controller!;
        controller.selection = const TextSelection.collapsed(offset: 6);
        await tester.pump();
        final draftValue = controller.value;
        final actions = find.descendant(
          of: comments,
          matching: find.byType(CommentReactionButton),
        );
        final replyAction = actions.at(1);
        expect(tester.widget<CommentReactionButton>(replyAction).count, 1);
        expect(
          tester.getSemantics(replyAction).getSemanticsData().label,
          english ? 'Replies' : 'الردود',
        );
        final likeOnLeft =
            tester.getCenter(actions.at(0)).dx <
            tester.getCenter(replyAction).dx;
        expect(likeOnLeft, english);
        await tester.tap(replyAction.hitTestable());
        await tester.pumpAndSettle();
        final parent = tester
            .widget<AnimeWitcherRepliesScreen>(replies)
            .parentComment;
        expect(parent.path, '$_postEpisodePath/authored-0');
        expect(parent.text, _authoredBodies.first.$1);
        expect(Directionality.of(tester.element(replies)), ambient);
        expect(find.text(english ? 'Replies' : 'الردود'), findsOneWidget);
        await captureArabicSurface(
          tester,
          _postCapture,
          'episode-reply-content-direction-$language',
        );
        final replyLayout = _visibleAuthoredBodies(tester, replies);
        if (english) {
          expect(await tester.binding.handlePopRoute(), isTrue);
        } else {
          await tester.tap(
            find
                .descendant(of: replies, matching: find.byType(AppBackButton))
                .hitTestable(),
          );
        }
        await tester.pumpAndSettle();
        expect(tester.element(comments), same(commentsRoute));
        expect(tester.widget<TextField>(input).controller, same(controller));
        expect(controller.value, draftValue);
        expect(account.commentsReads, [_postEpisodePath]);
        expect(account.repliesReads, [parent.path]);
        expect(account.countReads, isEmpty);
        expect(account.posts, isEmpty);
        await tester.tap(
          find
              .descendant(of: comments, matching: find.byType(AppBackButton))
              .hitTestable(),
        );
        await tester.pumpAndSettle();
        expect(tester.element(find.byKey(_postPlayer)), same(player));
        expect(plays, 0);
        expect(tester.takeException(), isNull);
        final expected = (
          [for (final (_, direction) in _authoredBodies) direction ?? ambient],
          [true, true, false],
        );
        debugPrint(
          'C56 $language comment directions/punctuation=$commentLayout replies=$replyLayout',
        );
        expect(commentLayout.$1, expected.$1);
        expect(commentLayout.$2, expected.$2);
        expect(replyLayout.$1, expected.$1);
        expect(replyLayout.$2, expected.$2);
      },
    );
  }

  for (final (language, newerSort) in [
    ('ar', false),
    ('en', false),
    ('en', true),
  ]) {
    testWidgets(
      'Episode replies update only the authoritative parent ($language, newer=$newerSort)',
      (tester) async {
        final english = language == 'en';
        final notifications = NotificationService();
        addTearDown(notifications.dispose);
        final storage = _Storage();
        final account = _ReplyCountAccount(
          storage,
          english: english,
          holdChildReload: newerSort,
        );
        var plays = 0;
        await _mountNativeEpisodeComments(
          tester,
          storage: storage,
          account: account,
          notifications: notifications,
          language: language,
          onPlay: (_) => plays++,
        );
        final player = tester.element(find.byKey(_postPlayer));
        await tester.tap(
          find
              .descendant(
                of: find.byKey(const ValueKey('watch-episode-heading')),
                matching: find.byTooltip(
                  english ? 'Episode comments' : 'تعليقات الحلقة',
                ),
              )
              .hitTestable(),
        );
        await tester.pumpAndSettle();
        final comments = find.byType(AnimeWitcherCommentsScreen);
        final replies = find.byType(AnimeWitcherRepliesScreen);
        final liveThread = tester.element(comments);
        final list = find.descendant(
          of: comments,
          matching: find.byType(ListView),
        );
        final scroll = find.descendant(
          of: list,
          matching: find.byType(Scrollable),
        );
        final position = tester.state<ScrollableState>(scroll).position;
        await tester.drag(list.hitTestable(), const Offset(0, -680));
        await tester.pumpAndSettle();
        final initialOffset = position.pixels;
        expect(initialOffset, greaterThan(0));
        final target = account.target;
        final peer = account.peer;

        Finder tile(AnimeWitcherComment entry) => find
            .ancestor(
              of: find.text(entry.text),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is Material &&
                    w.clipBehavior == Clip.antiAlias &&
                    w.borderRadius == BorderRadius.circular(16),
              ),
            )
            .first;
        Finder replyAction(AnimeWitcherComment entry) => find.descendant(
          of: tile(entry),
          matching: find.byWidgetPredicate(
            (w) => w is CommentReactionButton && w.selected == null,
          ),
        );
        int count(AnimeWitcherComment entry) =>
            tester.widget<CommentReactionButton>(replyAction(entry)).count;

        Future<void> openReplies(AnimeWitcherComment entry) async {
          expect(replyAction(entry).hitTestable(), findsOneWidget);
          await tester.tap(replyAction(entry).hitTestable());
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<AnimeWitcherRepliesScreen>(replies)
                .parentComment
                .path,
            entry.path,
          );
        }

        Future<void> back(Finder page, {bool deviceBack = false}) async {
          if (deviceBack) {
            expect(await tester.binding.handlePopRoute(), isTrue);
          } else {
            await tester.tap(
              find
                  .descendant(of: page, matching: find.byType(AppBackButton))
                  .hitTestable(),
            );
          }
          await tester.pumpAndSettle();
        }

        expect((count(target), count(peer)), (0, 2));
        await openReplies(peer);
        await back(replies);
        expect(account.parentCountReads, isEmpty);
        expect(account.commentsReads, [_postEpisodePath]);
        expect(account.replyWrites, isEmpty);
        expect(tester.state<ScrollableState>(scroll).position, same(position));
        expect(position.pixels, initialOffset);

        await openReplies(target);
        final field = find.descendant(
          of: replies,
          matching: find.byType(TextField),
        );
        final send = find.descendant(
          of: replies,
          matching: find.byWidgetPredicate(
            (w) => w is IconButton && w.tooltip == (english ? 'Send' : 'إرسال'),
          ),
        );
        final body = english
            ? 'Yes, I remember this station!'
            : 'نعم، أتذكر هذه المحطة!';
        await tester.enterText(field, body);
        final sent = (target.repliesCollectionPath, body, null);
        await tester.tap(send.hitTestable());
        await tester.pump();
        expect(tester.widget<IconButton>(send).onPressed, isNull);
        expect(account.replyWrites, [sent]);
        expect(account.parentCountReads, isEmpty);
        account.replyResponses.single.completeError(
          StateError('fixture rejects first send'),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field).controller!.text, body);
        expect(account.parentCountReads, isEmpty);
        expect(account.commentsReads, [_postEpisodePath]);
        final error = notifications.toasts.single;
        expect(error.type, ToastType.error);
        final warning = find.descendant(
          of: find.byType(M3ToastOverlay),
          matching: find.text(
            english
                ? 'Something went wrong. Try again.'
                : 'حدث خطأ. حاول مرة أخرى.',
          ),
        );
        expect(warning, findsOneWidget);
        // The bottom notice must not cover the still-enabled Send control.
        // Retry through the same composer with the notice and draft intact.
        expect(tester.widget<IconButton>(send).onPressed, isNotNull);
        expect(send.hitTestable(), findsOneWidget);
        await tester.tap(send.hitTestable());
        await tester.pump();
        expect(warning, findsOneWidget);
        expect(tester.widget<TextField>(field).controller!.text, body);
        expect(tester.widget<IconButton>(send).onPressed, isNull);
        expect(account.replyWrites, [sent, sent]);
        expect(account.parentCountReads, isEmpty);
        account.replyResponses.last.complete();
        if (newerSort) {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(account.childReload.isCompleted, isFalse);
        } else {
          await tester.pumpAndSettle();
          expect(
            find
                .descendant(of: replies, matching: find.text(body))
                .hitTestable(),
            findsOneWidget,
          );
        }
        expect(account.savedReply?.text, body);
        expect(account.parentCountReads, isEmpty);
        expect(account.repliesReads, [peer.path, target.path, target.path]);
        await tester.pump(const Duration(seconds: 2));
        await back(replies, deviceBack: english);
        expect(tester.element(comments), same(liveThread));
        expect(tester.state<ScrollableState>(scroll).position, same(position));
        expect(position.pixels, initialOffset);
        expect((count(target), count(peer)), (0, 2));
        expect(account.commentsReads, [_postEpisodePath]);

        if (newerSort) {
          await tester.tap(find.byTooltip('Sort comments').hitTestable());
          await tester.pumpAndSettle();
          await tester.tap(find.text('Oldest').hitTestable());
          await tester.pumpAndSettle();
          expect(count(account.newest), 6);
          expect(account.childReload.isCompleted, isFalse);
          account.childReload.complete();
        }
        // The exact parent document reports 3 even though this visit displayed
        // only one reply and the old badge was 0. No derived +1/paged count.
        account.countResponse.complete(3);
        await tester.pumpAndSettle();
        final liveTarget = newerSort ? account.newest : target;
        final actual = (
          count(liveTarget),
          count(peer),
          account.parentCountReads.length,
        );
        debugPrint(
          'C55 $language newer=$newerSort after authorized read (target, peer, reads)=$actual',
        );
        if (!newerSort) {
          await captureArabicSurface(
            tester,
            _postCapture,
            'episode-reply-count-after-back-$language',
          );
        }
        expect(actual, (newerSort ? 6 : 3, 2, 1));
        expect(account.parentCountReads, [target.path]);
        expect(
          tester.getSemantics(replyAction(liveTarget)).getSemanticsData().value,
          newerSort ? '6' : '3',
        );
        expect(tester.element(comments), same(liveThread));
        expect(
          account.commentsReads,
          newerSort ? [_postEpisodePath, _postEpisodePath] : [_postEpisodePath],
        );
        if (!newerSort) {
          expect(
            tester.state<ScrollableState>(scroll).position,
            same(position),
          );
          expect(position.pixels, initialOffset);
        }
        expect(account.replyWrites, [sent, sent]);
        expect(account.posts, isEmpty);
        await back(comments);
        expect(tester.element(find.byKey(_postPlayer)), same(player));
        expect(plays, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final (language, hydrated) in [('ar', false), ('en', true)]) {
    testWidgets(
      'Episode comment delayed Like keeps the refreshed row ($language)',
      (tester) async {
        final english = language == 'en';
        final notifications = NotificationService();
        addTearDown(notifications.dispose);
        final storage = _Storage();
        final account = _CommentLikeAccount(
          storage,
          english: english,
          hydratedLike: hydrated,
        );
        var plays = 0;
        await _mountNativeEpisodeComments(
          tester,
          storage: storage,
          account: account,
          notifications: notifications,
          language: language,
          onPlay: (_) => plays++,
        );
        final player = tester.element(find.byKey(_postPlayer));
        await tester.tap(
          find
              .descendant(
                of: find.byKey(const ValueKey('watch-episode-heading')),
                matching: find.byTooltip(
                  english ? 'Episode comments' : 'تعليقات الحلقة',
                ),
              )
              .hitTestable(),
        );
        await tester.pumpAndSettle();
        final comments = find.byType(AnimeWitcherCommentsScreen);
        final liveThread = tester.element(comments);
        final sorts = [
          (
            collection: _postEpisodePath,
            sort: AnimeWitcherCommentSort.newest,
            cursor: null,
            limit: 20,
          ),
          (
            collection: _postEpisodePath,
            sort: AnimeWitcherCommentSort.oldest,
            cursor: null,
            limit: 20,
          ),
        ];
        expect(account.loads, sorts.take(1));
        Finder row(String text) => find
            .ancestor(
              of: find.text(text),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is Material &&
                    w.clipBehavior == Clip.antiAlias &&
                    w.borderRadius == BorderRadius.circular(16),
              ),
            )
            .first;
        Finder button(String text, {bool heart = true}) => find.descendant(
          of: row(text),
          matching: find.byWidgetPredicate(
            (w) => w is CommentReactionButton && (w.selected != null) == heart,
          ),
        );
        CommentReactionButton action(String text, {bool heart = true}) =>
            tester.widget<CommentReactionButton>(button(text, heart: heart));
        final old = account.parent;
        final fresh = account.fresh;
        final peer = account.peer;
        expect(
          tester.getTopLeft(row(old.text)).dy,
          lessThan(tester.getTopLeft(row(peer.text)).dy),
        );
        expect(
          (action(old.text).count, action(old.text, heart: false).count),
          (3, 1),
        );
        await tester.tap(button(old.text).hitTestable());
        await tester.pump();
        expect(account.likeInputs.single, same(old));
        expect(action(old.text).busy, isTrue);
        // The pending heart keeps ticking while the real sort popup opens.
        Future<void> menuFrame() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          await tester.pump();
        }

        await tester.tap(
          find
              .byTooltip(english ? 'Sort comments' : 'ترتيب التعليقات')
              .hitTestable(),
        );
        await menuFrame();
        final oldest = find.text(english ? 'Oldest' : 'الأقدم').hitTestable();
        expect(oldest, findsOneWidget);
        await tester.tap(oldest);
        await menuFrame();
        expect(account.loads, sorts);
        expect(account.likeResponses.single.isCompleted, isFalse);
        expect(tester.element(comments), same(liveThread));
        expect(find.text(old.text), findsNothing);
        expect(find.text(fresh.text).hitTestable(), findsOneWidget);
        expect(
          tester.getTopLeft(row(peer.text)).dy,
          lessThan(tester.getTopLeft(row(fresh.text)).dy),
        );
        expect(action(fresh.text).busy, isTrue);
        expect(
          (
            action(fresh.text).count,
            action(fresh.text).selected,
            action(fresh.text, heart: false).count,
          ),
          (fresh.likes, hydrated, 4),
        );
        expect(
          (
            action(peer.text).count,
            action(peer.text).selected,
            action(peer.text).busy,
          ),
          (12, true, false),
        );
        await captureArabicSurface(
          tester,
          _postCapture,
          'episode-comment-like-before-ack-$language',
        );
        account.likeResponses.single.complete();
        await tester.pumpAndSettle();
        final hasFresh = find
            .text(fresh.text)
            .hitTestable()
            .evaluate()
            .isNotEmpty;
        final visible = hasFresh ? fresh.text : old.text;
        final actual = (
          hasFresh,
          action(visible).count,
          action(visible, heart: false).count,
          action(visible).selected,
        );
        debugPrint(
          'C54 $language hydrated=$hydrated after old ACK (fresh-body, likes, replies, liked)=$actual',
        );
        await captureArabicSurface(
          tester,
          _postCapture,
          'episode-comment-like-after-ack-$language',
        );
        expect(actual, (true, 7, 4, true));
        expect(account.likeInputs.single, same(old));
        expect(account.loads, sorts);
        expect(action(fresh.text).busy, isFalse);
        expect(
          (
            action(peer.text).count,
            action(peer.text).selected,
            action(peer.text, heart: false).count,
          ),
          (12, true, 2),
        );
        expect(
          tester.getTopLeft(row(peer.text)).dy,
          lessThan(tester.getTopLeft(row(fresh.text)).dy),
        );

        // The same old ACK must not reopen replies that the refreshed row closed.
        await tester.tap(button(fresh.text, heart: false).hitTestable());
        await tester.pumpAndSettle();
        final replyPage = find.byType(AnimeWitcherRepliesScreen);
        final parent = tester
            .widget<AnimeWitcherRepliesScreen>(replyPage)
            .parentComment;
        expect(
          (parent.path, parent.text, parent.replies, parent.repliesClosed),
          (old.path, fresh.text, 4, true),
        );
        expect(account.repliesReads, [old.path]);
        await tester.tap(
          find
              .descendant(of: replyPage, matching: find.byType(AppBackButton))
              .hitTestable(),
        );
        await tester.pumpAndSettle();
        expect(tester.element(comments), same(liveThread));
        expect(account.loads, sorts);

        // A failure leaves the freshest card and its previous marker alone.
        // Manually retrying Unlike must use the still-current marker and path.
        await tester.tap(button(fresh.text).hitTestable());
        await tester.pump();
        expect(action(fresh.text).busy, isTrue);
        account.likeResponses.last.completeError(
          StateError('fixture unlike failed'),
        );
        await tester.pump();
        expect(
          (
            action(fresh.text).count,
            action(fresh.text).selected,
            action(fresh.text).busy,
          ),
          (7, true, false),
        );
        final error = notifications.toasts.single;
        expect(error.type, ToastType.error);
        final warning = find.descendant(
          of: find.byType(M3ToastOverlay),
          matching: find.text(
            english
                ? 'Something went wrong. Try again.'
                : 'حدث خطأ. حاول مرة أخرى.',
          ),
        );
        await tester.pump(const Duration(milliseconds: 450));
        expect(warning, findsOneWidget);
        // Let this deliberate failure expire before testing the retry and a
        // stale acknowledgement from a previous sign-in session.
        await tester.pump(error.duration);
        expect(warning, findsNothing);
        expect(notifications.toasts, isEmpty);
        await tester.tap(button(fresh.text).hitTestable());
        await tester.pump();
        account.likeResponses.last.complete();
        await tester.pumpAndSettle();
        expect(
          (
            action(fresh.text).count,
            action(fresh.text).selected,
            action(fresh.text, heart: false).count,
          ),
          (6, false, 4),
        );
        expect(account.likeInputs.map((c) => (c.path, c.text, c.likedByMe)), [
          (old.path, old.text, false),
          (old.path, fresh.text, true),
          (old.path, fresh.text, true),
        ]);
        expect(account.loads, sorts);
        if (!english) {
          // Acknowledging a previous sign-in session must not repaint the
          // viewer marker, even if this route and comment path are still live.
          await tester.tap(button(fresh.text).hitTestable());
          await tester.pump();
          expect(action(fresh.text).busy, isTrue);
          final container = ProviderScope.containerOf(liveThread);
          account.owner = 'replacement session';
          container.invalidate(animeWitcherAccountControllerProvider);
          await tester.pump();
          account.likeResponses.last.complete();
          await tester.pumpAndSettle();
          expect(
            (
              action(fresh.text).count,
              action(fresh.text).selected,
              action(fresh.text).busy,
            ),
            (6, false, false),
          );
          expect(action(fresh.text, heart: false).count, 4);
          expect(account.likeInputs.length, 4);
          expect(account.likeInputs.last.path, old.path);
          expect(account.loads, sorts);
          expect(notifications.toasts, isEmpty);
        }
        await tester.tap(
          find
              .descendant(of: comments, matching: find.byType(AppBackButton))
              .hitTestable(),
        );
        await tester.pumpAndSettle();
        expect(tester.element(find.byKey(_postPlayer)), same(player));
        expect((plays, account.writes.length, account.posts.length), (0, 0, 0));
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final (language, english) in [('ar', false), ('en', true)]) {
    testWidgets('Episode comment send failure stays with its draft ($language)', (
      tester,
    ) async {
      final storage = _Storage();
      final account = _CommentPostAccount(storage, english: english);
      final notifications = NotificationService();
      addTearDown(notifications.dispose);
      var plays = 0;
      await _mountNativeEpisodeComments(
        tester,
        storage: storage,
        account: account,
        notifications: notifications,
        language: language,
        onPlay: (_) => plays++,
      );
      final player = tester.element(find.byKey(_postPlayer));
      final comments = find.byType(AnimeWitcherCommentsScreen);
      final replies = find.byType(AnimeWitcherRepliesScreen);
      final commentsButton = find.descendant(
        of: find.byKey(const ValueKey('watch-episode-heading')),
        matching: find.byTooltip(
          english ? 'Episode comments' : 'تعليقات الحلقة',
        ),
      );
      Finder within(Finder page, Finder child) =>
          find.descendant(of: page, matching: child).hitTestable();
      Future<void> back(Finder page) async {
        final button = within(page, find.byType(AppBackButton));
        expect(button, findsOneWidget);
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      await tester.tap(commentsButton.hitTestable());
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AnimeWitcherCommentsScreen>(comments)
            .target
            .collectionPath,
        _postEpisodePath,
      );
      final commentsElement = tester.element(comments);
      final field = within(comments, find.byType(TextField));
      final spoiler = within(
        comments,
        find.byTooltip(english ? 'Contains spoilers' : 'يحتوي على حرق'),
      );
      final post = find.descendant(
        of: comments,
        matching: find.byWidgetPredicate(
          (w) => w is IconButton && w.tooltip == (english ? 'Post' : 'نشر'),
        ),
      );
      final draft = english
          ? 'I think I recognized the station.'
          : 'أعتقد أنني عرفت المحطة.';
      final sent = (
        path: _postEpisodePath,
        owner: 'fixture-viewer',
        text: draft,
        spoiler: true,
      );
      await tester.enterText(field, draft);
      await tester.tap(spoiler);
      final editor = tester.element(field);
      final controller = tester.widget<TextField>(field).controller!;
      final value = controller.value;
      await tester.tap(post);
      await tester.pump();
      expect(account.posts, [sent]);
      expect(tester.widget<IconButton>(post).onPressed, isNull);
      final oldComment = within(comments, find.text(account.parent.text));
      expect(oldComment, findsOneWidget);

      await tester.tap(
        within(comments, find.byTooltip(english ? 'Replies' : 'الردود')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(within(replies, find.text(account.reply.text)), findsOneWidget);
      expect(account.repliesReads, [account.parent.path]);
      expect(account.commentsReads, [_postEpisodePath]);
      expect(ModalRoute.of(tester.element(replies))?.isCurrent, isTrue);
      account.completions.single.completeError(
        StateError('fixture send failed'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 440));
      final wrongToast = notifications.toasts.any(
        (item) => item.type == ToastType.error,
      );
      await captureArabicSurface(
        tester,
        _postCapture,
        'episode-comment-failure-over-replies-$language',
      );
      await tester.pump(const Duration(seconds: 2));
      expect(notifications.toasts, isEmpty);
      await back(replies);
      expect(tester.element(comments), same(commentsElement));
      expect(tester.element(field), same(editor));
      expect(tester.widget<TextField>(field).controller, same(controller));
      expect(controller.value, value);
      expect(tester.widget<IconButton>(post).onPressed, isNotNull);
      final inlineFailure = within(
        comments,
        find.text(
          english
              ? 'Comment not sent. Try again.'
              : 'لم يُرسل التعليق. حاول مرة أخرى.',
        ),
      );
      final hasInlineFailure = inlineFailure.evaluate().isNotEmpty;
      debugPrint(
        'C53 $language: wrong global toast=$wrongToast; draft visible=true; inline failure=$hasInlineFailure',
      );
      await captureArabicSurface(
        tester,
        _postCapture,
        'episode-comment-failure-back-to-draft-$language',
      );
      expect((wrongToast, hasInlineFailure), (false, true));
      expect(
        tester.getSemantics(inlineFailure).flagsCollection.isLiveRegion,
        isTrue,
      );
      expect(
        tester.getRect(inlineFailure).bottom,
        lessThan(tester.getRect(field).top),
      );

      await tester.tap(post);
      await tester.pump();
      expect(account.posts, [sent, sent]);
      expect(tester.widget<IconButton>(post).onPressed, isNull);
      expect(inlineFailure, findsNothing);
      account.completions.last.complete();
      await tester.pumpAndSettle();
      expect(controller.text, isEmpty);
      expect(account.commentsReads, [_postEpisodePath, _postEpisodePath]);
      expect(within(comments, find.text(account.parent.text)), findsOneWidget);
      expect(inlineFailure, findsNothing);
      await tester.pump(const Duration(seconds: 2));
      await back(comments);
      expect(tester.element(find.byKey(_postPlayer)), same(player));
      expect(plays, 0);
      expect(account.writes, isEmpty);
      await tester.tap(commentsButton.hitTestable());
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(inlineFailure, findsNothing);
      expect(account.commentsReads, List.filled(3, _postEpisodePath));
      expect(account.posts, [sent, sent]);

      if (english) {
        // A genuine Back retires this second visit before its write settles.
        // The rejected write can't announce itself on the Episode page.
        await tester.enterText(field, 'This second post is refused.');
        await tester.tap(post);
        await tester.pump();
        final leaving = tester.element(comments);
        await tester.tap(within(comments, find.byType(AppBackButton)));
        expect(leaving.mounted, isTrue);
        expect(ModalRoute.of(leaving)?.isActive, isFalse);
        account.completions.last.completeError(
          const AnimeWitcherAccountException(
            'comment-limit',
            'fixture rejects the second post',
          ),
        );
        await tester.pump();
        expect(notifications.toasts, isEmpty);
        await tester.pumpAndSettle();
        expect(tester.element(find.byKey(_postPlayer)), same(player));
        expect(account.commentsReads, List.filled(3, _postEpisodePath));
        expect(account.posts, [
          sent,
          sent,
          (
            path: _postEpisodePath,
            owner: 'fixture-viewer',
            text: 'This second post is refused.',
            spoiler: false,
          ),
        ]);
        expect(plays, 0);
      } else {
        // A failed previous payload must not be presented as a failure of a
        // different draft the viewer has not yet chosen to submit.
        await tester.enterText(field, 'تعليق سابق');
        await tester.tap(post);
        await tester.pump();
        await tester.enterText(field, 'مسودة جديدة لم أنشرها بعد');
        final newDraft = tester.widget<TextField>(field).controller!.value;
        account.completions.last.completeError(
          StateError('previous write failed'),
        );
        await tester.pumpAndSettle();
        final prior = within(comments, find.text('لم يُرسل التعليق السابق.'));
        expect(prior, findsOneWidget);
        expect(inlineFailure, findsNothing);
        expect(tester.widget<TextField>(field).controller!.value, newDraft);
        expect(tester.widget<IconButton>(post).onPressed, isNotNull);
        expect(notifications.toasts, isEmpty);
        expect(account.posts.map((entry) => entry.text), [
          draft,
          draft,
          'تعليق سابق',
        ]);
        expect(account.commentsReads, List.filled(3, _postEpisodePath));

        // A refreshed sign-in session cannot see prior-session feedback.
        final container = ProviderScope.containerOf(tester.element(comments));
        account.owner = 'replacement session';
        container.invalidate(animeWitcherAccountControllerProvider);
        await tester.pumpAndSettle();
        expect(prior, findsNothing);
        expect(account.posts, hasLength(3));
        expect(account.commentsReads, List.filled(3, _postEpisodePath));
      }
      expect(tester.takeException(), isNull);
    });
  }

  group('episode poll on the watch page', () {
    late _RatingAccount account;
    late ValueNotifier<Episode> current;
    const episode = 'anime_list/series/episodes/ep12';
    const prompt = 'ما رأيك في الحلقة؟';
    final heading = find.byKey(const ValueKey('watch-episode-heading'));
    final percents = find.textContaining('%');
    setUp(() {
      account = _RatingAccount(_Storage());
      current = ValueNotifier(
        Episode(episode: 12, name: '', url: 'series|ep12'),
      );
      addTearDown(current.dispose);
    });

    testWidgets('title alias changes without changing the route or rating IO', (
      tester,
    ) async {
      final language = ValueNotifier(const Locale('ar'));
      addTearDown(language.dispose);
      final originalEpisode = current.value.copyWith(
        name: 'الأفق البعيد',
        aniZipEnglishTitle: 'The Far Horizon',
      );
      final currentWithAlias = ValueNotifier(originalEpisode);
      addTearDown(currentWithAlias.dispose);
      void expectEpisodeHeading(String text) => expect(
        find.descendant(of: heading, matching: find.text(text)),
        findsOneWidget,
      );
      await _showRatingPage(
        tester,
        account,
        currentWithAlias,
        locale: language,
        englishTitle: 'City of Stars',
      );
      final watchPage = find.byType(EpisodeWatchPage);
      final originalItem = tester.widget<EpisodeWatchPage>(watchPage).item;
      final originalPage = tester.element(watchPage);
      expect(find.text('مدينة النجوم'), findsOneWidget);
      expect(find.text('City of Stars'), findsNothing);
      expectEpisodeHeading('حلقة 12: الأفق البعيد');
      expect(account.reads, [(episode, 'first')]);

      language.value = const Locale('en');
      await tester.pumpAndSettle();
      expect(find.text('City of Stars'), findsOneWidget);
      expect(find.text('مدينة النجوم'), findsNothing);
      expectEpisodeHeading('Episode 12: The Far Horizon');
      expect(tester.element(watchPage), same(originalPage));
      expect(
        tester.widget<EpisodeWatchPage>(watchPage).item,
        same(originalItem),
      );
      expect(currentWithAlias.value, same(originalEpisode));
      expect(originalItem.title, 'مدينة النجوم');
      expect(originalEpisode.name, 'الأفق البعيد');
      expect(account.reads, [(episode, 'first')]);
      expect(account.writes, isEmpty);

      language.value = const Locale('ar');
      await tester.pumpAndSettle();
      expect(find.text('مدينة النجوم'), findsOneWidget);
      expect(find.text('City of Stars'), findsNothing);
      expectEpisodeHeading('حلقة 12: الأفق البعيد');
      expect(account.reads, [(episode, 'first')]);
      expect(account.writes, isEmpty);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('phone: rate, replace, withdraw below the episode title', (
      tester,
    ) async {
      await tester.runAsync(loadArabicSurfaceFonts);
      await _showRatingPage(tester, account, current);
      final title = find.descendant(
        of: heading,
        matching: find.text('حلقة 12'),
      );
      expect(
        tester.getBottomLeft(title).dy,
        lessThan(tester.getTopLeft(find.text(prompt)).dy),
      );
      expect(
        tester.getBottomLeft(find.text('جيدة')).dy,
        lessThan(tester.getTopLeft(find.text('الحلقات')).dy),
      );
      expect(
        tester.getCenter(find.text('سيئة')).dx,
        greaterThan(tester.getCenter(find.text('أسطورية')).dx),
      );
      void expectFlatTiles() {
        final materials = find.descendant(
          of: find.byType(EpisodeRatingRow),
          matching: find.byType(Material),
        );
        expect(materials, findsNWidgets(5));
        for (final material in tester.widgetList<Material>(materials)) {
          expect(material.type, MaterialType.transparency);
        }
      }

      expect(account.reads, [(episode, 'first')]);
      expectFlatTiles();
      expect(find.byIcon(Icons.star_border_rounded), findsNWidgets(5));
      expect(percents, findsNothing);
      await captureArabicSurface(tester, _shot, 'episode-rating-flat-before');
      await tester.tap(find.text('أسطورية'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
      expect(find.byIcon(Icons.star_border_rounded), findsNWidgets(4));
      expect(percents, findsNWidgets(5));
      expect(find.text('61%'), findsOneWidget);
      expectFlatTiles();
      final selectedStar = find.byIcon(Icons.star_rounded);
      expect(
        tester.widget<Icon>(selectedStar).color,
        Theme.of(tester.element(selectedStar)).colorScheme.primary,
      );
      await captureArabicSurface(tester, _shot, 'episode-rating-flat-selected');
      await tester.tap(find.text('رائعة'));
      await tester.pumpAndSettle();
      expect(find.text('60%'), findsOneWidget);
      expect(find.text('26%'), findsOneWidget);
      await tester.tap(find.text('رائعة'));
      await tester.pumpAndSettle();
      expect(percents, findsNothing);
      expect(find.byIcon(Icons.star_border_rounded), findsNWidgets(5));
      expect(account.writes, [
        (episode, 'first', 5),
        (episode, 'first', 4),
        (episode, 'first', null),
      ]);
      expect(account.reads, hasLength(1));
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets(
      'slow write and late reads never cross episode, profile or logout',
      (tester) async {
        final oldRead = account.pendingRead = Completer<EpisodeRating>();
        final container = await _showRatingPage(tester, account, current);
        account.pendingRead = null;
        current.value = current.value.copyWith(url: 'series|other');
        await tester.pumpAndSettle();
        oldRead.complete(EpisodeRating.fromServer({'star2': 1}, 2));
        await tester.pumpAndSettle();
        expect(percents, findsNothing);
        final write = account.pendingWrite = Completer<void>();
        await tester.tap(find.text('جيدة'));
        await tester.pump();
        await tester.tap(find.text('أسطورية'));
        await tester.pump();
        expect(account.writes, [
          ('anime_list/series/episodes/other', 'first', 3),
        ]);
        expect(percents, findsNothing);
        account.owner = 'second';
        account.selected = 4;
        container.read(accountDataRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
        expect(find.text('25%'), findsOneWidget);
        write.complete();
        await tester.pumpAndSettle();
        expect(find.text('25%'), findsOneWidget);
        expect(find.text('9%'), findsNothing);
        account.owner = null;
        container.read(accountDataRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
        expect(percents, findsNothing);
        await tester.tap(find.text('أسطورية'));
        await tester.pump();
        final messages = container.read(notificationServiceProvider);
        expect(messages.toasts.single.message, contains('الدخول'));
        messages.clearToasts();
        expect(account.reads, hasLength(3));
        expect(account.writes, hasLength(1));
      },
    );

    testWidgets(
      'retry the initial read, keep confirmed selection after a failed write',
      (tester) async {
        account.failRead = true;
        final container = await _showRatingPage(tester, account, current);
        account.failRead = false;
        account.failWrite = true;
        account.selected = 4;
        await tester.tap(find.textContaining('إعادة المحاولة'));
        await tester.pumpAndSettle();
        expect(find.text('25%'), findsOneWidget);
        await tester.tap(find.text('رائعة'));
        await tester.pumpAndSettle();
        expect(find.text('25%'), findsOneWidget);
        final messages = container.read(notificationServiceProvider);
        expect(messages.toasts.single.message, 'تعذر حفظ تقييمك.');
        messages.clearToasts();
        expect(account.reads, hasLength(2));
      },
    );

    testWidgets(
      'desktop places one poll below metadata and outside the catalogue',
      (tester) async {
        await _showRatingPage(
          tester,
          account,
          current,
          size: const Size(1300, 900),
        );
        final metadata = find.byKey(
          const PageStorageKey('watch-episode-metadata'),
        );
        expect(
          find.descendant(of: metadata, matching: find.text(prompt)),
          findsOneWidget,
        );
        expect(find.text(prompt), findsOneWidget);
        await tester.tap(find.text('سيئة'));
        await tester.pumpAndSettle();
        expect(account.writes.single, (episode, 'first', 1));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('compact large text and non-native targets', (tester) async {
      await _showRatingPage(
        tester,
        account,
        current,
        size: const Size(340, 900),
        scale: 2,
        language: 'en',
      );
      expect(find.text('How was the episode?'), findsOneWidget);
      expect(find.text('Legendary'), findsOneWidget);
      expect(tester.takeException(), isNull);
      current.value = current.value.copyWith(
        url: 'https://other.test/episode12',
      );
      await tester.pumpAndSettle();
      expect(find.text('How was the episode?'), findsNothing);
      expect(account.reads, hasLength(1));
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  testWidgets(
    'startup image uses only the target width throughout fullscreen motion',
    (tester) async {
      const cutout = FakeViewPadding(left: 44, right: 44);
      tester.view
        ..physicalSize = const Size(844, 390)
        ..devicePixelRatio = 1
        ..padding = cutout
        ..viewPadding = cutout;
      addTearDown(tester.view.reset);
      final old = highQualityArtwork.value;
      highQualityArtwork.value = true;
      addTearDown(() => highQualityArtwork.value = old);
      const url = 'https://example.test/episode-still.jpg';
      final image = (await tester.runAsync(
        () => createTestImage(cache: false),
      ))!;
      for (final width in [960, 1024, 1088, 756]) {
        final key = await ResizeImage.resizeIfNeeded(
          width,
          null,
          const CachedNetworkImageProvider(url),
        ).obtainKey(ImageConfiguration.empty);
        imageCache.putIfAbsent(
          key,
          () => OneFrameImageStreamCompleter(
            SynchronousFuture(ImageInfo(image: image.clone())),
          ),
        );
        addTearDown(() => imageCache.evict(key));
      }
      image.dispose();
      final expanded = ValueNotifier(false);
      addTearDown(expanded.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [storageServiceProvider.overrideWithValue(_Storage())],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: ValueListenableBuilder<bool>(
              valueListenable: expanded,
              builder: (_, full, _) => EpisodeWatchPage(
                item: MultimediaItem(
                  title: 'Fixture',
                  url: 'fixture',
                  posterUrl: '',
                ),
                episodes: const [],
                current: null,
                expanded: full,
                player: const EpisodeStartupArtwork(still: url, fallback: null),
                onPlay: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final art = find.descendant(
        of: find.byType(EpisodeStartupArtwork),
        matching: find.byType(OctoImage),
      );
      for (final full in [true, false]) {
        expanded.value = full;
        await tester.pump();
        final first = tester.widget<OctoImage>(art);
        expect((first.image as ResizeImage).width, full ? 1088 : 960);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 35));
          expect(tester.widget(art), same(first));
        }
        await tester.pumpAndSettle();
      }
      highQualityArtwork.value = false;
      await tester.pump();
      expect((tester.widget<OctoImage>(art).image as ResizeImage).width, 756);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('episode fullscreen opens and closes around one live surface', (
    tester,
  ) async {
    const phone = Size(390, 844);
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(loadArabicSurfaceFonts);
    final expanded = ValueNotifier(false);
    final progress = ValueNotifier(86);
    addTearDown(expanded.dispose);
    addTearDown(progress.dispose);
    const screen = ValueKey('episode-transition-frame');
    const surface = ValueKey('episode-transition-video');
    const picture = ValueKey('episode-transition-picture');
    const toggle = ValueKey('episode-transition-toggle');
    final episodes = [
      for (var i = 1; i <= 26; i++)
        Episode(
          episode: i,
          name: i == 1 ? 'البداية' : 'الرحلة',
          url: 'show|$i',
        ),
    ];
    final item = MultimediaItem(
      title: 'مدينة النجوم',
      url: 'show',
      posterUrl: '',
      episodes: episodes,
    );
    var builds = 0;
    final player = Builder(
      key: surface,
      builder: (context) {
        builds++;
        return ColoredBox(
          color: Colors.black,
          child: Stack(
            children: [
              Center(
                child: AspectRatio(
                  key: picture,
                  aspectRatio: 16 / 9,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xff3265cd), Color(0xff122144)],
                      ),
                    ),
                    child: Center(
                      child: ValueListenableBuilder(
                        valueListenable: progress,
                        builder: (_, value, _) => Text(
                          '1:${value - 60} / 23:40',
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                bottom: 4,
                right: 4,
                child: IconButton(
                  key: toggle,
                  icon: const Icon(Icons.fullscreen, color: Colors.white),
                  onPressed: () => expanded.value = !expanded.value,
                ),
              ),
            ],
          ),
        );
      },
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(_Downloads.new),
          downloadedFilesProvider.overrideWith(_Files.new),
          watchHistoryProvider.overrideWith(_History.new),
        ],
        child: RepaintBoundary(
          key: screen,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ValueListenableBuilder(
              valueListenable: expanded,
              builder: (context, full, _) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(viewPadding: const EdgeInsets.only(top: 47)),
                child: EpisodeWatchPage(
                  item: item,
                  episodes: episodes,
                  current: episodes.first,
                  expanded: full,
                  onPlay: (_) {},
                  player: player,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final video = find.byKey(surface);
    final original = tester.element(video);
    final baselineBuilds = builds;
    final inline = tester.getRect(video);
    expect(inline, const Rect.fromLTWH(0, 47, 390, 219.375));
    final full = Offset.zero & phone;
    Future<Rect> frame(String name, int step) async {
      await tester.pump(Duration(milliseconds: step));
      expect(tester.element(video), same(original));
      final rect = tester.getRect(video);
      await captureArabicSurface(tester, screen, 'stage-$name');
      return rect;
    }

    await frame('inline', 0);
    await tester.tap(find.byKey(toggle));
    final start = await frame('open-start', 0);
    final slot = find.byKey(const ValueKey('episode-live-frame'));
    final expanding = tester.widget(slot);
    final early = await frame('open-early', 40);
    // Geometry belongs to layout; the stage should not rebuild to move it.
    expect(tester.widget(slot), same(expanding));
    progress.value++;
    final middle = await frame('open-half', 110);
    expect(find.text('1:27 / 23:40'), findsOneWidget);
    await tester.pumpAndSettle();
    final opened = await frame('full', 0);
    // Display metrics can change well after the expansion has finished.
    // Rotating the same episode upright must not restart that animation,
    // reinsert the catalogue, or center the picture in only the safe area.
    const wide = Size(844, 390);
    tester.view.physicalSize = wide;
    expect(await frame('wide', 0), Offset.zero & wide);
    expect(find.byType(CustomScrollView), findsNothing);
    progress.value++;
    tester.view
      ..physicalSize = phone
      ..padding = const FakeViewPadding(top: 47, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    expect(await frame('upright', 0), full);
    expect(
      tester.getRect(find.byKey(picture)),
      Rect.fromCenter(center: full.center, width: 390, height: 219.375),
    );
    expect(find.byType(CustomScrollView), findsNothing);
    expect(
      find.byKey(const ValueKey('watch-player-status-band')),
      findsNothing,
    );
    expect(find.text('1:28 / 23:40'), findsOneWidget);
    expect(await frame('upright-settled', 320), full);
    await tester.tap(find.byKey(toggle));
    final exit = await frame('close-start', 0);
    final shrinking = tester.widget(slot);
    final closing = await frame('close-half', 125);
    expect(tester.widget(slot), same(shrinking));
    await tester.pumpAndSettle();
    final closed = await frame('closed', 0);
    expect(start, inline);
    expect(early.height, inExclusiveRange(inline.height, middle.height));
    expect(middle.height, inExclusiveRange(early.height, full.height));
    expect(middle.top, inExclusiveRange(full.top, inline.top));
    expect(opened, full);
    expect(exit, full);
    expect(closing.height, closeTo(middle.height, .01));
    expect(closed, inline);
    expect(builds, baselineBuilds);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  for (final (label, rotate, large) in [
    ('phone', false, false),
    ('phone', true, false),
    ('large display', true, true),
  ]) {
    testWidgets(
      'episode fullscreen reverses in place and retains scroll ($label, rotation=$rotate)',
      (tester) async {
        final tablet =
            defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.android;
        final initial = !large
            ? const Size(390, 844)
            : tablet
            ? const Size(1180, 820)
            : const Size(1360, 960);
        final resized = !large
            ? const Size(844, 390)
            : tablet
            ? const Size(820, 1180)
            : const Size(1100, 810);
        tester.view.physicalSize = initial;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final wideMode = ValueNotifier(false);
        final pip = ValueNotifier(false);
        final reduced = ValueNotifier(false);
        for (final setting in [wideMode, pip, reduced]) {
          addTearDown(setting.dispose);
        }
        const surface = ValueKey('retained-surface');
        const measure = ValueKey('display-probe');
        final item = MultimediaItem(
          title: 'Fixture',
          url: 'show',
          posterUrl: '',
        );
        final list = [
          for (var i = 1; i < 30; i++)
            Episode(episode: i, name: 'Title', url: 'show|$i'),
        ];
        final targets = <Size>[];
        final target = LayoutBuilder(
          key: measure,
          builder: (context, bounds) {
            targets.add(bounds.biggest);
            return const SizedBox.expand();
          },
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageServiceProvider.overrideWithValue(_Storage()),
              downloadsProvider.overrideWith(_Downloads.new),
              downloadedFilesProvider.overrideWith(_Files.new),
              watchHistoryProvider.overrideWith(_History.new),
            ],
            child: MaterialApp(
              theme: AppTheme.createLightTheme(null),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: ListenableBuilder(
                listenable: Listenable.merge([wideMode, pip, reduced]),
                builder: (context, _) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    // iOS reports Reduce Motion separately.
                    disableAnimations: !rotate && reduced.value,
                    reduceMotion: rotate && reduced.value,
                  ),
                  child: EpisodeWatchPage(
                    item: item,
                    episodes: list,
                    current: null,
                    expanded: wideMode.value || pip.value,
                    inPip: pip.value,
                    onPlay: (_) {},
                    displayTarget: target,
                    player: const ColoredBox(key: surface, color: Colors.teal),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final video = find.byKey(surface);
        final original = tester.element(video);
        final inline = tester.getRect(video);
        final catalog = find.byType(CustomScrollView);
        await tester.drag(catalog, const Offset(0, -328));
        await tester.pumpAndSettle();
        double scrollOffset() => tester
            .state<ScrollableState>(
              find
                  .descendant(of: catalog, matching: find.byType(Scrollable))
                  .first,
            )
            .position
            .pixels;
        final scroll = scrollOffset();
        expect(scroll, greaterThan(0));
        Future<Rect> step(int ms) async {
          await tester.pump(Duration(milliseconds: ms));
          expect(tester.element(video), same(original));
          expect(tester.takeException(), isNull);
          return tester.getRect(video);
        }

        // Reverse before opening finishes. There must not be a restart
        // from full or inline, even after a second change of direction.
        targets.clear();
        wideMode.value = true;
        expect(await step(0), inline);
        final midway = await step(112);
        expect(midway.height, inExclusiveRange(inline.height, initial.height));
        expect(targets, isEmpty);
        expect(tester.getSize(find.byKey(measure)), inline.size);
        wideMode.value = false;
        expect(await step(0), midway);
        final closing = await step(52);
        expect(closing.height, inExclusiveRange(inline.height, midway.height));
        wideMode.value = true;
        expect(await step(0), closing);
        targets.clear();
        if (rotate) tester.view.physicalSize = resized;
        final size = rotate ? resized : initial;
        final first = await step(0);
        expect(first.height, lessThan(size.height));
        expect(first.left, greaterThanOrEqualTo(0));
        expect(first.right, lessThanOrEqualTo(size.width));
        var previous = first;
        for (var i = 0; i < 20; i++) {
          final rect = await step(16);
          expect(rect.height, greaterThanOrEqualTo(previous.height));
          if (rect.height < size.height) {
            expect(tester.getSize(find.byKey(measure)), inline.size);
          }
          previous = rect;
        }
        expect(previous, Offset.zero & size);
        expect(targets, [size]);
        expect(catalog, findsNothing);

        targets.clear();
        wideMode.value = false;
        expect(await step(0), Offset.zero & size);
        await step(68);
        tester.view.physicalSize = initial;
        final shrinking = await step(0);
        expect(
          shrinking.height,
          inExclusiveRange(inline.height, initial.height),
        );
        expect(targets, isEmpty);
        expect(tester.getSize(find.byKey(measure)), size);
        expect(await step(260), inline);
        expect(targets, [inline.size]);
        expect(scrollOffset(), closeTo(scroll, .01));

        // A changed accessibility setting finishes immediately. PiP owns its
        // own system transition and must never start a second animation.
        wideMode.value = true;
        await step(0);
        await step(70);
        reduced.value = true;
        expect(await step(0), Offset.zero & initial);
        wideMode.value = false;
        expect(await step(0), inline);
        reduced.value = false;
        pip.value = true;
        expect(await step(0), Offset.zero & initial);
        pip.value = false;
        expect(await step(0), inline);
        wideMode.value = true;
        await step(0);
        await step(60);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
      variant: large
          ? const TargetPlatformVariant({
              TargetPlatform.windows,
              TargetPlatform.macOS,
              TargetPlatform.linux,
              TargetPlatform.iOS,
              TargetPlatform.android,
            })
          : TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets('episode motion: only the tapped card grows and returns in RTL', (
    tester,
  ) async {
    await tester.runAsync(loadArabicSurfaceFonts);
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final list = [
      for (final (number, name) in [
        (1, 'البداية'),
        (2, 'الرحلة'),
        (3, 'العودة'),
      ])
        Episode(episode: number, name: name, url: 'series|ep-$number'),
    ];
    final item = MultimediaItem(
      title: 'مدينة النجوم',
      url: 'show://series',
      posterUrl: '',
      episodes: list,
    );
    late _MotionDetails launcher;
    const capture = ValueKey('card-motion-screen');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(_Downloads.new),
          downloadedFilesProvider.overrideWith(_Files.new),
          watchHistoryProvider.overrideWith(_History.new),
          detailsControllerProvider.overrideWith2(
            (_) => launcher = _MotionDetails(),
          ),
        ],
        child: RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette)
                .copyWith(platform: TargetPlatform.iOS),
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              appBar: AppBar(title: Text(item.title)),
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  for (final ep in list)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: EpisodeCard(
                        key: ValueKey(ep.url),
                        episode: ep,
                        parentItem: item,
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
    final selected = find.byKey(ValueKey(list[1].url));
    final origin = tester.getRect(selected);
    final clipFinder = find.byKey(const ValueKey('card-flight-clip'));
    Rect flightRect() {
      final clip = tester.widget<ClipRRect>(clipFinder);
      return clip.clipper!.getClip(tester.getSize(clipFinder)).outerRect;
    }

    double sourceOpacity(Episode episode) {
      final anchor = find.descendant(
        of: find.byKey(ValueKey(episode.url)),
        matching: find.byType(CardFlightSource),
      );
      return tester.renderObject<RenderOpacity>(anchor).opacity;
    }

    expect(sourceOpacity(list[1]), 1);
    await captureArabicSurface(tester, capture, '01-episode-list');
    await tester.tap(selected);
    await tester.idle();
    await tester.pump();
    expect(launcher.opens, 1);
    // Flutter measures the new route offstage before the first painted tick.
    await tester.pump();
    expect(clipFinder, findsOneWidget);
    expect(flightRect(), origin);
    const videoKey = ValueKey('motion-video');
    final video = tester.element(find.byKey(videoKey));
    await tester.pump(FlightSamples.openBlend);
    final blend = flightRect();
    final lift = find.byKey(const ValueKey('card-flight-lift'));
    expect(lift, findsOneWidget);
    expect(tester.element(find.byKey(videoKey)), same(video));
    await tester.pump(FlightSamples.openHalf - FlightSamples.openBlend);
    final opening = flightRect();
    expect(lift, findsNothing);
    expect(sourceOpacity(list[1]), 0);
    expect(sourceOpacity(list.first), 1);
    expect(sourceOpacity(list.last), 1);
    expect(opening.width, greaterThan(origin.width));
    expect(opening.height, greaterThan(origin.height));
    expect(opening.height, lessThan(874));
    await captureArabicSurface(tester, capture, '02-episode-enter');
    await tester.pumpAndSettle();
    expect(tester.element(find.byKey(videoKey)), same(video));
    await captureArabicSurface(tester, capture, '03-episode-open');
    await tester.tap(find.byKey(ValueKey(episodeSelectionKey(list.first))));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(launcher.inPlaceOrigin, 'in-place');
    expect(launcher.opens, 1);
    Navigator.of(video).pop();
    await tester.pump();
    await tester.pump(FlightSamples.backHalf);
    expect(flightRect().left, closeTo(opening.left, .02));
    expect(flightRect().bottom, closeTo(opening.bottom, .02));
    expect(sourceOpacity(list[1]), 0);
    expect(lift, findsNothing);
    expect(sourceOpacity(list.first), 1);
    await captureArabicSurface(tester, capture, '04-episode-return');
    await tester.pump(FlightSamples.backBlend - FlightSamples.backHalf);
    expect(flightRect(), rectMoreOrLessEquals(blend, epsilon: .01));
    expect(lift, findsOneWidget);
    expect(tester.element(find.byKey(videoKey)), same(video));
    await tester.pumpAndSettle();
    expect(tester.getRect(selected), origin);
    expect(sourceOpacity(list[1]), 1);
    expect(clipFinder, findsNothing);
    expect(lift, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the status band follows the raw inset on portrait phones only', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    const statuses = [
      (TargetPlatform.iOS, Size(402, 874), false, true),
      (TargetPlatform.android, Size(402, 874), false, true),
      (TargetPlatform.iOS, Size(874, 402), false, false),
      (TargetPlatform.iOS, Size(768, 1024), false, false),
      (TargetPlatform.linux, Size(402, 874), false, false),
      (TargetPlatform.iOS, Size(402, 874), true, false),
    ];
    const band = ValueKey('watch-player-status-band');
    const video = ValueKey('watch-player-test-video');
    final theme = AppTheme.createPaletteTheme(AppTheme.oceanPalette);
    final item = MultimediaItem(title: 'Anime', url: 'anime', posterUrl: '');

    try {
      for (final (platform, size, expanded, hasBand) in statuses) {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [storageServiceProvider.overrideWithValue(_Storage())],
            child: MaterialApp(
              theme: theme,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  viewPadding: const EdgeInsets.only(top: 47),
                ),
                child: EpisodeWatchPage(
                  item: item,
                  episodes: const [],
                  current: null,
                  expanded: expanded,
                  player: const ColoredBox(key: video, color: Colors.white),
                  onPlay: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final status = find.byKey(band);
        expect(status, hasBand ? findsOneWidget : findsNothing);
        expect(tester.getTopLeft(find.byKey(video)).dy, hasBand ? 47 : 0);
        if (hasBand) {
          expect(tester.getSize(status), Size(size.width, 47));
          final color = tester.widget<ColoredBox>(
            find.descendant(of: status, matching: find.byType(ColoredBox)),
          );
          expect(color.color, theme.scaffoldBackgroundColor);
        }
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the watch page keeps its player while selecting and expanding', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Two variants can use the same watch URL and must still have distinct
    // selection targets and a single current row.
    final first = Episode(
      episode: 1,
      name: 'بداية',
      url: 'anime|episode-1',
      dubStatus: DubStatus.subbed,
    );
    final dubbed = first.copyWith(
      name: 'بداية مدبلجة',
      dubStatus: DubStatus.dubbed,
    );
    final next = Episode(
      episode: 2,
      season: 2,
      name: 'الرحلة',
      url: 'anime|episode-2',
    );
    final episodes = [first, dubbed, next];
    final item = MultimediaItem(
      title: 'مدينة النجوم',
      url: 'https://animewitcher.com/watch/anime',
      provider: 'AnimeWitcher',
      posterUrl: '',
      episodes: episodes,
    );
    late _DownloadLauncher download;
    final observer = _RouteObserver();
    final expanded = ValueNotifier(false);
    final active = ValueNotifier((first, first.dubStatus));
    addTearDown(expanded.dispose);
    addTearDown(active.dispose);
    const playerKey = ValueKey('player-surface');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(_Downloads.new),
          downloadedFilesProvider.overrideWith(_Files.new),
          watchHistoryProvider.overrideWith(_History.new),
          downloadLauncherProvider.overrideWith(
            (ref) => download = _DownloadLauncher(ref),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          navigatorObservers: [observer],
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ListenableBuilder(
            listenable: Listenable.merge([expanded, active]),
            builder: (_, _) => EpisodeWatchPage(
              item: item,
              episodes: episodes,
              current: active.value.$1,
              expanded: expanded.value,
              onPlay: (episode) => active.value = (episode, episode.dubStatus),
              player: const ColoredBox(key: playerKey, color: Colors.black),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Finder row(Episode episode) =>
        find.byKey(ValueKey(episodeSelectionKey(episode)));

    expect(find.text('مدينة النجوم'), findsOneWidget);
    expect(find.text('حلقة 1: بداية'), findsOneWidget);
    expect(tester.widget<EpisodeCard>(row(first)).isCurrent, isTrue);
    expect(tester.widget<EpisodeCard>(row(dubbed)).isCurrent, isFalse);

    final sort = find.byKey(const ValueKey('watch-episode-sort-toggle'));
    final episodesHeading = find.text('الحلقات');
    expect(
      tester.getCenter(sort).dx,
      lessThan(tester.getCenter(episodesHeading).dx),
    );
    final surfaceBeforeSort = tester.element(find.byKey(playerKey));
    final ref = ProviderScope.containerOf(tester.element(sort));
    final details = detailsControllerProvider(detailsControllerKey(item));
    expect(ref.read(details).isAscending, isTrue);
    expect(
      tester.widgetList<EpisodeCard>(find.byType(EpisodeCard)).first.episode,
      same(first),
    );
    await tester.tap(sort);
    await tester.pumpAndSettle();
    expect(
      tester.widgetList<EpisodeCard>(find.byType(EpisodeCard)).first.episode,
      same(next),
    );
    expect(tester.widget<EpisodeCard>(row(first)).isCurrent, isTrue);
    expect(tester.element(find.byKey(playerKey)), same(surfaceBeforeSort));
    expect(ref.read(details).isAscending, isFalse);
    await tester.tap(sort);
    await tester.pumpAndSettle();
    expect(ref.read(details).isAscending, isTrue);

    final heading = find.byKey(const ValueKey('watch-episode-heading'));
    final downloadButton = find.descendant(
      of: heading,
      matching: find.byTooltip('تنزيل الحلقة'),
    );
    final commentsButton = find.descendant(
      of: heading,
      matching: find.byTooltip('تعليقات الحلقة'),
    );
    final animeName = tester.getRect(find.text('مدينة النجوم'));
    final downloadRect = tester.getRect(downloadButton);
    final commentsRect = tester.getRect(commentsButton);
    expect(downloadRect.center.dy, closeTo(animeName.center.dy, 0.5));
    expect(downloadRect.right, lessThan(animeName.right));
    expect(commentsRect.center.dx, closeTo(downloadRect.center.dx, 0.5));
    expect(commentsRect.top, greaterThanOrEqualTo(downloadRect.bottom));
    expect(
      find.descendant(of: heading, matching: find.text('تنزيل')),
      findsNothing,
    );
    expect(
      find.descendant(of: heading, matching: find.text('تعليقات الحلقة')),
      findsNothing,
    );
    await tester.tap(downloadButton);
    expect(download.single, same(first));

    await tester.tap(commentsButton);
    final commentsRoute = observer.lastPushed! as MaterialPageRoute<void>;
    final comments = commentsRoute.builder(
      tester.element(commentsButton),
    ) as AnimeWitcherCommentsScreen;
    expect(
      comments.target.collectionPath,
      'anime_list/anime/episodes/episode-1/comments',
    );
    commentsRoute.navigator!.removeRoute(commentsRoute);
    await tester.pumpAndSettle();

    await tester.tapAt(tester.getRect(row(dubbed)).center);
    await tester.pumpAndSettle();
    expect(find.text('حلقة 1: بداية مدبلجة'), findsOneWidget);
    expect(tester.widget<EpisodeCard>(row(first)).isCurrent, isFalse);
    expect(tester.widget<EpisodeCard>(row(dubbed)).isCurrent, isTrue);

    final surface = tester.element(find.byKey(playerKey));
    final inlineHeight = tester.getSize(find.byKey(playerKey)).height;
    await tester.longPress(row(first));
    await tester.pumpAndSettle();
    Finder episodeScroll() => find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      row(next),
      120,
      scrollable: episodeScroll(),
    );
    await tester.pumpAndSettle();
    await tester.tap(row(next));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('batch-download-episodes')));
    expect(download.batch, [first, next]);
    expect(active.value.$1, same(dubbed));

    expanded.value = true;
    await tester.pumpAndSettle();
    expect(find.byType(EpisodeCard), findsNothing);
    expect(tester.element(find.byKey(playerKey)), same(surface));
    expect(
      tester.getSize(find.byKey(playerKey)).height,
      greaterThan(inlineHeight),
    );
    expanded.value = false;
    await tester.pumpAndSettle();
    expect(tester.element(find.byKey(playerKey)), same(surface));
    await tester.scrollUntilVisible(
      row(next),
      120,
      scrollable: episodeScroll(),
    );
    expect(tester.widget<EpisodeCard>(row(next)).selection?.selected, isTrue);
    await tester.scrollUntilVisible(
      row(first),
      -120,
      scrollable: episodeScroll(),
    );
    expect(tester.widget<EpisodeCard>(row(first)).selection?.selected, isTrue);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
