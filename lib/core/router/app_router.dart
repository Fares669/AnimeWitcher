import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/foundation.dart';

import '../../features/home/presentation/home_screen.dart';
import '../../features/search/presentation/search_screen.dart';
import '../../features/library/presentation/library_screen.dart';
import '../../features/library/presentation/downloads_screen.dart';
import '../../features/settings/presentation/settings_screen.dart';
import '../../features/details/presentation/details_screen.dart';
import '../../features/manga/presentation/manga_details_screen.dart';
import '../../features/manga/presentation/manga_home_screen.dart';
import '../../features/manga/reader/manga_reader_screen.dart';
import '../../features/player/presentation/player_screen.dart';
import '../../features/home/presentation/view_all_screen.dart';
import '../domain/entity/manga.dart';
import '../domain/entity/multimedia_item.dart';
import '../../shared/widgets/app_scaffold.dart';
import '../../shared/widgets/card_flight.dart';
import '../storage/settings_repository.dart';
import '../extensions/base_provider.dart';
import '../extensions/providers/anime3rb_provider.dart';
import '../extensions/providers/witanime_provider.dart';
import '../navigation/taskbar_destination.dart';
import '../utils/localized_text.dart';
import '../account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;

part 'app_router.g.dart';

// GoRouter 18 detects material_ui.MaterialApp, while this app uses Flutter's
// MaterialApp. Explicit pages retain our themed transitions and iOS back swipe.
MaterialPage<void> _materialPage(GoRouterState state, Widget child) {
  final name = state.name ?? state.path;
  final arguments = <String, String>{
    ...state.pathParameters,
    ...state.uri.queryParameters,
  };
  if (state.extra case _CardExtra(flight: final flight?)) {
    return CardFlightPage<void>(
      flight: flight,
      detailPage:
          state.extra is DetailsRouteExtra ||
          state.extra is MangaDetailsRouteExtra,
      key: state.pageKey,
      name: name,
      arguments: arguments,
      restorationId: state.pageKey.value,
      child: child,
    );
  }
  return MaterialPage<void>(
    key: state.pageKey,
    name: name,
    arguments: arguments,
    restorationId: state.pageKey.value,
    child: child,
  );
}

abstract class _AppGoRouteData extends GoRouteData {
  const _AppGoRouteData();

  @override
  Page<void> buildPage(BuildContext context, GoRouterState state) =>
      _materialPage(
        state,
        Builder(builder: (context) => build(context, state)),
      );
}

@TypedStatefulShellRoute<AppShellRouteData>(
  branches: <TypedStatefulShellBranch<StatefulShellBranchData>>[
    TypedStatefulShellBranch<HomeBranchData>(
      routes: <TypedRoute<RouteData>>[TypedGoRoute<HomeRoute>(path: '/home')],
    ),
    TypedStatefulShellBranch<SearchBranchData>(
      routes: <TypedRoute<RouteData>>[
        TypedGoRoute<SearchRoute>(path: '/search'),
      ],
    ),
    TypedStatefulShellBranch<LibraryBranchData>(
      routes: <TypedRoute<RouteData>>[
        TypedGoRoute<LibraryRoute>(path: '/library'),
      ],
    ),
    TypedStatefulShellBranch<DownloadsBranchData>(
      routes: <TypedRoute<RouteData>>[
        TypedGoRoute<DownloadsRoute>(path: '/downloads'),
      ],
    ),
    TypedStatefulShellBranch<SettingsBranchData>(
      routes: <TypedRoute<RouteData>>[
        TypedGoRoute<SettingsRoute>(path: '/settings'),
      ],
    ),
    // Last, so the branches before it keep their numbers.
    TypedStatefulShellBranch<MangaBranchData>(
      routes: <TypedRoute<RouteData>>[
        TypedGoRoute<MangaHomeRoute>(path: '/manga'),
      ],
    ),
  ],
)
class AppShellRouteData extends StatefulShellRouteData {
  const AppShellRouteData();

  static final GlobalKey<NavigatorState> $navigatorKey = rootNavigatorKey;
  static const ShellNavigationContainerBuilder $navigatorContainerBuilder =
      AppScaffold.buildBranchContainer;

