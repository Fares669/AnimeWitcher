import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/domain/entity/manga.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/services/download_parallel.dart';
import '../../../core/services/download_v2/download_file_planner_v2.dart';
import '../../../core/services/download_v2/download_manager_v2.dart';
import '../../../core/services/download_v2/download_v2_identity.dart';
import '../../../core/services/download_v2/download_v2_models.dart';
import '../../../core/services/download_v2/download_v2_provider.dart';
import '../../../core/storage/storage_service.dart';
import 'manga_details_state.dart';
import 'widgets/manga_chapter_browse.dart';

part 'manga_details_controller.g.dart';

MultimediaItem mergeMangaDetails({
  required MultimediaItem base,
  required MultimediaItem incoming,
}) {
  final mergedSync = <String, String>{...?base.syncData, ...?incoming.syncData};
  final incomingTags = incoming.tags;
  return MultimediaItem(
    title: incoming.title.trim().isEmpty ? base.title : incoming.title,
    url: incoming.url.trim().isEmpty ? base.url : incoming.url,
    posterUrl: incoming.posterUrl.trim().isEmpty
        ? base.posterUrl
        : incoming.posterUrl,
    fullPosterUrl: incoming.fullPosterUrl ?? base.fullPosterUrl,
    bannerUrl: incoming.bannerUrl ?? base.bannerUrl,
    logoUrl: incoming.logoUrl ?? base.logoUrl,
    description: (incoming.description ?? '').trim().isEmpty
        ? base.description
        : incoming.description,
    contentType: MultimediaContentType.manga,
    provider: incoming.provider ?? base.provider,
    headers: incoming.headers ?? base.headers,
    year: incoming.year ?? base.year,
    score: incoming.score ?? base.score,
    status: incoming.status,
    tags: incomingTags == null || incomingTags.isEmpty
        ? base.tags
        : incomingTags,
    contentRating: incoming.contentRating ?? base.contentRating,
    syncData: mergedSync.isEmpty ? null : mergedSync,
    tmdbId: incoming.tmdbId ?? base.tmdbId,
    imdbId: incoming.imdbId ?? base.imdbId,
    source: incoming.source ?? base.source,
    catalogType: incoming.catalogType ?? base.catalogType,
    publishedAt: incoming.publishedAt ?? base.publishedAt,
    isDubbed: incoming.isDubbed || base.isDubbed,
  );
}

typedef _MangaDownloadIdentity = ({
  String mangaId,
  String chapterId,
  String providerId,
  DownloadLogicalId logicalId,
});

_MangaDownloadIdentity _downloadIdentity(
  MultimediaItem manga,
  MangaChapter chapter,
) {
  final mangaId = manga.syncData?['mangaId']?.trim().isNotEmpty == true
      ? manga.syncData!['mangaId']!.trim()
      : chapter.mangaId.trim();
  final chapterId = chapter.id.trim();
  final providerId = manga.provider?.trim() ?? '';
  if (mangaId.isEmpty || chapterId.isEmpty || providerId.isEmpty) {
    throw StateError('Manga download identity is incomplete.');
  }

  return (
    mangaId: mangaId,
    chapterId: chapterId,
    providerId: providerId,
    logicalId: logicalDownloadIdForMangaChapter(
      mangaId: mangaId,
      chapterId: chapterId,
    ),
  );
}

Future<DownloadStartRequestV2> mangaChapterDownloadRequest(
  MultimediaItem manga,
  MangaChapter chapter, {
  int parallelChunks = 4,
  Iterable<LogicalDownloadRecordV2> existingDownloads = const [],
}) async {
  final identity = _downloadIdentity(manga, chapter);
  final existing = existingDownloads
      .where((record) => record.logicalId == identity.logicalId)
      .firstOrNull;
  return _planMangaDownload(
    manga,
    chapter,
    identity,
    existing: existing,
    parallelChunks: parallelChunks,
  );
}

