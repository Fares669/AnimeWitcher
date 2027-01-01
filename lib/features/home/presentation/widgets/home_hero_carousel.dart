import 'dart:math' as math;

import 'home_hero_cinematic_title.dart';
import 'home_hero_layout.dart';

import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../../../core/router/app_router.dart';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:octo_image/octo_image.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../../core/network/poster_cache.dart';
import '../../../../core/network/queued_poster_image_provider.dart';
import '../../../../core/utils/artwork_host_fallback.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/storyblok_image.dart';
import '../../../../core/utils/layout_constants.dart';
import '../../../../shared/widgets/artwork_status_bar_band.dart';
import '../../../../shared/widgets/card_flight.dart';
import '../../../../shared/widgets/fallback_poster_image.dart';
import '../../../../shared/widgets/cards_wrapper.dart';
import '../../../../shared/widgets/native_details_warmup.dart';
import '../../../../core/utils/responsive_breakpoints.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/utils/catalog_title.dart';

import '../../../../core/providers/device_info_provider.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/services/artwork_fallback_service.dart'
    show animeCinematicNativeArtworkCandidates, supportsCinematicAnimeArtwork;
import '../../../details/presentation/details_ratings.dart';
import '../../../../l10n/generated/app_localizations.dart';

/// Lightweight controller for the hero carousel.
/// API-compatible with the old CarouselSliderController (nextPage/previousPage).
class HeroCarouselController {
  VoidCallback? onNextPage;
  VoidCallback? onPreviousPage;

  void nextPage({Duration? duration, Curve? curve}) => onNextPage?.call();
  void previousPage({Duration? duration, Curve? curve}) =>
      onPreviousPage?.call();
}

class HomeHeroCarousel extends ConsumerStatefulWidget {
  final List<MultimediaItem> movies;
  final ScrollController? scrollController;

  /// True only when the complete Hero frame is the first content at
  /// offset zero in its downward parent scroll view. This allows parallax
  /// notifications to stop while the whole frame is above the viewport.
  final bool parallaxStartsAtScrollOrigin;
  final void Function(MultimediaItem)? onTap;
  final void Function(MultimediaItem)? onPlay;
  final VoidCallback? onNavigateUp;
  final bool cinematicAnimeDetails;

  /// Called once after initState with the internal [HeroCarouselController]
  /// so the parent can drive prev/next from an external UI (e.g. header arrows).
  final void Function(HeroCarouselController controller)? onControllerReady;

  const HomeHeroCarousel({
    super.key,
    required this.movies,
    this.scrollController,
    this.parallaxStartsAtScrollOrigin = false,
    this.onTap,
    this.onPlay,
    this.onNavigateUp,
    this.cinematicAnimeDetails = false,
    this.onControllerReady,
  });

  @override
  ConsumerState<HomeHeroCarousel> createState() => _HomeHeroCarouselState();
}

// Intents used by the carousel's keyboard shortcuts. Defined at file scope so
// they're const-constructible and stable across rebuilds.
class _CarouselUpIntent extends Intent {
  const _CarouselUpIntent();
}

class _CarouselPrevIntent extends Intent {
  const _CarouselPrevIntent();
}

class _CarouselNextIntent extends Intent {
  const _CarouselNextIntent();
}