  @override
  Page<void> pageBuilder(
    BuildContext context,
    GoRouterState state,
    StatefulNavigationShell navigationShell,
  ) => _materialPage(
    state,
    Builder(builder: (context) => builder(context, state, navigationShell)),
  );

  @override
  Widget builder(
    BuildContext context,
    GoRouterState state,
    StatefulNavigationShell navigationShell,
  ) {
    return AppScaffold(navigationShell: navigationShell);
  }
}

class HomeBranchData extends StatefulShellBranchData {
  const HomeBranchData();
}

class HomeRoute extends _AppGoRouteData with $HomeRoute {
  const HomeRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) => const HomeScreen();
}

class SearchBranchData extends StatefulShellBranchData {
  const SearchBranchData();
}

class SearchRoute extends _AppGoRouteData with $SearchRoute {
  const SearchRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const SearchScreen();
}

class LibraryBranchData extends StatefulShellBranchData {
  const LibraryBranchData();
}

class LibraryRoute extends _AppGoRouteData with $LibraryRoute {
  const LibraryRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const LibraryScreen();
}

class DownloadsBranchData extends StatefulShellBranchData {
  const DownloadsBranchData();
}

class DownloadsRoute extends _AppGoRouteData with $DownloadsRoute {
  const DownloadsRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const DownloadsScreen();
}

class SettingsBranchData extends StatefulShellBranchData {
  const SettingsBranchData();
}

class SettingsRoute extends _AppGoRouteData with $SettingsRoute {
  const SettingsRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const SettingsScreen();
}

class MangaBranchData extends StatefulShellBranchData {
  const MangaBranchData();
}

class MangaHomeRoute extends _AppGoRouteData with $MangaHomeRoute {
  const MangaHomeRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const MangaHomeScreen();
}

// --- Typed Extras ---

// Keep motion local to this push, never in the route location or a global
// last-tapped-item map. Reusing the same extra for another launch stays safe.
sealed class _CardExtra {
  const _CardExtra({this.flight});
  final CardFlight? flight;

  _CardExtra get _forPush {
    final origin = CardFlight.take();
    if (origin == null) return this;
    return switch (this) {
      DetailsRouteExtra e => DetailsRouteExtra(
        item: e.item,
        autoPlay: e.autoPlay,
        resumeEpisodeUrl: e.resumeEpisodeUrl,
        resumeEpisodeNumber: e.resumeEpisodeNumber,
        resumeSeason: e.resumeSeason,
        flight: origin,
      ),
      MangaDetailsRouteExtra e => MangaDetailsRouteExtra(
        item: e.item,
        flight: origin,
      ),
      MangaReaderRouteExtra e => MangaReaderRouteExtra(
        manga: e.manga,
        chapter: e.chapter,
        chapters: e.chapters,
        localChapterDirectory: e.localChapterDirectory,
        localChapterArchiveRefresh: e.localChapterArchiveRefresh,
        flight: origin,
      ),
      PlayerRouteExtra e => PlayerRouteExtra(
        item: e.item,
        videoUrl: e.videoUrl,
        progressUrl: e.progressUrl,
        episode: e.episode,
        selectedSource: e.selectedSource,
        sourceResolution: e.sourceResolution,
        autoSelectEpisodeSource: e.autoSelectEpisodeSource,
        onMediaReleased: e.onMediaReleased,
        flight: origin,
      ),
    };
  }
}

class DetailsRouteExtra extends _CardExtra {
  const DetailsRouteExtra({
    super.flight,
    required this.item,
    this.autoPlay = false,
    this.resumeEpisodeUrl,
    this.resumeEpisodeNumber,
    this.resumeSeason,
  });

  final MultimediaItem item;
  final bool autoPlay;
  final String? resumeEpisodeUrl;
  final int? resumeEpisodeNumber;
  final int? resumeSeason;
}

class MangaDetailsRouteExtra extends _CardExtra {
  const MangaDetailsRouteExtra({super.flight, required this.item});

  final MultimediaItem item;
}

/// Opening a title's details page — the one way every card, rail and
/// list does it, so the route's construction lives in a single place.
extension OpenDetailsRoute on MultimediaItem {
  /// Opens mixed catalog cards through their existing typed Details route.
  Future<void> openCatalogDetails(BuildContext context) =>
      contentType == MultimediaContentType.manga
      ? MangaDetailsRoute($extra: MangaDetailsRouteExtra(item: this))
            .push<void>(context)
      : openDetails(context);

