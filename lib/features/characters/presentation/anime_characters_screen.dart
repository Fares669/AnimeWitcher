import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../core/account/animewitcher_character_models.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/native_provider_resolution.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../shared/widgets/card_flight.dart';
import '../../../shared/widgets/catalog_page.dart';
import 'character_card.dart';
import 'character_details_screen.dart';

class AnimeCharactersScreen extends ConsumerStatefulWidget {
  const AnimeCharactersScreen({
    super.key,
    required this.animeId,
    this.animeTitle,
    this.characterType,
  });

  final String animeId;
  final String? animeTitle;

  /// APK `CharactersByIds` role filter: `Main` or `Supporting`.
  final String? characterType;

  @override
  ConsumerState<AnimeCharactersScreen> createState() =>
      _AnimeCharactersScreenState();
}

class _AnimeCharactersScreenState extends ConsumerState<AnimeCharactersScreen> {
  List<Actor> _cast = const <Actor>[];
  Set<String> _repeatedIds = const {};
  final _scrollController = ScrollController();
  AnimeWitcherCastCursor? _cursor;
  AnimeWitcherNativeProvider? _sourceProvider;
  bool _failed = false;
  bool _failedAppend = false;
  bool _loading = true;
  bool _pending = false;
  bool _observingScroll = false;
  int _loadGeneration = 0;

  static String? _roleLabel(String? raw) {
    final role = raw?.trim();
    return switch (role?.toLowerCase()) {
      null || '' => null,
      'main' => 'Main',
      'supporting' => 'Supporting',
      _ => role,
    };
  }

  @override
  void initState() {
    super.initState();
    _scheduleLoad();
  }

  @override
  void dispose() {
    if (_observingScroll) {
      _scrollController.removeListener(_onScroll);
    }
    _scrollController.dispose();
    super.dispose();
  }

  void _syncScrollDemand() {
    // Listen only while the existing automatic continuation guard can pass.
    // Explicit retry/refresh and the real scroll activity check are unchanged.
    final accepts = !_pending && !_failed && _cursor != null;
    if (accepts == _observingScroll) return;
    _observingScroll = accepts;
    if (accepts) {
      _scrollController.addListener(_onScroll);
    } else {
      _scrollController.removeListener(_onScroll);
    }
  }

  void _onScroll() {
    if (_pending || _failed || _cursor == null ||
        !_scrollController.hasClients) {
      return;
    }
    if (_scrollController.position.extentAfter < 450 &&
        _scrollController.position.isScrollingNotifier.value) {
      unawaited(_load(append: true));
    }
  }

  Future<void> _retry() =>
      _load(append: _failedAppend, forceRefresh: !_failedAppend);

  Future<void> _refresh() => _load(forceRefresh: true);