class _HomeHeroCarouselState extends ConsumerState<HomeHeroCarousel>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final ValueNotifier<int> _currentIndexNotifier = ValueNotifier<int>(0);
  final HeroCarouselController _heroCarouselController =
      HeroCarouselController();
  final ValueNotifier<int> _parallaxRevision = ValueNotifier(0);
  double _actualScrollOffset = 0;
  double? _leadingParallaxExtent;
  // Single anchor focus node so the carousel acts as ONE focus target on TV/
  // keyboard. Otherwise each slide is independently focusable and pages cause
  // focus to drop into the next row when slides unmount.
  final FocusNode _carouselFocusNode = FocusNode(debugLabel: 'carousel_anchor');
  bool _isFocusHighlighted = false;
  bool _carouselHasFocus = false;
  bool _pointerHovering = false;
  final _pressedPointers = <int>{};
  double _dragDistance = 0;
  bool _retiredDrag = false;
  bool _tickerEnabled = true;
  // True while the carousel occupies any visible viewport. Drives autoPlay
  // so the 5s slide loop pauses when the user scrolls past it — eliminates
  // off-screen frame work and the resulting battery / raster drain.
  bool _isVisibleOnScreen = true;
  bool? _reducedMotion;

  // Crossfade + scale transition
  late final AnimationController _transitionController;
  late final CurvedAnimation _transitionAnimation;
  int _currentSlide = 0;
  int? _previousSlide;
  bool _isTransitioning = false;

  // The incoming slide moves out of the animation wrappers when it settles.
  // Retain only that slide's outer controls; do not keep an idle opacity layer.
  GlobalKey<State<CardsWrapper>>? _settlingSlideKey;

  // A slide's animation wrappers change when it enters or exits. Reparent
  // only its still-visible artwork, not the slide's gesture/focus controls.
  // The exiting key is released when that slide leaves the stack.
  final _slideArtworkKeys = <int, GlobalKey<State<StatefulWidget>>>{};

  // Progress bar fill — also serves as the auto-advance timer (5s).
  late final AnimationController _fillController;

  @override
  void initState() {
    super.initState();

    _transitionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _transitionAnimation = CurvedAnimation(
      parent: _transitionController,
      curve: Curves.fastOutSlowIn,
    );
    _transitionController.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() {
          _isTransitioning = false;
          _slideArtworkKeys.remove(_previousSlide);
          _previousSlide = null;
        });
      }
    });

    _fillController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 5),
    );
    _fillController.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        _goToNextSlide();
      }
    });

    _heroCarouselController.onNextPage = _goToNextSlide;
    _heroCarouselController.onPreviousPage = _goToPreviousSlide;

    WidgetsBinding.instance.addObserver(this);
    CardFlight.isAnimating.addListener(_syncAutoplay);
    widget.scrollController?.addListener(_onParentScroll);
    if (widget.scrollController != null) _syncRestoredOffset();
    // Expose the internal controller to the parent so header arrows can
    // drive carousel navigation. Deferred to post-frame to avoid calling
    // setState on an ancestor while the widget tree is still building.
    if (widget.onControllerReady != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onControllerReady?.call(_heroCarouselController);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disabled =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    final ticking =
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true);
    if (_reducedMotion != disabled || _tickerEnabled != ticking) {
      _tickerEnabled = ticking;
      _reducedMotion = disabled;
      if (disabled && _isTransitioning) {
        _transitionController.stop();
        _isTransitioning = false;
        _slideArtworkKeys.remove(_previousSlide);
        _previousSlide = null;
      }
      _syncAutoplay();
    }
  }

  @override
  void didUpdateWidget(HomeHeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scrollController != oldWidget.scrollController) {
      oldWidget.scrollController?.removeListener(_onParentScroll);
      final scroll = widget.scrollController;
      scroll?.addListener(_onParentScroll);
      if (_actualScrollOffset != 0) {
        _actualScrollOffset = 0;
        _parallaxRevision.value++;
      }
      if (scroll != null) {
        _onParentScroll();
        _syncRestoredOffset();
      }
    }
    final old = oldWidget.movies, movies = widget.movies;
    // A provider can reuse its list while shrinking a page. Always check
    // both active indices before using the fast path.
    if (identical(old, movies) &&
        _currentSlide < movies.length &&
        (_previousSlide == null || _previousSlide! < movies.length)) {
      _syncAutoplay();
      return;
    }
    bool sameTitle(MultimediaItem a, MultimediaItem b) {
      if (a.url != b.url || a.provider != b.provider) return false;
      if (a.url.trim().isNotEmpty) return true;
      if (a.contentType != b.contentType) return false;
      if (a.tmdbId != null || b.tmdbId != null) return a.tmdbId == b.tmdbId;
      return a.title == b.title;
    }

    bool stable(int i) =>
        i < old.length && i < movies.length && sameTitle(old[i], movies[i]);
    final previous = _previousSlide;
    if (!stable(_currentSlide) || (previous != null && !stable(previous))) {
      // A refreshed provider may reorder or remove even the two cards in a
      // live crossfade. Keep the chosen title, not a stale array index.
      final retained = _currentSlide < old.length
          ? movies.indexWhere((m) => sameTitle(old[_currentSlide], m))
          : -1;
      _currentSlide = retained >= 0 ? retained : 0;
      _retiredDrag = true;
      if (movies.isEmpty) {
        // Removing the touch surface does not guarantee a final pointer event.
        _pressedPointers.clear();
        _pointerHovering = false;
        _carouselHasFocus = false;
      }
      _transitionController.stop();
      _isTransitioning = false;
      _previousSlide = null;
      _settlingSlideKey = null;
      _slideArtworkKeys.clear();
      _currentIndexNotifier.value = _currentSlide;
      _restartFill();
    } else if (old.length != movies.length) {
      _syncAutoplay();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _syncAutoplay();

  void _releasePress(PointerEvent event) {
    if (_pressedPointers.remove(event.pointer) && _pressedPointers.isEmpty) {
      _syncAutoplay();
    }
  }

  void _syncAutoplay() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if ((lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
        _tickerEnabled &&
        !CardFlight.isAnimating.value &&
        _isVisibleOnScreen &&
        _pressedPointers.isEmpty &&
        !_carouselHasFocus &&
        !_pointerHovering &&
        widget.movies.length > 1 &&
        _reducedMotion == false) {
      if (!_fillController.isAnimating) {
        _fillController.forward(from: _fillController.isCompleted ? 0.0 : null);
      }
    } else {
      _fillController.stop();
    }
  }

  void _goToNextSlide() {
    if (widget.movies.length <= 1) return;
    final next = (_currentSlide + 1) % widget.movies.length;
    _startTransitionTo(next);
  }

  void _goToPreviousSlide() {
    if (widget.movies.length <= 1) return;
    final prev =
        (_currentSlide - 1 + widget.movies.length) % widget.movies.length;
    _startTransitionTo(prev);
  }

  void _startTransitionTo(int nextIndex) {
    if (nextIndex == _currentSlide || !mounted) return;
    if (_isTransitioning) {
      // A deliberate second input must not disappear during a crossfade.
      // Transition from the current card; retain at most two artwork layers.
      _transitionController.stop();
      if (_previousSlide != nextIndex) _slideArtworkKeys.remove(_previousSlide);
    }
    if (_reducedMotion == true) {
      setState(() {
        _slideArtworkKeys.remove(_currentSlide);
        _currentSlide = nextIndex;
        _settlingSlideKey = null;
      });
      _currentIndexNotifier.value = nextIndex;
      return;
    }
    setState(() {
      _previousSlide = _currentSlide;
      _currentSlide = nextIndex;
      _settlingSlideKey = GlobalKey<State<CardsWrapper>>();
      _isTransitioning = true;
    });
    _currentIndexNotifier.value = nextIndex;
    _transitionController.forward(from: 0.0);
    _restartFill();
  }

  void _restartFill() {
    _fillController.reset();
    _syncAutoplay();
  }

  void _syncRestoredOffset() {
    // A ScrollPosition restored before we subscribe may not emit a change.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onParentScroll();
    });
  }

  void _onParentScroll() {
    // Always retain the real offset. VisibilityDetector is throttled, so
    // pausing on its visible flag and catching up on a later callback can
    // snap the Hero as it returns onscreen. Only a guaranteed leading
    // frame has a synchronous, geometry-based offscreen bound.
    final scroll = widget.scrollController;
    if (scroll == null || !scroll.hasClients) return;
    final position = scroll.positions.last;
    if (!position.hasPixels) return;
    final previousOffset = _actualScrollOffset;
    _actualScrollOffset = position.pixels;
    if (previousOffset == _actualScrollOffset) return;
    final extent = widget.parallaxStartsAtScrollOrigin
        ? _leadingParallaxExtent
        : null;
    if (extent != null &&
        position.axisDirection == AxisDirection.down &&
        position.hasContentDimensions &&
        position.minScrollExtent == 0 &&
        previousOffset >= extent &&
        _actualScrollOffset >= extent) {
      return;
    }
    // A revision rather than a cached offset avoids missing a frame when
    // a newly expanded viewport reveals an offset we previously notified.
    _parallaxRevision.value++;
  }

  void _activateCurrent() {
    final movie = widget.movies[_currentSlide];
    CardFlight.run(
      _slideArtworkKeys[_currentSlide]?.currentContext ?? context,
      () {
        if (widget.onTap != null) {
          widget.onTap!(movie);
        } else {
          _navigateToDetails(context, movie);
        }
      },
      identity: movie.url,
    );
  }

  @override
  void dispose() {
    CardFlight.isAnimating.removeListener(_syncAutoplay);
    WidgetsBinding.instance.removeObserver(this);
    _heroCarouselController.onPreviousPage = null;
    _heroCarouselController.onNextPage = null;
    _transitionAnimation.dispose();
    _transitionController.dispose();
    _fillController.dispose();
    widget.scrollController?.removeListener(_onParentScroll);
    _parallaxRevision.dispose();
    _currentIndexNotifier.dispose();
    _carouselFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.movies.isEmpty) return const SizedBox.shrink();

    final isDesktop = context.isDesktop;
    final fallbackTv = context.isTv;
    final isTv = ref.watch(
      deviceProfileProvider.select(
        (state) => state.asData?.value.isTv ?? fallbackTv,
      ),
    );

    return HomeHeroFrame(
      builder: (context, heroHeight) => VisibilityDetector(
        key: const Key('explore-carousel-visibility'),
        // Visibility is tracked only to gate the 5s auto-advance timer.
        // Parallax ignores this throttled flag; see [_onParentScroll].
        onVisibilityChanged: (info) {
          final visible = info.visibleFraction > 0.1;
          if (visible != _isVisibleOnScreen && mounted) {
            // Visibility changes the clock, not the carousel's widget tree.
            _isVisibleOnScreen = visible;
            _syncAutoplay();
          }
        },
        child: MouseRegion(
          onEnter: (_) {
            _pointerHovering = true;
            _syncAutoplay();
          },
          onExit: (_) {
            _pointerHovering = false;
            _syncAutoplay();
          },
          child: FocusableActionDetector(
            focusNode: _carouselFocusNode,
            onFocusChange: (focused) {
              _carouselHasFocus = focused;
              _syncAutoplay();
            },
            // Only auto-focus on TV where D-pad is the primary input. On desktop
            // we skip autofocus so the focus ring doesn't appear on app launch
            // (Flutter defaults to 'traditional' highlight mode until a mouse
            // event arrives, which would show the ring immediately).
            autofocus: false,
            mouseCursor: SystemMouseCursors.click,
            // Arrow keys are wired as explicit Shortcuts/Actions at this level so
            // they fire when _carouselFocusNode has focus. Using a nested
            // Focus(onKeyEvent:) for arrows is unreliable here — that child Focus
            // is a descendant of _carouselFocusNode, and key events only propagate
            // UP from the focused node, so the child's handler never runs. Worse,
            // unhandled arrow keys fall through to Flutter's default ScrollAction
            // which then scrolls the outer vertical CustomScrollView — exactly the
            // "Right pages carousel AND scrolls page vertically" bug we saw.
            shortcuts: const <ShortcutActivator, Intent>{
              SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.arrowUp): _CarouselUpIntent(),
              SingleActivator(LogicalKeyboardKey.arrowLeft):
                  _CarouselPrevIntent(),
              SingleActivator(LogicalKeyboardKey.arrowRight):
                  _CarouselNextIntent(),
            },
            actions: <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  _activateCurrent();
                  return null;
                },
              ),
              _CarouselUpIntent: CallbackAction<_CarouselUpIntent>(
                onInvoke: (_) {
                  widget.onNavigateUp?.call();
                  return null;
                },
              ),
              _CarouselPrevIntent: CallbackAction<_CarouselPrevIntent>(
                onInvoke: (_) {
                  _goToPreviousSlide();
                  return null;
                },
              ),
              _CarouselNextIntent: CallbackAction<_CarouselNextIntent>(
                onInvoke: (_) {
                  _goToNextSlide();
                  return null;
                },
              ),
            },
            onShowFocusHighlight: (show) =>
                setState(() => _isFocusHighlighted = show),
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragStart: (_) {
                _dragDistance = 0;
                _retiredDrag = false;
              },
              onHorizontalDragUpdate: (details) =>
                  _dragDistance += details.primaryDelta ?? 0,
              onHorizontalDragEnd: (details) {
                if (_retiredDrag) return;
                final velocity = details.primaryVelocity ?? 0;
                // Deliberate slow gestures and quick short flicks both page.
                final direction = _dragDistance.abs() >= 56
                    ? _dragDistance
                    : velocity.abs() > 300
                    ? velocity
                    : 0;
                _dragDistance = 0;
                if (direction < 0) {
                  _goToNextSlide();
                } else if (direction > 0) {
                  _goToPreviousSlide();
                }
              },
              onHorizontalDragCancel: () => _dragDistance = 0,
              child: isDesktop
                  ? RepaintBoundary(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        decoration: BoxDecoration(
                          border: _isFocusHighlighted
                              ? Border.all(
                                  color: Theme.of(context).colorScheme.primary,
                                  width: 2.5,
                                )
                              : null,
                        ),
                        child: _buildFramedHero(
                          heroHeight,
                          isDesktop: isDesktop || isTv,
                        ),
                      ),
                    )
                  : Padding(
                      padding: EdgeInsets.zero,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        decoration: BoxDecoration(
                          border: _isFocusHighlighted
                              ? Border.all(
                                  color: Theme.of(context).colorScheme.primary,
                                  width: 2.5,
                                )
                              : null,
                        ),
                        child: SizedBox(
                          height: heroHeight,
                          child: _buildCarouselStack(
                            heroHeight,
                            isDesktop: isDesktop || isTv,
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Custom carousel with crossfade + scale transition
  // Entry: scale 0.8→1, opacity 0→1  |  Exit: scale 1→1.2, opacity 1→0  |  400ms
  // ---------------------------------------------------------------------------

  /// The hero, run to the window's edges, with a way through it at each side.
  ///
  /// The arrows keep their physical sides whatever the language: one on the
  /// left, one on the right, each pointing the way it moves the row.
  Widget _buildFramedHero(double height, {required bool isDesktop}) {
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          _buildCarouselStack(height, isDesktop: isDesktop),
          if (widget.movies.length > 1) ...[
            Positioned(
              left: 8,
              top: 0,
              bottom: 0,
              child: Center(
                child: _HeroEdgeArrow(
                  icon: Icons.chevron_left_rounded,
                  tooltip: MaterialLocalizations.of(context)
                      .previousPageTooltip,
                  onTap: _goToPreviousSlide,
                ),
              ),
            ),
            Positioned(
              right: 8,
              top: 0,
              bottom: 0,
              child: Center(
                child: _HeroEdgeArrow(
                  icon: Icons.chevron_right_rounded,
                  tooltip: MaterialLocalizations.of(context).nextPageTooltip,
                  onTap: _goToNextSlide,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCarouselStack(double height, {required bool isDesktop}) {
    // Update once with the current frame, never from an outgoing slide's
    // retained builder. Include any portrait status-bar band; without one
    // this conservative cutoff only stops a little later than necessary.
    _leadingParallaxExtent =
        widget.scrollController != null && widget.parallaxStartsAtScrollOrigin
        ? height + ArtworkStatusBarBand.heightOf(context)
        : null;
    final content = Stack(
      children: [
        // Previous slide (exiting) — only during transition
        if (_isTransitioning && _previousSlide != null)
          FadeTransition(
            opacity: ReverseAnimation(_transitionAnimation),
            child: _SlideZoom(
              progress: _transitionAnimation,
              start: 1,
              // The outgoing layer is decorative. It must not open the old
              // title or leave an invisible duplicate in keyboard/VoiceOver.
              child: ExcludeFocus(
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: _buildSlideForIndex(
                      height,
                      _previousSlide!,
                      isDesktop: isDesktop,
                    ),
                  ),
                ),
              ),
            ),
          ),

        // Current slide (entering or static)
        _isTransitioning
            ? FadeTransition(
                opacity: _transitionAnimation,
                child: _SlideZoom(
                  progress: _transitionAnimation,
                  start: 0.8,
                  child: _buildSlideForIndex(
                    height,
                    _currentSlide,
                    isDesktop: isDesktop,
                    slideKey: _settlingSlideKey,
                  ),
                ),
              )
            : _buildSlideForIndex(
                height,
                _currentSlide,
                isDesktop: isDesktop,
                slideKey: _settlingSlideKey,
              ),

        // Progress bar indicators
        if (widget.movies.length > 1)
          Positioned(
            bottom: 20,
            left: 0,
            right: 0,
            child: RepaintBoundary(child: _buildProgressIndicators()),
          ),
      ],
    );
    return Listener(
      onPointerDown: (event) {
        if (_pressedPointers.add(event.pointer) &&
            _pressedPointers.length == 1) {
          _syncAutoplay();
        }
      },
      onPointerUp: _releasePress,
      onPointerCancel: _releasePress,
      child: content,
    );
  }

  Widget _buildProgressIndicators() {
    return ValueListenableBuilder<int>(
      valueListenable: _currentIndexNotifier,
      builder: (context, currentIndex, _) {
        final total = widget.movies.length;
        final local = MaterialLocalizations.of(context);
        String position(int at) =>
            '${local.formatDecimal((at % total) + 1)} / ${local.formatDecimal(total)}';
        final value = position(currentIndex);
        Widget dot(int index) => _ProgressDot(
          key: ValueKey('hcd_$index'),
          isActive: currentIndex == index,
          fillController: _fillController,
          reduceMotion: _reducedMotion == true,
        );
        // A focus ring can resize this row on each tick. Reuse the dots
        // for the active selection without building a long compact rail.
        late final fullDots = List<Widget>.generate(
          total,
          dot,
          growable: false,
        );
        late final compactDot = dot(currentIndex);
        return Semantics(
          container: true,
          excludeSemantics: true,
          value: value,
          increasedValue: position(currentIndex + 1),
          decreasedValue: position(currentIndex - 1),
          onIncrease: _goToNextSlide,
          onDecrease: _goToPreviousSlide,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: LayoutBuilder(
              builder: (context, bounds) {
                // Unexpectedly long rails do not need an animation controller
                // for every offscreen title. Keep a single active timer.
                final compact =
                    _ProgressDotState.totalWidth(total) + 24 > bounds.maxWidth;
                return Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: compact
                      ? [
                          Flexible(
                            child: Text(
                              value,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                height: 1,
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                shadows: [
                                  Shadow(blurRadius: 4, color: Colors.black),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          compactDot,
                        ]
                      : fullDots,
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildSlideForIndex(
    double height,
    int index, {
    required bool isDesktop,
    Key? slideKey,
  }) {
    final movie = widget.movies[index];
    final artworkKey = _slideArtworkKeys.putIfAbsent(index, GlobalKey.new);
    final parallax = widget.scrollController != null;
    final context = this.context;
    final theme = Theme.of(context);
    final scaffoldColor = theme.scaffoldBackgroundColor;

    Widget buildSlide(BuildContext slideContext) => _buildSlideBase(
      context: slideContext,
      movie: movie,
      artworkKey: artworkKey,
      height: height,
      isDesktop: isDesktop,
      parallax: parallax,
      scaffoldColor: scaffoldColor,
      theme: theme,
    );

    final slide = CardsWrapper(
      key: slideKey,
      scaleFactor: 1.0,
      onTap: () {
        if (widget.onTap != null) {
          widget.onTap!(movie);
        } else {
          _navigateToDetails(context, movie);
        }
      },
      borderRadius: BorderRadius.zero,
      child: parallax
          ? RepaintBoundary(child: Builder(builder: buildSlide))
          : buildSlide(context),
    );
    // The current hero and the immediately adjacent selection are useful
    // warm candidates; don't prefetch the whole carousel as it loads.
    final movies = widget.movies;
    return NativeDetailsWarmup(
      item: movie,
      group: (movies, index),
      nearbyItems: () => [
        if (index == _currentSlide && movies.length > 1)
          movies[(index + 1) % movies.length],
      ],
      child: slide,
    );
  }

  void _navigateToDetails(BuildContext context, MultimediaItem item) {
    item.openDetails(context);
  }

  Widget _buildSlideBase({
    required BuildContext context,
    required MultimediaItem movie,
    required Key artworkKey,
    required double height,
    required bool isDesktop,
    required bool parallax,
    required Color scaffoldColor,
    required ThemeData theme,
  }) {
    final cinematic =
        widget.cinematicAnimeDetails && supportsCinematicAnimeArtwork(movie);
    // Home's wide Hero remains banner-first, even on a portrait phone.
    // The optional mode uses only catalogue-proven artwork, so an unavailable
    // banner can fall back to a catalogue poster but never start an external
    // picture search or use another widget's cached AniList/AniZip result.
    final nativeUrls = cinematic
        ? <String>{
            for (final candidate in animeCinematicNativeArtworkCandidates(
              movie,
              portrait: false,
            ))
              candidate.isPoster
                  ? candidate.url
                  : storyblokAtStoredWidth(
                      candidate.url,
                      maxWidth: storyblokBannerWidth,
                    ),
          }.toList(growable: false)
        : const <String>[];
    // Keep the original non-cinematic picture choice unchanged.
    final banner = movie.bannerUrl?.trim();
    final poster = movie.posterImageUrl.trim();
    final imageUrl = banner == null || banner.isEmpty
        ? poster
        : storyblokAtStoredWidth(banner, maxWidth: storyblokBannerWidth);

    // The details-page banner is painted directly into its frame with no
    // vertical overdraw. Keep the portrait-phone hero identical so the same
    // banner has the same crop/scale on Home and Details. Retain the existing
    // bleed elsewhere for the desktop/landscape parallax treatment.
    final size = MediaQuery.sizeOf(context);
    final isPortraitPhone =
        !isDesktop &&
        ResponsiveBreakpoints.isHandset(context) &&
        size.height > size.width;
    final bleed = isPortraitPhone ? 0.0 : 60.0;

    // The layers themselves do not change when the parent scrolls. Keeping
    // these widget instances avoids rebuilding providers and rich text on
    // every offset; inherited changes still run the outer build normally.
    final artwork = ArtworkDecode(
      key: artworkKey,
      paintedWidth: size.width,
      sizeHighQualityToDisplay: true,
      builder: (BuildContext context, int? decodeWidth) {
        Widget blank() =>
            Container(color: theme.colorScheme.surfaceContainerHighest);
        // The caption owns the title. Rendering a second copy inside the
        // missing-art placeholder overlaps it on a narrow portrait phone.
        Widget missing() => DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                theme.colorScheme.surfaceContainerHighest,
                theme.colorScheme.surface,
              ],
            ),
          ),
        );
        Widget directFallback(
          String url,
          Widget Function() onFailure, {
          bool nativeOnly = false,
        }) => OctoImage(
          key: ValueKey<String>(
            nativeOnly ? 'hero-native-artwork:$url' : 'hero-fallback-$url',
          ),
          image:
              !kIsWeb &&
                      defaultTargetPlatform != TargetPlatform.windows &&
                      decodeWidth != null
                  ? (nativeOnly
                        ? QueuedPosterImageProvider.quietPosterDisk(url)
                        : QueuedPosterImageProvider.posterDiskWithProgress(url))
                  : CachedNetworkImageProvider(
                      url,
                      cacheManager: posterCacheManager,
                    ),
          fit: BoxFit.cover,
          memCacheWidth: decodeWidth,
          filterQuality: FilterQuality.medium,
          fadeInDuration: const Duration(milliseconds: 120),
          fadeOutDuration: Duration.zero,
          placeholderBuilder: (_) => blank(),
          errorBuilder: (_, _, _) => onFailure(),
        );
        if (cinematic) {
          return ValueListenableBuilder<bool>(
            valueListenable: malArtworkUnreachable,
            builder: (_, malBlocked, _) {
              Widget nativeAt(int index) {
                while (index < nativeUrls.length) {
                  final url = nativeUrls[index++];
                  if (malBlocked && isMalArtworkUrl(url)) continue;
                  final next = index;
                  return directFallback(
                    url,
                    () => nativeAt(next),
                    nativeOnly: true,
                  );
                }
                return missing();
              }

              return nativeAt(0);
            },
          );
        }
        return FallbackPosterImage(
          imageUrl: imageUrl,
          // Static hero placeholders already use this native path in Details.
          quietNativeDisk: true,
          preferBanner: true,
          malId: movie.artworkLookupMalId,
          title: movie.artworkLookupTitle,
          fit: BoxFit.cover,
          memCacheWidth: decodeWidth,
          filterQuality: FilterQuality.medium,
          placeholder: (_) => blank(),
          errorWidget: (_) =>
              poster.isEmpty || poster == imageUrl || poster == banner
                  ? missing()
                  : directFallback(poster, missing),
        );
      },
    );
    final gradient = Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDesktop
              ? [
                  Colors.black.withValues(alpha: 0.2),
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.45),
                  Colors.black.withValues(alpha: 0.75),
                ]
              : [
                  Colors.black.withValues(alpha: 0.3),
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.4),
                  Colors.black.withValues(alpha: 0.8),
                ],
          stops: isDesktop
              ? const [0.0, 0.35, 0.75, 1.0]
              : const [0.0, 0.4, 0.6, 1.0],
        ),
      ),
    );
    final feather = Positioned(
      bottom: -1,
      left: 0,
      right: 0,
      height: 120,
      child: IgnorePointer(
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                scaffoldColor.withValues(alpha: 0.0),
                scaffoldColor.withValues(alpha: 0.15),
                scaffoldColor.withValues(alpha: 0.45),
                scaffoldColor.withValues(alpha: 0.8),
                scaffoldColor,
              ],
              stops: const [0.0, 0.5, 0.75, 0.9, 1.0],
            ),
          ),
        ),
      ),
    );
    final content = _buildCarouselContent(
      height: height,
      isDesktop: isDesktop,
      movie: movie,
      theme: theme,
      context: context,
      cinematic: cinematic,
    );

    // Keep the art edge to edge, but never place the title or actions in
    // a landscape display cutout. The normal design margins remain intact.
    final safe = MediaQuery.paddingOf(context);
    // Keep an 8dp gap beside each desktop navigation target.
    final captionInset = isDesktop && widget.movies.length > 1 ? 64.0 : 24.0;
    // The title takes the former genre slot, without covering the progress
    // dots or the readable counter used when the full rail doesn't fit.
    var captionBottom = 48.0;
    if (cinematic && !isDesktop) {
      final compactCounter =
          widget.movies.length > 1 &&
          _ProgressDotState.totalWidth(widget.movies.length) + 24 > size.width;
      captionBottom = compactCounter
          ? math.max(30.0, 26.0 + MediaQuery.textScalerOf(context).scale(11))
          : 30.0;
    }

    final backdrop = Stack(fit: StackFit.expand, children: [artwork, gradient]);
    // The two opposing inset changes used to relayout the stack at every
    // scroll tick without resizing the backdrop. Keep the same bleed and
    // translate it in paint instead. The feather remains fixed to the frame.
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: -bleed,
            bottom: -bleed,
            left: 0,
            right: 0,
            child: parallax
                ? ValueListenableBuilder<int>(
                    valueListenable: _parallaxRevision,
                    child: backdrop,
                    // Read the real offset, not an old notification value.
                    // If a larger frame is revealed during resize,
                    // its first rebuilt paint is correct without waiting
                    // for even one more scroll/visibility notification.
                    builder: (context, _, child) =>
                        Transform.translate(
                          offset: Offset(0, _actualScrollOffset * 0.1),
                          child: child,
                        ),
                  )
                : backdrop,
          ),
          feather,
          Positioned(
            left: safe.left + captionInset,
            right: safe.right + captionInset,
            bottom: captionBottom,
            child: parallax
                ? ValueListenableBuilder<int>(
                    valueListenable: _parallaxRevision,
                    child: content,
                    builder: (context, _, child) {
                      final scrollOffset = _actualScrollOffset;
                      final opacity = (1.0 - (scrollOffset / (height * 0.5)))
                          .clamp(0.0, 1.0);
                      // A zero-opacity caption must not accept taps or focus.
                      final hidden = opacity <= 0;
                      return Transform.translate(
                        offset: Offset(0, -scrollOffset * 0.2),
                        child: ExcludeFocus(
                          excluding: hidden,
                          child: IgnorePointer(
                            ignoring: hidden,
                            child: opacity >= 0.999
                                ? child
                                : Opacity(opacity: opacity, child: child),
                          ),
                        ),
                      );
                    },
                  )
                : content,
          ),
        ],
      ),
    );
  }

  Widget _buildCarouselContent({
    required double height,
    required bool isDesktop,
    required MultimediaItem movie,
    required ThemeData theme,
    required BuildContext context,
    required bool cinematic,
  }) {
    final logoUrl = movie.logoUrl?.trim();
    final name = catalogDisplayTitle(context, movie).trim();
    final fallback = name.isEmpty ? movie.artworkLookupTitle.trim() : name;
    final title = fallback.isEmpty
        ? AppLocalizations.of(context)!.unknown
        : fallback;
    final genres =
        movie.tags
            ?.map((tag) => tag.trim())
            .where((tag) => tag.isNotEmpty)
            .toSet()
            .join(' • ') ??
        '';
    final size = MediaQuery.sizeOf(context);
    final compactLandscape =
        context.isHandsetLandscape ||
        (context.isDesktopLandscape && size.height < 560);
    final hasLogo = logoUrl != null && logoUrl.isNotEmpty;
    final cinematicLogoHeight = cinematic
        ? math.min(
            height * 0.4,
            compactLandscape ? 72.0 : (isDesktop ? 120.0 : 84.0),
          )
        : 0.0;
    final cinematicTitleHeight = cinematic
        ? math.max(
            MediaQuery.textScalerOf(context).scale(
              _titleFontSize(isDesktop, compactLandscape),
            ) * 1.2,
            cinematicLogoHeight,
          ) + LayoutConstants.spacingXs
        : 0.0;
    final synopsis = isDesktop ? movie.description?.trim() ?? '' : '';
    int synopsisLines = 0;
    if (synopsis.isNotEmpty) {
      // The title and Play must survive short windows and large text. Budget
      // any remaining room for the optional summary rather than clipping
      // the start of the stack behind the artwork edge.
      final scaler = MediaQuery.textScalerOf(context);
      final titleHeight = cinematic
          ? cinematicTitleHeight
          : hasLogo
          ? compactLandscape
                ? 88 + LayoutConstants.spacingSm
                : 140 + LayoutConstants.spacingLg
          : scaler.scale(compactLandscape ? 18 : 26) * 1.2 +
                LayoutConstants.spacingXs;
      final genreHeight = genres.isEmpty
          ? 0
          : scaler.scale(theme.textTheme.labelSmall?.fontSize ?? 11) * 1.6;
      final playHeight = 24 + math.max(22, scaler.scale(15) * 1.6);
      final available =
          height -
          MediaQuery.paddingOf(context).top -
          48 -
          titleHeight -
          genreHeight -
          14 -
          20 -
          playHeight -
          12;
      final line =
          scaler.scale(theme.textTheme.bodyMedium?.fontSize ?? 14) * 1.5;
      synopsisLines = (available / line).floor().clamp(0, 3);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: isDesktop
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        if (cinematic)
          HomeHeroCinematicTitle(
            item: movie,
            title: title,
            height: cinematicTitleHeight,
            logoHeight: cinematicLogoHeight,
            maxLogoWidth: compactLandscape ? 220 : (isDesktop ? 360 : 300),
            alignment: isDesktop
                ? AlignmentDirectional.bottomStart
                : Alignment.bottomCenter,
            fallback: _buildTitleFallback(
              context,
              title,
              isDesktop: isDesktop,
              compactLandscape: compactLandscape,
            ),
          )
        else if (hasLogo)
          Padding(
            padding: EdgeInsets.only(
              bottom: compactLandscape
                  ? LayoutConstants.spacingSm
                  : LayoutConstants.spacingLg,
            ),
            child: _buildLogo(
              logoUrl,
              title,
              isDesktop: isDesktop,
              compactLandscape: compactLandscape,
            ),
          )
        else
          _buildTitleFallback(
            context,
            title,
            isDesktop: isDesktop,
            compactLandscape: compactLandscape,
          ),
        if (!cinematic && genres.isNotEmpty)
          // Under the name and on the same edge as it. Pinned left to right
          // in a box the width of the window, the line ran to the far side
          // of the screen from the title it belongs to.
          SizedBox(
            width: double.infinity,
            child: Directionality(
              textDirection: Directionality.of(context),
              child: Text(
                genres,
                textAlign: isDesktop ? TextAlign.start : TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: Colors.white.withValues(alpha: 0.7),
                ),
              ),
            ),
          ),
        if (isDesktop) ...[
          if (synopsisLines > 0) ...[
            const SizedBox(height: 14),
            // Enough of the story to decide by, held to a readable measure.
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Text(
                synopsis,
                textDirection: catalogTextDirection(
                  synopsis,
                  fallback: Directionality.of(context),
                ),
                textAlign: Directionality.of(context) == TextDirection.rtl
                    ? TextAlign.right
                    : TextAlign.left,
                maxLines: synopsisLines,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: Colors.white.withValues(alpha: 0.82),
                  height: 1.5,
                ),
              ),
            ),
          ],
          const SizedBox(height: 20),
          Builder(
            builder: (context) =>
                _buildHeroActions(context, movie, theme, title),
          ),
        ],
      ],
    );
  }

  /// Start watching, keep for later, and what it scores.
  Widget _buildHeroActions(
    BuildContext context,
    MultimediaItem movie,
    ThemeData theme,
    String title,
  ) {
    final l10n = AppLocalizations.of(context)!;
    final malMean = AnimeDetailsRatings.fromItem(movie).malMean;
    return Wrap(
      spacing: 14,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // White, and the only filled thing on the artwork: it is what the
        // banner is advertising.
        Semantics(
          container: true,
          button: true,
          label: title,
          child: Material(
            color: const Color(0xFFF2F3F5),
            borderRadius: BorderRadius.circular(24),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => CardFlight.run(
                context
                        .findAncestorStateOfType<State<CardsWrapper>>()
                        ?.context ??
                    context,
                () => _startWatching(context, movie),
                identity: movie.url,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 12,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.play_arrow_rounded,
                      size: 22,
                      color: Color(0xFF101114),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.play,
                      style: const TextStyle(
                        color: Color(0xFF101114),
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (malMean != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'MAL',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: Colors.white.withValues(alpha: 0.7),
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                malMean.toStringAsFixed(malMean >= 10 ? 0 : 1),
                style: theme.textTheme.titleSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
      ],
    );
  }

  void _startWatching(BuildContext context, MultimediaItem movie) {
    final play = widget.onPlay ?? widget.onTap;
    if (play != null) {
      play(movie);
      return;
    }
    // Straight into the episode, rather than the page about it: the button
    // says watching, so it should not stop at a description.
    movie.openDetails(context, autoPlay: true);
  }

  Widget _buildLogo(
    String logoUrl,
    String title, {
    bool isDesktop = false,
    bool compactLandscape = false,
  }) {
    final logoHeight = compactLandscape ? 88.0 : 140.0;
    final logoWidth = compactLandscape ? 220.0 : 300.0;
    final path = Uri.tryParse(logoUrl)?.path.toLowerCase();
    if (path?.endsWith('.svg') == true) {
      return SvgPicture.network(
        logoUrl,
        height: logoHeight,
        width: logoWidth,
        fit: BoxFit.contain,
        placeholderBuilder: (context) =>
            SizedBox(height: logoHeight, width: logoWidth),
        errorBuilder: (context, error, stackTrace) => _buildTitleFallback(
          context,
          title,
          isDesktop: isDesktop,
          compactLandscape: compactLandscape,
        ),
      );
    }
    return ArtworkDecode(
      paintedWidth: logoWidth,
      // The finite contain-fit logo already has display-width headroom in
      // High; avoid decoding the full raster on smaller native displays.
      sizeHighQualityToDisplay: !kIsWeb,
      builder: (BuildContext context, int? decodeWidth) => OctoImage(
        image: !kIsWeb && defaultTargetPlatform != TargetPlatform.windows && decodeWidth != null
            ? QueuedPosterImageProvider.defaultCacheDisk(logoUrl)
            : CachedNetworkImageProvider(logoUrl),
        height: logoHeight,
        width: logoWidth,
        memCacheWidth: decodeWidth,
        fit: BoxFit.contain,
        alignment: Alignment.bottomCenter,
        placeholderBuilder: (context) =>
            SizedBox(height: logoHeight, width: logoWidth),
        errorBuilder: (context, error, stackTrace) => _buildTitleFallback(
          context,
          title,
          isDesktop: isDesktop,
          compactLandscape: compactLandscape,
        ),
      ),
    );
  }

  Widget _buildTitleFallback(
    BuildContext context,
    String title, {
    bool isDesktop = false,
    bool compactLandscape = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: LayoutConstants.spacingXs),
      child: Text(
        title,
        textDirection: catalogTextDirection(
          title,
          fallback: Directionality.of(context),
        ),
        textAlign: isDesktop ? TextAlign.left : TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: Colors.white,
          fontSize: _titleFontSize(isDesktop, compactLandscape),
          // Match MultimediaCard title typography: use the app's default
          // font face with the same semibold weight and line height.
          fontWeight: FontWeight.w600,
          height: 1.2,
          shadows: [Shadow(color: Colors.black, blurRadius: 10)],
        ),
      ),
    );
  }
}

double _titleFontSize(bool isDesktop, bool compactLandscape) =>
    compactLandscape ? 18 : (isDesktop ? 26 : 19);

/// The two posters scale as they crossfade, but their contents rarely change.
/// Retain the slide in the transform layer itself, only during the transition.
class _SlideZoom extends SingleChildRenderObjectWidget {
  const _SlideZoom({
    required this.progress,
    required this.start,
    required super.child,
  });

  final Animation<double> progress;
  final double start;

  @override
  _RenderSlideZoom createRenderObject(BuildContext context) =>
      _RenderSlideZoom(progress, start);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSlideZoom renderObject,
  ) => renderObject.update(progress, start);
}

