import 'package:flutter/widgets.dart';

import 'localized_text.dart';

enum Anime3rbVerificationSection { site, player }

typedef Anime3rbVerificationCopy = ({
  String title,
  String subtitle,
  String reload,
  String close,
});

/// App-owned copy around the verification page. The embedded page chooses
/// its own language; this only translates the host UI.
Anime3rbVerificationCopy anime3rbVerificationCopy(
  BuildContext? context,
  Anime3rbVerificationSection section,
) {
  final english = context != null && appUsesEnglish(context);
  final (title, subtitle) = switch ((section, english)) {
    (Anime3rbVerificationSection.site, true) => (
      'Verify Anime3rb',
      'Complete verification to continue browsing and downloading.',
    ),
    (Anime3rbVerificationSection.site, false) => (
      'التحقق من Anime3rb',
      'أكمل التحقق الأمني للمتابعة في التصفح والتحميل.',
    ),
    (Anime3rbVerificationSection.player, true) => (
      'Verify Vid3rb',
      'Complete verification to load playback and download servers.',
    ),
    (Anime3rbVerificationSection.player, false) => (
      'التحقق من مشغّل Vid3rb',
      'أكمل التحقق الأمني لتحميل سيرفرات المشاهدة والتحميل.',
    ),
  };
  return (
    title: title,
    subtitle: subtitle,
    reload: english ? 'Reload' : 'إعادة التحميل',
    close: english ? 'Close' : 'إغلاق',
  );
}
