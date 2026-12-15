import 'package:flutter/widgets.dart';

import '../../../core/utils/catalog_text_direction.dart';

TextDirection searchTextDirection(
  String text, {
  required TextDirection fallback,
}) => catalogTextDirection(text, fallback: fallback);