class _RenderSlideZoom extends RenderProxyBox {
  _RenderSlideZoom(this._progress, this._start);

  Animation<double> _progress;
  double _start;
  double _scale = 1;
  Matrix4? _matrix;

  void update(Animation<double> progress, double start) {
    if (_progress == progress && _start == start) return;
    if (attached) _progress.removeListener(_tick);
    _progress = progress;
    _start = start;
    if (attached) _progress.addListener(_tick);
    _tick();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _progress.addListener(_tick);
    _tick();
  }

  @override
  void detach() {
    _progress.removeListener(_tick);
    super.detach();
  }

  // At the exact endpoints a full-size slide needs no transform layer.
  @override
  bool get isRepaintBoundary => _scale != 1;

  void _tick() {
    final scale = _start + 0.2 * _progress.value;
    if (scale == _scale) return;
    final wasScaled = isRepaintBoundary;
    _scale = scale;
    _matrix = null;
    if (wasScaled != isRepaintBoundary) markNeedsCompositingBitsUpdate();
    markNeedsCompositedLayerUpdate();
    markNeedsSemanticsUpdate();
  }

  @override
  void performLayout() {
    super.performLayout();
    _matrix = null;
  }

  // Use one centered matrix for compositing, hit tests and semantics.
  Matrix4 get _transform => _matrix ??= _centeredScale();

