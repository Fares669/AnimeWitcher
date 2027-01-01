/// Finding one episode in a list of a thousand.
///
/// A long-running series runs to four figures, and scrolling to episode 847
/// is not a thing anyone should have to do. The control is a single glyph
/// until it is asked for, so a twelve-episode season is not made to carry a
/// search box it will never need.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/apple_liquid_glass.dart';
import 'details_hero_actions.dart';
import 'episode_search_query.dart';

export 'episode_search_query.dart';

/// What the viewer is looking for, for as long as the page is open.
///
/// Reset when a details page opens: a number typed for one series means
/// nothing on the next, and arriving at an anime already filtered down to
/// four episodes reads as a broken list rather than a remembered search.
final ValueNotifier<String> episodeSearchQuery = ValueNotifier<String>('');

/// A glyph that opens into a field, and closes again when left empty.
class EpisodeSearchButton extends StatefulWidget {
  const EpisodeSearchButton({super.key, this.height = 38, this.query})
    : _forChapters = false,
      fieldKey = null;

  /// Use the same control and interactions for a manga's chapter list.
  const EpisodeSearchButton.chapters({
    super.key,
    this.height = 38,
    required ValueNotifier<String> query,
    this.fieldKey,
  }) : query = query,
       _forChapters = true;

  final double height;
  final Key? fieldKey;
  final bool _forChapters;

  /// The search belongs to one details route, not every route on the stack.
  final ValueNotifier<String>? query;

  @override
  State<EpisodeSearchButton> createState() => _EpisodeSearchButtonState();
}