Future<DownloadStartRequestV2> _planMangaDownload(
  MultimediaItem manga,
  MangaChapter chapter,
  _MangaDownloadIdentity identity, {
  required LogicalDownloadRecordV2? existing,
  required int parallelChunks,
}) async {
  final (:mangaId, :chapterId, :providerId, :logicalId) = identity;
  final destination =
      existing?.destinationPath ??
      await mangaChapterDestinationDirectoryV2(manga, chapter);

  return DownloadStartRequestV2(
    logicalId: logicalId,
    mediaKind: DownloadMediaKind.mangaChapter,
    mediaId: mangaId,
    unitKey: chapterId,
    variantKey: 'pages',
    destinationPath: destination,
    sourceDescriptor: <String, Object?>{
      'providerId': providerId,
      'mangaUrl': manga.url,
      'mangaId': mangaId,
      'chapterId': chapterId,
      'chapterUrl': chapter.url,
      'chapterName': chapter.name,
      if (chapter.number != null) 'chapterNumber': chapter.number,
    },
    allowPause: true,
    retries: 2,
    parallelChunks: parallelChunks
        .clamp(kDownloadPartsMin, kDownloadPartsMax)
        .toInt(),
  );
}

@riverpod
class MangaDetailsController extends _$MangaDetailsController {
  bool _started = false;
  bool _chaptersRequested = false;
  bool _chaptersFetched = false;
  Future<void>? _chaptersLoadFuture;

  @override
  MangaDetailsState build(String itemUrl) => const MangaDetailsState();

  AnimeWitcherProvider _providerFor(MultimediaItem item) {
    final manager = ref.read(extensionManagerProvider.notifier);
    final requested = item.provider?.trim() ?? '';
    final selected = requested.isEmpty ? null : manager.getProvider(requested);
    if (selected != null) return selected;

    for (final provider in manager.getAllProviders()) {
      if (provider.supportedTypes.contains(ProviderType.manga)) {
        return provider;
      }
    }
    throw StateError('No Manga provider is available.');
  }

  Future<void> load(MultimediaItem item) async {
    if (_started) return;
    _started = true;
    await _load(item);
  }

  Future<void> retry() async {
    final item = state.item;
    if (item == null) return;
    if (state.details.hasError) {
      state = state.copyWith(details: const AsyncLoading<MultimediaItem?>());
    }
    try {
      final provider = _providerFor(item);
      await _loadDetails(provider, item);
    } catch (error, stackTrace) {
      if (ref.mounted) {
        state = state.copyWith(
          details: AsyncError<MultimediaItem?>(error, stackTrace),
        );
      }
      return;
    }
    if (!ref.mounted || !_chaptersRequested) return;
    await loadChaptersOnDemand(forceReload: true);
  }

  Future<void> loadChaptersOnDemand({bool forceReload = false}) async {
    _chaptersRequested = true;
    final activeLoad = _chaptersLoadFuture;
    if (activeLoad != null) {
      await activeLoad;
      return;
    }
    if (!forceReload && _chaptersFetched) return;

    final item = state.item;
    if (item == null) return;
    final provider = _providerFor(item);
    state = state.copyWith(chapters: const AsyncLoading<List<MangaChapter>>());
    _chaptersLoadFuture = _loadChapters(provider, item);
    await _chaptersLoadFuture;
  }

  /// Persist the batch in order without awaiting page resolution or transport.
  Future<int> downloadChapters(List<MangaChapter> chapters) async {
    var failed = 0;
    for (final chapter in chapters) {
      try {
        await downloadChapter(chapter, enqueueOnly: true);
      } catch (_) {
        failed++;
      }
    }
    return failed;
  }

