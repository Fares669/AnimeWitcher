import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/utils/layout_constants.dart';
import 'account_ui_helpers.dart';
import 'widgets/settings_widgets.dart';

final _privacyOwner = animeWitcherAccountControllerProvider.select((state) {
  final profile = state.asData?.value.profile;
  return profile == null
      ? null
      : (documentId: profile.documentId, uid: profile.uid);
});

/// Account privacy is saved as one coherent `users/{id}.settings` update.
/// Content filtering applies to catalog discovery; it never deletes library,
/// history, downloads, or direct links owned by the current user.
class AnimeWitcherPrivacySettingsScreen extends ConsumerStatefulWidget {
  const AnimeWitcherPrivacySettingsScreen({
    super.key,
    required this.initialSettings,
    this.owner,
  });

  final AnimeWitcherPrivacySettings initialSettings;
  final ({String documentId, String uid})? owner;

  @override
  ConsumerState<AnimeWitcherPrivacySettingsScreen> createState() =>
      _AnimeWitcherPrivacySettingsScreenState();
}

class _AnimeWitcherPrivacySettingsScreenState
    extends ConsumerState<AnimeWitcherPrivacySettingsScreen> {
  late AnimeWitcherPrivacySettings _settings;
  bool _saving = false;
  bool _retired = false;
  String? _error;

  bool get _ownsDraft =>
      mounted &&
      !_retired &&
      (widget.owner == null || ref.read(_privacyOwner) == widget.owner);

  bool get _canEdit =>
      !_saving &&
      !_confirmingDiscard &&
      _ownsDraft &&
      ModalRoute.isCurrentOf(context) != false;

  @override
  void initState() {
    super.initState();
    _settings = widget.initialSettings;
  }

  bool get _hasChanges =>
      _settings.showFavoritesToUsers !=
          widget.initialSettings.showFavoritesToUsers ||
      _settings.showCommentsToUsers !=
          widget.initialSettings.showCommentsToUsers ||
      _settings.showReviewsToUsers !=
          widget.initialSettings.showReviewsToUsers ||
      _settings.hideEcchiAnime != widget.initialSettings.hideEcchiAnime;

  void _update(AnimeWitcherPrivacySettings next) {
    if (!_canEdit) return;
    setState(() {
      _error = null;
      _settings = next;
    });
  }

  // This is a whole-profile write. Only replace switches the viewer actually
  // changed; a sync during editing may have made other fields private.
  AnimeWitcherPrivacySettings _submission() {
    final initial = widget.initialSettings;
    final latest = ref
        .read(animeWitcherAccountControllerProvider)
        .asData
        ?.value
        .profile
        ?.privacySettings;
    if (widget.owner == null || latest == null || identical(latest, initial)) {
      return _settings;
    }
    return latest.copyWith(
      showFavoritesToUsers:
          _settings.showFavoritesToUsers == initial.showFavoritesToUsers
          ? null
          : _settings.showFavoritesToUsers,
      showCommentsToUsers:
          _settings.showCommentsToUsers == initial.showCommentsToUsers
          ? null
          : _settings.showCommentsToUsers,
      showReviewsToUsers:
          _settings.showReviewsToUsers == initial.showReviewsToUsers
          ? null
          : _settings.showReviewsToUsers,
      hideEcchiAnime: _settings.hideEcchiAnime == initial.hideEcchiAnime
          ? null
          : _settings.hideEcchiAnime,
    );
  }

  Future<void> _save() async {
    if (!_canEdit || !_hasChanges) return;
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(animeWitcherAccountControllerProvider.notifier)
          .updatePrivacySettings(_submission());
    } catch (error) {
      if (!_ownsDraft) return;
      setState(() {
        _saving = false;
        _error = localizedAnimeWitcherAccountError(context, error);
      });
      return;
    }
    if (!_ownsDraft || route == null || !route.isActive) return;
    if (route.isCurrent) {
      navigator.pop(true);
    } else {
      navigator.removeRoute(route, true);
    }
  }

  bool _confirmingDiscard = false;

  Future<void> _confirmDiscard() async {
    if (!_canEdit || !_hasChanges) return;
    _confirmingDiscard = true;
    try {
      final discard = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: Text(
            appText(
              context,
              english: 'Leave without saving?',
              arabic: 'مغادرة دون حفظ؟',
            ),
          ),
          content: Text(
            appText(
              context,
              english: 'Your privacy changes haven’t been saved.',
              arabic: 'لم تُحفظ خيارات الخصوصية التي غيّرتها.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(
                appText(
                  context,
                  english: 'Discard changes',
                  arabic: 'تجاهل التغييرات',
                ),
              ),
            ),
            FilledButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(
                appText(
                  context,
                  english: 'Keep editing',
                  arabic: 'متابعة التعديل',
                ),
              ),
            ),
          ],
        ),
      );
      if (discard == true &&
          mounted &&
          _ownsDraft &&
          ModalRoute.isCurrentOf(context) != false) {
        Navigator.of(context).pop(false);
      }
    } finally {
      _confirmingDiscard = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.owner != null) {
      ref.listen(_privacyOwner, (_, next) {
        if (next != widget.owner && !_retired) setState(() => _retired = true);
      });
      if (!_ownsDraft) {
        return Scaffold(
          appBar: AppPageAppBar.adaptive(
            context,
            title: appText(
              context,
              english: 'Privacy and content',
              arabic: 'الخصوصية والمحتوى',
            ),
          ),
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Text(
                  appText(
                    context,
                    english: 'Your account changed. Reopen Privacy and content to continue.',
                    arabic: 'تغيّر الحساب. افتح إعدادات الخصوصية من جديد.',
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        );
      }
    }
    return PopScope<bool>(
      canPop: !_saving && !_hasChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmDiscard();
      },
      child: _screen(context),
    );
  }

  Widget _screen(BuildContext context) {
    final insets = MediaQuery.paddingOf(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar.adaptive(
        context,
        title: appText(
          context,
          english: 'Privacy and content',
          arabic: 'الخصوصية والمحتوى',
        ),
        canPop: Navigator.of(context).canPop(),
      ),
      body: ListView(
        padding: EdgeInsets.only(
          top: appPageAdaptiveHeaderContentTopInset(context),
          left: insets.left,
          right: insets.right,
          bottom: LayoutConstants.spacingMd + (_hasChanges ? 0 : insets.bottom),
        ),
        children: [
          SettingsGroup(
            title: appText(
              context,
              english: 'Profile visibility',
              arabic: 'ظهور الملف الشخصي',
            ),
            children: [
              _PreferenceTile(
                icon: Icons.favorite_outline_rounded,
                title: appText(
                  context,
                  english: 'Show my favorites to users',
                  arabic: 'إظهار مفضلتي للمستخدمين',
                ),
                value: _settings.showFavoritesToUsers,
                enabled: !_saving,
                onChanged: (value) =>
                    _update(_settings.copyWith(showFavoritesToUsers: value)),
              ),
              _PreferenceTile(
                icon: Icons.forum_outlined,
                title: appText(
                  context,
                  english: 'Show my comments to users',
                  arabic: 'إظهار تعليقاتي للمستخدمين',
                ),
                value: _settings.showCommentsToUsers,
                enabled: !_saving,
                onChanged: (value) =>
                    _update(_settings.copyWith(showCommentsToUsers: value)),
              ),
              _PreferenceTile(
                icon: Icons.rate_review_outlined,
                title: appText(
                  context,
                  english: 'Show my reviews to users',
                  arabic: 'إظهار مراجعاتي للمستخدمين',
                ),
                value: _settings.showReviewsToUsers,
                enabled: !_saving,
                isLast: true,
                onChanged: (value) =>
                    _update(_settings.copyWith(showReviewsToUsers: value)),
              ),
            ],
          ),
          const SizedBox(height: LayoutConstants.spacingLg),
          SettingsGroup(
            title: appText(
              context,
              english: 'Content visibility',
              arabic: 'ظهور المحتوى',
            ),
            children: [
              _PreferenceTile(
                icon: Icons.visibility_off_outlined,
                title: appText(
                  context,
                  english: 'Hide ecchi anime',
                  arabic: 'إخفاء أنميات الإيتشي',
                ),
                subtitle: appText(
                  context,
                  english: 'Hide titles tagged Ecchi in the catalog',
                  arabic: 'من نتائج الكتالوج',
                ),
                value: _settings.hideEcchiAnime,
                enabled: !_saving,
                isLast: true,
                onChanged: (value) =>
                    _update(_settings.copyWith(hideEcchiAnime: value)),
              ),
            ],
          ),
        ],
      ),
      bottomNavigationBar: !_hasChanges && !_saving
          ? null
          : SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_error case final message?)
                      Semantics(
                        liveRegion: true,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            message,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      ),
                    FilledButton.icon(
                      onPressed: _saving || !_hasChanges ? null : _save,
                      icon: _saving
                          ? SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                semanticsLabel: appText(
                                  context,
                                  english: 'Saving',
                                  arabic: 'جارٍ الحفظ',
                                ),
                              ),
                            )
                          : const Icon(Icons.save_outlined),
                      label: Text(
                        appText(
                          context,
                          english: 'Save changes',
                          arabic: 'حفظ التغييرات',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _PreferenceTile extends StatelessWidget {
  const _PreferenceTile({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.value,
    required this.enabled,
    required this.onChanged,
    this.isLast = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool value;
  final bool enabled;
  final bool isLast;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: SettingsTile(
        icon: icon,
        title: title,
        subtitle: subtitle,
        isLast: isLast,
        onTap: enabled ? () => onChanged(!value) : null,
        trailing: ExcludeFocus(
          child: Switch(value: value, onChanged: enabled ? onChanged : null),
        ),
      ),
    );
  }
}
