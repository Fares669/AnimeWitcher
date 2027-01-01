import 'package:flutter/foundation.dart' show Listenable, ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/widgets/app_search_field.dart';
import '../../../../shared/widgets/loading_indicator.dart';
import '../search_domain.dart';
import '../search_provider.dart';
import '../search_text_direction.dart';
import 'search_action_buttons.dart';

/// Builds the native editor for both toolbars. Their host owns sizing, focus,
/// outer direction and paint isolation; the editor only watches the domain
/// and whether a committed search is loading.
Widget buildSearchToolbarField(
  BuildContext context, {
  required WidgetRef fieldRef,
  WidgetRef? clearRef,
  required TextDirection fieldDirection,
  required double fieldExtent,
  required TextEditingController textController,
  required ValueListenable<String>? displayText,
  required FocusNode searchFocusNode,
  required FocusNode clearButtonFocusNode,
  required ValueChanged<String> onChanged,
  required ValueChanged<String> onSubmitted,
  bool isolateEditorPaint = false,
}) {
  final searching = fieldRef.watch(
    searchPagedResultsProvider.select((state) => state.isLoading),
  );
  final hint = searchDomainHint(context, fieldRef.watch(searchDomainProvider));
  final loadingColor = Theme.of(context).colorScheme.primary;
  Widget editor(_SearchEditorChrome chrome) {
    final field = AppSearchField(
      controller: textController,
      fieldExtent: fieldExtent,
      focusNode: searchFocusNode,
      hintText: hint,
      textDirection: chrome.direction,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      suffixIcon: _buildSearchFieldSuffix(
        hasText: chrome.hasText,
        searching: searching,
        loadingColor: loadingColor,
        clearButtonFocusNode: clearButtonFocusNode,
        ref: clearRef ?? fieldRef,
        clearEditor: textController.clear,
        focusEditor: searchFocusNode.requestFocus,
      ),
    );
    return isolateEditorPaint ? RepaintBoundary(child: field) : field;
  }

  return _SearchTextChrome(
    controller: textController,
    displayText: displayText,
    fallbackDirection: fieldDirection,
    builder: editor,
  );
}

typedef _SearchEditorChrome = ({TextDirection direction, bool hasText});

/// The controller already updates the editor's text, cursor, and IME
/// composition. The surrounding field configuration only changes when its
/// writing direction or clear-action presence changes. Parent rebuilds
/// still replace the builder for new theme/domain/loading/focus/callbacks.
class _SearchTextChrome extends StatefulWidget {
  const _SearchTextChrome({
    required this.controller,
    required this.displayText,
    required this.fallbackDirection,
    required this.builder,
  });

  final TextEditingController controller;
  final ValueListenable<String>? displayText;
  final TextDirection fallbackDirection;
  final Widget Function(_SearchEditorChrome) builder;

  @override
  State<_SearchTextChrome> createState() => _SearchTextChromeState();
}

class _SearchTextChromeState extends State<_SearchTextChrome> {
  late String _lastText;
  late _SearchEditorChrome _chrome;

  Listenable get _source => widget.displayText ?? widget.controller;
  String get _text => widget.displayText?.value ?? widget.controller.text;

  _SearchEditorChrome _project(String text) => (
    direction: searchTextDirection(text, fallback: widget.fallbackDirection),
    hasText: text.isNotEmpty,
  );

  @override
  void initState() {
    super.initState();
    _lastText = _text;
    _chrome = _project(_lastText);
    _source.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant _SearchTextChrome oldWidget) {
    super.didUpdateWidget(oldWidget);
    final Listenable previous = oldWidget.displayText ?? oldWidget.controller;
    if (!identical(previous, _source)) {
      previous.removeListener(_changed);
      _source.addListener(_changed);
    }
    // The fallback direction may change (e.g. when the app's locale does).
    _lastText = _text;
    _chrome = _project(_lastText);
  }

  void _changed() {
    final text = _text;
    if (text == _lastText) return;
    _lastText = text;
    final next = _project(text);
    if (next != _chrome) setState(() => _chrome = next);
  }

  @override
  void dispose() {
    _source.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_chrome);
}

Widget? _buildSearchFieldSuffix({
  required bool hasText,
  required bool searching,
  required Color loadingColor,
  required FocusNode clearButtonFocusNode,
  required WidgetRef ref,
  required VoidCallback clearEditor,
  required VoidCallback focusEditor,
}) {
  if (!hasText) {
    if (!searching) return null;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: AppLoadingIndicator(
        color: loadingColor,
        constraints: BoxConstraints.tight(const Size(18, 18)),
      ),
    );
  }
  return SearchFieldClearButton(
    focusNode: clearButtonFocusNode,
    searching: searching,
    onPressed: () {
      clearEditor();
      ref.read(searchSuggestionControllerProvider.notifier).clear();
      ref.read(searchQueryProvider.notifier).set('');
      focusEditor();
    },
  );
}
