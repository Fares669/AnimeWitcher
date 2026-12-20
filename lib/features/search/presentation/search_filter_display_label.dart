import 'package:flutter/widgets.dart';

import '../../../core/utils/catalog_vocabulary.dart';
import '../../../core/utils/localized_text.dart';

/// Translates known catalogue vocabulary for display only. Provider filters
/// use the original values and IDs for selection, persistence, and requests.
String searchFilterDisplayLabel(
  BuildContext context,
  String group,
  String value,
) {
  if (!appUsesEnglish(context)) return value;
  return catalogEnglishLabel(group, value);
}