  Matrix4 _centeredScale() {
    final center = size.center(Offset.zero);
    return Matrix4.translationValues(center.dx, center.dy, 0)
      ..scaleByDouble(_scale, _scale, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
  }

  @override
  TransformLayer updateCompositedLayer({required TransformLayer? oldLayer}) =>
      (oldLayer ?? TransformLayer())..transform = _transform;

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.multiply(_transform);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: _transform,
        position: position,
        hitTest: (result, point) =>
            super.hitTestChildren(result, position: point),
      );
}

/// A single progress dot whose width animates with spring physics.
///
/// When [isActive] toggles the dot springs between inactive (11 px) and active
/// (35 px) width. The active dot also renders a fill bar driven by
/// [fillController] that grows from 0 % → 100 % over the auto-advance interval.
///
/// Each dot's width spring drives its [AnimatedBuilder]. Only the active
/// dot has a fill painter, which listens to [fillController] independently
/// so advancing the fill does not rebuild the dots.
class _ProgressDot extends StatefulWidget {
  final bool isActive;
  final AnimationController fillController;
  final bool reduceMotion;

  const _ProgressDot({
    super.key,
    required this.isActive,
    required this.fillController,
    required this.reduceMotion,
  });

  @override
  State<_ProgressDot> createState() => _ProgressDotState();
}

