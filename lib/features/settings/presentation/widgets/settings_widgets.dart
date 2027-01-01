import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/utils/layout_constants.dart';

import 'package:animewitcher/core/utils/localized_text.dart';

/// A run of settings under a quiet heading, each setting a rounded tile of
/// its own with a little space between them.
///
/// The tiles carry their controls on the row — a switch, a value, a row of
/// choices underneath — so most settings change where they are read rather
/// than behind a dialog.
class SettingsGroup extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const SettingsGroup({super.key, required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: LayoutConstants.spacingMd,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [if (title.isNotEmpty) SettingsHeading(title), ...children],
      ),
    );
  }
}

class SettingsHeading extends StatelessWidget {
  const SettingsHeading(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      4,
      LayoutConstants.spacingLg,
      4,
      LayoutConstants.spacingSm,
    ),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

/// The colour of a settings tile: a step up from the page, taken from the
/// theme so each theme draws its own.
Color settingsTileColor(ColorScheme colors) =>
    Color.alphaBlend(colors.onSurface.withValues(alpha: 0.06), colors.surface);

/// A row of pill choices under a setting, one of them chosen — for settings
/// with a handful of values, picked where they are read.
class SettingsChoices<T> extends StatelessWidget {
  const SettingsChoices({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onSelected,
    this.enabled = true,
    this.swatch,
  }) : _onboarding = false,
       _appearance = false;

  /// Appearance choices need visible selection and readable labels even in
  /// narrow panes, without changing ordinary settings or onboarding chips.
  const SettingsChoices.appearance({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onSelected,
    required Color Function(T value) this.swatch,
  }) : _onboarding = false,
       _appearance = true,
       enabled = true;

  /// The same selector with the higher-contrast palette of first-run setup.
  const SettingsChoices.onboarding({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onSelected,
    this.enabled = true,
    this.swatch,
  }) : _onboarding = true,
       _appearance = false;

  final bool _onboarding;
  final bool _appearance;
  final bool enabled;
  final List<T> values;
  final T selected;
  final String Function(T value) label;
  final ValueChanged<T> onSelected;

  /// A colour shown as a dot before each choice's name, as the themes have.
  final Color Function(T value)? swatch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final swatchBorder = _onboarding
        ? Colors.white38
        : colors.onSurface.withValues(alpha: 0.35);
    final background = _onboarding
        ? const Color(0xFF232322)
        : colors.onSurface.withValues(alpha: 0.08);
    final selectedLabel = _onboarding ? Colors.black : colors.onPrimary;
    final labelColor = _onboarding ? Colors.white : colors.onSurface;
    final padding = _onboarding
        ? const EdgeInsets.symmetric(horizontal: 8, vertical: 6)
        : const EdgeInsets.symmetric(horizontal: 6, vertical: 4);
    const swatchSlot = 20.0;
    const appearanceLabelPadding = EdgeInsets.symmetric(horizontal: 6);
    Widget choices({double? labelWidth}) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final value in values)
          ChoiceChip(
            avatar: _swatch(value, swatchBorder),
            avatarBoxConstraints: _appearance
                ? const BoxConstraints.tightFor(
                    width: swatchSlot,
                    height: swatchSlot,
                  )
                : null,
            label: labelWidth == null
                ? Text(label(value))
                : ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: labelWidth),
                    child: Builder(
                      builder: (context) => DefaultTextStyle(
                        // Preserve the chip's own selected/unselected colours
                        // but let the label wrap instead of fading at one line.
                        style: DefaultTextStyle.of(context).style,
                        child: Text(label(value)),
                      ),
                    ),
                  ),
            labelPadding: _appearance ? appearanceLabelPadding : null,
            materialTapTargetSize: _appearance
                ? MaterialTapTargetSize.padded
                : null,
            visualDensity: _appearance ? VisualDensity.standard : null,
            selected: value == selected,
            onSelected: enabled ? (_) => onSelected(value) : null,
            showCheckmark: false,
            backgroundColor: background,
            selectedColor: colors.primary,
            labelStyle: TextStyle(
              color: value == selected ? selectedLabel : labelColor,
              fontFamily: _onboarding
                  ? null
                  : theme.textTheme.labelLarge?.fontFamily,
              fontWeight: FontWeight.w700,
            ),
            side: BorderSide.none,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(99),
            ),
            padding: padding,
          ),
      ],
    );
    if (!_appearance) return choices();
    return LayoutBuilder(
      builder: (context, bounds) {
        // RawChip measures its label before reserving room for the swatch
        // and padding. Fit both measurements to the actual text area so a
        // newly wrapped label grows the chip rather than getting clipped.
        final labelWidth =
            bounds.maxWidth -
            swatchSlot -
            padding.horizontal -
            appearanceLabelPadding.horizontal;
        return choices(labelWidth: math.max(0.0, labelWidth));
      },
    );
  }

  Widget? _swatch(T value, Color border) {
    final color = swatch?.call(value);
    if (color == null) return null;
    final marked = _appearance && value == selected;
    final size = _appearance ? 18.0 : 16.0;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: border),
      ),
      alignment: marked ? Alignment.center : null,
      child: marked
          ? Icon(
              Icons.check_rounded,
              size: 12,
              // Use the higher contrast on the swatch itself, not the pill.
              color: color.computeLuminance() > 0.179
                  ? Colors.black
                  : Colors.white,
            )
          : null,
    );
  }
}

