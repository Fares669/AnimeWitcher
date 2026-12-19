import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/widgets/loading_indicator.dart';
import '../search_provider.dart';
import 'search_action_buttons.dart';

/// Builds the Search editor's trailing control without owning its focus or text.
Widget? buildSearchFieldSuffix({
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
