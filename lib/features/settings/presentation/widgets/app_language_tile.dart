import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/providers/locale_provider.dart';
import '../../../../l10n/generated/app_localizations.dart';
import 'settings_dialog_route.dart';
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
    var saving = false;
    var failed = false;
    final feedbackAnchor = GlobalKey();
    await showDialog<void>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (dialogContext, update) {
          final strings = AppLocalizations.of(dialogContext)!;
          final direction = Directionality.of(dialogContext);
          final colors = Theme.of(dialogContext).colorScheme;
          final navigator = Navigator.of(dialogContext);
          final route = ModalRoute.of(dialogContext)!;

          bool editable() =>
              !saving &&
              context.mounted &&
              dialogContext.mounted &&
              route.isCurrent;

          void revealFeedback() {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!dialogContext.mounted || !route.isCurrent) return;
              final feedback = feedbackAnchor.currentContext;
              if (feedback == null) return;
              Scrollable.ensureVisible(
                feedback,
                alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
              );
            });
          }

          Future<void> save() async {
            if (!editable() || pending == current) return;
            final choice = pending;
            update(() {
              saving = true;
              failed = false;
            });
            revealFeedback();
            try {
              await persist(choice);
            } catch (_) {
              if (!dialogContext.mounted) return;
              update(() {
                saving = false;
                failed = true;
              });
              revealFeedback();
              return;
            }
            if (dialogContext.mounted) finishSettingsDialog(navigator, route);
          }

          final activeInk = colors.brightness == Brightness.light
              ? colors.onPrimaryFixedVariant
              : null;
          return PopScope<void>(
            canPop: !saving,
            child: AlertDialog(
              key: appLanguagePickerKey,
              scrollable: true,
              title: Text(strings.selectLanguage),
              content: RadioGroup<AppLanguage>(
                groupValue: pending,
                onChanged: (choice) {
                  if (choice == null || !editable()) return;
                  update(() {
                    pending = choice;
                    failed = false;
                  });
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
                        enabled: !saving,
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
                    if (saving || failed)
                      Padding(
                        key: feedbackAnchor,
                        padding: const EdgeInsets.only(top: 8),
                        child: saving
                            ? const SettingsSaveFeedback(failed: false)
                            : Semantics(
                                liveRegion: true,
                                child: Text(
                                  strings.languageSaveFailed,
                                  style: TextStyle(color: colors.error),
                                ),
                              ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving
                      ? null
                      : () {
                          if (editable()) navigator.pop<void>();
                        },
                  child: Text(strings.cancel),
                ),
                FilledButton(
                  onPressed: saving || pending == current ? null : save,
                  child: Text(strings.save),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
