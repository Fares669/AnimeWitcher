import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:animewitcher/shared/widgets/glass_dialog.dart';

import 'details_seasons_bar.dart';

/// Asks how the seasons bar on an anime's page should look, with a drawing
/// of each style.
///
/// On the first launch [firstRun] is set and a choice has to be made; from
/// settings the dialog can be closed without changing anything.
Future<void> showSeasonsBarStylePicker(
  BuildContext context,
  WidgetRef ref, {
  bool firstRun = false,
}) {
  var selected = ref.read(seasonsBarStyleProvider);

  return showGlassPreferencePicker(
    context: context,
    firstRun: firstRun,
    maxWidth: 620,
    scrollable: true,
    title: 'شكل شريط المواسم',
    description: 'يظهر فوق الحلقات للتنقل بين المواسم والأفلام. يمكنك تغييره لاحقًا من الإعدادات.',
    onConfirm: () =>
        ref.read(seasonsBarStyleProvider.notifier).select(selected),
    buildChoices: (setState, width) {
      // The glass picker passes its requested width; the dialog still needs
      // room for its insets. Flex shares the *actual* width between columns.
      final sideBySide = width >= 504;
      Widget choice(SeasonsBarStyle style) => _StyleCard(
        style: style,
        selected: style == selected,
        onTap: () => setState(() => selected = style),
      );
      return Flex(
        direction: sideBySide ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: sideBySide
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          for (final style in SeasonsBarStyle.values)
            if (sideBySide) Expanded(child: choice(style)) else choice(style),
        ],
      );
    },
  );
}

class _StyleCard extends StatelessWidget {
  const _StyleCard({
    required this.style,
    required this.selected,
    required this.onTap,
  });

  final SeasonsBarStyle style;

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      selected: selected,
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 150),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected
                    ? colors.primary
                    : colors.outlineVariant.withValues(alpha: 0.5),
                width: selected ? 2 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: ColoredBox(
                    color: const Color(0xFF141412),
                    child: SizedBox(
                      height: 84,
                      child: Center(
                        // This is a thumbnail, not three additional actions.
                        // The real choice label below follows the user's text size.
                        child: ExcludeSemantics(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: MediaQuery.withNoTextScaling(
                              child: SeasonsBarStylePreview(
                                style: style,
                                accent: colors.primary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        style.label(),
                        style: Theme.of(context).textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (selected)
                      Icon(
                        Icons.check_circle_rounded,
                        size: 18,
                        color: colors.primary,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A miniature of the bar in [style], three seasons long.
class SeasonsBarStylePreview extends StatelessWidget {
  const SeasonsBarStylePreview({
    super.key,
    required this.style,
    required this.accent,
  });

  final SeasonsBarStyle style;
  final Color accent;

  static const _art = <Color>[
    Color(0xFF7A2A22),
    Color(0xFF3C3489),
    Color(0xFF085041),
  ];
  static const _labels = <String>['الموسم 1', 'الموسم 2', 'اوفا'];

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            switch (style) {
              SeasonsBarStyle.cards => Container(
                width: 64,
                height: 44,
                decoration: BoxDecoration(
                  color: _art[i],
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: i == 0 ? accent : Colors.transparent,
                    width: 1.5,
                  ),
                ),
                alignment: AlignmentDirectional.bottomStart,
                padding: const EdgeInsets.all(4),
                child: Text(
                  _labels[i],
                  style: TextStyle(
                    color: i == 0 ? accent : Colors.white,
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              SeasonsBarStyle.pills => Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: i == 0 ? accent : const Color(0xFF2C2C2A),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  _labels[i],
                  style: TextStyle(
                    color: i == 0 ? Colors.black : Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            },
          ],
        ],
      ),
    );
  }
}