  Future<void> openDetails(BuildContext context, {bool autoPlay = false}) {
    final watch = switch (provider) {
      WitanimeProvider.id
          when syncData?[WitanimeProvider.watchUrlKey] != null =>
        WitanimeProvider.parseCatalogLink(
          syncData![WitanimeProvider.watchUrlKey]!,
        ),
      Anime3rbProvider.id
          when syncData?[Anime3rbProvider.watchUrlKey] != null =>
        Anime3rbProvider.parseCatalogLink(
          syncData![Anime3rbProvider.watchUrlKey]!,
        ),
      _ => null,
    };
    return DetailsRoute(
      $extra: DetailsRouteExtra(
        item: this,
        autoPlay: autoPlay,
        resumeEpisodeUrl: watch?.work.toString() == url
            ? watch?.watch?.toString()
            : null,
      ),
    ).push<void>(context);
  }
}

class MangaReaderRouteExtra extends _CardExtra {
  const MangaReaderRouteExtra({
    super.flight,
    required this.manga,
    required this.chapter,
    required this.chapters,
    this.localChapterDirectory,
    this.localChapterArchiveRefresh,
  });

  final MultimediaItem manga;
  final MangaChapter chapter;
  final List<MangaChapter> chapters;
  final String? localChapterDirectory;

  /// A provisional path stays tied to its archive without retaining all rows.
  final WeakReference<Object>? localChapterArchiveRefresh;
}

class PlayerRouteExtra extends _CardExtra {
  const PlayerRouteExtra({
    super.flight,
    required this.item,
    required this.videoUrl,
    this.progressUrl,
    this.episode,
    this.selectedSource,
    this.sourceResolution,
    this.autoSelectEpisodeSource = false,
    this.onMediaReleased,
  });

  factory PlayerRouteExtra.localVideo({
    required String title,
    required Uri uri,
    Future<void> Function()? onMediaReleased,
  }) => PlayerRouteExtra(
    item: MultimediaItem(
      title: title,
      url: '',
      posterUrl: '',
      provider: 'Local',
      contentType: MultimediaContentType.other,
    ),
    videoUrl: uri.toString(),
    onMediaReleased: onMediaReleased,
  );

  final MultimediaItem item;
  final String videoUrl;
  final String? progressUrl;
  final Episode? episode;
  final StreamResult? selectedSource;
  final Future<List<StreamResult>>? sourceResolution;
  final bool autoSelectEpisodeSource;
  final Future<void> Function()? onMediaReleased;
}

class ViewAllRouteExtra {
  const ViewAllRouteExtra({
    required this.title,
    required this.initialMediaList,
    required this.category,
    this.onTap,
    this.loadPage,
    this.initialOffset,
    this.initialHasMore = true,
    this.forcePortrait = false,
    this.highlightWatching = false,
  });
  final String title;
  final List<MultimediaItem> initialMediaList;
  final ViewAllCategory category;
  final void Function(MultimediaItem item)? onTap;
  final Future<ProviderMediaPage> Function(int offset)? loadPage;
  final int? initialOffset;
  final bool initialHasMore;
  final bool forcePortrait;
  final bool highlightWatching;
}

// --- Full Screen Routes ---

final _pendingDetailOrigins = Expando<bool>();

Future<T?> _pushDetailsOnce<T>(
  BuildContext context, {
  required String location,
  required _CardExtra extra,
  required WidgetBuilder builder,
}) async {
  if (!context.mounted) return null;
  final navigator = Navigator.of(context, rootNavigator: true);
  final origin = ModalRoute.of(context) ?? navigator;
  if (_pendingDetailOrigins[origin] == true ||
      (origin is ModalRoute && !origin.isCurrent)) {
    return null;
  }
  // Lock before parsing: cards share their page's origin, while related items
  // on the new details page have their own origin and can still be opened.
  _pendingDetailOrigins[origin] = true;
  try {
    final router = GoRouter.maybeOf(context);
    final result = router != null
        ? router.push<T>(location, extra: extra._forPush)
        : navigator.push<T>(CardFlight.route<T>(builder: builder));
    WidgetsBinding.instance.ensureVisualUpdate();
    return await result;
  } finally {
    _pendingDetailOrigins[origin] = null;
  }
}

