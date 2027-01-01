import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/services/anime_logo_settings.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/glass_dialog.dart';
import 'reorder_settings_dialog.dart';
import 'settings_dialog_route.dart';
import 'settings_widgets.dart';

String _sourceTitle(AnimeLogoSource source) => switch (source) {
  AnimeLogoSource.tmdb => 'TMDB',
  AnimeLogoSource.tvdb => 'TheTVDB',
  AnimeLogoSource.cinemeta => 'Cinemeta',
};

class AnimeLogoPrioritySettingsTile extends ConsumerWidget {
  const AnimeLogoPrioritySettingsTile({super.key, required this.routeContext});

  final BuildContext routeContext;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final order = ref.watch(
      animeLogoSettingsProvider.select((snapshot) => snapshot.value?.order),
    );
    final title = appText(
      context,
      english: 'ClearLogo source priority',
      arabic: 'ترتيب مصادر الشعارات',
    );
    return SettingsTile(
      icon: Icons.low_priority_rounded,
      title: title,
      subtitle: (order ?? defaultAnimeLogoSourceOrder)
          .map(_sourceTitle)
          .join(' → '),
      subtitleDirection: TextDirection.ltr,
      subtitleIsDescription: true,
      onTap: order == null
          ? null
          : () => _showOrder(routeContext, title, order),
    );
  }
}

Future<void> _showOrder(
  BuildContext context,
  String title,
  List<AnimeLogoSource> order,
) {
  final container = ProviderScope.containerOf(context, listen: false);
  return showReorderSettingsDialog<AnimeLogoSource>(
    context: context,
    title: title,
    instructions: appText(
      context,
      english: 'Drag the handles to set which source is tried first. Sources without a key are skipped. This changes cinematic title logos only, not posters or banners.',
      arabic: 'اسحب المقابض لترتيب أولوية المصادر. يتم تخطّي المصادر بدون مفتاح. ينطبق الترتيب على الشعارات السينمائية فقط، وليس البوسترات أو البانرات.',
    ),
    initialOrder: order,
    label: _sourceTitle,
    itemKey: (source) => ValueKey(source),
    onSave: (order) =>
        container.read(animeLogoSettingsProvider.notifier).setOrder(order),
    restoreDefaultOrder: () => defaultAnimeLogoSourceOrder,
    scrollHeadingInCompactLayout: true,
    rowBuilder: (context, source, move, _, _) {
      final stored = container
          .read(animeLogoSettingsProvider)
          .value
          ?.hasCredential(source);
      return ListTile(
        title: Text(_sourceTitle(source)),
        subtitle: source == AnimeLogoSource.cinemeta
            ? Text(
                appText(
                  context,
                  english: 'No key needed',
                  arabic: 'لا يحتاج إلى مفتاح',
                ),
              )
            : stored == true
            ? null
            : Text(
                appText(
                  context,
                  english: 'No key saved',
                  arabic: 'لا يوجد مفتاح محفوظ',
                ),
              ),
        trailing: move,
      );
    },
  );
}

class AnimeLogoCredentialSettingsTile extends ConsumerWidget {
  const AnimeLogoCredentialSettingsTile({
    super.key,
    required this.source,
    required this.routeContext,
    this.isLast = false,
  }) : assert(source != AnimeLogoSource.cinemeta);

  final AnimeLogoSource source;
  final BuildContext routeContext;
  final bool isLast;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(
      animeLogoSettingsProvider.select((snapshot) {
        final value = snapshot.value;
        return (
          ready: value != null,
          saved: value?.hasCredential(source) ?? false,
          unavailable:
              value?.secureStorageUnavailable == true || snapshot.hasError,
        );
      }),
    );
    final l10n = AppLocalizations.of(context)!;
    final provider = _sourceTitle(source);
    final title = appText(
      context,
      english: '$provider API key',
      arabic: 'مفتاح API لـ$provider',
    );
    return SettingsTile(
      icon: Icons.key_outlined,
      title: title,
      subtitle: status.saved
          ? appText(
              context,
              english: 'Saved on this device',
              arabic: 'محفوظ على هذا الجهاز',
            )
          : status.unavailable
          ? appText(
              context,
              english: 'Secure storage unavailable',
              arabic: 'التخزين الآمن غير متاح',
            )
          : status.ready
          ? appText(context, english: 'Optional', arabic: 'اختياري')
          : l10n.loading,
      onTap: status.ready
          ? () => _showCredentialEditor(
              routeContext,
              source: source,
              title: title,
              hasSaved: status.saved,
              canRemove: status.saved || status.unavailable,
            )
          : null,
      below: status.unavailable && source == AnimeLogoSource.tvdb
          ? Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                onPressed: () => ref.invalidate(animeLogoSettingsProvider),
                child: Text(
                  appText(
                    context,
                    english: 'Retry secure storage',
                    arabic: 'أعد محاولة قراءة التخزين الآمن',
                  ),
                ),
              ),
            )
          : null,
      isLast: isLast,
    );
  }
}

