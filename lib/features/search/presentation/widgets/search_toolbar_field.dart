import 'package:flutter/foundation.dart' show ValueListenable;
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
  Widget editor(BuildContext context, String text, Widget? _) {
    final field = AppSearchField(
      controller: textController,
      fieldExtent: fieldExtent,
      focusNode: searchFocusNode,
      hintText: hint,
      textDirection: searchTextDirection(text, fallback: fieldDirection),
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      suffixIcon: _buildSearchFieldSuffix(
        text: text,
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

  return displayText == null
      ? ValueListenableBuilder<TextEditingValue>(
          valueListenable: textController,
          builder: (context, value, child) =>
              editor(context, value.text, child),
        )
      : ValueListenableBuilder<String>(
          valueListenable: displayText,
          builder: editor,
        );
}

Widget? _buildSearchFieldSuffix({
  required String text,
  required bool searching,
  required Color loadingColor,
  required FocusNode clearButtonFocusNode,
  required WidgetRef ref,
  required VoidCallback clearEditor,
  required VoidCallback focusEditor,
}) {
  if (text.isEmpty) {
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