class _ProgressDotState extends State<_ProgressDot>
    with SingleTickerProviderStateMixin {
  static const double _activeWidth = 35.0;
  static const double _inactiveWidth = 11.0;
  static const double _height = 4.0;
  static const double _margin = 3.0;
  static double totalWidth(int count) =>
      _activeWidth + (count - 1) * _inactiveWidth + count * _margin * 2;

  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this);
    _controller.value = widget.isActive ? 1.0 : 0.0;
  }

  @override
  void didUpdateWidget(_ProgressDot old) {
    super.didUpdateWidget(old);
    if (widget.reduceMotion) {
      _controller.value = widget.isActive ? 1 : 0;
    } else if (widget.isActive != old.isActive) {
      _animateToTarget();
    }
  }

  void _animateToTarget() {
    _controller.animateWith(
      SpringSimulation(
        const SpringDescription(mass: 1, stiffness: 300, damping: 30),
        _controller.value,
        widget.isActive ? 1.0 : 0.0,
        0,
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const radius = BorderRadius.all(Radius.circular(2));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _margin),
      child: AnimatedBuilder(
        animation: _controller,
        // The spring changes only the width. Keep the active fill's
        // painter and listener attached while its clip follows the box.
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            color: Colors.white.withValues(alpha: widget.isActive ? 0.3 : 0.2),
          ),
          child: widget.isActive
              ? ClipRRect(
                  borderRadius: radius,
                  child: CustomPaint(
                    painter: _ProgressDotFill(widget.fillController),
                  ),
                )
              : null,
        ),
        builder: (context, child) {
          final t = _controller.value;
          final width = _inactiveWidth + (_activeWidth - _inactiveWidth) * t;
          return SizedBox(width: width, height: _height, child: child);
        },
      ),
    );
  }
}