  void _scheduleLoad() {
    final expected = _loadGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _loadGeneration == expected) unawaited(_load());
    });
  }

  @override
  void didUpdateWidget(covariant AnimeCharactersScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animeId.trim() == widget.animeId.trim() &&
        _roleLabel(oldWidget.characterType) ==
            _roleLabel(widget.characterType)) {
      return;
    }
    _loadGeneration++;
    _cast = const <Actor>[];
    _repeatedIds = const {};
    _cursor = null;
    _sourceProvider = null;
    _failedAppend = false;
    _pending = false;
    _failed = false;
    _loading = true;
    _syncScrollDemand();
    _scheduleLoad();
  }

  Future<void> _load({bool append = false, bool forceRefresh = false}) async {
    if (!mounted || _pending || (append && _cursor == null)) return;
    final generation = ++_loadGeneration;
    final animeId = widget.animeId.trim();
    final role = _roleLabel(widget.characterType);
    // A continuation is valid only on the provider that created it. Its
    // public catalogue data has no account-specific state.
    final provider = append ? _sourceProvider : ref.nativeProvider;
    bool isCurrent() => mounted && generation == _loadGeneration;

    setState(() {
      _pending = true;
      _loading = true;
      _failed = false;
      _failedAppend = false;
      _syncScrollDemand();
      if (!append && !forceRefresh && _cast.isEmpty && provider != null) {
        _setCast(provider.cachedAnimeCharacterPreview(animeId, role: role));
      }
    });
    try {
      if (provider == null) throw nativeProviderUnavailable();
      var page = await provider.getAnimeCharacterPage(
        animeId,
        role: role,
        cursor: append ? _cursor : null,
        forceRefresh: forceRefresh,
      );
      if (!isCurrent()) return;
      // A relation can outlive its canonical character document. Step over
      // a few empty pages so a missing summary doesn't trap the first view;
      // leave an explicit continuation after the bounded skip.
      for (var skipped = 0;
          page.items.isEmpty && page.hasMore && skipped < 2;
          skipped++) {
        page = await provider.getAnimeCharacterPage(
          animeId,
          role: role,
          cursor: page.cursor,
        );
        if (!isCurrent()) return;
      }
      final rows = <Actor>[];
      if (append) {
        rows.addAll(_cast);
        // Don't repeat a credit on a later page; preserve separately
        // credited roles, as well as older provider fixtures.
        final seen = {
          for (final actor in _cast)
            if ((actor.id?.trim() ?? '').isNotEmpty)
              (actor.id!.trim(), actor.role),
        };
        for (final actor in page.items) {
          final id = actor.id?.trim() ?? '';
          if (id.isEmpty || seen.add((id, actor.role))) rows.add(actor);
        }
      } else {
        rows.addAll(page.items);
      }
      setState(() {
        _setCast(rows);
        _sourceProvider = provider;
        _cursor = page.cursor;
        _loading = false;
        _pending = false;
        _syncScrollDemand();
      });
    } catch (_) {
      if (!isCurrent()) return;
      setState(() {
        _failed = true;
        _failedAppend = append;
        _loading = false;
        _pending = false;
        _syncScrollDemand();
      });
    }
  }

  void _setCast(List<Actor> cast) {
    // A malformed or legacy provider can expose two separately credited
    // rows with one ID; disable duplicate Hero tags rather than losing a
    // legitimate card. Native relation queries deduplicate within each role.
    final seen = <String>{};
    final duplicates = <String>{};
    for (final actor in cast) {
      final id = actor.id?.trim() ?? '';
      if (id.isNotEmpty && !seen.add(id)) duplicates.add(id);
    }
    _cast = List<Actor>.unmodifiable(cast);
    _repeatedIds = duplicates;
  }

  Widget _moreButton(BuildContext context) => Center(
    child: TextButton(
      key: const ValueKey('cast-load-more'),
      onPressed: _pending ? null : () => unawaited(_load(append: true)),
      child: Text(appText(context, english: 'Load more', arabic: 'تحميل المزيد')),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final role = _roleLabel(widget.characterType);
    final title = role == 'Main'
        ? appText(
            context,
            english: 'Main Characters',
            arabic: animeWitcherMainCharactersHeader,
          )
        : role == 'Supporting'
        ? appText(
            context,
            english: 'Supporting Characters',
            arabic: animeWitcherSupportingCharactersHeader,
          )
        : (widget.animeTitle?.trim().isNotEmpty == true
              ? widget.animeTitle!
              : appText(context, english: 'Characters', arabic: 'الشخصيات'));
    return CatalogPage(
      title: title,
      onBack: () => Navigator.of(context).pop(),
      builder: (context, topInset) => CatalogBody(
        topInset: topInset,
        isLoading: _loading,
        errorMessage: _failed
            ? appText(
                context,
                english: 'Could not load characters',
                arabic: 'تعذر تحميل الشخصيات',
              )
            : null,
        scrollController: _scrollController,
        footer: _failed && _cast.isNotEmpty
            ? CatalogFooter.retry
            : _loading && _cast.isNotEmpty
                ? CatalogFooter.loading
                : _cursor != null && _cast.isNotEmpty
                    ? CatalogFooter.continuation
                    : CatalogFooter.none,
        footerBuilder: _failed && _cast.isNotEmpty
            ? (_, _) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        appText(
                          context,
                          english: 'Could not refresh characters',
                          arabic: 'تعذر تحديث الشخصيات',
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      tooltip: appText(
                        context,
                        english: 'Retry refreshing characters',
                        arabic: 'إعادة محاولة تحديث الشخصيات',
                      ),
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: _retry,
                    ),
                  ],
                ),
              )
            : !_loading && _cursor != null && _cast.isNotEmpty
                ? (context, _) => _moreButton(context)
                : null,
        onRetry: _retry,
        emptyWidget: _cast.isEmpty && _cursor != null
            ? _moreButton(context)
            : null,
        emptyMessage: appText(
          context,
          english: 'No characters available',
          arabic: animeWitcherCharactersEmptyMessage,
        ),
        onRefresh: _refresh,
        characterTiles: true,
        maxCrossAxisExtent: 140,
        crossAxisSpacingFallback: 12,
        mainAxisSpacingFallback: 14,
        itemCount: _cast.length,
        itemBuilder: (context, index) {
          final actor = _cast[index];
          final id = actor.id?.trim() ?? '';
          return CharacterPosterCard(
            heroEnabled: !_repeatedIds.contains(id),
            isInteractive: id.isNotEmpty,
            character: AnimeWitcherCharacterHit(
              id: id,
              name: actor.name,
              imageUrl: actor.image,
              likes: actor.likes,
            ),
            onTap: id.isEmpty
                ? () {}
                : () {
                    Navigator.of(context).push(
                      CardFlight.route<void>(
                        builder: (_) => CharacterDetailsScreen(
                          characterId: id,
                          initialName: actor.name,
                          initialImageUrl: actor.image,
                        ),
                      ),
                    );
                  },
          );
        },
      ),
    );
  }
}