@TypedGoRoute<DetailsRoute>(path: '/details')
class DetailsRoute extends _AppGoRouteData with $DetailsRoute {
  const DetailsRoute({
    this.provider,
    this.url,
    this.title,
    this.poster,
    this.$extra,
  });

  /// Optional public query representation used only by explicit cold deep
  /// links. In-app navigation keeps the richer [$extra] object in memory and
  /// deliberately does not copy item URLs/posters into the route location.
  ///
  /// Callers constructing a cold link must pass a stable catalog identity here,
  /// never a signed stream URL, bearer token, or other credential.
  final String? provider;
  final String? url;
  final String? title;
  final String? poster;
  final DetailsRouteExtra? $extra;

  String? _canonicalNativeCatalogUrl(String rawUrl) {
    final parsed = Uri.tryParse(rawUrl.trim());
    if (parsed == null) return null;
    final resolved = parsed.hasScheme || parsed.hasAuthority
        ? parsed
        : Uri.parse('https://animewitcher.com').resolveUri(parsed);
    if (resolved.scheme != 'https' ||
        resolved.userInfo.isNotEmpty ||
        (resolved.host != 'animewitcher.com' &&
            resolved.host != 'www.animewitcher.com') ||
        resolved.pathSegments.isEmpty) {
      return null;
    }
    return 'https://animewitcher.com${resolved.path}';
  }

  @visibleForTesting
  DetailsRouteExtra? get resolvedExtra {
    final extra = $extra;
    if (extra != null) return extra;
    final itemUrl = url?.trim() ?? '';
    if (itemUrl.isEmpty) return null;
    final providerId = provider?.trim() ?? '';
    final resolvedProvider = providerId.isEmpty
        ? animeWitcherNativeProviderId
        : providerId;
    final witanime = resolvedProvider == WitanimeProvider.id
        ? WitanimeProvider.parseCatalogLink(itemUrl)
        : null;
    final anime3rb = resolvedProvider == Anime3rbProvider.id
        ? Anime3rbProvider.parseCatalogLink(itemUrl)
        : null;
    final resolvedUrl = resolvedProvider == animeWitcherNativeProviderId
        ? _canonicalNativeCatalogUrl(itemUrl)
        : witanime?.work.toString() ?? anime3rb?.work.toString();
    if (resolvedUrl == null) return null;
    final itemTitle = title?.trim() ?? '';
    return DetailsRouteExtra(
      item: MultimediaItem(
        title: itemTitle.isEmpty ? resolvedUrl : itemTitle,
        url: resolvedUrl,
        // Cold-link metadata is untrusted and details loading supplies the
        // authoritative artwork. In-app navigation uses $extra instead.
        posterUrl: '',
        provider: resolvedProvider,
        contentType: witanime?.movie == true
            ? MultimediaContentType.movie
            : MultimediaContentType.anime,
      ),
      resumeEpisodeUrl:
          witanime?.watch?.toString() ?? anime3rb?.watch?.toString(),
    );
  }

  @override
  Future<T?> push<T>(BuildContext context) {
    final extra = $extra;
    if (extra == null) return super.push<T>(context);
    return _pushDetailsOnce<T>(
      context,
      location: location,
      extra: extra,
      builder: (_) => _screen(),
    );
  }

  @override
  Widget build(BuildContext context, GoRouterState state) => _screen();

  Widget _screen() {
    final extra = resolvedExtra;
    if (extra == null) {
      return const _InvalidDetailsLink();
    }
    return DetailsScreen(
      key: ValueKey<String>(
        '${extra.item.provider?.trim() ?? ''}\u0000${extra.item.url.trim()}',
      ),
      item: extra.item,
      autoPlay: extra.autoPlay,
      resumeEpisodeUrl: extra.resumeEpisodeUrl,
      resumeEpisodeNumber: extra.resumeEpisodeNumber,
      resumeSeason: extra.resumeSeason,
    );
  }
}