class _EpisodeSearchButtonState extends State<EpisodeSearchButton> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _launcherFocus = FocusNode(debugLabel: 'Catalog search launcher');
  // Do not share the details page's vertical PageStorage scroll offset with
  // the field's short-lived horizontal scroll handle.
  ScrollController? _fieldScrollController;
  bool _open = false;

  ValueNotifier<String> get _query => widget.query ?? episodeSearchQuery;

  @override
  void initState() {
    super.initState();
    _controller.text = _query.value;
    _open = _controller.text.isNotEmpty;
    _focusNode.addListener(_onFocusChanged);
    _query.addListener(_onQueryChanged);
  }

  @override
  void didUpdateWidget(covariant EpisodeSearchButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query) {
      (oldWidget.query ?? episodeSearchQuery).removeListener(_onQueryChanged);
      _query.addListener(_onQueryChanged);
      _onQueryChanged();
    }
  }

  void _onQueryChanged() {
    final text = _query.value;
    if (_controller.text == text) return;
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    final open = text.isNotEmpty || _focusNode.hasFocus;
    if (_open != open) setState(() => _open = open);
  }

  @override
  void dispose() {
    _query.removeListener(_onQueryChanged);
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    _launcherFocus.dispose();
    _fieldScrollController?.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// An empty field that has been left alone folds back into its glyph, so
  /// the toolbar does not keep a box nobody is using.
  void _onFocusChanged() {
    if (!_open) return;
    if (!_focusNode.hasFocus &&
        (widget._forChapters
            ? _controller.text.trim().isEmpty
            : EpisodeSearchQuery(_controller.text).isEmpty)) {
      _close();
      return;
    }
    // Highlight the whole capsule, not a second border inside it.
    setState(() {});
  }

  void _close({bool restoreLauncherFocus = false}) {
    _controller.clear();
    _query.value = '';
    setState(() => _open = false);
    // FocusNode defers the request until the collapsed button is mounted.
    if (restoreLauncherFocus) _launcherFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final label = appText(
      context,
      english: widget._forChapters ? 'Find a chapter' : 'Find an episode',
      arabic: widget._forChapters ? 'ابحث عن فصل' : 'ابحث عن حلقة',
    );

    final height = widget.height < 44 ? 44.0 : widget.height;
    return AppleLiquidGlassSurface(
      borderRadius: BorderRadius.circular(height / 2),
      // No blur: this control sits below the artwork, on the page's own flat
      // background, where a blur costs a per-frame layer and returns a
      // blurred copy of one colour. The chips over the hero keep theirs.
      fallbackBlur: false,
      // Match the adjacent episode-view controls: the light palette's
      // muted ink needs a light surface, not the hero's dark artwork glass.
      fallbackColor: colors.brightness == Brightness.light
          ? colors.surfaceContainerHigh
          : kDetailsHeroGlassFallback,
      fallbackBorder: BorderSide(
        color: _open && _focusNode.hasFocus
            ? colors.primary
            : colors.onSurfaceVariant.withValues(alpha: 0.12),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: height),
        child: _open
            ? Focus(
                canRequestFocus: false,
                skipTraversal: true,
                includeSemantics: false,
                onKeyEvent: (_, event) {
                  if (event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.escape) {
                    _close(restoreLauncherFocus: true);
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: _buildField(context, colors, label, height),
              )
            : Tooltip(
                message: label,
                child: Semantics(
                  button: true,
                  label: label,
                  child: Material(
                    color: Colors.transparent,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      focusNode: _launcherFocus,
                      onTap: () {
                        setState(() => _open = true);
                        _focusNode.requestFocus();
                      },
                      child: SizedBox.square(
                        dimension: height,
                        child: Icon(
                          Icons.search_rounded,
                          size: 18,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildField(
    BuildContext context,
    ColorScheme colors,
    String label,
    double height,
  ) {
    final textScaler = MediaQuery.textScalerOf(context);
    final largeText = textScaler.scale(14) > 18;
    return SizedBox(
      width: largeText ? 210 : 168,
      height: largeText ? null : height,
      child: Row(
        children: [
          const SizedBox(width: 12),
          Icon(Icons.search_rounded, size: 17, color: colors.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: _EpisodeQueryDirection(
              query: _query,
              builder: (context, direction) => TextField(
                key: widget.fieldKey,
                scrollController: _fieldScrollController ??= ScrollController(
                  keepScrollOffset: false,
                ),
                textDirection: direction,
                controller: _controller,
                focusNode: _focusNode,
                autofocus: true,
                // This control also matches a title. On iOS the number pad
                // hides both the Arabic letters and the Search action.
                keyboardType: TextInputType.text,
                textInputAction: TextInputAction.search,
                inputFormatters: widget._forChapters
                    ? null
                    : <TextInputFormatter>[
                        LengthLimitingTextInputFormatter(24),
                      ],
                style: Theme.of(context).textTheme.bodyMedium,
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  hintText: label,
                  hintMaxLines: largeText ? 2 : 1,
                  hintStyle: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.brightness == Brightness.light
                        ? colors.onSurfaceVariant
                        : colors.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
                onChanged: (value) => _query.value = value,
                onSubmitted: (_) => _focusNode.unfocus(),
              ),
            ),
          ),
          Tooltip(
            message: appText(
              context,
              english: widget._forChapters ? 'Clear chapter search' : 'Clear',
              arabic: widget._forChapters ? 'مسح بحث الفصول' : 'مسح',
            ),
            child: IconButton(
              onPressed: _close,
              iconSize: 17,
              visualDensity: VisualDensity.standard,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              icon: Icon(Icons.close_rounded, color: colors.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// The controller owns the actual editing value (text, selection and IME).
/// This field's surrounding configuration only depends on the query's
/// writing direction. Keep the query notifier available to the list filter
/// without rebuilding the TextField config for every same-script keystroke.
class _EpisodeQueryDirection extends StatefulWidget {
  const _EpisodeQueryDirection({required this.query, required this.builder});

  final ValueNotifier<String> query;
  final Widget Function(BuildContext, TextDirection) builder;

  @override
  State<_EpisodeQueryDirection> createState() => _EpisodeQueryDirectionState();
}

class _EpisodeQueryDirectionState extends State<_EpisodeQueryDirection> {
  TextDirection? _fallback;
  late TextDirection _direction;

  TextDirection _project(TextDirection fallback) =>
      catalogTextDirection(widget.query.value, fallback: fallback);

  @override
  void initState() {
    super.initState();
    widget.query.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final fallback = Directionality.of(context);
    _fallback = fallback;
    _direction = _project(fallback);
  }

  @override
  void didUpdateWidget(covariant _EpisodeQueryDirection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query) {
      oldWidget.query.removeListener(_changed);
      widget.query.addListener(_changed);
    }
    _direction = _project(_fallback!);
  }

  void _changed() {
    final fallback = _fallback;
    if (fallback == null) return;
    final next = _project(fallback);
    if (next != _direction) setState(() => _direction = next);
  }

  @override
  void dispose() {
    widget.query.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _direction);
}