class SettingsTile extends StatefulWidget {
  final IconData icon;
  final Widget? leading;
  final String title;
  final String? subtitle;

  /// Optional visual formatting of [subtitle], with the original wording
  /// retained for assistive technology and value-pill placement.
  final String? displaySubtitle;
  final TextDirection? subtitleDirection;

  /// Keeps explanatory text under the title, even when it is short enough to
  /// otherwise be treated as a current value in a trailing pill.
  final bool subtitleIsDescription;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// Additional assistive context for the row action, not its secondary UI.
  final String? actionHint;

  /// Index rows share a single background instead of individual tiles.
  final bool grouped;
  final bool isLast;
  final bool isBeta;
  final FocusNode? focusNode;

  /// Shown under the row inside the same tile: a row of choices, say, so a
  /// setting with a few values is picked where it is read.
  final Widget? below;
  final EdgeInsetsGeometry? belowPadding;

  const SettingsTile({
    super.key,
    required this.icon,
    this.leading,
    required this.title,
    this.subtitle,
    this.displaySubtitle,
    this.subtitleDirection,
    this.subtitleIsDescription = false,
    this.trailing,
    this.onTap,
    this.actionHint,
    this.grouped = false,
    this.isLast = false,
    this.isBeta = false,
    this.focusNode,
    this.below,
    this.belowPadding,
  });

  @override
  State<SettingsTile> createState() => _SettingsTileState();
}

class _SettingsTileState extends State<SettingsTile> {
  final _isFocused = ValueNotifier<bool>(false);
  int _focusRequest = 0;

  bool get _localFocusOutline => widget.runtimeType == SettingsTile;

