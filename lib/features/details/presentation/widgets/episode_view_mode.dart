/// How the episode list is laid out, and the control that switches it.
///
/// The same episodes read three ways: a column to scan titles and summaries,
/// one row to flick along, or a wall of cards to see the artwork. Which one
/// suits depends on whether a viewer is picking up where they left off or
/// looking for a particular episode, so it is theirs to choose.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/storage/storage_service.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/apple_liquid_glass.dart';
import 'details_hero_actions.dart';

enum EpisodeViewMode { list, rail, grid }

/// One preference for every desktop episode list, including its loading
/// placeholders. Restoring it synchronously avoids a list-to-grid flash.
final episodeViewModeProvider =
    NotifierProvider<EpisodeViewModeNotifier, EpisodeViewMode>(
      EpisodeViewModeNotifier.new,
    );

class EpisodeViewModeNotifier extends Notifier<EpisodeViewMode> {
  static const storageKey = 'desktop_episode_view_mode';

  Future<void> _writes = Future<void>.value();

  @override
  EpisodeViewMode build() {
    try {
      final saved = ref.watch(storageServiceProvider).getString(storageKey);
      return switch (saved) {
        'rail' => EpisodeViewMode.rail,
        'grid' => EpisodeViewMode.grid,
        _ => EpisodeViewMode.list,
      };
    } catch (_) {
      // An unavailable or malformed preference cannot block the episode list.
      return EpisodeViewMode.list;
    }
  }

  void select(EpisodeViewMode mode) {
    if (mode == state) return;
    state = mode;
    final storage = ref.read(storageServiceProvider);
    // Keep rapid taps in order even if the first disk write is still pending.
    _writes = _writes.then((_) async {
      try {
        await storage.setString(storageKey, mode.name);
      } catch (_) {
        // The layout remains usable for this session after a storage failure.
      }
    });
    unawaited(_writes);
  }
}

/// Three glyphs in a capsule, the chosen one filled.
class EpisodeViewModeToggle extends ConsumerWidget {
  const EpisodeViewModeToggle({super.key, this.height = 38});

  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;
    final mode = ref.watch(episodeViewModeProvider);

    return AppleLiquidGlassSurface(
      borderRadius: BorderRadius.circular(height / 2),
      // This sits on the page, not over artwork. Keep the dark capsule
      // for dark themes, but give light-theme glyphs their raised light
      // surface instead of laying dark ink over black glass.
      // A flat background needs no per-frame blur.
      fallbackBlur: false,
      fallbackColor: colors.brightness == Brightness.light
          ? colors.surfaceContainerHigh
          : kDetailsHeroGlassFallback,
      fallbackBorder: BorderSide(
        color: colors.onSurfaceVariant.withValues(alpha: 0.12),
      ),
      child: SizedBox(
        height: height,
        // The three follow the app's language, so in Arabic the list —
        // the one to reach for first — is the one nearest the edge the
        // eye starts from.
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ModeButton(
              mode: EpisodeViewMode.list,
              current: mode,
              icon: Icons.view_list_rounded,
              size: height,
              tooltip: appText(context, english: 'List', arabic: 'قائمة'),
            ),
            _ModeButton(
              mode: EpisodeViewMode.rail,
              current: mode,
              icon: Icons.view_carousel_rounded,
              size: height,
              tooltip: appText(context, english: 'Row', arabic: 'صف'),
            ),
            _ModeButton(
              mode: EpisodeViewMode.grid,
              current: mode,
              icon: Icons.grid_view_rounded,
              size: height,
              tooltip: appText(context, english: 'Grid', arabic: 'شبكة'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModeButton extends ConsumerWidget {
  const _ModeButton({
    required this.mode,
    required this.current,
    required this.icon,
    required this.size,
    required this.tooltip,
  });

  final EpisodeViewMode mode;
  final EpisodeViewMode current;
  final IconData icon;
  final double size;
  final String tooltip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;
    final selected = mode == current;

    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        selected: selected,
        label: tooltip,
        child: Material(
          // The chosen one is filled rather than merely brighter: three
          // glyphs of the same colour gave no answer to which was on.
          color: selected ? colors.onSurface : Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () =>
                ref.read(episodeViewModeProvider.notifier).select(mode),
            child: SizedBox.square(
              dimension: size,
              child: Icon(
                icon,
                size: 18,
                color: selected ? colors.surface : colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
