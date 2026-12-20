import 'package:flutter/material.dart';

import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/localized_text.dart';

/// Some older accounts use their own address as a display name. It should
/// not bypass the account's explicit reveal action in headers and menus.
String accountPublicName(AnimeWitcherProfile profile) {
  final name = profile.userName?.trim() ?? '';
  if (name.contains('@') &&
      name.toLowerCase() == profile.email?.trim().toLowerCase()) {
    return '';
  }
  return name;
}

/// Keep the same recognizable hint on More and Account. Do not copy a
/// malformed address into text, including its accessibility label.
String maskedAccountEmail(String email) {
  final at = email.indexOf('@');
  if (at <= 0 || at != email.lastIndexOf('@') || at == email.length - 1) {
    return '•' * email.length.clamp(4, 12);
  }
  final name = email.substring(0, at).characters;
  final hidden = '•' * (name.length - 1).clamp(3, 8);
  return '${name.first}$hidden${email.substring(at)}';
}

String localizedAnimeWitcherAccountError(BuildContext context, Object error) {
  if (error is! AnimeWitcherAccountException) {
    return appText(
      context,
      english: 'The operation could not be completed. Try again.',
      arabic: 'تعذر إكمال العملية. حاول مرة ثانية.',
    );
  }

  if (appUsesEnglish(context)) {
    return switch (error.code) {
      'email-already-in-use' => 'An account already uses this email address.',
      'invalid-credentials' => 'The email address or password is incorrect.',
      'email-not-verified' => 'Verify your email address to continue.',
      'verification-cooldown' =>
        'Wait 60 seconds before requesting another verification email.',
      'weak-password' => 'Use at least 6 characters for your password.',
      'untrusted-email-domain' => 'Use a Gmail, Outlook, or Yahoo address.',
      'invalid-email' => 'Enter a valid email address.',
      'same-email' => 'This is already your current email address.',
      'user-disabled' => 'This account has been disabled.',
      'too-many-attempts' => 'Too many attempts. Try again later.',
      'unsupported-sign-in-provider' =>
        'Your sign-in method does not support this action.',
      'recent-login-required' => 'Verify your identity again to continue.',
      'not-configured' => 'AnimeWitcher sync is unavailable in this build.',
      'storage-not-configured' =>
        'Profile image uploads are unavailable in this build.',
      'storage-permission-denied' =>
        'AnimeWitcher rejected the profile image upload.',
      'invalid-image' => 'Choose a valid image.',
      'image-too-large' => 'The selected image is too large.',
      'image-download-url-missing' =>
        'The image was uploaded, but its link could not be retrieved.',
      'image-upload-failed' => 'Could not upload the profile image. Try again.',
      'bio-too-long' => 'Your bio can be at most 200 characters.',
      'country-too-long' => 'The country name can be at most 30 characters.',
      'invalid-birth-year' => 'Enter a birth year between 1970 and 2020.',
      'birth-year-locked' => 'Your birth year cannot be changed after saving.',
      'account-banned' => 'This AnimeWitcher account has been suspended.',
      'duplicate-user-documents' =>
        'There is a duplicate account record. Contact AnimeWitcher support.',
      'permission-denied' => 'AnimeWitcher rejected this action.',
      'invalid-session' ||
      'not-signed-in' => 'Your session expired. Sign in again.',
      'invalid-user-name' => 'Use 5 to 25 characters for your username.',
      'profile-not-found' => 'The AnimeWitcher profile was not found.',
      'account-not-found' => 'The account was not found.',
      'sync-failed' ||
      'network-or-server-error' ||
      'email-sync-failed' => 'Could not connect to AnimeWitcher. Try again.',
      _ => 'The operation could not be completed. Try again.',
    };
  }

  return switch (error.code) {
    'email-already-in-use' => 'يوجد حساب مسجل بهذا البريد.',
    'invalid-credentials' => 'البريد الإلكتروني أو كلمة المرور غير صحيحة.',
    'email-not-verified' => 'لم يتم التحقق من البريد الإلكتروني بعد.',
    'verification-cooldown' => 'يمكنك طلب رسالة تفعيل جديدة بعد مرور 60 ثانية.',
    'weak-password' => 'يجب أن تحتوي كلمة المرور على 6 أحرف على الأقل.',
    'untrusted-email-domain' => 'استخدم بريد Gmail أو Outlook أو Yahoo.',
    'invalid-email' => 'أدخل بريدًا إلكترونيًا صحيحًا.',
    'same-email' => 'هذا هو البريد الإلكتروني الحالي بالفعل.',
    'user-disabled' => 'تم تعطيل هذا الحساب.',
    'too-many-attempts' => 'محاولات كثيرة. حاول لاحقًا.',
    'unsupported-sign-in-provider' =>
      'طريقة تسجيل الدخول الحالية لا تدعم هذه العملية.',
    'recent-login-required' => 'يلزم تأكيد هويتك من جديد قبل إكمال العملية.',
    'not-configured' => 'مزامنة AnimeWitcher غير مهيأة لهذه النسخة.',
    'storage-not-configured' => 'رفع صور الحساب غير مهيأ لهذه النسخة.',
    'storage-permission-denied' => 'رفض AnimeWitcher رفع صورة الحساب.',
    'invalid-image' => 'اختر صورة صالحة.',
    'image-too-large' => 'الصورة المحددة كبيرة جدًا.',
    'image-download-url-missing' => 'تم رفع الصورة لكن تعذر الحصول على رابطها.',
    'image-upload-failed' => 'تعذر رفع صورة الحساب. حاول مرة ثانية.',
    'bio-too-long' => 'يجب ألا تتجاوز النبذة 200 حرف.',
    'country-too-long' => 'يجب ألا يتجاوز اسم الدولة 30 حرفًا.',
    'invalid-birth-year' => 'أدخل سنة ميلاد صحيحة بين 1970 و2020.',
    'birth-year-locked' => 'لا يمكن تغيير سنة الميلاد بعد حفظها.',
    'account-banned' => 'تم إيقاف حساب AnimeWitcher هذا.',
    'duplicate-user-documents' =>
      'يوجد تكرار قديم في بيانات الحساب. تواصل مع دعم AnimeWitcher.',
    'permission-denied' => 'رفض خادم AnimeWitcher العملية.',
    'invalid-session' ||
    'not-signed-in' => 'انتهت جلسة الحساب. سجل الدخول من جديد.',
    'invalid-user-name' => 'يجب أن يتكون اسم المستخدم من 5 إلى 25 حرفًا.',
    'profile-not-found' => 'لم يتم العثور على ملف حساب AnimeWitcher.',
    'account-not-found' => 'لم يتم العثور على الحساب.',
    'sync-failed' ||
    'network-or-server-error' ||
    'email-sync-failed' => 'تعذّر الاتصال بخادم AnimeWitcher. حاول مرة ثانية.',
    _ => error.message,
  };
}

void showAnimeWitcherAccountMessage(
  BuildContext context,
  String message, {
  bool isError = false,
}) {
  final notifications = notificationServiceOf(context);
  if (isError) {
    notifications.showError(message);
  } else {
    notifications.showSuccess(message);
  }
}
