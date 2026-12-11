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
          title: const Text('مغادرة دون حفظ؟'),
          content: const Text('لم تُحفظ خيارات الخصوصية التي غيّرتها.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('تجاهل التغييرات'),
            ),
            FilledButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('متابعة التعديل'),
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
          appBar: AppPageAppBar.adaptive(context, title: 'الخصوصية والمحتوى'),
          body: const SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.all(24),
                child: Text(
                  'تغيّر الحساب. افتح إعدادات الخصوصية من جديد.',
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
          Padding(
            padding: const EdgeInsets.fromLTRB(
              LayoutConstants.spacingLg,
              LayoutConstants.spacingMd,
              LayoutConstants.spacingLg,
              LayoutConstants.spacingSm,
            ),
            child: Text(
              appText(
                context,
                english: 'These choices are saved to your AnimeWitcher profile. Turning a visibility option off keeps that part of your profile private.',
                arabic: 'تُحفظ هذه الخيارات في ملف AnimeWitcher. إيقاف خيار الظهور يجعل هذا الجزء من ملفك خاصًا.',
              ),
              textAlign: TextAlign.right,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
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
                subtitle: appText(
                  context,
                  english:
                      'Allow other AnimeWitcher users to view your favorites',
                  arabic: 'السماح لمستخدمي AnimeWitcher بعرض مفضلتك',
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
                subtitle: appText(
                  context,
                  english:
                      'Let other users view your comments from your profile',
                  arabic: 'السماح للمستخدمين بعرض تعليقاتك من ملفك',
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
                subtitle: appText(
                  context,
                  english: 'Let other users view your published reviews',
                  arabic: 'السماح للمستخدمين بعرض مراجعاتك المنشورة',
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
                  english: 'Filters titles tagged Ecchi from catalog results. Your library and history are kept.',
                  arabic: 'يخفي الأعمال ذات وسم إيتشي من نتائج الكتالوج، مع الاحتفاظ بمكتبتك وسجلك.',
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
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                semanticsLabel: 'جارٍ الحفظ',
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
    required this.subtitle,
    required this.value,
    required this.enabled,
    required this.onChanged,
    this.isLast = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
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
