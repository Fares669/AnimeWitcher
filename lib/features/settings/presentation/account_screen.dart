import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_config.dart';
import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/utils/account_profile_avatar.dart';
import '../../../core/utils/account_profile_cover.dart';
import '../../../core/utils/artwork_quality.dart';
import '../../../core/utils/layout_constants.dart';
import '../../../core/utils/localized_text.dart';
import '../../../shared/widgets/account_notifications_button.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../../shared/widgets/custom_widgets.dart';
import '../../../shared/widgets/glass_dialog.dart';
import '../../comments/presentation/animewitcher_my_comments_screen.dart';
import '../../more/presentation/more_sidebar_shell.dart';
import 'account_management_screens.dart';
import 'account_privacy_settings_screen.dart';
import 'account_ui_helpers.dart';
import 'widgets/anime3rb_account_section.dart';
import 'widgets/settings_widgets.dart';
import 'widgets/witanime_account_section.dart';

final _accountEmailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

enum _AccountFormMode { signIn, createAccount }

typedef _SettingsOwner = ({String documentId, String uid});

_SettingsOwner? _settingsIdentity(AnimeWitcherProfile? profile) =>
    profile == null ? null : (documentId: profile.documentId, uid: profile.uid);

/// Private management surface, separate from the profile visitors can see.
/// The entry point may pin the account identity when it opens this page.
class AnimeWitcherAccountSettingsScreen extends StatelessWidget {
  const AnimeWitcherAccountSettingsScreen({super.key, this.owner});

  final ({String documentId, String uid})? owner;

  @override
  Widget build(BuildContext context) =>
      AnimeWitcherAccountScreen._settings(key: ValueKey(owner), owner: owner);
}

class AnimeWitcherAccountScreen extends ConsumerStatefulWidget {
  const AnimeWitcherAccountScreen({super.key})
    : _settingsOnly = false,
      _settingsOwner = null;

  const AnimeWitcherAccountScreen._settings({
    super.key,
    required _SettingsOwner? owner,
  })
    : _settingsOnly = true,
      _settingsOwner = owner;

  final bool _settingsOnly;
  final _SettingsOwner? _settingsOwner;

  @override
  ConsumerState<AnimeWitcherAccountScreen> createState() =>
      _AnimeWitcherAccountScreenState();
}

