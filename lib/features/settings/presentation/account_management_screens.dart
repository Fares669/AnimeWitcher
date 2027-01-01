import '../../../core/utils/artwork_quality.dart';

import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/utils/account_profile_avatar.dart';
import '../../../core/utils/account_profile_cover.dart';
import '../../../core/utils/layout_constants.dart';
import '../../../core/utils/localized_text.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../../shared/widgets/glass_dialog.dart';
import 'account_cropped_cover_preview.dart';
import 'account_image_crop_screen.dart';
import 'account_image_input.dart';
import 'account_ui_helpers.dart';

class AnimeWitcherProfileEditScreen extends ConsumerStatefulWidget {
  const AnimeWitcherProfileEditScreen({
    super.key,
    required this.profile,
    this.bindToCurrentAccount = false,
  });

  final AnimeWitcherProfile profile;
  // Only the live Account route should subscribe to account changes. A
  // standalone editor/preview need not start an account session.
  final bool bindToCurrentAccount;

  @override
  ConsumerState<AnimeWitcherProfileEditScreen> createState() =>
      _AnimeWitcherProfileEditScreenState();
}

class _AnimeWitcherProfileEditScreenState
    extends ConsumerState<AnimeWitcherProfileEditScreen> {
  late final TextEditingController _nameController;
  late final TextEditingController _bioController;
  late final TextEditingController _countryController;
  late final TextEditingController _birthYearController;
  Uint8List? _avatarBytes;
  AccountProfileAvatar? _localAvatarProvider;
  double? _localAvatarDevicePixelRatio;
  Object? _currentLocalAvatarKey;
  final _retiredLocalAvatars = <Object, Timer>{};
  Uint8List? _coverBytes;
  bool _saving = false;
  bool _dirty = false;
  bool _askingToDiscard = false;
  String? _saveFailure;
  bool _retired = false;

  bool _sameOwner(AnimeWitcherProfile? current) =>
      current?.uid == widget.profile.uid &&
      current?.documentId == widget.profile.documentId;

  AnimeWitcherProfile? get _currentProfile {
    if (!mounted || _retired) return null;
    if (!widget.bindToCurrentAccount) return widget.profile;
    final current = ref
        .read(animeWitcherAccountControllerProvider)
        .asData
        ?.value
        .profile;
    return _sameOwner(current) ? current : null;
  }

  bool get _foreground =>
      _currentProfile != null &&
      TickerMode.valuesOf(context).enabled &&
      ModalRoute.of(context)?.isCurrent == true;

  String _westernDigits(String text) => String.fromCharCodes(
    text.codeUnits.map(
      (c) => c >= 0x0660 && c <= 0x0669
          ? c - 0x0660 + 0x30
          : c >= 0x06f0 && c <= 0x06f9
          ? c - 0x06f0 + 0x30
          : c,
    ),
  );

  void _editDraft(String _) {
    final profile = widget.profile;
    final dirty =
        _nameController.text.trim() != (profile.userName ?? '').trim() ||
        _bioController.text.trim() != (profile.bio ?? '').trim() ||
        _countryController.text.trim() != (profile.country ?? '').trim() ||
        _westernDigits(_birthYearController.text.trim()) !=
            _westernDigits((profile.birthYear ?? '').trim()) ||
        _avatarBytes != null ||
        _coverBytes != null;
    if (dirty == _dirty && _saveFailure == null) return;
    setState(() {
      _dirty = dirty;
      _saveFailure = null;
    });
  }

  Future<void> _confirmDiscard(bool didPop) async {
    if (didPop || _saving || !_dirty || _askingToDiscard || !_foreground) {
      return;
    }
    _askingToDiscard = true;
    final discard = await showGlassDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(
          appText(
            context,
            english: 'Discard changes?',
            arabic: 'تجاهل التغييرات؟',
          ),
        ),
        content: Text(
          appText(
            context,
            english: 'Your profile changes haven’t been saved.',
            arabic: 'التعديلات على ملفك الشخصي لم تُحفظ بعد.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(
              appText(
                context,
                english: 'Keep editing',
                arabic: 'متابعة التعديل',
              ),
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(appText(context, english: 'Discard', arabic: 'تجاهل')),
          ),
        ],
      ),
    );
    _askingToDiscard = false;
    if (discard == true && mounted && !_saving && _foreground) {
      Navigator.of(context).pop(false);
    }
  }

  bool _preparingImage = false;
  AccountImageReadCancellation? _readingImage;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.profile.userName);
    _bioController = TextEditingController(text: widget.profile.bio);
    _countryController = TextEditingController(text: widget.profile.country);
    _birthYearController = TextEditingController(
      text: widget.profile.birthYear,
    );
  }

  @override
  void dispose() {
    _readingImage?.cancel();
    for (final entry in _retiredLocalAvatars.entries) {
      entry.value.cancel();
      imageCache.evict(entry.key);
    }
    _retiredLocalAvatars.clear();
    final current = _currentLocalAvatarKey;
    if (current != null) imageCache.evict(current);
    _nameController.dispose();
    _bioController.dispose();
    _countryController.dispose();
    _birthYearController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.bindToCurrentAccount) {
      ref.listen(animeWitcherAccountControllerProvider, (_, next) {
        if (!_retired && !_sameOwner(next.asData?.value.profile)) {
          _readingImage?.cancel();
          setState(() => _retired = true);
        }
      });
      if (_currentProfile == null) {
        return Scaffold(
          appBar: AppPageAppBar.adaptive(
            context,
            title: appText(
              context,
              english: 'Edit profile',
              arabic: 'تعديل الملف الشخصي',
            ),
          ),
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    appText(
                      context,
                      english: 'Your account changed. Reopen Edit profile to continue.',
                      arabic: 'تغيّر الحساب. افتح تعديل الملف الشخصي من جديد.',
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }
    final busy = _saving || _preparingImage;
    return PopScope<bool>(
      canPop: !_saving && !_dirty,
      onPopInvokedWithResult: (didPop, _) => _confirmDiscard(didPop),
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppPageAppBar(
          title: appText(
            context,
            english: 'Edit profile',
            arabic: 'تعديل الملف الشخصي',
          ),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                LayoutConstants.spacingLg,
                appPageHeaderContentTopInset(context) +
                    LayoutConstants.spacingMd,
                LayoutConstants.spacingLg,
                100,
              ),
              children: [
                _buildImages(busy),
                const SizedBox(height: LayoutConstants.spacingLg),
                _field(
                  controller: _nameController,
                  readOnly: busy,
                  label: appText(
                    context,
                    english: 'User name',
                    arabic: 'اسم المستخدم',
                  ),
                  maxLength: 25,
                  helperText: appText(
                    context,
                    english: '5–25 characters',
                    arabic: 'من 5 إلى 25 حرفًا',
                  ),
                  textInputAction: TextInputAction.next,
                ),
                _field(
                  controller: _bioController,
                  readOnly: busy,
                  label: appText(context, english: 'Bio', arabic: 'النبذة'),
                  maxLength: 200,
                  maxLines: 4,
                  keyboardType: TextInputType.multiline,
                ),
                _field(
                  controller: _countryController,
                  readOnly: busy,
                  label: appText(context, english: 'Country', arabic: 'الدولة'),
                  maxLength: 30,
                  textInputAction: TextInputAction.next,
                ),
                _field(
                  controller: _birthYearController,
                  readOnly: busy,
                  label: appText(
                    context,
                    english: 'Birth year',
                    arabic: 'سنة الميلاد',
                  ),
                  keyboardType: TextInputType.number,
                  helperText: appText(
                    context,
                    english: 'Optional · 1970–2020',
                    arabic: 'اختياري · 1970–2020',
                  ),
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) {
                    if (!busy) _save();
                  },
                ),
                if (_saveFailure case final message?)
                  Padding(
                    padding: const EdgeInsets.only(
                      bottom: LayoutConstants.spacingMd,
                    ),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        message,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: LayoutConstants.spacingMd),
                FilledButton.icon(
                  onPressed: busy || !_dirty ? null : _save,
                  icon: busy
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_rounded),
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
      ),
    );
  }

  Widget _buildImages(bool busy) {
    final colors = Theme.of(context).colorScheme;
    final coverUrl = widget.profile.coverUrl?.trim() ?? '';
    final avatarUrl = widget.profile.photoUrl?.trim() ?? '';
    final ImageProvider<Object>? avatarImage = _avatarBytes != null
        ? _localAvatarImage(context, _avatarBytes!)
        : avatarUrl.isEmpty
        ? null
        : AccountProfileAvatar(NetworkImage(avatarUrl));

    Widget cover;
    if (_coverBytes != null) {
      cover = AccountCroppedCoverPreview(_coverBytes!);
    } else if (coverUrl.isNotEmpty) {
      cover = ArtworkDecode(
        paintedWidth: MediaQuery.sizeOf(context).width,
        builder: (context, decodeWidth) => Image(
          image: ResizeImage.resizeIfNeeded(
            decodeWidth,
            null,
            accountProfileCover(widget.profile.uid, coverUrl),
          ),
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          errorBuilder: (_, _, _) => _coverPlaceholder(colors),
        ),
      );
    } else {
      cover = _coverPlaceholder(colors);
    }

    return SizedBox(
      height: 250,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            bottom: 64,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  cover,
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.34),
                        ],
                      ),
                    ),
                  ),
                  if (PlatformCapabilities.current.supportsFilePicker)
                    PositionedDirectional(
                      end: 10,
                      bottom: 10,
                      child: FilledButton.tonalIcon(
                        onPressed: busy
                            ? null
                            : () => _pickImage(
                                AnimeWitcherProfileImageKind.cover,
                              ),
                        icon: const Icon(Icons.photo_camera_back_rounded),
                        label: Text(
                          appText(
                            context,
                            english: 'Change cover',
                            arabic: 'تغيير الغلاف',
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          PositionedDirectional(
            start: 22,
            bottom: 0,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                CircleAvatar(
                  radius: AccountProfileAvatar.largestPaintedDiameter / 2,
                  backgroundColor: colors.primaryContainer,
                  foregroundImage: avatarImage,
                  onForegroundImageError: avatarImage == null
                      ? null
                      : (_, _) {},
                  child: Icon(
                    Icons.person_rounded,
                    size: 54,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                if (PlatformCapabilities.current.supportsFilePicker)
                  PositionedDirectional(
                    end: -4,
                    bottom: 2,
                    child: IconButton.filled(
                      tooltip: appText(
                        context,
                        english: 'Change account picture',
                        arabic: 'تغيير صورة الحساب',
                      ),
                      onPressed: busy
                          ? null
                          : () =>
                                _pickImage(AnimeWitcherProfileImageKind.avatar),
                      icon: const Icon(Icons.photo_camera_rounded),
                    ),
                  ),
              ],
            ),
          ),
          if (_preparingImage)
            const PositionedDirectional(
              end: 18,
              bottom: 10,
              child: CircularProgressIndicator(),
            ),
        ],
      ),
    );
  }

  AccountProfileAvatar _localAvatarImage(
    BuildContext context,
    Uint8List bytes,
  ) {
    final cached = _localAvatarProvider;
    final source = cached?.source;
    final sameBytes = source is MemoryImage && identical(source.bytes, bytes);
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    if (sameBytes && dpr == _localAvatarDevicePixelRatio) return cached!;

    final image = sameBytes
        ? cached!
        : AccountProfileAvatar(MemoryImage(bytes));
    _localAvatarProvider = image;
    _localAvatarDevicePixelRatio = dpr;
    // A MemoryImage key is configuration-independent; only the wrapper's
    // density can change the private key that this editor needs to retire.
    unawaited(
      image.obtainKey(ImageConfiguration(devicePixelRatio: dpr)).then((key) {
        if (!mounted) return;
        final previous = _currentLocalAvatarKey;
        if (previous == key) return;
        _retiredLocalAvatars.remove(key)?.cancel();
        _currentLocalAvatarKey = key;
        if (previous == null) return;
        // CircleAvatar can still paint its old foreground during the tween.
        _retiredLocalAvatars[previous] = Timer(kThemeChangeDuration * 2, () {
          _retiredLocalAvatars.remove(previous);
          imageCache.evict(previous);
        });
      }),
    );
    return image;
  }

  Widget _coverPlaceholder(ColorScheme colors) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [colors.primaryContainer, colors.secondaryContainer],
        ),
      ),
      child: Center(
        child: Icon(
          Icons.landscape_rounded,
          size: 54,
          color: colors.onPrimaryContainer.withValues(alpha: 0.72),
        ),
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    int? maxLength,
    int maxLines = 1,
    TextInputType? keyboardType,
    TextInputAction? textInputAction,
    String? helperText,
    bool readOnly = false,
    ValueChanged<String>? onSubmitted,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: LayoutConstants.spacingMd),
      child: TextField(
        controller: controller,
        maxLength: maxLength,
        maxLines: maxLines,
        keyboardType: keyboardType,
        textInputAction: textInputAction,
        readOnly: readOnly,
        onChanged: _editDraft,
        onSubmitted: onSubmitted,
        decoration: InputDecoration(
          labelText: label,
          helperText: helperText,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  Future<void> _pickImage(AnimeWitcherProfileImageKind kind) async {
    if (!PlatformCapabilities.current.supportsFilePicker) return;
    // The disabled controls become visible on the next frame. Before then,
    // a second callback must not open another system picker.
    if (_preparingImage || _saving || _askingToDiscard || !_foreground) return;
    setState(() => _preparingImage = true);
    try {
      final selection = await FilePicker.pickFile(type: FileType.image);
      if (selection == null || !mounted || !_foreground) return;
      final reader = AccountImageReadCancellation();
      _readingImage = reader;
      final raw = await readAnimeWitcherAccountImage(
        selection,
        cancellation: reader,
      );
      _readingImage = null;
      if (!mounted || !_foreground) return;
      final prepared = await showAnimeWitcherAccountImageCropper(
        context,
        bytes: raw,
        kind: kind,
      );
      // The returning crop route can still mute this editor for one frame.
      // Applying the draft locally only requires the original owner.
      if (prepared == null || _currentProfile == null) return;
      setState(() {
        _dirty = true;
        _saveFailure = null;
        if (kind == AnimeWitcherProfileImageKind.avatar) {
          _avatarBytes = prepared;
        } else {
          _coverBytes = prepared;
        }
      });
    } on AnimeWitcherAccountException catch (error) {
      if (mounted && _foreground) {
        showAnimeWitcherAccountMessage(
          context,
          localizedAnimeWitcherAccountError(context, error),
          isError: true,
        );
      }
    } catch (_) {
      if (mounted && _foreground) {
        showAnimeWitcherAccountMessage(
          context,
          appText(
            context,
            english: 'Choose a valid JPG, PNG, or WebP image.',
            arabic: 'اختر صورة JPG أو PNG أو WebP صالحة.',
          ),
          isError: true,
        );
      }
    } finally {
      _readingImage = null;
      if (mounted) setState(() => _preparingImage = false);
    }
  }

  Future<void> _save() async {
    if (_saving ||
        _preparingImage ||
        !_dirty ||
        _askingToDiscard ||
        !_foreground) {
      return;
    }
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    final current = _currentProfile;
    if (route == null || current == null) return;

    // Profile writes include all four text fields. A concurrent refresh
    // should not be undone by fields the viewer did not actually change.
    String edited(String draft, String? original, String? latest) =>
        draft.trim() == (original ?? '').trim() ? latest ?? '' : draft;
    final original = widget.profile;
    final name = edited(
      _nameController.text,
      original.userName,
      current.userName,
    ).trim();
    final bio = edited(_bioController.text, original.bio, current.bio);
    final country = edited(
      _countryController.text,
      original.country,
      current.country,
    );
    final year = edited(
      _westernDigits(_birthYearController.text.trim()),
      _westernDigits((original.birthYear ?? '').trim()),
      _westernDigits((current.birthYear ?? '').trim()),
    );
    if (name.length < 5 || name.length > 25) {
      setState(
        () => _saveFailure = appText(
          context,
          english: 'Use 5 to 25 characters for your username.',
          arabic: 'يجب أن يتكون اسم المستخدم من 5 إلى 25 حرفًا.',
        ),
      );
      return;
    }
    final number = int.tryParse(year);
    if (year.isNotEmpty && (number == null || number < 1970 || number > 2020)) {
      setState(
        () => _saveFailure = appText(
          context,
          english: 'Enter a birth year between 1970 and 2020.',
          arabic: 'يجب أن تكون سنة الميلاد بين 1970 و2020.',
        ),
      );
      return;
    }
    setState(() {
      _saving = true;
      _saveFailure = null;
    });
    try {
      await ref
          .read(animeWitcherAccountControllerProvider.notifier)
          .updateProfile(
            userName: name,
            bio: bio,
            country: country,
            birthYear: year,
            avatarBytes: _avatarBytes,
            coverBytes: _coverBytes,
          );
      if (_currentProfile == null || !route.isActive) return;
      if (route.isCurrent) {
        navigator.pop(true);
      } else {
        navigator.removeRoute(route, true);
      }
    } catch (error) {
      if (mounted && _currentProfile != null) {
        setState(
          () =>
              _saveFailure = localizedAnimeWitcherAccountError(context, error),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

/// Credential forms reached from real account settings must not be reusable
/// after a sign-out or account switch. Standalone fixtures can remain unbound.
mixin _CredentialFormOwner<T extends ConsumerStatefulWidget>
    on ConsumerState<T> {
  AnimeWitcherProfile get _formOwner;
  bool get _bindToCurrentAccount;
  bool _formRetired = false;

  bool _sameFormOwner(AnimeWitcherProfile? profile) =>
      profile?.uid == _formOwner.uid &&
      profile?.documentId == _formOwner.documentId;

  AnimeWitcherAccountSnapshot? get _currentAccount =>
      ref.read(animeWitcherAccountControllerProvider).asData?.value;

  bool get _ownsCredentialForm =>
      mounted &&
      (!_bindToCurrentAccount ||
          (!_formRetired && _sameFormOwner(_currentAccount?.profile)));

  bool get _canSubmitCredentials =>
      _ownsCredentialForm && ModalRoute.isCurrentOf(context) != false;

  Widget? _blockedCredentialForm(String title) {
    if (!_bindToCurrentAccount) return null;
    ref.listen(animeWitcherAccountControllerProvider, (_, next) {
      if (!_formRetired &&
          next.asData != null &&
          !_sameFormOwner(next.asData?.value.profile)) {
        setState(() => _formRetired = true);
      }
    });
    if (_ownsCredentialForm) return null;
    return _AccountFormScaffold(
      title: title,
      isSubmitting: false,
      children: [
        _AccountInfoCard(
          icon: Icons.lock_outline_rounded,
          text: appText(
            context,
            english: 'Your account changed. Reopen this setting to continue.',
            arabic: 'تغيّر الحساب. افتح هذا الإعداد من جديد للمتابعة.',
          ),
        ),
      ],
    );
  }

  void _finishCredentials(
    ModalRoute<dynamic>? route, {
    bool maySignOut = false,
  }) {
    if (!mounted || route == null || !route.isActive) return;
    if (!_ownsCredentialForm &&
        !(maySignOut && _currentAccount?.isSignedIn == false)) {
      return;
    }
    if (route.isCurrent) {
      route.navigator?.pop(true);
    } else {
      route.navigator?.removeRoute(route, true);
    }
  }
}

class AnimeWitcherChangeEmailScreen extends ConsumerStatefulWidget {
  const AnimeWitcherChangeEmailScreen({
    super.key,
    required this.profile,
    this.bindToCurrentAccount = false,
  });

  final AnimeWitcherProfile profile;
  final bool bindToCurrentAccount;

  @override
  ConsumerState<AnimeWitcherChangeEmailScreen> createState() =>
      _AnimeWitcherChangeEmailScreenState();
}

class _AnimeWitcherChangeEmailScreenState
    extends ConsumerState<AnimeWitcherChangeEmailScreen>
    with _CredentialFormOwner<AnimeWitcherChangeEmailScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _submitting = false;
  String? _failure;

  @override
  AnimeWitcherProfile get _formOwner => widget.profile;

  @override
  bool get _bindToCurrentAccount => widget.bindToCurrentAccount;

  void _reportFailure(String message) => setState(() => _failure = message);
  void _clearFailure(String _) {
    if (_failure != null) setState(() => _failure = null);
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = appText(
      context,
      english: 'Change email',
      arabic: 'تغيير البريد الإلكتروني',
    );
    final blocked = _blockedCredentialForm(title);
    if (blocked != null) return blocked;
    return _AccountFormScaffold(
      isSubmitting: _submitting,
      title: title,
      children: [
        _AccountInfoCard(
          icon: Icons.mark_email_read_rounded,
          text: appText(
            context,
            english: 'Enter your current password. We will send a verification link to the new address, then sign you out.',
            arabic: 'أدخل كلمة المرور الحالية. سنرسل رابط تحقق إلى البريد الجديد ثم نسجل خروجك.',
          ),
        ),
        const SizedBox(height: LayoutConstants.spacingLg),
        TextField(
          controller: _emailController,
          autofocus: true,
          readOnly: _submitting,
          onChanged: _clearFailure,
          textDirection: TextDirection.ltr,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.newUsername],
          decoration: InputDecoration(
            labelText: appText(
              context,
              english: 'New email address',
              arabic: 'البريد الإلكتروني الجديد',
            ),
            prefixIcon: const Icon(Icons.alternate_email_rounded),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: LayoutConstants.spacingMd),
        TextField(
          controller: _passwordController,
          readOnly: _submitting,
          onChanged: _clearFailure,
          obscureText: true,
          textInputAction: TextInputAction.done,
          autofillHints: const [AutofillHints.password],
          onSubmitted: (_) {
            if (!_submitting) _submit();
          },
          decoration: InputDecoration(
            labelText: appText(
              context,
              english: 'Current password',
              arabic: 'كلمة المرور الحالية',
            ),
            prefixIcon: const Icon(Icons.password_rounded),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: LayoutConstants.spacingLg),
        if (_failure case final message?) _AccountFormFailure(message),
        FilledButton.icon(
          onPressed: _submitting ? null : _submit,
          icon: _submitting
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.send_rounded),
          label: Text(
            appText(
              context,
              english: 'Send verification link',
              arabic: 'إرسال رابط التحقق',
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _submit() async {
    if (_submitting || !_canSubmitCredentials) return;
    final route = ModalRoute.of(context);
    final email = _emailController.text.trim();
    String? inputError;
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)) {
      inputError = appText(
        context,
        english: 'Enter a valid email address.',
        arabic: 'أدخل بريدًا إلكترونيًا صحيحًا.',
      );
    } else if (email.toLowerCase() ==
        widget.profile.email?.trim().toLowerCase()) {
      inputError = appText(
        context,
        english: 'This is already your current email address.',
        arabic: 'هذا هو بريدك الإلكتروني الحالي.',
      );
    } else if (_passwordController.text.isEmpty) {
      inputError = appText(
        context,
        english: 'Enter your current password.',
        arabic: 'أدخل كلمة المرور الحالية.',
      );
    }
    if (inputError != null) {
      _reportFailure(inputError);
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _submitting = true;
      _failure = null;
    });
    try {
      await ref
          .read(animeWitcherAccountControllerProvider.notifier)
          .requestEmailChange(
            newEmail: email,
            currentPassword: _passwordController.text,
          );
      _finishCredentials(route, maySignOut: true);
    } catch (error) {
      if (_ownsCredentialForm) {
        _reportFailure(localizedAnimeWitcherAccountError(context, error));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}

class AnimeWitcherChangePasswordScreen extends ConsumerStatefulWidget {
  const AnimeWitcherChangePasswordScreen({
    super.key,
    required this.profile,
    this.bindToCurrentAccount = false,
  });

  final AnimeWitcherProfile profile;
  final bool bindToCurrentAccount;

  @override
  ConsumerState<AnimeWitcherChangePasswordScreen> createState() =>
      _AnimeWitcherChangePasswordScreenState();
}

class _AnimeWitcherChangePasswordScreenState
    extends ConsumerState<AnimeWitcherChangePasswordScreen>
    with _CredentialFormOwner<AnimeWitcherChangePasswordScreen> {
  final _currentController = TextEditingController();
  final _newController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _submitting = false;
  String? _failure;

  @override
  AnimeWitcherProfile get _formOwner => widget.profile;

  @override
  bool get _bindToCurrentAccount => widget.bindToCurrentAccount;

  void _reportFailure(String message) => setState(() => _failure = message);
  void _clearFailure(String _) {
    if (_failure != null) setState(() => _failure = null);
  }

  @override
  void dispose() {
    _currentController.dispose();
    _newController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = appText(
      context,
      english: 'Change password',
      arabic: 'تغيير كلمة المرور',
    );
    final blocked = _blockedCredentialForm(title);
    if (blocked != null) return blocked;
    return _AccountFormScaffold(
      isSubmitting: _submitting,
      title: title,
      children: [
        _AccountInfoCard(
          icon: Icons.lock_reset_rounded,
          text: appText(
            context,
            english: 'Confirm your current password before choosing a new one.',
            arabic: 'أكد كلمة المرور الحالية قبل اختيار كلمة مرور جديدة.',
          ),
        ),
        const SizedBox(height: LayoutConstants.spacingLg),
        _passwordField(
          controller: _currentController,
          label: appText(
            context,
            english: 'Current password',
            arabic: 'كلمة المرور الحالية',
          ),
          action: TextInputAction.next,
        ),
        const SizedBox(height: LayoutConstants.spacingMd),
        _passwordField(
          controller: _newController,
          isNew: true,
          label: appText(
            context,
            english: 'New password',
            arabic: 'كلمة المرور الجديدة',
          ),
          action: TextInputAction.next,
        ),
        const SizedBox(height: LayoutConstants.spacingMd),
        _passwordField(
          controller: _confirmController,
          isNew: true,
          label: appText(
            context,
            english: 'Confirm new password',
            arabic: 'تأكيد كلمة المرور الجديدة',
          ),
          action: TextInputAction.done,
          onSubmitted: (_) {
            if (!_submitting) _submit();
          },
        ),
        const SizedBox(height: LayoutConstants.spacingSm),
        Text(
          appText(
            context,
            english: 'Use at least 6 characters.',
            arabic: 'استخدم 6 أحرف على الأقل.',
          ),
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: LayoutConstants.spacingLg),
        if (_failure case final message?) _AccountFormFailure(message),
        FilledButton.icon(
          onPressed: _submitting ? null : _submit,
          icon: _submitting
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.password_rounded),
          label: Text(
            appText(
              context,
              english: 'Change password',
              arabic: 'تغيير كلمة المرور',
            ),
          ),
        ),
      ],
    );
  }

  Widget _passwordField({
    required TextEditingController controller,
    required String label,
    required TextInputAction action,
    bool isNew = false,
    ValueChanged<String>? onSubmitted,
  }) {
    return TextField(
      controller: controller,
      readOnly: _submitting,
      onChanged: _clearFailure,
      obscureText: true,
      textInputAction: action,
      autofillHints: [
        isNew ? AutofillHints.newPassword : AutofillHints.password,
      ],
      onSubmitted: onSubmitted,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: const Icon(Icons.password_rounded),
        border: const OutlineInputBorder(),
      ),
    );
  }

  Future<void> _submit() async {
    if (_submitting || !_canSubmitCredentials) return;
    final route = ModalRoute.of(context);
    if (_currentController.text.isEmpty) {
      _reportFailure(
        appText(
          context,
          english: 'Enter your current password.',
          arabic: 'أدخل كلمة المرور الحالية.',
        ),
      );
      return;
    }
    if (_newController.text.length < 6) {
      _reportFailure(
        appText(
          context,
          english: 'Use at least 6 characters for your password.',
          arabic: 'يجب أن تحتوي كلمة المرور على 6 أحرف على الأقل.',
        ),
      );
      return;
    }
    if (_newController.text != _confirmController.text) {
      _reportFailure(
        appText(
          context,
          english: 'The passwords do not match.',
          arabic: 'كلمتا المرور غير متطابقتين.',
        ),
      );
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _submitting = true;
      _failure = null;
    });
    try {
      await ref
          .read(animeWitcherAccountControllerProvider.notifier)
          .changePassword(
            currentPassword: _currentController.text,
            newPassword: _newController.text,
          );
      _finishCredentials(route);
    } catch (error) {
      if (_ownsCredentialForm) {
        _reportFailure(localizedAnimeWitcherAccountError(context, error));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}

class _AccountFormFailure extends StatelessWidget {
  const _AccountFormFailure(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: LayoutConstants.spacingMd),
      child: Semantics(
        liveRegion: true,
        child: Text(
          message,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: colors.error),
        ),
      ),
    );
  }
}

class _AccountFormScaffold extends StatelessWidget {
  const _AccountFormScaffold({
    required this.title,
    required this.children,
    required this.isSubmitting,
  });

  final String title;
  final List<Widget> children;
  final bool isSubmitting;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !isSubmitting,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppPageAppBar.adaptive(context, title: title),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                LayoutConstants.spacingLg,
                appPageAdaptiveHeaderContentTopInset(context) +
                    LayoutConstants.spacingLg,
                LayoutConstants.spacingLg,
                100,
              ),
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}

class _AccountInfoCard extends StatelessWidget {
  const _AccountInfoCard({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(LayoutConstants.spacingMd),
      decoration: BoxDecoration(
        color: colors.primaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: colors.onPrimaryContainer),
          const SizedBox(width: LayoutConstants.spacingMd),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: colors.onPrimaryContainer),
            ),
          ),
        ],
      ),
    );
  }
}