class _InvalidDetailsLink extends StatelessWidget {
  const _InvalidDetailsLink();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Text(
        appText(
          context,
          english: 'Invalid anime details link',
          arabic: 'رابط تفاصيل الأنمي غير صالح.',
        ),
      ),
    ),
  );
}

@TypedGoRoute<MangaDetailsRoute>(path: '/manga-details')
class MangaDetailsRoute extends _AppGoRouteData with $MangaDetailsRoute {
  const MangaDetailsRoute({required this.$extra});

  final MangaDetailsRouteExtra $extra;

  @override
  Future<T?> push<T>(BuildContext context) => _pushDetailsOnce<T>(
    context,
    location: location,
    extra: $extra,
    builder: (_) => MangaDetailsScreen(item: $extra.item),
  );

  @override
  Widget build(BuildContext context, GoRouterState state) {
    return MangaDetailsScreen(item: $extra.item);
  }
}

@TypedGoRoute<MangaReaderRoute>(path: '/manga-reader')
class MangaReaderRoute extends _AppGoRouteData with $MangaReaderRoute {
  const MangaReaderRoute({required this.$extra});

  final MangaReaderRouteExtra $extra;

  @override
  Future<T?> push<T>(BuildContext context) =>
      context.push<T>(location, extra: $extra._forPush);

  @override
  Widget build(BuildContext context, GoRouterState state) {
    return MangaReaderScreen(
      // A replacement may reuse /manga-reader's page element. Its reader
      // state owns progress and pending image/catalogue work for one entry.
      key: ValueKey((
        $extra.manga.provider?.trim(),
        $extra.manga.url,
        $extra.chapter.mangaId,
        $extra.chapter.id,
        $extra.chapter.url,
        $extra.localChapterDirectory,
        $extra.localChapterArchiveRefresh,
      )),
      manga: $extra.manga,
      chapter: $extra.chapter,
      chapters: $extra.chapters,
      localChapterDirectory: $extra.localChapterDirectory,
      localChapterArchiveRefresh: $extra.localChapterArchiveRefresh,
    );
  }
}

@TypedGoRoute<ViewAllRoute>(path: '/view-all')
class ViewAllRoute extends _AppGoRouteData with $ViewAllRoute {
  const ViewAllRoute({required this.$extra});
  final ViewAllRouteExtra $extra;

  @override
  Widget build(BuildContext context, GoRouterState state) {
    return ViewAllScreen(
      title: $extra.title,
      initialMediaList: $extra.initialMediaList,
      category: $extra.category,
      onTap: $extra.onTap,
      loadPage: $extra.loadPage,
      initialOffset: $extra.initialOffset,
      initialHasMore: $extra.initialHasMore,
      forcePortrait: $extra.forcePortrait,
      highlightWatching: $extra.highlightWatching,
    );
  }
}

@TypedGoRoute<PlayerRoute>(path: '/player')
class PlayerRoute extends _AppGoRouteData with $PlayerRoute {
  const PlayerRoute({required this.$extra});
  final PlayerRouteExtra $extra;

  @override
  Future<T?> push<T>(BuildContext context) =>
      context.push<T>(location, extra: $extra._forPush);

  @override
  Widget build(BuildContext context, GoRouterState state) {
    return PlayerScreen(
      item: $extra.item,
      videoUrl: $extra.videoUrl,
      progressUrl: $extra.progressUrl,
      episode: $extra.episode,
      selectedSource: $extra.selectedSource,
      sourceResolution: $extra.sourceResolution,
      autoSelectEpisodeSource: $extra.autoSelectEpisodeSource,
      onMediaReleased: $extra.onMediaReleased,
    );
  }
}

// --- GoRouter Definition ---

final rootNavigatorKey = GlobalKey<NavigatorState>();

@Riverpod(keepAlive: true)
GoRouter appRouter(Ref ref) {
  final repository = ref.read(settingsRepositoryProvider);
  final initial = resolveInitialTaskbarRoute(
    repository.getDefaultHomeScreen(),
    repository.getTaskbarOrder(),
    repository.getHiddenTaskbarItems(),
  );

  return GoRouter(
    initialLocation: initial,
    navigatorKey: rootNavigatorKey,
    debugLogDiagnostics: kDebugMode,
    routes: $appRoutes,
  );
}

// End of Routes
