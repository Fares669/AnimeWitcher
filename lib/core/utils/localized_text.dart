import 'package:flutter/widgets.dart';

import '../../l10n/generated/app_localizations.dart';

/// Localized UI copy kept next to its call site. Use the app's delegate so
/// preview widgets without app localizations keep their original Arabic.
bool appUsesEnglish(BuildContext context) =>
    AppLocalizations.of(context)?.localeName == 'en';

String appText(
  BuildContext context, {
  required String english,
  required String arabic,
}) => appUsesEnglish(context) ? english : arabic;