  void _focusChanged(bool focused) {
    if (!mounted || _isFocused.value == focused) return;
    final request = ++_focusRequest;
    if (_localFocusOutline) {
      _isFocused.value = focused;
    } else {
      // A subtype may provide virtual setting content. Continue to read it
      // on focus changes, just as the original complete tile build did.
      setState(() => _isFocused.value = focused);
    }
    if (!focused) return;

    final focus = FocusManager.instance.primaryFocus;
    final targetContext = focus?.context;
    if (focus == null || targetContext == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // The pane can hand keyboard focus elsewhere before this frame lays out.
      // Center only the control that requested it, while this row still owns it.
      if (!mounted ||
          request != _focusRequest ||
          !focus.hasPrimaryFocus ||
          !targetContext.mounted ||
          !identical(focus.context, targetContext) ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      final target = targetContext.findRenderObject();
      if (target == null || !target.attached) return;
      Scrollable.maybeOf(targetContext)?.position.ensureVisible(
        target,
        alignment: 0.5,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 380),
        curve: Curves.fastOutSlowIn,
      );
    });
  }

  @override
  void dispose() {
    _isFocused.dispose();
    super.dispose();
  }

  Widget _focusOutline({
    required Duration duration,
    required bool focused,
    required Color primary,
    required Color focusOutline,
    required Widget child,
  }) {
    Widget decorate(bool focused, Widget child) => AnimatedContainer(
      duration: duration,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: focused ? primary.withValues(alpha: 0.22) : Colors.transparent,
        border: Border.all(
          color: focused ? focusOutline : Colors.transparent,
          width: 2,
        ),
      ),
      child: child,
    );
    if (!_localFocusOutline) return decorate(focused, child);
    // Only the outline changes when a TV/keyboard moves through settings.
    // Keep the actual ListTile, labels and controls in the same mounted
    // subtree until their parent or inherited inputs change.
    return ValueListenableBuilder<bool>(
      valueListenable: _isFocused,
      child: child,
      builder: (_, focused, child) => decorate(focused, child!),
    );
  }

  /// Longest a subtitle can be and still read as the setting's current value.
  ///
  /// "داكن", "10 ثانية", "3 دقيقة" are values and belong on the pill at the
  /// end of the row, where a column of them can be read down. A sentence
  /// explaining what a switch does is not a value and stays under its title,
  /// where it has the width to be read.
  static const int _valueLengthLimit = 28;

  bool get _showsValuePill {
    if (widget.subtitleIsDescription) return false;
    final subtitle = widget.subtitle?.trim();
    if (subtitle == null || subtitle.isEmpty) return false;
    // A row with its own control has its answer there already.
    if (widget.trailing != null) return false;
    return subtitle.length <= _valueLengthLimit && !subtitle.contains('\n');
  }

  @override
  Widget build(BuildContext context) {
    // Current values normally align in trailing pills. At accessibility
    // sizes the title and value need the same column so neither is clipped.
    final valuePill =
        _showsValuePill && MediaQuery.textScalerOf(context).scale(14) < 20;
    final subtitle = widget.displaySubtitle ?? widget.subtitle;
    final subtitleSemanticsLabel = widget.displaySubtitle == null
        ? null
        : widget.subtitle;
    final colors = Theme.of(context).colorScheme;
    final primary = colors.primary;
    final onSurface = colors.onSurface;
    // The light theme uses gold for fills, but that pale tone blends into
    // the cream tile. Use its stronger ink tone for the keyboard outline.
    final focusOutline = colors.brightness == Brightness.light
        ? colors.onPrimaryFixedVariant
        : primary;
    final label = Text(
      widget.title,
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(fontWeight: FontWeight.w700, color: onSurface),
    );
    final hint = widget.actionHint;
    return Padding(
      padding: widget.grouped
          ? EdgeInsets.zero
          : const EdgeInsets.only(bottom: 8),
      child: Container(
        decoration: widget.grouped
            ? null
            : BoxDecoration(
                color: settingsTileColor(Theme.of(context).colorScheme),
                borderRadius: BorderRadius.circular(14),
              ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Focus(
              // Passive observer — we want the inner ListTile's InkWell to remain
              // the actual focus target (it's what handles onTap when OK is
              // pressed). hasFocus on this node reflects "any descendant focused"
              // so onFocusChange still fires when the tile is reached.
              focusNode: widget.focusNode,
              canRequestFocus: false,
              skipTraversal: true,
              onFocusChange: _focusChanged,
              child: _focusOutline(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
                focused: _isFocused.value,
                primary: primary,
                focusOutline: focusOutline,
                child: Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    focusColor: Colors.transparent,
                    hoverColor: primary.withValues(alpha: 0.10),
                    minTileHeight: widget.grouped ? 52 : null,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: LayoutConstants.spacingMd,
                      vertical: widget.grouped ? 0 : LayoutConstants.spacingXs,
                    ),
                    leading:
                        widget.leading ??
                        SizedBox.square(
                          dimension: 24,
                          child: Icon(widget.icon, color: primary, size: 21),
                        ),
                    minLeadingWidth: 24,
                    title: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: hint == null
                              ? label
                              : Semantics(hint: hint, child: label),
                        ),
                        if (widget.isBeta) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary
                                  .withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              appText(
                                context,
                                english: 'BETA',
                                arabic: 'تجريبي',
                              ),
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.primary,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    subtitle: valuePill
                        ? null
                        : widget.subtitle != null
                        ? Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              subtitle!,
                              semanticsLabel: subtitleSemanticsLabel,
                              textDirection: widget.subtitleDirection,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                    height: 1.35,
                                  ),
                            ),
                          )
                        : null,
                    trailing: valuePill
                        ? _ValuePill(
                            text: subtitle!,
                            textDirection: widget.subtitleDirection,
                            semanticsLabel: subtitleSemanticsLabel,
                          )
                        : widget.trailing ??
                              (widget.onTap == null
                                  ? null
                                  : const Icon(
                                      // This glyph already mirrors in RTL.
                                      Icons.chevron_right_rounded,
                                      size: 20,
                                    )),
                    onTap: widget.onTap,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
              ),
            ),
            if (widget.below case final below?)
              Padding(
                padding:
                    widget.belowPadding ??
                    const EdgeInsetsDirectional.fromSTEB(56, 0, 16, 14),
                child: below,
              ),
          ],
        ),
      ),
    );
  }
}

