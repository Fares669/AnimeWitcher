import 'dart:async';

import 'package:flutter/material.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/account/animewitcher_account_service.dart';
import '../../../core/account/animewitcher_character_models.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/native_provider_resolution.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/localized_text.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../../shared/widgets/loading_indicator.dart';
import '../../comments/presentation/animewitcher_comments_screen.dart';
import '../../../core/router/app_router.dart';
import '../../../shared/widgets/account_avatar_button.dart';
import 'character_animes_grid.dart';
import 'character_portrait_image.dart';
import 'character_profile_panel.dart';

class CharacterDetailsScreen extends ConsumerStatefulWidget {
  const CharacterDetailsScreen({
    super.key,
    required this.characterId,
    this.initialName,
    this.initialImageUrl,
  });

  final String characterId;
  final String? initialName;
  final String? initialImageUrl;

  @override
  ConsumerState<CharacterDetailsScreen> createState() =>
      _CharacterDetailsScreenState();
}

typedef _FavoriteScope = ({
  AnimeWitcherAccountService service,
  String? uid,
  Object? session,
  bool signedIn,
  String characterId,
});

class _CharacterDetailsScreenState
    extends ConsumerState<CharacterDetailsScreen> {
  AnimeWitcherCharacterDocument? _document;
  CharacterAnimesGrid? _animesGrid;
  ({String id, String url, String name, Widget child})? _portrait;
  Object? _error;
  Object? _animesError;
  bool _loading = true;
  final _favoriteState = ValueNotifier<({bool favorite, bool busy})>(
    (favorite: false, busy: false),
  );
  _FavoriteScope? _favoriteOwner;
  bool _animesLoading = false;

  _FavoriteScope _favoriteScope() {
    final service = ref.read(animeWitcherAccountServiceProvider);
    return (
      service: service,
      uid: service.accountUid,
      session: service.animeLibrarySessionIdentity,
      signedIn: service.isSignedIn,
      characterId: widget.characterId,
    );
  }

  void _observeFavoriteOwner(_FavoriteScope scope) {
    if (_favoriteOwner == scope) return;
    _favoriteOwner = scope;
    _favoriteState.value = (favorite: false, busy: false);
  }

  bool _ownsFavorite(_FavoriteScope scope) =>
      mounted && _favoriteOwner == scope && _favoriteScope() == scope;

  void _publishFavorite(bool favorite) {
    _favoriteState.value = (favorite: favorite, busy: _favoriteState.value.busy);
  }

  Future<void> _refreshFavorite() async {
    if (!mounted) return;
    final scope = _favoriteScope();
    _observeFavoriteOwner(scope);
    if (!scope.signedIn) {
      _publishFavorite(false);
      return;
    }
    try {
      final favorite = await scope.service.isFavoriteCharacter(scope.characterId);
      if (_ownsFavorite(scope)) _publishFavorite(favorite);
    } catch (_) {
      // Preserve existing current-owner error propagation, but a retired
      // read cannot publish or fail the replacement account's shortcut.
      if (_ownsFavorite(scope)) rethrow;
    }
  }

  @override
  void dispose() {
    _favoriteState.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_load());
    });
  }

  Future<void> _load() async {
    final provider = ref.nativeProvider;
    if (provider == null) {
      if (mounted) {
        setState(() {
          _error = nativeProviderUnavailable();
          _loading = false;
        });
      }
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final scope = _favoriteScope();
      _observeFavoriteOwner(scope);
      final results = await Future.wait<Object?>([
        provider.getCharacterDocument(widget.characterId),
        if (scope.signedIn)
          scope.service.isFavoriteCharacter(scope.characterId)
        else
          Future<bool>.value(false),
      ]);
      if (!mounted) return;
      final document = results[0] as AnimeWitcherCharacterDocument?;
      final favorite = results[1] as bool;
      if (document == null) {
        setState(() {
          _error = StateError('missing');
          _loading = false;
        });
        return;
      }
      setState(() {
        _document = document;
        _loading = false;
        _animesGrid = null;
        _animesError = null;
        _animesLoading = true;
      });
      if (_ownsFavorite(scope)) _publishFavorite(favorite);
      unawaited(_loadAnimes(provider, document));
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _loadAnimes(
    AnimeWitcherNativeProvider provider,
    AnimeWitcherCharacterDocument document,
  ) async {
    try {
      final animes = await provider.getCharacterAnimes(document);
      if (!mounted) return;
      // This grid depends on the fetched shows, not on favorite or header
      // state. Keep its role-labelled items and widget while that page is
      // current so unrelated updates do not rebuild every poster.
      final grid = animes.isEmpty
          ? null
          : CharacterAnimesGrid(
              items: [
                for (final show in animes)
                  show.item.copyWith(relationLabel: show.roleLabel),
              ],
              onItemTap: _openAnime,
            );
      setState(() {
        _animesGrid = grid;
        _animesError = null;
        _animesLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _animesError = error;
        _animesLoading = false;
      });
    }
  }

  void _showSignInRequired() {
    ref
        .read(notificationServiceProvider)
        .showInfo(
          appText(
            context,
            english: 'Sign in required',
            arabic: 'يجب تسجيل الدخول',
          ),
          icon: Icons.lock_outline_rounded,
          duration: const Duration(seconds: 3),
        );
  }

  Future<void> _toggleFavorite() async {
    if (!mounted) return;
    final scope = _favoriteScope();
    _observeFavoriteOwner(scope);
    if (_favoriteState.value.busy) return;

    final service = scope.service;
    if (!service.isSignedIn) {
      _showSignInRequired();
      if (!mounted) return;
      await openAccountScreen(context);
      if (!mounted) return;
      if (service.isSignedIn) await _toggleFavorite();
      return;
    }
    final previous = _favoriteState.value.favorite;
    _favoriteState.value = (favorite: !previous, busy: true);
    try {
      final next = await service.toggleFavoriteCharacter(scope.characterId);
      if (!_ownsFavorite(scope)) return;
      _favoriteState.value = (favorite: next, busy: false);
    } on AnimeWitcherAccountException catch (error) {
      if (!_ownsFavorite(scope)) return;
      _favoriteState.value = (favorite: previous, busy: false);
      if (error.code == 'not-signed-in') {
        _showSignInRequired();
      } else {
        ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english: 'Could not update favorites',
                arabic: 'تعذر تحديث المفضلة',
              ),
            );
      }
    } catch (_) {
      if (!_ownsFavorite(scope)) return;
      _favoriteState.value = (favorite: previous, busy: false);
      ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: 'Could not update favorites',
              arabic: 'تعذر تحديث المفضلة',
            ),
          );
    }
  }

  Future<void> _openComments() async {
    final document = _document;
    if (document == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AnimeWitcherCommentsScreen(
          target: animeWitcherCharacterCommentTarget(
            characterId: document.id,
            name: document.name,
          ),
        ),
      ),
    );
  }

  Future<void> _openMal() async {
    final uri = Uri.tryParse(_document?.url?.trim() ?? '');
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      ref
          .read(notificationServiceProvider)
          .showInfo(
            appText(
              context,
              english: 'No link available',
              arabic: 'لا يوجد رابط',
            ),
          );
      return;
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  void _openAnime(MultimediaItem item) {
    item.openDetails(context);
  }

  Widget _portraitFor(String url, String name) {
    final id = widget.characterId;
    final previous = _portrait;
    if (previous != null &&
        previous.id == id &&
        previous.url == url &&
        previous.name == name) {
      return previous.child;
    }
    // The portrait is independent of favorite and associated-show updates.
    // Its children still own the viewport, quality and image dependencies.
    final child = Center(
      child: SizedBox(
        width: 168,
        height: 236,
        child: Hero(
          tag: 'character-$id',
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: CharacterPortraitImage(
              url: url,
              name: name,
              radius: 18,
              standardWidth: 240,
            ),
          ),
        ),
      ),
    );
    _portrait = (id: id, url: url, name: name, child: child);
    return child;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(accountDataRevisionProvider, (previous, next) {
      if (previous == next) return;
      unawaited(_refreshFavorite());
    });

    final document = _document;
    final name = document?.name.isNotEmpty == true
        ? document!.name
        : (widget.initialName ?? '');
    final imageUrl = document?.imageUrl ?? widget.initialImageUrl;
    final likes = document?.likes ?? 0;
    final profile = document?.profile;
    final english = appUsesEnglish(context);
    final works = english ? 'Anime' : 'الأنميات';
    final noData = english ? 'No data available' : 'لا يوجد بيانات';
    final retry = english ? 'Try again' : 'إعادة المحاولة';

    final headerTop = appPageHeaderContentTopInset(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar(
        title: name.isEmpty ? (english ? 'Character' : 'الشخصية') : name,
        onBack: () => Navigator.of(context).maybePop(),
      ),
      body: _loading && document == null
          ? Padding(
              padding: EdgeInsets.only(top: headerTop),
              child: const Center(child: AppLoadingIndicator()),
            )
          : _error != null && document == null
          ? Padding(
              padding: EdgeInsets.only(top: headerTop),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(noData, textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      FilledButton.tonalIcon(
                        onPressed: _load,
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text(retry),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : MouseDragRefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: EdgeInsets.fromLTRB(20, headerTop + 16, 20, 110),
                children: [
                  _portraitFor(imageUrl ?? '', name),
                  const SizedBox(height: 16),
                  Text(
                    name,
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.ltr,
                    style: Theme.of(context).textTheme.headlineSmall
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    english
                        ? '${MaterialLocalizations.of(context).formatDecimal(likes)} ${likes == 1 ? 'like' : 'likes'}'
                        : '$likes أعجب بهذه الشخصية',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  ValueListenableBuilder<({bool favorite, bool busy})>(
                    valueListenable: _favoriteState,
                    builder: (_, state, _) => CharacterShortcuts(
                      onComments: document != null ? _openComments : null,
                      onFavorite: state.busy ? null : _toggleFavorite,
                      onMore: document != null ? _openMal : null,
                      isFavorite: state.favorite,
                    ),
                  ),
                  if (profile != null && !profile.isEmpty) ...[
                    const SizedBox(height: 12),
                    CharacterProfilePanel(profile: profile),
                  ],
                  const SizedBox(height: 16),
                  if (_animesLoading)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(child: AppLoadingIndicator()),
                    )
                  else if (_animesError != null)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          works,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          english
                              ? 'Could not load anime'
                              : 'تعذر تحميل الأنميات',
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonalIcon(
                          onPressed: () {
                            final current = _document;
                            final provider = ref.nativeProvider;
                            if (current == null || provider == null) {
                              unawaited(_load());
                              return;
                            }
                            setState(() {
                              _animesError = null;
                              _animesLoading = true;
                            });
                            unawaited(_loadAnimes(provider, current));
                          },
                          icon: const Icon(Icons.refresh_rounded),
                          label: Text(retry),
                        ),
                      ],
                    )
                  else if (_animesGrid == null)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          works,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          noData,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                      ],
                    )
                  else
                    _animesGrid!,
                ],
              ),
            ),
    );
  }
}
