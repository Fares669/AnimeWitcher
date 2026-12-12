import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/providers/locale_provider.dart';
import '../../../../l10n/generated/app_localizations.dart';
import 'settings_widgets.dart';

const appLanguageTileKey = ValueKey<String>('app-language-tile');
const appLanguagePickerKey = ValueKey<String>('app-language-picker');

String _languageLabel(AppLanguage language, AppLocalizations strings) =>
    switch (language) {
      AppLanguage.arabic => 'العربية',
      AppLanguage.english => 'English',
      AppLanguage.system => strings.followSystemLanguage,
    };

class AppLanguageSettingsTile extends ConsumerWidget {
  const AppLanguageSettingsTile({super.key, required this.routeContext});

  // An isolated settings group can leave the viewport while its modal stays.
  final BuildContext routeContext;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppLocalizations.of(context)!;
    final current = ref.watch(localeProvider);
    return SettingsTile(
      key: appLanguageTileKey,
      icon: Icons.translate_rounded,
      title: strings.language,
      subtitle: _languageLabel(current, strings),
      onTap: () => _pick(
        routeContext,
        current,
        ref.read(localeProvider.notifier).select,
      ),
    );
  }

  Future<void> _pick(
    BuildContext context,
    AppLanguage current,
    Future<void> Function(AppLanguage) persist,
  ) async {
    var pending = current;
    final picked = await showDialog<AppLanguage>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final strings = AppLocalizations.of(context)!;
          final direction = Directionality.of(context);
          final colors = Theme.of(context).colorScheme;
          final activeInk = colors.brightness == Brightness.light
              ? colors.onPrimaryFixedVariant
              : null;
          return AlertDialog(
            key: appLanguagePickerKey,
            scrollable: true,
            title: Text(strings.selectLanguage),
            content: RadioGroup<AppLanguage>(
              groupValue: pending,
              onChanged: (choice) {
                if (choice != null) update(() => pending = choice);
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final choice in AppLanguage.values)
                    RadioListTile<AppLanguage>(
                      key: ValueKey<String>(
                        'app-language-${choice.preference}',
                      ),
                      value: choice,
                      selected: pending == choice,
                      // Brand gold is a fill, not readable ink on cream.
                      activeColor: activeInk,
                      title: Text(
                        _languageLabel(choice, strings),
                        // Keep the label beside the radio in either layout,
                        // while preserving each autonym's text direction.
                        textAlign: direction == TextDirection.rtl
                            ? TextAlign.right
                            : TextAlign.left,
                        textDirection: choice.localeOverride == null
                            ? direction
                            : choice == AppLanguage.arabic
                            ? TextDirection.rtl
                            : TextDirection.ltr,
                      ),
                      contentPadding: EdgeInsets.zero,
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: pending == current
                    ? null
                    : () => Navigator.pop(context, pending),
                child: Text(strings.save),
              ),
            ],
          );
        },
      ),
    );
    if (picked == null || !context.mounted) return;
    try {
      await persist(picked);
    } catch (_) {
      if (!context.mounted) return;
      final strings = AppLocalizations.of(context)!;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(strings.languageSaveFailed)));
    }
  }
}