Future<void> _showCredentialEditor(
  BuildContext context, {
  required AnimeLogoSource source,
  required String title,
  required bool hasSaved,
  required bool canRemove,
}) {
  final container = ProviderScope.containerOf(context, listen: false);
  return showGlassDialog<void>(
    context: context,
    builder: (_) => _AnimeLogoCredentialEditor(
      source: source,
      title: title,
      hasSaved: hasSaved,
      canRemove: canRemove,
      save: (key, pin) {
        final notifier = container.read(animeLogoSettingsProvider.notifier);
        return source == AnimeLogoSource.tmdb
            ? notifier.setTmdbCredential(key)
            : notifier.setTvdbCredentials(apiKey: key, pin: pin);
      },
    ),
  );
}

class _AnimeLogoCredentialEditor extends StatefulWidget {
  const _AnimeLogoCredentialEditor({
    required this.source,
    required this.title,
    required this.hasSaved,
    required this.canRemove,
    required this.save,
  });

  final AnimeLogoSource source;
  final String title;
  final bool hasSaved;
  final bool canRemove;
  final Future<void> Function(String? key, String? pin) save;

  @override
  State<_AnimeLogoCredentialEditor> createState() =>
      _AnimeLogoCredentialEditorState();
}

enum _CredentialFeedback { invalid, failed, linkFailed }

class _AnimeLogoCredentialEditorState
    extends State<_AnimeLogoCredentialEditor> {
  // Existing secrets never enter a widget or an editing controller. Open a
  // blank, masked replacement form; clearing separately also deletes the PIN.
  final _keyInput = TextEditingController();
  final _pinInput = TextEditingController();
  bool _saving = false;
  _CredentialFeedback? _feedback;

  bool get _isTvdb => widget.source == AnimeLogoSource.tvdb;

  @override
  void dispose() {
    _keyInput.dispose();
    _pinInput.dispose();
    super.dispose();
  }

  Future<void> _save({bool remove = false}) async {
    if (_saving || ModalRoute.isCurrentOf(context) != true) return;
    final key = _keyInput.text.trim();
    if (!remove && key.isEmpty) return;
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context)!;
    setState(() {
      _saving = true;
      _feedback = null;
    });
    try {
      await widget.save(
        remove ? null : key,
        remove ? null : _pinInput.text.trim(),
      );
      if (!mounted) return;
      _keyInput.clear();
      _pinInput.clear();
      finishSettingsDialog(navigator, route);
    } on FormatException {
      _showFeedback(_CredentialFeedback.invalid);
    } catch (_) {
      _showFeedback(_CredentialFeedback.failed);
    }
  }

  void _showFeedback(_CredentialFeedback feedback) {
    if (!mounted) return;
    setState(() {
      _saving = false;
      _feedback = feedback;
    });
  }

  Future<void> _openSignup() async {
    final uri = Uri.parse(
      _isTvdb
          ? 'https://thetvdb.com/api-information/signup'
          : 'https://www.themoviedb.org/settings/api',
    );
    if (!await _openArtworkLink(uri) && mounted && !_saving) {
      setState(() => _feedback = _CredentialFeedback.linkFailed);
    }
  }

  Widget _secretField(
    BuildContext context, {
    required Key key,
    required TextEditingController controller,
    required String label,
    required TextInputAction action,
  }) => TextField(
    key: key,
    controller: controller,
    enabled: !_saving,
    obscureText: true,
    keyboardType: TextInputType.visiblePassword,
    textDirection: TextDirection.ltr,
    textInputAction: action,
    enableSuggestions: false,
    autocorrect: false,
    enableIMEPersonalizedLearning: false,
    onChanged: (_) => setState(() => _feedback = null),
    onSubmitted: action == TextInputAction.done ? (_) => _save() : null,
    decoration: InputDecoration(
      labelText: label,
      border: const OutlineInputBorder(),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final feedback = switch (_feedback) {
      _CredentialFeedback.invalid => appText(
        context,
        english: 'Enter a valid key or PIN without spaces.',
        arabic: 'أدخل مفتاحًا أو رمز PIN صالحًا بدون مسافات.',
      ),
      _CredentialFeedback.failed => appText(
        context,
        english: 'Couldn’t update secure storage. Try again.',
        arabic: 'تعذّر تحديث التخزين الآمن. جرّب مرة ثانية.',
      ),
      _CredentialFeedback.linkFailed => appText(
        context,
        english: 'Couldn’t open the link.',
        arabic: 'تعذّر فتح الرابط.',
      ),
      null => null,
    };
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        key: const ValueKey('anime-logo-credential-dialog'),
        title: Text(widget.title),
        scrollable: true,
        surfaceTintColor: Colors.transparent,
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                appText(
                  context,
                  english: 'Keys are stored securely on this device and aren’t synced with your account.',
                  arabic: 'تُحفظ المفاتيح بشكل آمن على هذا الجهاز ولا تُزامَن مع حسابك.',
                ),
              ),
              const SizedBox(height: 12),
              _secretField(
                context,
                key: const ValueKey('anime-logo-api-key-input'),
                controller: _keyInput,
                label: _isTvdb
                    ? appText(context, english: 'API key', arabic: 'مفتاح API')
                    : appText(
                        context,
                        english: 'API key or Read Access Token',
                        arabic: 'مفتاح API أو رمز الوصول للقراءة',
                      ),
                action: _isTvdb ? TextInputAction.next : TextInputAction.done,
              ),
              if (_isTvdb) ...[
                const SizedBox(height: 12),
                _secretField(
                  context,
                  key: const ValueKey('anime-logo-tvdb-pin-input'),
                  controller: _pinInput,
                  label: appText(
                    context,
                    english: 'Subscriber PIN (optional)',
                    arabic: 'رمز PIN للمشترك (اختياري)',
                  ),
                  action: TextInputAction.done,
                ),
              ],
              if (widget.hasSaved) ...[
                const SizedBox(height: 8),
                Text(
                  appText(
                    context,
                    english: 'Saving replaces the existing credentials.',
                    arabic: 'الحفظ يستبدل بيانات الوصول الحالية.',
                  ),
                ),
              ],
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _saving ? null : _openSignup,
                  child: Text(
                    appText(
                      context,
                      english: 'Get an API key',
                      arabic: 'احصل على مفتاح API',
                    ),
                  ),
                ),
              ),
              if (widget.canRemove)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    key: const ValueKey('anime-logo-remove-key'),
                    onPressed: _saving ? null : () => _save(remove: true),
                    style: TextButton.styleFrom(foregroundColor: colors.error),
                    child: Text(
                      appText(
                        context,
                        english: 'Remove saved key',
                        arabic: 'حذف المفتاح المحفوظ',
                      ),
                    ),
                  ),
                ),
              if (feedback != null)
                Semantics(
                  liveRegion: true,
                  child: Text(feedback, style: TextStyle(color: colors.error)),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop<void>(context),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('anime-logo-save-key'),
            onPressed: _saving || _keyInput.text.trim().isEmpty ? null : _save,
            child: Text(
              _saving
                  ? appText(context, english: 'Saving…', arabic: 'جارٍ الحفظ…')
                  : l10n.save,
            ),
          ),
        ],
      ),
    );
  }
}