/// The dot's outer width can still animate on slide changes; its continuing
/// fill only changes pixels, not the size or layout of any child.
class _ProgressDotFill extends CustomPainter {
  _ProgressDotFill(this.progress) : super(repaint: progress);

  final Animation<double> progress;
  static final _paint = Paint()..color = Colors.white.withValues(alpha: 0.9);

  @override
  void paint(Canvas canvas, Size size) {
    final width = math.min(
      size.width,
      _ProgressDotState._activeWidth * progress.value,
    );
    canvas.drawRect(Rect.fromLTWH(0, 0, width, size.height), _paint);
  }

  @override
  bool shouldRepaint(_ProgressDotFill oldDelegate) =>
      oldDelegate.progress != progress;
}

/// One of the two ways through the hero, at the edge of the artwork.
class _HeroEdgeArrow extends StatelessWidget {
  const _HeroEdgeArrow({
    required this.icon,
    required this.onTap,
    required this.tooltip,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      iconSize: 30,
      style: IconButton.styleFrom(
        fixedSize: const Size.square(46),
        padding: EdgeInsets.zero,
        foregroundColor: Colors.white.withValues(alpha: 0.85),
        shape: const CircleBorder(),
      ),
      // Each arrow points at its physical edge even on an Arabic page.
      icon: Icon(icon, textDirection: TextDirection.ltr),
    );
  }
}
