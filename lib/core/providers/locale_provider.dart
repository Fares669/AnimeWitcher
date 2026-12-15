import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../storage/storage_service.dart';

const Locale kAppLocale = Locale('ar');

/// Stored under the original language key, independently of catalogue or
/// subtitle language. Arabic remains the default until the viewer opts in.
enum AppLanguage {
  arabic('ar', kAppLocale),
  english('en', Locale('en')),
  system('system', null);

  const AppLanguage(this.preference, this.localeOverride);

  final String preference;
  final Locale? localeOverride;

  static AppLanguage fromPreference(String? raw) {
    final normalized = raw?.trim().toLowerCase().replaceAll('_', '-');
    if (normalized == 'system') return system;
    if (normalized?.split('-').first == 'en') return english;
    return arabic;
  }
}

/// An unavailable/old settings store must not prevent the startup UI from
/// rendering. Never rewrite a value just because it had to fall back.
AppLanguage readAppLanguage(String? Function() read) {
  try {
    return AppLanguage.fromPreference(read());
  } catch (_) {
    return AppLanguage.arabic;
  }
}

/// Respect the first supported device preference, including regional
/// variants (e.g. en-GB / ar-EG). An unsupported device falls back to Arabic.
Locale resolveAppLocale(List<Locale>? requested, Iterable<Locale> supported) {
  for (final choice in requested ?? const <Locale>[]) {
    for (final locale in supported) {
      if (choice.languageCode == locale.languageCode) return locale;
    }
  }
  return kAppLocale;
}

final localeProvider = NotifierProvider<LocaleNotifier, AppLanguage>(
  LocaleNotifier.new,
);

class LocaleNotifier extends Notifier<AppLanguage> {
  Future<void> _writes = Future<void>.value();

  @override
  AppLanguage build() =>
      readAppLanguage(() => ref.watch(storageServiceProvider).getLanguage());

  Future<void> select(AppLanguage language) {
    // Persist in request order. Selecting Arabic while a write of English
    // is still pending must be able to restore Arabic, not be treated as a
    // no-op against the stale view.
    final operation = _writes.then((_) async {
      if (!ref.mounted || language == state) return;
      await ref.read(storageServiceProvider).setLanguage(language.preference);
      if (ref.mounted) state = language;
    });
    // A failed save stays visible to its caller without poisoning later saves.
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }
}
