import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../core/account/animewitcher_character_models.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/native_provider_resolution.dart';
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
  bool _failed = false;
  bool _loading = true;
  bool _pending = false;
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
    _pending = false;
    _failed = false;
    _loading = true;
    _scheduleLoad();
  }

  Future<void> _load() async {
    if (!mounted || _pending) return;
    final generation = ++_loadGeneration;
    final animeId = widget.animeId.trim();
    final role = _roleLabel(widget.characterType);
    bool isCurrent() => mounted && generation == _loadGeneration;

    setState(() {
      _pending = true;
      _loading = true;
      _failed = false;
    });
    try {
      final provider = ref.nativeProvider;
      if (provider == null) throw nativeProviderUnavailable();
      final cast = role == null
          ? await provider.getAnimeCharacters(animeId)
          : await provider.getAnimeCharactersByRole(animeId, role);
      if (!isCurrent()) return;

      // Preserve separately credited rows, but never offer duplicate
      // transition tags in the same navigator route.
      final seen = <String>{};
      final duplicates = <String>{};
      for (final actor in cast) {
        final id = actor.id?.trim();
        if (id != null && id.isNotEmpty && !seen.add(id)) duplicates.add(id);
      }
      setState(() {
        _cast = List<Actor>.unmodifiable(cast);
        _repeatedIds = duplicates;
        _loading = false;
        _pending = false;
      });
    } catch (_) {
      if (!isCurrent()) return;
      setState(() {
        _failed = true;
        _loading = false;
        _pending = false;
      });
    }
  }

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
        footer: _failed && _cast.isNotEmpty
            ? CatalogFooter.retry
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
                      onPressed: _load,
                    ),
                  ],
                ),
              )
            : null,
        onRetry: _load,
        emptyMessage: appText(
          context,
          english: 'No characters available',
          arabic: animeWitcherCharactersEmptyMessage,
        ),
        onRefresh: _load,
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