  Future<void> downloadChapter(
    MangaChapter chapter, {
    bool enqueueOnly = false,
  }) async {
    final item = state.item;
    if (item == null) {
      throw StateError('Manga details are not loaded.');
    }
    final storage = ref.read(storageServiceProvider);
    final manager = ref.read(downloadManagerV2Provider);
    final identity = _downloadIdentity(item, chapter);
    final existing = await manager.accessibleRecord(identity.logicalId);
    final request = await _planMangaDownload(
      item,
      chapter,
      identity,
      existing: existing,
      parallelChunks: mangaChapterPageConnectionsFromPreference(
        storage.getDownloadParallelParts(),
      ),
    );
    final hasExistingMetadata =
        await storage.getDownloadMetadata(request.logicalId.value) != null;
    if (!hasExistingMetadata) {
      await storage.saveDownloadMetadata(
        request.logicalId.value,
        item,
        trackingUrl: chapter.url,
        filePath: request.destinationPath,
        logicalId: request.logicalId.value,
        taskSnapshot: <String, dynamic>{
          'mediaKind': DownloadMediaKind.mangaChapter.name,
          'chapter': <String, Object?>{
            'id': chapter.id,
            'mangaId': chapter.mangaId,
            'url': chapter.url,
            'name': chapter.name,
            if (chapter.number != null) 'number': chapter.number,
            if (chapter.publishedAt != null)
              'publishedAt': chapter.publishedAt!.toIso8601String(),
          },
        },
      );
    }

    try {
      await manager.start(request, enqueueOnly: enqueueOnly);
      if (hasExistingMetadata) {
        await storage.saveDownloadMetadata(
          request.logicalId.value,
          item,
          trackingUrl: chapter.url,
          filePath: request.destinationPath,
          logicalId: request.logicalId.value,
          taskSnapshot: <String, dynamic>{
            'mediaKind': DownloadMediaKind.mangaChapter.name,
            'chapter': <String, Object?>{
              'id': chapter.id,
              'mangaId': chapter.mangaId,
              'url': chapter.url,
              'name': chapter.name,
              if (chapter.number != null) 'number': chapter.number,
              if (chapter.publishedAt != null)
                'publishedAt': chapter.publishedAt!.toIso8601String(),
            },
          },
        );
      }
    } catch (error, stackTrace) {
      if (!hasExistingMetadata) {
        await storage.removeDownloadMetadata(request.logicalId.value);
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> _load(MultimediaItem item) async {
    state = state.copyWith(
      item: item,
      details: const AsyncLoading<MultimediaItem?>(),
    );

    // Chapter data is deliberately not requested here. The collapsed Chapters
    // section starts that request on first open, after route-owned metadata is
    // available and the provider cache is warm.
    try {
      final provider = _providerFor(item);
      await _loadDetails(provider, item);
    } catch (error, stackTrace) {
      if (ref.mounted) {
        state = state.copyWith(
          details: AsyncError<MultimediaItem?>(error, stackTrace),
        );
      }
    }
  }

  Future<void> _loadDetails(
    AnimeWitcherProvider provider,
    MultimediaItem item,
  ) async {
    try {
      final fetched = await provider.getMangaDetails(item.url);
      final merged = mergeMangaDetails(base: item, incoming: fetched);
      if (!ref.mounted) return;
      state = state.copyWith(
        item: merged,
        details: AsyncData<MultimediaItem?>(merged),
      );
    } catch (error, stackTrace) {
      if (!ref.mounted) return;
      state = state.copyWith(
        details: AsyncError<MultimediaItem?>(error, stackTrace),
      );
    }
  }

  Future<void> _loadChapters(
    AnimeWitcherProvider provider,
    MultimediaItem item,
  ) async {
    try {
      final chapters = await provider.getMangaChapters(item.url);
      if (!ref.mounted) return;
      _chaptersFetched = true;
      // View projections are tied to this published snapshot. A provider
      // retaining its working list cannot mutate a visible chapter table.
      state = state.copyWith(
        chapters: AsyncData<List<MangaChapter>>(
          freezeMangaChapterCatalog(chapters),
        ),
      );
    } catch (error, stackTrace) {
      if (!ref.mounted) return;
      state = state.copyWith(
        chapters: AsyncError<List<MangaChapter>>(error, stackTrace),
      );
    } finally {
      _chaptersLoadFuture = null;
    }
  }
}
