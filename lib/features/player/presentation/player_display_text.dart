import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers/locale_provider.dart';

/// Localizes feedback emitted by playback controllers without a BuildContext.
String playerDisplayText(
  Ref ref, {
  required String english,
  required String arabic,
}) {
  final mode = ref.read(localeProvider);
  final language =
      mode.localeOverride ??
      resolveAppLocale(PlatformDispatcher.instance.locales, const [
        kAppLocale,
        Locale('en'),
      ]);
  return language.languageCode == 'en' ? english : arabic;
}