/// A setting's current value, at the end of its row.
class _ValuePill extends StatelessWidget {
  const _ValuePill({
    required this.text,
    this.semanticsLabel,
    this.textDirection,
  });

  final TextDirection? textDirection;

  final String text;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(maxWidth: 168),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        semanticsLabel: semanticsLabel,
        textDirection: textDirection,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: colors.onSurface.withValues(alpha: 0.85)),
      ),
    );
  }
}

/// A labeled toggle that still accepts a tap anywhere on the setting tile.
/// The switch supplies the state to assistive technology; the row supplies
/// its name and the single keyboard/remote activation target.
class SettingsToggleTile extends StatefulWidget {
  const SettingsToggleTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.isLast = false,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool isLast;
  final bool value;
  final Future<void> Function(bool)? onChanged;

  @override
  State<SettingsToggleTile> createState() => _SettingsToggleTileState();
}

class _SettingsToggleTileState extends State<SettingsToggleTile> {
  bool _saving = false;
  bool _failed = false;
  bool? _optimisticValue;

  @override
  void didUpdateWidget(covariant SettingsToggleTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_saving && oldWidget.value != widget.value) {
      _optimisticValue = null;
    }
  }

  // A row tap and a trailing Switch gesture are two ways to edit the same
  // setting. Flip immediately and interlock overlapping writes silently so
  // toggles feel instantaneous without a "Saving…" banner.
  Future<void> _write(bool value) async {
    final current = _optimisticValue ?? widget.value;
    if (!mounted ||
        _saving ||
        current == value ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final change = widget.onChanged;
    if (change == null) return;
    setState(() {
      _saving = true;
      _failed = false;
      _optimisticValue = value;
    });
    try {
      await change(value);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _saving = false;
        _optimisticValue = null;
      });
      return;
    }
    if (mounted) {
      setState(() {
        _saving = false;
        _optimisticValue = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final canChange = widget.onChanged != null;
    final value = _optimisticValue ?? widget.value;
    return MergeSemantics(
      child: SettingsTile(
        icon: widget.icon,
        title: widget.title,
        subtitle: widget.subtitle,
        isLast: widget.isLast,
        onTap: canChange ? () => _write(!value) : null,
        trailing: ExcludeFocus(
          child: Switch(value: value, onChanged: canChange ? _write : null),
        ),
        below: _failed ? const SettingsSaveFeedback(failed: true) : null,
      ),
    );
  }
}

/// Builds the live status for a pending or failed settings write.
Semantics buildSettingsSaveFeedback(
  BuildContext context, {
  required bool failed,
}) => Semantics(
  liveRegion: true,
  child: Text(
    !failed
        ? appText(context, english: 'Saving…', arabic: 'جارٍ الحفظ…')
        : appText(
            context,
            english: 'Could not save. Try again.',
            arabic: 'تعذّر الحفظ. حاول مرة أخرى.',
          ),
    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: failed
          ? Theme.of(context).colorScheme.error
          : Theme.of(context).colorScheme.onSurface,
    ),
  ),
);

/// The same live, retryable storage feedback for simple and compound rows.
class SettingsSaveFeedback extends StatelessWidget {
  const SettingsSaveFeedback({super.key, required this.failed});

  final bool failed;

  @override
  Widget build(BuildContext context) =>
      buildSettingsSaveFeedback(context, failed: failed);
}