class _AnimeWitcherAccountScreenState
    extends ConsumerState<AnimeWitcherAccountScreen> {
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  _AccountFormMode _mode = _AccountFormMode.signIn;
  bool _submitting = false;
  bool _confirming = false;
  ModalRoute<dynamic>? _confirmationRoute;
  int _ownerRevision = 0;
  _SettingsOwner? _settingsOwner;
  bool _settingsRetired = false;

  String? _formError;
  String? _verificationEmail;
  String? _verificationMessage;
  bool _editedAfterFailure = false;

  void _editSignInDraft() {
    if (_formError == null &&
        _verificationEmail == null &&
        _verificationMessage == null &&
        _editedAfterFailure)
      return;
    setState(() {
      _formError = null;
      _verificationEmail = null;
      _verificationMessage = null;
      _editedAfterFailure = true;
    });
  }

  void _switchFormMode(_AccountFormMode mode) {
    if (mode == _mode) return;
    _passwordController.clear();
    _confirmController.clear();
    _editSignInDraft();
    setState(() => _mode = mode);
  }

  @override
  void initState() {
    super.initState();
    _settingsOwner = widget._settingsOwner;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A prompt must not become valid again after A → signed out → A, even
    // when those events are coalesced into the same frame. Ordinary syncs
    // for the same person do not invalidate a choice.
    ref.listen(animeWitcherAccountControllerProvider, (before, after) {
      final a = before?.asData?.value.profile;
      final b = after.asData?.value.profile;
      if (widget._settingsOnly &&
          !_settingsRetired &&
          _settingsOwner != null &&
          after.asData != null &&
          _settingsIdentity(b) != _settingsOwner) {
        // A profile opened by A does not become a management page for B.
        // Retire it even when A signs out and back in within the same frame.
        _settingsRetired = true;
      }
      if (a?.uid != b?.uid || a?.documentId != b?.documentId) {
        _ownerRevision++;
        final obsolete = _confirmationRoute;
        if (!_submitting && obsolete != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (identical(_confirmationRoute, obsolete)) {
              _finishAccountDialog(obsolete);
            }
          });
        }
      }
    });
    // A background sync can advance lastSyncAt without changing the account
    // page. Keep the complete profile for editing and privacy actions, but
    // only listen to the parts of the snapshot this page actually uses.
    final account = ref.watch(
      animeWitcherAccountControllerProvider.select(
        (state) => (
          profile: state.asData?.value.profile,
          isLoading: state.isLoading,
          error: state.when<Object?>(
            data: (_) => null,
            error: (error, _) => error,
            loading: () => null,
          ),
        ),
      ),
    );
    final profile = account.profile;
    final configured = AnimeWitcherAccountConfig.firebaseConfigured;
    // Missing configuration disables auth, but it is not ongoing work.
    final inProgress = _submitting || account.isLoading;
    final busy = inProgress || !configured;
    final canPop = !MorePaneScope.of(context) && Navigator.of(context).canPop();
    // In the extended Scaffold body, MediaQuery already includes the full
    // app bar. Read the actual safe area here so it is only applied once.
    final headerTop = appPageAdaptiveHeaderContentTopInset(context);

    if (widget._settingsOnly) {
      final identity = _settingsIdentity(profile);
      _settingsOwner ??= identity;
      if (identity != null && identity != _settingsOwner) {
        _settingsRetired = true;
      }
      return _buildSettingsPage(
        _settingsRetired || identity != _settingsOwner ? null : profile,
        busy: busy,
        loading: account.isLoading && !_settingsRetired,
        configured: configured,
        headerTop: headerTop,
      );
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar.adaptive(
        context,
        // A large title should only reserve the actual notification-button
        // width plus its gutter, not the generic multi-action space.
        titleActionClearance: kMinInteractiveDimension + 8,
        title: appText(context, english: 'Account', arabic: 'الحساب'),
        canPop: canPop,
        actions: [
          if (profile != null)
            const AccountNotificationsButton(containLargeBadge: true),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // A window with a second column to put the management rows in shows
          // the whole account at once; stacked in one column they ran past the
          // bottom of the screen and sign out had to be scrolled to.
          if (profile != null && constraints.maxWidth >= 900) {
            return Padding(
              padding: EdgeInsets.only(top: headerTop),
              child: _buildSignedInWide(profile, busy),
            );
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: EdgeInsets.only(top: headerTop, bottom: 100),
                children: [
                  const SizedBox(height: LayoutConstants.spacingMd),
                  if (profile != null)
                    _buildSignedIn(profile, busy)
                  else
                    _buildSignedOut(
                      busy,
                      account.error,
                      inProgress: inProgress,
                    ),
                  _anime3rbAccountTile(),
                  _witanimeAccountTile(),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _anime3rbAccountTile() => const Anime3rbAccountSection();

  Widget _witanimeAccountTile() => const WitanimeAccountSection();

  Widget _buildSettingsPage(
    AnimeWitcherProfile? profile, {
    required bool busy,
    required bool loading,
    required bool configured,
    required double headerTop,
  }) {
    final insets = MediaQuery.paddingOf(context);
    final title = appText(
      context,
      english: 'Account settings',
      arabic: 'إعدادات الحساب',
    );
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar.adaptive(
        context,
        title: title,
        canPop: Navigator.of(context).canPop(),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: profile == null
              ? Padding(
                  padding: EdgeInsets.fromLTRB(
                    LayoutConstants.spacingLg,
                    headerTop,
                    LayoutConstants.spacingLg,
                    insets.bottom,
                  ),
                  child: Center(
                    child: loading
                        ? const CircularProgressIndicator()
                        : Semantics(
                            liveRegion: true,
                            child: Text(
                              _settingsRetired
                                  ? appText(
                                      context,
                                      english:
                                          'Your account changed. Reopen Account settings to continue.',
                                      arabic:
                                          'تغيّر الحساب. افتح إعدادات الحساب من جديد للمتابعة.',
                                    )
                                  : appText(
                                      context,
                                      english:
                                          'Sign in to manage your account settings.',
                                      arabic:
                                          'سجّل الدخول لإدارة إعدادات حسابك.',
                                    ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                  ),
                )
              : ListView(
                  padding: EdgeInsets.fromLTRB(
                    insets.left,
                    headerTop + LayoutConstants.spacingMd,
                    insets.right,
                    insets.bottom + LayoutConstants.spacingLg,
                  ),
                  children: [
                    _buildSettingsIdentity(profile),
                    if (!configured)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: _ErrorBanner(
                          message: appText(
                            context,
                            english:
                                'Account sync is unavailable in this build.',
                            arabic: 'مزامنة الحساب غير متاحة في هذه النسخة.',
                          ),
                        ),
                      ),
                    SettingsGroup(
                      title: appText(
                        context,
                        english: 'Profile and privacy',
                        arabic: 'الملف الشخصي والخصوصية',
                      ),
                      children: [
                        _editProfileTile(profile, busy),
                        _privacyTile(profile, busy),
                      ],
                    ),
                    SettingsGroup(
                      title: appText(
                        context,
                        english: 'Security',
                        arabic: 'الأمان',
                      ),
                      children: [
                        if (_usesPassword(profile)) ...[
                          _emailTile(profile, busy),
                          _passwordTile(profile, busy),
                        ],
                        _signOutTile(profile, busy),
                      ],
                    ),
                    _buildDangerGroup(profile, busy),
                    _anime3rbAccountTile(),
                    _witanimeAccountTile(),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildSettingsIdentity(AnimeWitcherProfile profile) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final name = accountPublicName(profile);
    final email = profile.email?.trim() ?? '';
    final photo = profile.photoUrl?.trim() ?? '';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: LayoutConstants.spacingMd),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: settingsTileColor(colors),
          border: Border.all(
            color: colors.outlineVariant.withValues(alpha: 0.5),
          ),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Padding(
          padding: const EdgeInsets.all(LayoutConstants.spacingMd),
          child: Row(
            children: [
              CircleAvatar(
                radius: 24,
                backgroundColor: colors.primaryContainer,
                foregroundImage: photo.isEmpty
                    ? null
                    : AccountProfileAvatar(NetworkImage(photo)),
                onForegroundImageError: photo.isEmpty ? null : (_, _) {},
                child: Icon(
                  Icons.person_rounded,
                  color: colors.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: LayoutConstants.spacingMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name.isEmpty ? 'AnimeWitcher' : name,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (email.isNotEmpty) _RevealableEmail(email: email),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSignedOut(
    bool busy,
    Object? asyncError, {
    required bool inProgress,
  }) {
    final colors = Theme.of(context).colorScheme;
    final isCreate = _mode == _AccountFormMode.createAccount;
    return Column(
      children: [
        if (!AnimeWitcherAccountConfig.firebaseConfigured)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              LayoutConstants.spacingLg,
              LayoutConstants.spacingMd,
              LayoutConstants.spacingLg,
              0,
            ),
            child: _ErrorBanner(
              message: appText(
                context,
                english: 'Account sync is unavailable in this build.',
                arabic: 'مزامنة الحساب غير متاحة في هذه النسخة.',
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: LayoutConstants.spacingLg,
            vertical: LayoutConstants.spacingMd,
          ),
          child: Column(
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.13),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.cloud_sync_rounded,
                  size: 36,
                  color: colors.primary,
                ),
              ),
              const SizedBox(height: LayoutConstants.spacingMd),
              Text(
                appText(
                  context,
                  english: 'Account sync',
                  arabic: 'مزامنة الحساب',
                ),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: LayoutConstants.spacingSm),
              Text(
                appText(
                  context,
                  english: 'Sync watch progress and lists across devices.',
                  arabic: 'زامن تقدّم المشاهدة وقوائمك بين أجهزتك.',
                ),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
        SettingsGroup(
          title: appText(
            context,
            english: isCreate ? 'Create a new account' : 'Sign in',
            arabic: isCreate ? 'إنشاء حساب جديد' : 'تسجيل الدخول',
          ),
          children: [
            Padding(
              padding: const EdgeInsets.all(LayoutConstants.spacingMd),
              child: AutofillGroup(
                onDisposeAction: AutofillContextAction.cancel,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SegmentedButton<_AccountFormMode>(
                      segments: [
                        ButtonSegment<_AccountFormMode>(
                          value: _AccountFormMode.signIn,
                          icon: const Icon(Icons.login_rounded),
                          label: Text(
                            appText(
                              context,
                              english: 'Sign in',
                              arabic: 'دخول',
                            ),
                          ),
                        ),
                        ButtonSegment<_AccountFormMode>(
                          value: _AccountFormMode.createAccount,
                          icon: const Icon(Icons.person_add_alt_1_rounded),
                          label: Text(
                            appText(
                              context,
                              english: 'New account',
                              arabic: 'حساب جديد',
                            ),
                          ),
                        ),
                      ],
                      selected: <_AccountFormMode>{_mode},
                      onSelectionChanged: busy
                          ? null
                          : (selection) => _switchFormMode(selection.first),
                    ),
                    const SizedBox(height: LayoutConstants.spacingLg),
                    if (isCreate) ...[
                      CustomTextField(
                        controller: _nameController,
                        enabled: !busy,
                        onChanged: (_) => _editSignInDraft(),
                        autofillHints: [AutofillHints.nickname],

                        decoration: InputDecoration(
                          labelText: appText(
                            context,
                            english: 'Username',
                            arabic: 'اسم المستخدم',
                          ),
                        ),
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: LayoutConstants.spacingMd),
                    ],
                    CustomTextField(
                      controller: _emailController,
                      enabled: !busy,
                      onChanged: (_) => _editSignInDraft(),
                      autofillHints: [AutofillHints.email],
                      textDirection: TextDirection.ltr,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: appText(
                          context,
                          english: 'Email address',
                          arabic: 'البريد الإلكتروني',
                        ),
                      ),
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: LayoutConstants.spacingMd),
                    CustomTextField(
                      controller: _passwordController,
                      enabled: !busy,
                      onChanged: (_) => _editSignInDraft(),
                      autofillHints: [
                        isCreate
                            ? AutofillHints.newPassword
                            : AutofillHints.password,
                      ],

                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: appText(
                          context,
                          english: 'Password',
                          arabic: 'كلمة المرور',
                        ),
                      ),
                      obscureText: true,
                      textInputAction: isCreate
                          ? TextInputAction.next
                          : TextInputAction.done,
                      onSubmitted: (_) {
                        if (!isCreate && !busy) _submitEmail();
                      },
                    ),
                    if (isCreate) ...[
                      const SizedBox(height: LayoutConstants.spacingMd),
                      CustomTextField(
                        controller: _confirmController,
                        enabled: !busy,
                        onChanged: (_) => _editSignInDraft(),
                        autofillHints: [AutofillHints.newPassword],

                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                          labelText: appText(
                            context,
                            english: 'Confirm password',
                            arabic: 'تأكيد كلمة المرور',
                          ),
                        ),
                        obscureText: true,
                        onSubmitted: (_) {
                          if (!busy) _submitEmail();
                        },
                      ),
                    ],
                    if (_formError ??
                            (_editedAfterFailure || asyncError == null
                                ? null
                                : _localizedError(asyncError))
                        case final message?) ...[
                      const SizedBox(height: LayoutConstants.spacingMd),
                      Semantics(
                        liveRegion: true,
                        child: _ErrorBanner(message: message),
                      ),
                    ],
                    const SizedBox(height: LayoutConstants.spacingLg),
                    if (_verificationEmail != null)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: busy ? null : _resendVerification,
                          child: Text(
                            appText(
                              context,
                              english: 'Resend verification email',
                              arabic: 'إعادة إرسال رسالة التحقق',
                            ),
                          ),
                        ),
                      ),
                    if (_verificationMessage case final message?)
                      Semantics(liveRegion: true, child: Text(message)),
                    FilledButton.icon(
                      onPressed: busy ? null : _submitEmail,
                      icon: inProgress
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              isCreate
                                  ? Icons.person_add_alt_1_rounded
                                  : Icons.login_rounded,
                            ),
                      label: Text(
                        appText(
                          context,
                          english: isCreate ? 'Create account' : 'Sign in',
                          arabic: isCreate ? 'إنشاء الحساب' : 'تسجيل الدخول',
                        ),
                      ),
                    ),
                    if (!isCreate)
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: TextButton(
                          onPressed: busy ? null : _showPasswordResetDialog,
                          child: Text(
                            appText(
                              context,
                              english: 'Forgot password?',
                              arabic: 'نسيت كلمة المرور؟',
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// The account in one column, for a handset or a narrow window.
  Widget _buildSignedIn(AnimeWitcherProfile profile, bool busy) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: LayoutConstants.spacingMd,
          ),
          child: _buildIdentityBanner(profile),
        ),
        _buildManageGroup(profile, busy),
        const SizedBox(height: LayoutConstants.spacingSm),
        _buildDangerGroup(profile, busy),
      ],
    );
  }

  /// The account on a wide window: who you are across the top, and what you
  /// can do about it underneath.
  ///
  /// The actions are the same rows the settings panes use — one panel, a
  /// glyph, a name, a hairline between. A board of cards here made one section
  /// of the app look like a different app to the section beside it.
  Widget _buildSignedInWide(AnimeWitcherProfile profile, bool busy) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        LayoutConstants.spacingMd,
        LayoutConstants.spacingSm,
        LayoutConstants.spacingMd,
        100,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: LayoutConstants.contentMaxWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildIdentityBanner(profile),
              _buildManageGroup(profile, busy),
              const SizedBox(height: LayoutConstants.spacingSm),
              _buildDangerGroup(profile, busy),
              _anime3rbAccountTile(),
              _witanimeAccountTile(),
            ],
          ),
        ),
      ),
    );
  }

  /// The account across the top of its page: cover behind, avatar and name on
  /// it, the way a profile header reads everywhere else.
  Widget _buildIdentityBanner(AnimeWitcherProfile profile) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final largeText = MediaQuery.textScalerOf(context).scale(14) >= 20;
    final photoUrl = profile.photoUrl?.trim() ?? '';
    final coverUrl = profile.coverUrl?.trim() ?? '';
    final name = accountPublicName(profile);
    final email = profile.email?.trim() ?? '';
    final bio = profile.bio?.trim() ?? '';
    final country = profile.country?.trim() ?? '';
    final birthYear = profile.birthYear?.trim() ?? '';

    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Stack(
        children: [
          Positioned.fill(
            child: coverUrl.isEmpty
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: AlignmentDirectional.topStart,
                        end: AlignmentDirectional.bottomEnd,
                        colors: [
                          colors.primaryContainer,
                          colors.secondaryContainer,
                        ],
                      ),
                    ),
                  )
                // Decode with the displayed width instead of using the
                // original cover's full-size bitmap to paint the banner.
                : ArtworkDecode(
                    paintedWidth: MediaQuery.sizeOf(context).width,
                    builder: (context, decodeWidth) => Image(
                      image: ResizeImage.resizeIfNeeded(
                        decodeWidth,
                        null,
                        accountProfileCover(profile.uid, coverUrl),
                      ),
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.primaryContainer,
                        ),
                      ),
                    ),
                  ),
          ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: AlignmentDirectional.centerStart,
                  end: AlignmentDirectional.centerEnd,
                  colors: [
                    Colors.black.withValues(alpha: 0.78),
                    Colors.black.withValues(alpha: 0.35),
                  ],
                ),
              ),
            ),
          ),
          // Retain the usual cover height, but allow a long, intentionally
          // revealed address or large type to extend it without clipping.
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 168),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: LayoutConstants.spacingLg,
                vertical: largeText ? LayoutConstants.spacingSm : 0,
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.22),
                    ),
                    child: CircleAvatar(
                      radius: 46,
                      backgroundColor: colors.primaryContainer,
                      foregroundImage: photoUrl.isEmpty
                          ? null
                          : AccountProfileAvatar(NetworkImage(photoUrl)),
                      onForegroundImageError: photoUrl.isEmpty
                          ? null
                          : (_, _) {},
                      child: Icon(
                        Icons.person_rounded,
                        size: 44,
                        color: colors.onPrimaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(width: LayoutConstants.spacingMd),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          // The address is private, not a fallback username.
                          name.isEmpty ? 'AnimeWitcher' : name,
                          maxLines: largeText ? null : 1,
                          overflow: largeText
                              ? TextOverflow.clip
                              : TextOverflow.ellipsis,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (email.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          _RevealableEmail(
                            email: email,
                            color: Colors.white.withValues(alpha: 0.82),
                          ),
                        ],
                        if (bio.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            bio,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: Colors.white.withValues(alpha: 0.78),
                            ),
                          ),
                        ],
                        if (country.isNotEmpty || birthYear.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              if (country.isNotEmpty)
                                _BannerFact(
                                  icon: Icons.public_rounded,
                                  label: country,
                                ),
                              if (birthYear.isNotEmpty)
                                _BannerFact(
                                  icon: Icons.cake_rounded,
                                  label: birthYear,
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  bool _usesPassword(AnimeWitcherProfile profile) =>
      profile.hasPasswordProvider ||
      (profile.providerIds.isEmpty &&
          profile.signInMethod == AnimeWitcherSignInMethod.email);

  SettingsTile _editProfileTile(AnimeWitcherProfile profile, bool busy) =>
      SettingsTile(
        icon: Icons.manage_accounts_rounded,
        title: appText(
          context,
          english: 'Edit profile',
          arabic: 'تعديل الملف الشخصي',
        ),
        onTap: busy ? null : () => _openProfileEditor(profile),
      );

  SettingsTile _privacyTile(AnimeWitcherProfile profile, bool busy) =>
      SettingsTile(
        icon: Icons.privacy_tip_outlined,
        title: appText(
          context,
          english: 'Privacy and content',
          arabic: 'الخصوصية والمحتوى',
        ),
        subtitle: appText(
          context,
          english: 'Profile visibility and ecchi content filtering',
          arabic: 'ظهور الملف الشخصي وفلترة محتوى الإيتشي',
        ),
        onTap: busy ? null : () => _openPrivacySettings(profile),
      );

  SettingsTile _emailTile(AnimeWitcherProfile profile, bool busy) =>
      SettingsTile(
        icon: Icons.alternate_email_rounded,
        title: appText(
          context,
          english: 'Change email',
          arabic: 'تغيير البريد الإلكتروني',
        ),
        subtitle: appText(
          context,
          english: 'The new address must be verified',
          arabic: 'يجب التحقق من البريد الجديد',
        ),
        subtitleIsDescription: true,
        onTap: busy ? null : () => _openEmailEditor(profile),
      );

  SettingsTile _passwordTile(AnimeWitcherProfile profile, bool busy) =>
      SettingsTile(
        icon: Icons.password_rounded,
        title: appText(
          context,
          english: 'Change password',
          arabic: 'تغيير كلمة المرور',
        ),
        subtitle: appText(
          context,
          english: 'Confirm your current password first',
          arabic: 'أكد كلمة المرور الحالية أولًا',
        ),
        subtitleIsDescription: true,
        onTap: busy ? null : () => _openPasswordEditor(profile),
      );

  SettingsTile _signOutTile(AnimeWitcherProfile profile, bool busy) =>
      SettingsTile(
        icon: Icons.logout_rounded,
        title: appText(context, english: 'Sign out', arabic: 'تسجيل الخروج'),
        isLast: true,
        onTap: busy ? null : () => _signOut(profile),
      );

  Widget _buildManageGroup(AnimeWitcherProfile profile, bool busy) =>
      SettingsGroup(
        title: appText(
          context,
          english: 'Manage account',
          arabic: 'إدارة الحساب',
        ),
        children: [
          _editProfileTile(profile, busy),
          _privacyTile(profile, busy),
          SettingsTile(
            icon: Icons.chat_bubble_outline_rounded,
            title: appText(context, english: 'My comments', arabic: 'تعليقاتي'),
            onTap: busy ? null : _openMyComments,
          ),
          SettingsTile(
            icon: Icons.rate_review_outlined,
            title: appText(context, english: 'My reviews', arabic: 'مراجعاتي'),
            onTap: busy ? null : _openMyReviews,
          ),
          if (_usesPassword(profile)) ...[
            _emailTile(profile, busy),
            _passwordTile(profile, busy),
          ],
          _signOutTile(profile, busy),
        ],
      );

  Widget _buildDangerGroup(AnimeWitcherProfile profile, bool busy) {
    return SettingsGroup(
      title: appText(context, english: 'Danger zone', arabic: 'منطقة حساسة'),
      children: [
        SettingsTile(
          icon: Icons.delete_forever_rounded,
          leading: widget._settingsOnly
              ? Icon(
                  Icons.delete_forever_rounded,
                  size: 21,
                  color: Theme.of(context).colorScheme.error,
                )
              : null,
          title: appText(
            context,
            english: 'Delete account',
            arabic: 'حذف الحساب',
          ),
          subtitle: appText(
            context,
            english: 'Request permanent deletion from AnimeWitcher',
            arabic: 'طلب حذف الحساب نهائيًا من AnimeWitcher',
          ),
          isLast: true,
          onTap: busy ? null : () => _deleteAccount(profile),
        ),
      ],
    );
  }

  Future<void> _openProfileEditor(AnimeWitcherProfile profile) async {
    final revision = _ownerRevision;
    if (!_activePage || !_canActOn(profile, revision)) return;
    final editor = MaterialPageRoute<bool>(
      builder: (_) => AnimeWitcherProfileEditScreen(
        profile: profile,
        bindToCurrentAccount: true,
      ),
    );
    if (await Navigator.of(context).push<bool>(editor) != true || !mounted) {
      return;
    }
    // A full-page editor keeps the account ticker muted during the return
    // transition. Wait until that page has actually left before notifying.
    await editor.completed;
    if (mounted && _activePage && _canActOn(profile, revision)) {
      _showMessage(
        appText(
          context,
          english: 'Your account profile was updated.',
          arabic: 'تم تحديث الملف الشخصي للحساب.',
        ),
      );
    }
  }

  Future<void> _openMyComments() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const AnimeWitcherMyCommentsScreen(),
      ),
    );
  }

  Future<void> _openMyReviews() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const AnimeWitcherMyCommentsScreen(isReviews: true),
      ),
    );
  }

  Future<void> _openPrivacySettings(AnimeWitcherProfile profile) async {
    final revision = _ownerRevision;
    if (!_activePage || !_canActOn(profile, revision)) return;
    final route = MaterialPageRoute<bool>(
      builder: (_) => AnimeWitcherPrivacySettingsScreen(
        initialSettings: profile.privacySettings,
        owner: (documentId: profile.documentId, uid: profile.uid),
      ),
    );
    if (await Navigator.of(context).push<bool>(route) != true || !mounted) {
      return;
    }
    await route.completed;
    if (_activePage && _canActOn(profile, revision)) {
      _showMessage(
        appText(
          context,
          english: 'Privacy and content preferences were updated.',
          arabic: 'تم تحديث تفضيلات الخصوصية والمحتوى.',
        ),
      );
    }
  }

  Future<void> _openEmailEditor(AnimeWitcherProfile profile) async {
    final revision = _ownerRevision;
    if (!_activePage || !_canActOn(profile, revision)) return;
    final route = MaterialPageRoute<bool>(
      builder: (_) => AnimeWitcherChangeEmailScreen(
        profile: profile,
        bindToCurrentAccount: true,
      ),
    );
    if (await Navigator.of(context).push<bool>(route) != true || !mounted) {
      return;
    }
    await route.completed;
    if (_activePage &&
        (_canActOn(profile, revision) || _justSignedOut(revision))) {
      _showMessage(
        appText(
          context,
          english: 'Verification link sent to the new email. Confirm it, then sign in again.',
          arabic: 'أُرسل رابط التحقق إلى البريد الجديد. أكده ثم سجل الدخول مرة ثانية.',
        ),
      );
      _leaveSettingsIfSignedOut(revision);
    }
  }

  Future<void> _openPasswordEditor(AnimeWitcherProfile profile) async {
    final revision = _ownerRevision;
    if (!_activePage || !_canActOn(profile, revision)) return;
    final route = MaterialPageRoute<bool>(
      builder: (_) => AnimeWitcherChangePasswordScreen(
        profile: profile,
        bindToCurrentAccount: true,
      ),
    );
    if (await Navigator.of(context).push<bool>(route) != true || !mounted) {
      return;
    }
    await route.completed;
    if (_activePage && _canActOn(profile, revision)) {
      _showMessage(
        appText(
          context,
          english: 'Your password was changed.',
          arabic: 'تم تغيير كلمة المرور.',
        ),
      );
    }
  }

  bool get _activePage =>
      mounted &&
      TickerMode.valuesOf(context).enabled &&
      ModalRoute.of(context)?.isCurrent == true;

  bool _canActOn(AnimeWitcherProfile expected, int revision) {
    if (!mounted ||
        _submitting ||
        _settingsRetired ||
        revision != _ownerRevision ||
        !TickerMode.valuesOf(context).enabled) {
      return false;
    }
    final current = ref
        .read(animeWitcherAccountControllerProvider)
        .asData
        ?.value
        .profile;
    return current?.uid == expected.uid &&
        current?.documentId == expected.documentId;
  }

  bool _justSignedOut(int revision) =>
      mounted &&
      _ownerRevision == revision + 1 &&
      ref
              .read(animeWitcherAccountControllerProvider)
              .asData
              ?.value
              .isSignedIn ==
          false;

  void _leaveSettingsIfSignedOut(int revision) {
    if (_activePage && widget._settingsOnly && _justSignedOut(revision)) {
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _deleteAccount(AnimeWitcherProfile profile) async {
    final revision = _ownerRevision;
    if (_confirming || !_activePage || !_canActOn(profile, revision)) {
      return;
    }
    _confirming = true;
    try {
      if (!await _confirmDeletion(profile) ||
          !_activePage ||
          !_canActOn(profile, revision)) {
        return;
      }
    } finally {
      _confirmationRoute = null;
      _confirming = false;
    }
    setState(() => _submitting = true);
    try {
      await ref
          .read(animeWitcherAccountControllerProvider.notifier)
          .deleteAccount();
      if (!mounted || !_activePage) return;
      // A successful request normally signs this person out. A replacement
      // account must not inherit success or failure messages from this one.
      if (revision == _ownerRevision || _justSignedOut(revision)) {
        _showMessage(
          appText(
            context,
            english: 'The account deletion request was sent.',
            arabic: 'تم إرسال طلب حذف الحساب.',
          ),
        );
        _leaveSettingsIfSignedOut(revision);
      }
    } catch (error) {
      if (_activePage && revision == _ownerRevision) {
        _showMessage(_localizedError(error), isError: true);
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<bool> _confirmDeletion(AnimeWitcherProfile profile) async {
    final name = accountPublicName(profile);
    final displayName = name.isEmpty ? 'AnimeWitcher' : name;
    final email = profile.email?.trim() ?? '';
    // A generic pop(true) is not the dialog's explicit confirmation.
    final approval = Object();
    final result = await showGlassDialog<Object>(
      context: context,
      builder: (dialogContext) {
        _confirmationRoute = ModalRoute.of(dialogContext);
        return AlertDialog(
          scrollable: true,
          icon: Icon(
            Icons.warning_amber_rounded,
            color: Theme.of(dialogContext).colorScheme.error,
          ),
          title: Text(
            appText(
              dialogContext,
              english: 'Delete $displayName?',
              arabic: 'حذف حساب $displayName؟',
            ),
          ),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (email.isNotEmpty) ...[
                Text(
                  maskedAccountEmail(email),
                  textAlign: TextAlign.center,
                  textDirection: TextDirection.ltr,
                ),
                const SizedBox(height: 12),
              ],
              Text(
                appText(
                  dialogContext,
                  english:
                      'This requests permanent deletion and signs you out now.',
                  arabic: 'سنطلب حذف الحساب نهائيًا ونسجّل خروجك فورًا.',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => _answerAccountDialog(dialogContext),
              child: Text(
                appText(dialogContext, english: 'Cancel', arabic: 'إلغاء'),
              ),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error,
                foregroundColor: Theme.of(dialogContext).colorScheme.onError,
              ),
              onPressed: () => _answerAccountDialog(dialogContext, approval),
              child: Text(
                appText(
                  dialogContext,
                  english: 'Delete account',
                  arabic: 'حذف الحساب',
                ),
              ),
            ),
          ],
        );
      },
    );
    return identical(result, approval);
  }

  Future<void> _submitEmail() async {
    if (_submitting) return;

    void explain(String message) => setState(() => _formError = message);
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    final isCreate = _mode == _AccountFormMode.createAccount;
    if (email.isEmpty || password.isEmpty) {
      explain(
        appText(
          context,
          english: 'Enter your email address and password.',
          arabic: 'أدخل البريد الإلكتروني وكلمة المرور.',
        ),
      );
      return;
    }
    if (!_accountEmailPattern.hasMatch(email)) {
      explain(
        appText(
          context,
          english: 'Enter a valid email address.',
          arabic: 'أدخل بريدًا إلكترونيًا صحيحًا.',
        ),
      );
      return;
    }
    if (isCreate) {
      final userName = _nameController.text.trim();
      if (userName.length < 5 || userName.length > 25) {
        explain(
          appText(
            context,
            english: 'The user name must contain 5 to 25 characters.',
            arabic: 'يجب أن يتكون اسم المستخدم من 5 إلى 25 حرفًا.',
          ),
        );
        return;
      }
      if (!AnimeWitcherAccountConfig.isTrustedRegistrationEmail(email)) {
        explain(
          appText(
            context,
            english: 'Use a Gmail, Outlook, or Yahoo email address.',
            arabic: 'استخدم بريد Gmail أو Outlook أو Yahoo.',
          ),
        );
        return;
      }
      if (password.length < 6) {
        explain(
          appText(
            context,
            english: 'The password must contain at least six characters.',
            arabic: 'يجب أن تحتوي كلمة المرور على 6 أحرف على الأقل.',
          ),
        );
        return;
      }
      if (password != _confirmController.text) {
        explain(
          appText(
            context,
            english: 'The two passwords do not match.',
            arabic: 'كلمتا المرور غير متطابقتين.',
          ),
        );
        return;
      }
    }

    setState(() {
      _submitting = true;
      _formError = null;
      _verificationEmail = null;
      _verificationMessage = null;
      _editedAfterFailure = false;
    });
    try {
      final controller = ref.read(
        animeWitcherAccountControllerProvider.notifier,
      );
      if (isCreate) {
        await controller.createEmailAccount(
          userName: _nameController.text.trim(),
          email: email,
          password: password,
        );
        if (!mounted) return;
        setState(() => _mode = _AccountFormMode.signIn);
        _passwordController.clear();
        _confirmController.clear();
        _showMessage(
          appText(
            context,
            english: 'Account created. Open the verification link sent to your email, then sign in.',
            arabic: 'تم إنشاء الحساب. افتح رابط التحقق المرسل إلى بريدك ثم سجل الدخول.',
          ),
        );
      } else {
        await controller.signInWithEmail(email: email, password: password);
        if (mounted) TextInput.finishAutofillContext();
      }
    } catch (error) {
      if (!mounted) return;
      explain(_localizedError(error));
      if (error is AnimeWitcherAccountException &&
          error.code == 'email-not-verified') {
        setState(() => _verificationEmail = email);
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _signOut(AnimeWitcherProfile profile) async {
    final revision = _ownerRevision;
    if (_confirming || !_activePage || !_canActOn(profile, revision)) {
      return;
    }
    _confirming = true;
    try {
      await showGlassDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          _confirmationRoute = ModalRoute.of(dialogContext);
          return _AccountSignOutDialog(
            signOut: () async {
              if (!_canActOn(profile, revision)) return;
              setState(() => _submitting = true);
              try {
                await ref
                    .read(animeWitcherAccountControllerProvider.notifier)
                    .signOut();
              } catch (_) {
                if (mounted && revision == _ownerRevision) rethrow;
              } finally {
                if (mounted) setState(() => _submitting = false);
              }
            },
          );
        },
      );
      if (mounted && widget._settingsOnly) {
        final dialog = _confirmationRoute;
        if (dialog != null) await dialog.completed;
        _leaveSettingsIfSignedOut(revision);
      }
    } finally {
      _confirmationRoute = null;
      _confirming = false;
    }
  }

  Future<void> _showPasswordResetDialog() async {
    final auth = ref.read(animeWitcherAccountControllerProvider.notifier);
    final requested = await showGlassDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _PasswordResetRequestDialog(
        initialEmail: _emailController.text,
        request: auth.sendPasswordResetEmail,
      ),
    );
    if (requested == true && mounted) {
      _showMessage(
        appText(
          context,
          english: 'If this address is linked to an account, you’ll receive a password reset link.',
          arabic:
              'إذا كان البريد مرتبطًا بحساب، فسيصلك رابط استعادة كلمة المرور.',
        ),
      );
    }
  }

  Future<void> _resendVerification() async {
    final email = _verificationEmail;
    if (_submitting || email == null || email != _emailController.text.trim())
      return;
    final password = _passwordController.text;
    if (password.isEmpty) return;
    setState(() {
      _submitting = true;
      _verificationMessage = appText(
        context,
        english: 'Resending verification email…',
        arabic: 'جارٍ إعادة إرسال رسالة التحقق…',
      );
    });
    try {
      await ref
          .read(animeWitcherAccountControllerProvider.notifier)
          .resendEmailVerification(email: email, password: password);
      if (!mounted) return;
      setState(() {
        _verificationEmail = null;
        _verificationMessage = appText(
          context,
          english: 'Verification email resent.',
          arabic: 'تم إرسال رسالة التحقق مرة ثانية.',
        );
      });
    } catch (error) {
      if (mounted)
        setState(() => _verificationMessage = _localizedError(error));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  String _localizedError(Object error) {
    return localizedAnimeWitcherAccountError(context, error);
  }

  void _showMessage(String message, {bool isError = false}) {
    showAnimeWitcherAccountMessage(context, message, isError: isError);
  }
}

// A delayed button event must never pop an unrelated route.
void _answerAccountDialog(BuildContext context, [Object? result]) {
  if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
    Navigator.of(context).pop(result);
  }
}

void _finishAccountDialog(ModalRoute<dynamic> route) {
  if (route.isCurrent) {
    route.navigator?.pop();
  } else if (route.isActive) {
    route.navigator?.removeRoute(route);
  }
}

class _AccountSignOutDialog extends StatefulWidget {
  const _AccountSignOutDialog({required this.signOut});
  final Future<void> Function() signOut;

  @override
  State<_AccountSignOutDialog> createState() => _AccountSignOutDialogState();
}

class _AccountSignOutDialogState extends State<_AccountSignOutDialog> {
  bool _pending = false;
  String? _error;

  Future<void> _confirm() async {
    if (!mounted || _pending) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;

    setState(() {
      _pending = true;
      _error = null;
    });
    try {
      await widget.signOut();
      if (!mounted) return;
      _finishAccountDialog(route);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _pending = false;
        _error = localizedAnimeWitcherAccountError(context, error);
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_pending,
    child: AlertDialog(
      scrollable: true,
      title: Text(
        appText(context, english: 'Sign out?', arabic: 'تسجيل الخروج؟'),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            appText(
              context,
              english: 'Your local data stays on this device.',
              arabic: 'تبقى بياناتك المحلية على هذا الجهاز.',
            ),
          ),
          if (_error case final error?) ...[
            const SizedBox(height: 12),
            Semantics(liveRegion: true, child: _ErrorBanner(message: error)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _pending ? null : () => _answerAccountDialog(context),
          child: Text(appText(context, english: 'Cancel', arabic: 'إلغاء')),
        ),
        FilledButton(
          onPressed: _pending ? null : _confirm,
          child: Text(
            _pending
                ? appText(
                    context,
                    english: 'Signing out…',
                    arabic: 'جارٍ تسجيل الخروج…',
                  )
                : appText(context, english: 'Sign out', arabic: 'خروج'),
          ),
        ),
      ],
    ),
  );
}

class _PasswordResetRequestDialog extends StatefulWidget {
  const _PasswordResetRequestDialog({
    required this.initialEmail,
    required this.request,
  });

  final String initialEmail;
  final Future<void> Function(String) request;

  @override
  State<_PasswordResetRequestDialog> createState() =>
      _PasswordResetRequestDialogState();
}

class _PasswordResetRequestDialogState
    extends State<_PasswordResetRequestDialog> {
  late final _email = TextEditingController(text: widget.initialEmail);
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending) return;
    final email = _email.text.trim();
    if (!_accountEmailPattern.hasMatch(email)) {
      setState(
        () => _error = appText(
          context,
          english: 'Enter a valid email address.',
          arabic: 'أدخل بريدًا إلكترونيًا صحيحًا.',
        ),
      );
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.request(email);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = localizedAnimeWitcherAccountError(context, error);
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_sending,
    child: AlertDialog(
      scrollable: true,
      title: Text(
        appText(
          context,
          english: 'Reset password',
          arabic: 'استعادة كلمة المرور',
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CustomTextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            enableSuggestions: false,
            enabled: !_sending,
            decoration: InputDecoration(
              labelText: appText(
                context,
                english: 'Email address',
                arabic: 'البريد الإلكتروني',
              ),
            ),
            onSubmitted: (_) => _send(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          if (_error case final error?) ...[
            const SizedBox(height: 12),
            Semantics(liveRegion: true, child: _ErrorBanner(message: error)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _sending ? null : () => Navigator.of(context).pop(false),
          child: Text(appText(context, english: 'Cancel', arabic: 'إلغاء')),
        ),
        FilledButton(
          onPressed: _sending ? null : _send,
          child: Text(
            _sending
                ? appText(context, english: 'Sending…', arabic: 'جارٍ الإرسال…')
                : appText(context, english: 'Send', arabic: 'إرسال'),
          ),
        ),
      ],
    ),
  );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: colors.onErrorContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: colors.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

/// An address kept covered until its owner asks for it.
///
/// This page is opened in front of other people — a shared screen, a stream,
/// a screenshot of a bug — and an address on it is the one thing here worth
/// keeping to yourself. It starts hidden and the eye shows it.
class _RevealableEmail extends StatefulWidget {
  const _RevealableEmail({required this.email, this.color});

  final String email;

  /// Set when the address is drawn over artwork rather than over a surface.
  final Color? color;

  @override
  State<_RevealableEmail> createState() => _RevealableEmailState();
}

class _RevealableEmailState extends State<_RevealableEmail> {
  bool _shown = false;

  @override
  void didUpdateWidget(covariant _RevealableEmail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.email != oldWidget.email) _shown = false;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = widget.color ?? colors.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            _shown ? widget.email : maskedAccountEmail(widget.email),
            textDirection: TextDirection.ltr,
            style: TextStyle(color: color),
          ),
        ),
        const SizedBox(width: 6),
        IconButton(
          onPressed: () => setState(() => _shown = !_shown),
          iconSize: 18,
          visualDensity: VisualDensity.standard,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(
            minWidth: kMinInteractiveDimension,
            minHeight: kMinInteractiveDimension,
          ),
          tooltip: _shown
              ? appText(context, english: 'Hide email', arabic: 'إخفاء البريد')
              : appText(context, english: 'Show email', arabic: 'إظهار البريد'),
          icon: Icon(
            _shown ? Icons.visibility_off_outlined : Icons.visibility_outlined,
            color: color,
          ),
        ),
      ],
    );
  }
}

/// One fact about the account, worn on the cover banner.
class _BannerFact extends StatelessWidget {
  const _BannerFact({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: Colors.white.withValues(alpha: 0.9)),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: Colors.white.withValues(alpha: 0.9)),
            ),
          ),
        ],
      ),
    );
  }
}