Future<bool> _openArtworkLink(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// Data-source credits are in About, available even without a configured key.
/// The original TMDB short logo is bundled, avoiding a network dependency.
Future<void> showAnimeLogoCredits(BuildContext context) =>
    showGlassDialog<void>(
      context: context,
      builder: (_) => const _AnimeLogoCreditsDialog(),
    );

class _AnimeLogoCreditsDialog extends StatefulWidget {
  const _AnimeLogoCreditsDialog();

  @override
  State<_AnimeLogoCreditsDialog> createState() =>
      _AnimeLogoCreditsDialogState();
}

class _AnimeLogoCreditsDialogState extends State<_AnimeLogoCreditsDialog> {
  bool _linkFailed = false;

  Future<void> _open(String url) async {
    final success = await _openArtworkLink(Uri.parse(url));
    if (mounted) setState(() => _linkFailed = !success);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      key: const ValueKey('anime-logo-credits-dialog'),
      title: Text(
        appText(context, english: 'Artwork credits', arabic: 'مصادر الشعارات'),
      ),
      scrollable: true,
      surfaceTintColor: Colors.transparent,
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextButton(
              onPressed: () => _open('https://www.themoviedb.org'),
              child: SvgPicture.asset(
                'assets/images/tmdb_attribution.svg',
                width: 120,
                height: 22,
                semanticsLabel: 'TMDB',
              ),
            ),
            const Text(
              'This product uses the TMDB API but is not endorsed or certified by TMDB.',
              textDirection: TextDirection.ltr,
            ),
            if (!appUsesEnglish(context))
              const Text(
                'يستخدم التطبيق واجهة TMDB، ولا يحمل موافقتها أو اعتمادها.',
              ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => _open('https://thetvdb.com'),
              child: Text(
                appText(
                  context,
                  english: 'Artwork provided by TheTVDB',
                  arabic: 'شعارات مقدّمة من TheTVDB',
                ),
              ),
            ),
            TextButton(
              onPressed: () => _open(
                'https://github.com/Stremio/stremio-addons/blob/master/docs/tutorial/using-cinemeta.md',
              ),
              child: Text(
                appText(
                  context,
                  english: 'Artwork via Cinemeta and MetaHub',
                  arabic: 'شعارات من Cinemeta وMetaHub',
                ),
              ),
            ),
            if (_linkFailed)
              Semantics(
                liveRegion: true,
                child: Text(
                  appText(
                    context,
                    english: 'Couldn’t open the link.',
                    arabic: 'تعذّر فتح الرابط.',
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop<void>(context),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}
