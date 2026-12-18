import 'more_sidebar_shell.dart';

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../../core/utils/localized_text.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/extensions/native_provider_resolution.dart';
import '../../../core/utils/offset_pager.dart';
import '../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../shared/widgets/catalog_page.dart';
import 'more_catalog_card.dart';
import 'more_catalog_feedback.dart';

class ComingSoonScreen extends ConsumerStatefulWidget {
  const ComingSoonScreen({super.key});

  @override
  ConsumerState<ComingSoonScreen> createState() => _ComingSoonScreenState();
}

class _ComingSoonScreenState extends ConsumerState<ComingSoonScreen> {
  final ScrollController _controller = ScrollController();
  OffsetPager<MultimediaItem> _pager = OffsetPager<MultimediaItem>(
    keyOf: multimediaItemPageKey,
  );
  // Kept only for a same-source, same-filter refresh. Retiring a pager
  // detaches the old request; its list can remain visible without cloning it.
  List<MultimediaItem>? _lastGoodItems;
  bool? _hidesEcchiAtLoad;
  CancelToken? _activeBrowse;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onScroll);
    // Start the request before the first layout so it cannot paint a false
    // empty state and then rebuild immediately just to show its shimmer.
    unawaited(_loadNext());
  }

  void _onScroll() {
    if (!_pager.shouldLoadMore(_controller)) return;
    final position = _controller.position;
    if (position.pixels > position.minScrollExtent &&
        position.maxScrollExtent > position.minScrollExtent) {
      unawaited(_loadNext());
    }
  }

  AnimeWitcherProvider? _readCatalogProvider() {
    final active = ref.read(activeProviderProvider);
    return active?.supportsUpcoming == true ? active : ref.nativeProvider;
  }

  Future<void> _loadNext() async {
    if (!mounted) return;
    final pager = _pager;
    if (pager.loading || !pager.hasMore) return;
    final provider = _readCatalogProvider();
    _hidesEcchiAtLoad ??=
        provider is AnimeWitcherNativeProvider &&
        provider.hidesEcchiInDiscovery;
    if (provider == null) {
      if (mounted) {
        setState(() => _pager.error = nativeProviderUnavailable());
      }
      return;
    }
    bool isCurrent() => mounted && identical(pager, _pager);
    // Only the native implementation opts into transport cancellation here.
    final token = provider is AnimeWitcherNativeProvider ? CancelToken() : null;
    _activeBrowse = token;
    final future = pager.loadNext((offset) async {
      final page = await provider.getUpcomingPage(
        offset: offset,
        cancelToken: token,
      );
      if (!isCurrent()) {
        // A refresh replaced this cursor. Do not iterate or retain its
        // response once it can no longer reach the screen.
        return (
          items: const <MultimediaItem>[],
          nextOffset: offset,
          hasMore: false,
        );
      }
      if (page.hasMore && page.nextOffset <= offset) {
        throw StateError('Upcoming catalogue cursor did not advance');
      }
      return (
        items: page.items,
        nextOffset: page.nextOffset,
        hasMore: page.hasMore,
      );
    });
    setState(() {});
    await future;
    if (identical(_activeBrowse, token)) _activeBrowse = null;
    if (isCurrent()) {
      setState(() {
        if (pager.error == null) _lastGoodItems = null;
      });
    }
  }

  void _cancelBrowse() {
    final token = _activeBrowse;
    _activeBrowse = null;
    token?.cancel('Upcoming browse retired');
  }

  Future<void> _refresh({bool discard = false}) async {
    if (!mounted || (!discard && _pager.loading && _pager.offset == 0)) {
      return;
    }
    _cancelBrowse();
    _hidesEcchiAtLoad = null;
    final retired = _pager;
    setState(() {
      _pager = OffsetPager<MultimediaItem>(keyOf: multimediaItemPageKey);
      if (discard) {
        _lastGoodItems = null;
      } else if (retired.items.isNotEmpty) {
        _lastGoodItems = retired.items;
      }
      if (!identical(retired.items, _lastGoodItems)) retired.reset();
    });
    await _loadNext();
  }

  @override
  void dispose() {
    _cancelBrowse();
    _controller
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(accountDataRevisionProvider, (previous, next) {
      // The scheduled first page will read the latest filter itself.
      if (previous == next || _hidesEcchiAtLoad == null) return;
      final provider = _readCatalogProvider();
      // Sign-in bookkeeping and sync do not change the public catalogue.
      final hidesEcchi =
          provider is AnimeWitcherNativeProvider &&
          provider.hidesEcchiInDiscovery;
      if (hidesEcchi == _hidesEcchiAtLoad) return;
      unawaited(_refresh(discard: true));
    });
    ref.listen(activeProviderProvider, (previous, next) {
      if (!identical(previous, next) &&
          (previous?.supportsUpcoming == true ||
              next?.supportsUpcoming == true)) {
        unawaited(_refresh(discard: true));
      }
    });

    final embedded = MorePaneScope.of(context);
    final items = _lastGoodItems ?? _pager.items;
    final hasError = _pager.error != null;
    final retry = _pager.offset == 0 ? _refresh : _loadNext;
    return CatalogPage(
      title: appText(context, english: 'Coming soon', arabic: 'القادم قريبًا'),
      canPop: !embedded && Navigator.of(context).canPop(),
      onBack: () => Navigator.of(context).pop(),
      builder: (context, topInset) {
        final body = CatalogBody(
          topInset: topInset,
          isLoading: _pager.loading,
          errorMessage: hasError
              ? appText(
                  context,
                  english: 'Could not load upcoming anime.',
                  arabic: 'تعذر تحميل الأعمال القادمة',
                )
              : null,
          errorWidget: hasError && items.isEmpty
              ? CatalogFirstPageError(
                  message: appText(
                    context,
                    english: 'Could not load upcoming anime.',
                    arabic: 'تعذر تحميل الأعمال القادمة',
                  ),
                  onRetry: retry,
                )
              : null,
          onRetry: retry,
          emptyMessage: appText(
            context,
            english: 'No upcoming anime right now.',
            arabic: 'لا توجد أعمال قادمة حاليًا',
          ),
          emptyWidget:
              _pager.items.isEmpty &&
                  !_pager.loading &&
                  _pager.error == null &&
                  _pager.hasMore
              ? Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: TextButton.icon(
                    onPressed: _loadNext,
                    icon: const Icon(Icons.expand_more_rounded),
                    label: Text(
                      appText(
                        context,
                        english: 'Load more',
                        arabic: 'تحميل المزيد',
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : null,
          onRefresh: _refresh,
          scrollController: _controller,
          footer: _lastGoodItems != null
              ? CatalogFooter.none
              : _pager.loading
              ? CatalogFooter.loading
              : !_pager.hasMore
              ? CatalogFooter.none
              : _pager.error != null
              ? CatalogFooter.retry
              : CatalogFooter.continuation,
          footerBuilder: (context, _) => _pager.loading
              ? const AnimePosterShimmer()
              : Center(
                  child: IconButton(
                    tooltip: _pager.error != null
                        ? appText(
                            context,
                            english: 'Try again',
                            arabic: 'إعادة المحاولة',
                          )
                        : appText(
                            context,
                            english: 'Load more',
                            arabic: 'تحميل المزيد',
                          ),
                    onPressed: _loadNext,
                    icon: Icon(
                      _pager.error != null
                          ? Icons.refresh_rounded
                          : Icons.expand_more_rounded,
                    ),
                  ),
                ),
          itemCount: items.length,
          itemsHaveRepaintBoundaries: true,
          itemBuilder: (context, index) {
            final item = items[index];
            return MoreCatalogCard(
              key: ValueKey(multimediaItemPageKey(item)),
              scope: 'coming',
              item: item,
              index: index,
            );
          },
        );
        if (items.isEmpty && _pager.loading) {
          return Semantics(
            container: true,
            liveRegion: true,
            excludeSemantics: true,
            label: appText(
              context,
              english: 'Loading upcoming anime',
              arabic: 'جارٍ تحميل الأعمال القادمة',
            ),
            child: body,
          );
        }
        return Column(
          children: [
            Expanded(child: body),
            if (_lastGoodItems != null && hasError)
              CatalogRecoveryNotice(
                message: appText(
                  context,
                  english: 'Could not refresh upcoming anime. Showing previous results.',
                  arabic: 'تعذر تحديث الأعمال القادمة، يتم عرض النتائج السابقة',
                ),
                onRetry: _refresh,
              ),
          ],
        );
      },
    );
  }
}
