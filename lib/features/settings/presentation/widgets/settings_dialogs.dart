import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/widgets/custom_widgets.dart';
import '../../../../shared/widgets/glass_dialog.dart';
import '../../../../core/account/account_providers.dart';
import '../../../../core/platform/platform_capabilities.dart';
import '../../../../core/storage/secure_token_storage.dart';
import '../../../../core/services/external_player_service.dart';
import '../../../../core/navigation/taskbar_destination.dart';
import '../../../../core/storage/settings_repository.dart';
import '../../../../core/utils/app_utils.dart';
import '../../../../core/utils/factory_reset.dart';
import '../player_settings_provider.dart';
import '../general_settings_provider.dart';

import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import 'settings_dialog_route.dart';
import 'settings_widgets.dart' show buildSettingsSaveFeedback;
import '../cache_provider.dart';
import '../../../../core/services/download_concurrency.dart';
import '../../../../core/services/download_parallel.dart';

import 'package:animewitcher/core/services/notification_service.dart';

/// Redistribution notices belong under About, not among playback controls.
/// No license text is read when the app, About, or video settings opens.
Future<void> showComponentLicenses(BuildContext context) {
  final strings = AppLocalizations.of(context)!;
  const copyLabel = 'نسخ الترخيص';
  final bundle = DefaultAssetBundle.of(context);
  Future<String?> readLicense() async {
    try {
      return await bundle.loadString(
        'assets/anime4k-preview/Anime4K-LICENSE.txt',
        cache: false,
      );
    } catch (_) {
      // The bundle can fail before the dialog's first build subscribes.
      return null;
    }
  }

  final document = readLicense();
  ({String message, bool failed})? copyStatus;
  var copying = false;
  return showDialog<void>(
    context: context,
    builder: (_) => FutureBuilder<String?>(
      future: document,
      builder: (context, snapshot) => StatefulBuilder(
        builder: (context, update) {
          final loading = snapshot.connectionState != ConnectionState.done;
          final license = snapshot.data;
          final hasDocument = license?.trim().isNotEmpty == true;

          Future<void> copy() async {
            if (copying || !hasDocument) return;
            copying = true;
            var result = (message: 'تم نسخ نص الترخيص', failed: false);
            try {
              await Clipboard.setData(ClipboardData(text: license!));
            } catch (_) {
              result = (message: 'تعذّر النسخ. جرّب مرة ثانية.', failed: true);
            } finally {
              copying = false;
            }
            if (context.mounted) update(() => copyStatus = result);
          }

          final media = MediaQuery.of(context);
          final height =
              media.size.height -
              media.padding.vertical -
              media.viewInsets.vertical;
          // Keep the footer from taking the reading area when enlarged action
          // labels need two rows in a short window.
          final compact = height < 168 + 2 * media.textScaler.scale(14);
          final colors = Theme.of(context).colorScheme;
          void close() => Navigator.pop(context);

          return AlertDialog(
            key: const ValueKey('component-licenses-dialog'),
            scrollable: true,
            insetPadding: compact
                ? const EdgeInsets.symmetric(horizontal: 16, vertical: 8)
                : null,
            actionsPadding: compact
                ? const EdgeInsetsDirectional.fromSTEB(12, 0, 12, 8)
                : null,
            title: Text(strings.componentLicenses),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (loading)
                    Center(
                      child: CircularProgressIndicator(
                        semanticsLabel: strings.loading,
                      ),
                    )
                  else if (hasDocument)
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: SelectableText(license!),
                    )
                  else
                    Text(strings.componentLicenseUnavailable),
                ],
              ),
            ),
            actions: [
              if (copyStatus case final status?)
                Semantics(
                  liveRegion: true,
                  label: compact ? status.message : null,
                  child: compact
                      ? Tooltip(
                          message: status.message,
                          excludeFromSemantics: true,
                          child: Icon(
                            status.failed
                                ? Icons.error_outline_rounded
                                : Icons.check_circle_outline_rounded,
                            color: status.failed
                                ? colors.error
                                : colors.onSurface,
                          ),
                        )
                      : Text(status.message),
                ),
              if (hasDocument)
                if (compact)
                  IconButton(
                    tooltip: copyLabel,
                    onPressed: copy,
                    icon: const Icon(Icons.copy_rounded),
                  )
                else
                  TextButton(onPressed: copy, child: const Text(copyLabel)),
              if (compact)
                IconButton(
                  tooltip: strings.close,
                  onPressed: close,
                  icon: const Icon(Icons.close_rounded),
                )
              else
                TextButton(onPressed: close, child: Text(strings.close)),
            ],
          );
        },
      ),
    ),
  );
}

/// Returns a localized label for a resize mode string.
String getResizeModeLabel(String mode, AppLocalizations l10n) {
  switch (mode.toLowerCase()) {
    case 'fit':
      return l10n.fit;
    case 'zoom':
      return l10n.zoom;
    case 'stretch':
      return l10n.stretch;
    default:
      return mode;
  }
}

/// Returns a human-readable label for a home screen route.
String getHomeScreenLabel(String route, AppLocalizations l10n) {
  return taskbarDestinationForRoute(route)?.label(l10n) ?? l10n.home;
}

/// Shows a dialog to pick the default home screen.
void showDefaultHomeScreenDialog(
  BuildContext context,
  WidgetRef ref,
  String current,
) {
  final l10n = AppLocalizations.of(context)!;
  final initial = ref.read(generalSettingsProvider).defaultHomeScreen;
  String? pending;
  String? failedRoute;
  final feedbackAnchor = GlobalKey();

  showGlassDialog<void>(
    context: context,
    builder: (_) => Consumer(
      builder: (_, dialogRef, _) {
        final tabs = dialogRef.watch(
          generalSettingsProvider.select(
            (s) => (
              order: s.taskbarOrder,
              hidden: s.hiddenTaskbarItems,
              start: s.defaultHomeScreen,
            ),
          ),
        );
        final options = visibleTaskbarDestinations(tabs.order, tabs.hidden);
        final preferred = tabs.start == initial ? current : tabs.start;
        final selected = options.any((item) => item.route == preferred)
            ? preferred
            : options.first.route;

        return StatefulBuilder(
          builder: (context, setState) {
            final route = ModalRoute.of(context)!;
            bool editable() =>
                context.mounted && route.isCurrent && pending == null;
            void revealFeedback(String attempt) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!context.mounted ||
                    !route.isCurrent ||
                    (pending ?? failedRoute) != attempt) {
                  return;
                }
                final status = feedbackAnchor.currentContext;
                if (status == null) return;
                Scrollable.ensureVisible(
                  status,
                  alignmentPolicy:
                      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                );
              });
            }

            Future<void> save(String? value) async {
              if (value == null || value == selected || !editable()) return;
              // A pending inline Manga switch can finish while this page is open.
              final live = dialogRef.read(generalSettingsProvider);
              final resolved = resolveInitialTaskbarRoute(
                value,
                live.taskbarOrder,
                live.hiddenTaskbarItems,
              );
              if (resolved != value) return;
              final navigator = Navigator.of(context);
              setState(() {
                pending = value;
                failedRoute = null;
              });
              revealFeedback(value);
              try {
                await dialogRef
                    .read(generalSettingsProvider.notifier)
                    .setDefaultHomeScreen(value);
                if (context.mounted) finishSettingsDialog(navigator, route);
              } catch (_) {
                if (!context.mounted) return;
                setState(() {
                  pending = null;
                  failedRoute = value;
                });
                revealFeedback(value);
              }
            }

            final attempt = pending ?? failedRoute;
            // Keep feedback beside the attempted choice. If that destination
            // disappears while saving, retain feedback after the remaining rows.
            final feedbackRoute =
                attempt == null || options.any((item) => item.route == attempt)
                ? attempt
                : options.last.route;

            return PopScope(
              canPop: pending == null,
              child: AlertDialog(
                scrollable: true,
                surfaceTintColor: Colors.transparent,
                title: Text(l10n.defaultHomeScreen),
                content: RadioGroup<String>(
                  groupValue: pending ?? selected,
                  onChanged: save,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final option in options) ...[
                        RadioListTile<String>(
                          key: ValueKey(option.route),
                          title: Text(option.label(l10n)),
                          value: option.route,
                          enabled: pending == null,
                        ),
                        if (option.route == feedbackRoute)
                          Semantics(
                            key: feedbackAnchor,
                            liveRegion: true,
                            child: Padding(
                              padding: const EdgeInsetsDirectional.fromSTEB(
                                16,
                                4,
                                16,
                                8,
                              ),
                              child: Text(
                                failedRoute != null
                                    ? 'تعذّر حفظ صفحة البداية. جرّب مرة ثانية.'
                                    : 'جارٍ حفظ صفحة البداية…',
                                style: failedRoute != null
                                    ? TextStyle(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .error,
                                      )
                                    : null,
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: pending != null
                        ? null
                        : () {
                            if (editable()) Navigator.pop<void>(context);
                          },
                    child: Text(l10n.cancel),
                  ),
                ],
              ),
            );
          },
        );
      },
    ),
  );
}

/// Formats seek duration for display (e.g. "10 sec", "2 min").
String formatSeekDuration(int seconds, AppLocalizations l10n) {
  if (seconds >= 60) {
    return '${seconds ~/ 60} ${l10n.min}';
  }
  return '$seconds ${l10n.sec}';
}

/// Displays the precise saved buffer depth, including partial minutes.
String formatReadahead(int seconds, AppLocalizations l10n) {
  return seconds % 60 == 0
      ? '${seconds ~/ 60} ${l10n.min}'
      : '$seconds ${l10n.sec}';
}

/// Returns a human-readable name for a player ID.
String getPlayerDisplayName(String? playerId, AppLocalizations l10n) {
  if (playerId == null) return l10n.internalPlayer;
  final player = ExternalPlayerService.instance.getPlayerById(playerId);
  return player?.displayName ?? playerId;
}

const List<int> kSeekDurationOptions = <int>[5, 10, 15, 20, 30, 60, 120];

int _closestSeekDurationIndex(int current) {
  var bestIndex = 0;
  var bestDistance = (kSeekDurationOptions.first - current).abs();
  for (var i = 1; i < kSeekDurationOptions.length; i++) {
    final distance = (kSeekDurationOptions[i] - current).abs();
    if (distance < bestDistance) {
      bestIndex = i;
      bestDistance = distance;
    }
  }
  return bestIndex;
}

/// Keep the draft and the user's place on a failed write. A setting can
/// appear in several routes; a delayed completion must dismiss only its owner.
void _showNumericSetting(
  BuildContext context, {
  required String title,
  required String keyPrefix,
  required int min,
  required int max,
  required int initialStep,
  required int current,
  required String Function(int) label,
  required Future<void> Function(int) write,
  int Function(int)? toValue,
  String Function(int)? help,
}) {
  final l10n = AppLocalizations.of(context)!;
  var step = initialStep;
  var saving = false;
  var failed = false;
  final failureAnchor = GlobalKey();
  int valueAt(int tick) => toValue?.call(tick) ?? tick;

  showGlassDialog<void>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setState) {
        final selected = valueAt(step);
        final theme = Theme.of(ctx);
        final route = ModalRoute.of(ctx)!;
        bool editable() => !saving && ctx.mounted && route.isCurrent;

        Future<void> save() async {
          if (!editable()) return;
          final value = valueAt(step);
          final navigator = Navigator.of(ctx);
          if (value == current) {
            navigator.pop<void>();
            return;
          }
          setState(() {
            saving = true;
            failed = false;
          });
          try {
            await write(value);
          } catch (_) {
            if (ctx.mounted) {
              setState(() {
                saving = false;
                failed = true;
              });
              WidgetsBinding.instance.addPostFrameCallback((_) {
                // In a short dialog the new status can land below the
                // viewport. Reveal it only for the still-active draft.
                if (!editable() || !failed) return;
                final status = failureAnchor.currentContext;
                if (status == null) return;
                Scrollable.ensureVisible(
                  status,
                  alignmentPolicy:
                      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                );
              });
            }
            return;
          }
          if (ctx.mounted) finishSettingsDialog(navigator, route);
        }

        return PopScope<void>(
          canPop: !saving,
          child: AlertDialog(
            surfaceTintColor: Colors.transparent,
            scrollable: true,
            title: Text(title),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label(selected),
                    key: ValueKey('$keyPrefix-value'),
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  CustomSlider(
                    key: ValueKey('$keyPrefix-slider'),
                    semanticFormatterCallback: (v) => label(valueAt(v.round())),
                    value: step.toDouble(),
                    min: min.toDouble(),
                    max: max.toDouble(),
                    divisions: max - min,
                    step: 1.0,
                    focusable: !saving,
                    onChanged: saving
                        ? null
                        : (value) {
                            if (!editable() || step == value.round()) return;
                            setState(() {
                              step = value.round();
                              failed = false;
                            });
                          },
                  ),
                  if (help != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      help(selected),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (failed || saving)
                    Semantics(
                      key: failed ? failureAnchor : null,
                      liveRegion: true,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          saving
                              ? appText(
                                  ctx,
                                  english: 'Saving…',
                                  arabic: 'جارٍ الحفظ…',
                                )
                              : appText(
                                  ctx,
                                  english: 'Couldn’t save. Try again.',
                                  arabic: 'تعذّر الحفظ. حاول مرة أخرى.',
                                ),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: saving
                                ? theme.colorScheme.onSurface
                                : theme.colorScheme.error,
                          ),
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
                        if (editable()) Navigator.pop<void>(ctx);
                      },
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.onSurfaceVariant,
                ),
                child: Text(l10n.cancel),
              ),
              CustomButton(
                isPrimary: true,
                onPressed: saving ? null : save,
                child: Text(l10n.save),
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// Moving the thumb is only a preview; commit on Save.
void showDurationDialog(BuildContext context, WidgetRef ref, int current) {
  final l10n = AppLocalizations.of(context)!;
  _showNumericSetting(
    context,
    title: l10n.selectSeekDuration,
    keyPrefix: 'seek-duration',
    min: 0,
    max: kSeekDurationOptions.length - 1,
    initialStep: _closestSeekDurationIndex(current),
    current: current,
    toValue: (i) => kSeekDurationOptions[i],
    label: (seconds) => formatSeekDuration(seconds, l10n),
    write: (value) =>
        ref.read(playerSettingsProvider.notifier).setSeekDuration(value),
  );
}

class _SettingChoice<T extends Object> {
  const _SettingChoice(this.id, this.label, {this.help, this.icon});

  final T id;
  final String label;
  final String? help;
  final IconData? icon;
}

AlertDialog _buildSettingsOptionsDialog({
  required String title,
  required Widget body,
  required List<Widget>? actions,
}) => AlertDialog(
  surfaceTintColor: Colors.transparent,
  scrollable: true,
  title: Text(title),
  insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
  content: SizedBox(width: 420, child: body),
  actions: actions,
);

/// Wait for storage before closing a choice. On a failed write the previous
/// value stays selected; the attempted row can be tapped again to retry.
void _showSettingChoice<T extends Object>(
  BuildContext context, {
  required String title,
  required T current,
  required List<_SettingChoice<T>> options,
  required Future<void> Function(T) write,
  bool showCancel = false,
}) {
  T? attempt;
  var saving = false;
  showGlassDialog<void>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setState) {
        final route = ModalRoute.of(ctx)!;
        final compact =
            MediaQuery.sizeOf(ctx).width < 380 ||
            MediaQuery.textScalerOf(ctx).scale(16) > 20;
        bool editable() =>
            !saving && context.mounted && ctx.mounted && route.isCurrent;

        Future<void> choose(T? id) async {
          if (id == null || !editable()) return;
          final navigator = Navigator.of(ctx);
          if (id == current) {
            navigator.pop<void>();
            return;
          }
          setState(() {
            attempt = id;
            saving = true;
          });
          try {
            await write(id);
          } catch (_) {
            if (ctx.mounted) setState(() => saving = false);
            return;
          }
          if (ctx.mounted) finishSettingsDialog(navigator, route);
        }

        return PopScope<void>(
          canPop: !saving,
          child: _buildSettingsOptionsDialog(
            title: title,
            body: RadioGroup<T>(
              groupValue: current,
              onChanged: choose,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final option in options) ...[
                    MergeSemantics(
                      child: ListTile(
                        enabled: !saving,
                        contentPadding: EdgeInsets.zero,
                        leading: Radio<T>(value: option.id, enabled: !saving),
                        title: Text(option.label),
                        subtitle: option.help == null
                            ? null
                            : Text(option.help!),
                        trailing: compact || option.icon == null
                            ? null
                            : Icon(option.icon),
                        onTap: saving ? null : () => choose(option.id),
                      ),
                    ),
                    if (option.id == attempt)
                      buildSettingsSaveFeedback(ctx, failed: !saving),
                  ],
                ],
              ),
            ),
            actions: showCancel
                ? [
                    TextButton(
                      onPressed: saving
                          ? null
                          : () {
                              if (editable()) Navigator.pop<void>(ctx);
                            },
                      child: Text(AppLocalizations.of(ctx)!.cancel),
                    ),
                  ]
                : null,
          ),
        );
      },
    ),
  );
}

/// Shows a dialog to pick the default resize mode.
void showResizeDialog(BuildContext context, WidgetRef ref, String current) {
  final l10n = AppLocalizations.of(context)!;
  _showSettingChoice(
    context,
    title: l10n.defaultResizeMode,
    current: current,
    options: [
      _SettingChoice('Fit', l10n.fit),
      _SettingChoice('Zoom', l10n.zoom),
      _SettingChoice('Stretch', l10n.stretch),
    ],
    write: (mode) =>
        ref.read(playerSettingsProvider.notifier).setDefaultResizeMode(mode),
  );
}

String downloadConcurrencyTitle({bool english = false}) =>
    english ? 'Simultaneous downloads' : 'التنزيلات المتزامنة';

String downloadConcurrencySubtitle(int count) =>
    clampDownloadConcurrency(count).toString();

String _downloadConcurrencyDialogValue(int count, bool english) {
  final n = clampDownloadConcurrency(count);
  if (english) return n == 1 ? '1 episode at a time' : '$n episodes at a time';
  return switch (n) {
    1 => 'حلقة واحدة',
    2 => 'حلقتان معًا',
    _ => '$n حلقات معًا',
  };
}

/// Pick how many episode downloads may transfer at once. The setting is only
/// committed when Save is pressed, matching SkyStream's slider interaction.
void showDownloadConcurrencyDialog(
  BuildContext context,
  WidgetRef ref,
  int current,
) {
  final english = appUsesEnglish(context);
  _showNumericSetting(
    context,
    title: downloadConcurrencyTitle(english: english),
    keyPrefix: 'download-concurrency',
    min: kDownloadConcurrencyMin,
    max: kDownloadConcurrencyMax,
    initialStep: clampDownloadConcurrency(current),
    current: current,
    label: (value) => _downloadConcurrencyDialogValue(value, english),
    write: (value) => ref
        .read(generalSettingsProvider.notifier)
        .setDownloadConcurrency(value),
  );
}

String downloadPartsTitle({bool english = false}) =>
    english ? 'Connections per download' : 'اتصالات التنزيل';

String downloadPartsSubtitle(int value, {bool english = false}) {
  final n = normalizeDownloadPartPreference(value);
  if (english) return n == 1 ? '1 connection' : '$n connections';
  return switch (n) {
    1 => 'اتصال واحد',
    2 => 'اتصالان',
    <= 10 => '$n اتصالات',
    _ => '$n اتصالًا',
  };
}

/// Each tick represents one supported manual connection count. The shared
/// choice list keeps the setting, accessibility labels and backend in sync.
void showDownloadPartsDialog(BuildContext context, WidgetRef ref, int current) {
  final english = appUsesEnglish(context);
  _showNumericSetting(
    context,
    title: downloadPartsTitle(english: english),
    keyPrefix: 'download-parts',
    min: 0,
    max: kDownloadPartChoices.length - 1,
    initialStep: kDownloadPartChoices.indexOf(
      normalizeDownloadPartPreference(current),
    ),
    toValue: (i) => kDownloadPartChoices[i],
    current: current,
    label: (value) => downloadPartsSubtitle(value, english: english),
    help: (_) => english
        ? 'Maximum per download, when the server supports it.'
        : 'الحد الأقصى لكل تنزيل إذا سمح السيرفر.',
    write: (value) => ref
        .read(generalSettingsProvider.notifier)
        .setDownloadParallelParts(value),
  );
}

String downloadNotificationsTitle({bool english = false}) =>
    english ? 'Download notifications' : 'إشعارات التنزيل';

String downloadNotificationsSubtitle(
  DownloadNotificationPrefs prefs, {
  bool english = false,
}) {
  if (prefs.noneEnabled) return english ? 'Off' : 'معطّلة';
  if (prefs.allEnabled) return english ? 'On' : 'مفعّلة';
  return english ? 'Custom' : 'مخصصة';
}

enum _NotificationSaveStatus { idle, saving, failed }

final _notificationSave =
    NotifierProvider.autoDispose<_NotificationSave, _NotificationSaveStatus>(
      _NotificationSave.new,
    );

/// Closing a dialog is allowed during a live notification change. Keep only
/// the in-flight write across that gap, not stale errors on a later visit.
class _NotificationSave extends Notifier<_NotificationSaveStatus> {
  @override
  _NotificationSaveStatus build() => _NotificationSaveStatus.idle;

  Future<void> apply(
    DownloadNotificationPrefs before,
    DownloadNotificationPrefs next,
  ) async {
    if (state == _NotificationSaveStatus.saving || before == next) return;
    if (before != ref.read(generalSettingsProvider).downloadNotifications) {
      return;
    }
    final pending = ref.keepAlive();
    state = _NotificationSaveStatus.saving;
    try {
      await ref
          .read(generalSettingsProvider.notifier)
          .setDownloadNotificationPrefs(next);
      if (ref.mounted) state = _NotificationSaveStatus.idle;
    } catch (_) {
      if (ref.mounted) state = _NotificationSaveStatus.failed;
    } finally {
      pending.close();
    }
  }
}

void showDownloadNotificationsDialog(BuildContext context, WidgetRef ref) {
  final l10n = AppLocalizations.of(context)!;
  showGlassDialog<void>(
    context: context,
    builder: (_) => Consumer(
      builder: (context, dialogRef, _) {
        final prefs = dialogRef.watch(
          generalSettingsProvider.select((s) => s.downloadNotifications),
        );
        final status = dialogRef.watch(_notificationSave);
        final applying = status == _NotificationSaveStatus.saving;
        final updateFailed = status == _NotificationSaveStatus.failed;
        final route = ModalRoute.of(context)!;
        void apply(DownloadNotificationPrefs next) {
          if (!context.mounted || !route.isCurrent) return;
          dialogRef.read(_notificationSave.notifier).apply(prefs, next);
        }

        final english = appUsesEnglish(context);
        final enabledCount = [
          prefs.running,
          prefs.complete,
          prefs.paused,
          prefs.canceled,
          prefs.error,
        ].where((enabled) => enabled).length;

        return AlertDialog(
          surfaceTintColor: Colors.transparent,
          scrollable: true,
          insetPadding: MediaQuery.sizeOf(context).height < 360
              ? const EdgeInsets.symmetric(horizontal: 20, vertical: 16)
              : null,
          title: Text(downloadNotificationsTitle(english: english)),
          content: RepaintBoundary(
            key: const ValueKey('download-notifications-dialog'),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (applying || updateFailed)
                  Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        applying
                            ? (english
                                  ? 'Updating notifications…'
                                  : 'جارٍ تحديث الإشعارات…')
                            : (english
                                  ? 'Couldn’t update notifications. Try again.'
                                  : 'تعذّر تحديث الإشعارات. جرّب مرة ثانية.'),
                        style: updateFailed
                            ? TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              )
                            : null,
                      ),
                    ),
                  ),
                SwitchListTile(
                  secondary: const Icon(Icons.notifications_active_rounded),
                  title: Text(english ? 'All notifications' : 'كل الإشعارات'),
                  subtitle: Text(
                    english
                        ? '$enabledCount of 5 on'
                        : 'مفعّلة: $enabledCount من 5',
                  ),
                  value: prefs.allEnabled,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyAll(val)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.play_arrow_rounded),
                  title: Text(english ? 'Started' : 'البدء'),
                  value: prefs.running,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyWith(running: val)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.check_circle_rounded),
                  title: Text(english ? 'Completed' : 'الانتهاء'),
                  value: prefs.complete,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyWith(complete: val)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.pause_rounded),
                  title: Text(english ? 'Paused' : 'الإيقاف'),
                  value: prefs.paused,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyWith(paused: val)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.cancel_rounded),
                  title: Text(english ? 'Canceled' : 'الإلغاء'),
                  value: prefs.canceled,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyWith(canceled: val)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.error_outline_rounded),
                  title: Text(
                    english ? 'Stopped or failed' : 'التوقف أو الفشل',
                  ),
                  value: prefs.error,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyWith(error: val)),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                if (context.mounted && route.isCurrent) {
                  Navigator.pop<void>(context);
                }
              },
              child: Text(
                l10n.close,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// Shows a slider to pick the readahead duration from 1 to 20 minutes. Moving
/// the thumb is provisional until Save, matching the other numeric settings.
void showReadaheadDialog(BuildContext context, WidgetRef ref, int current) {
  final l10n = AppLocalizations.of(context)!;
  final durations = <int>[
    for (var minute = 1; minute <= 20; minute++) minute * 60,
  ];
  final initial = current.clamp(durations.first, durations.last).toInt();
  // Preserve an in-range saved partial minute until the user actually edits
  // it. The usual one-minute stops remain available around that value.
  if (initial % 60 != 0) durations.insert(initial ~/ 60, initial);
  _showNumericSetting(
    context,
    title: l10n.selectBufferDepth,
    keyPrefix: 'buffer-depth',
    min: 1,
    max: durations.length,
    initialStep: durations.indexOf(initial) + 1,
    current: current,
    toValue: (step) => durations[step - 1],
    label: (seconds) => formatReadahead(seconds, l10n),
    write: (value) =>
        ref.read(playerSettingsProvider.notifier).setReadaheadSeconds(value),
  );
}

/// Shows a dialog to pick the default player (internal or external).
void showDefaultPlayerDialog(
  BuildContext context,
  WidgetRef ref,
  String? currentPlayerId,
) {
  final l10n = AppLocalizations.of(context)!;
  final platformPlayers = ExternalPlayerService.instance
      .getPlayersForPlatform();

  // The built-in option has no external ID. Keep null for persistence,
  // but use a concrete group value so keyboard selection works too.
  _showSettingChoice(
    context,
    title: l10n.defaultPlayer,
    current: currentPlayerId ?? '',
    options: [
      _SettingChoice(
        '',
        l10n.internalPlayer,
        help: l10n.builtInPlayer,
        icon: Icons.play_circle_filled_rounded,
      ),
      for (final player in platformPlayers)
        _SettingChoice(player.id, player.displayName, icon: player.icon),
    ],
    showCancel: true,
    write: (id) => ref
        .read(playerSettingsProvider.notifier)
        .setPreferredPlayer(id.isEmpty ? null : id),
  );
}

/// Shows a dialog to factory reset.
Future<void> showFactoryResetDialog(BuildContext context) async {
  final l10n = AppLocalizations.of(context)!;
  final container = ProviderScope.containerOf(context, listen: false);
  var resetting = false;
  var failed = false;
  var complete = false;

  await showGlassDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => StatefulBuilder(
      builder: (context, update) {
        Future<void> reset() async {
          if (resetting) return;
          update(() {
            resetting = true;
            failed = false;
          });
          try {
            await runFactoryReset(
              // Keep credential cleanup ahead of local preferences/metadata.
              clearAccountSession: () => container
                  .read(animeWitcherAccountControllerProvider.notifier)
                  .signOut(),
              clearSecureTokens: () =>
                  container.read(secureTokenStorageProvider).clearAll(),
              clearLocalData: () =>
                  container.read(settingsRepositoryProvider).deleteAllData(),
            );
          } catch (_) {
            if (context.mounted) {
              update(() {
                resetting = false;
                failed = true;
              });
            }
            return;
          }
          complete = true;
          if (context.mounted) Navigator.of(context).pop<void>();
        }

        return PopScope(
          canPop: !resetting,
          child: AlertDialog(
            scrollable: true,
            surfaceTintColor: Colors.transparent,
            title: Text(l10n.factoryResetDialogTitle),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.factoryResetDialogContent),
                if (failed || resetting) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      failed
                          ? 'تعذّرت إعادة ضبط التطبيق. جرّب مرة ثانية.'
                          : 'جارٍ إعادة ضبط التطبيق…',
                      style: TextStyle(
                        color: failed
                            ? Theme.of(context).colorScheme.error
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: resetting
                    ? null
                    : () => Navigator.pop<void>(context),
                child: Text(l10n.cancel),
              ),
              TextButton(
                onPressed: resetting ? null : reset,
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
                child: Text(l10n.factoryReset),
              ),
            ],
          ),
        );
      },
    ),
  );
  if (complete && context.mounted) await AppUtils.restartApp(context);
}

/// Confirms a cache clear without blocking unrelated settings during I/O.
Future<void> showClearCacheDialog(BuildContext context) async {
  final l10n = AppLocalizations.of(context)!;
  final container = ProviderScope.containerOf(context, listen: false);
  if (container.read(cacheClearProvider) == CacheClearStatus.running) return;
  var confirmed = false;
  final result = await showGlassDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      surfaceTintColor: Colors.transparent,
      title: Text(l10n.clearCacheDialogTitle),
      content: Text(l10n.clearCacheDialogContent),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop<bool>(context, false),
          child: Text(
            l10n.cancel,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        TextButton(
          onPressed: () {
            if (confirmed) return;
            confirmed = true;
            Navigator.pop<bool>(context, true);
          },
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.error,
          ),
          child: Text(l10n.clearCacheNow),
        ),
      ],
    ),
  );
  if (result != true || !context.mounted) return;
  final notifications = container.read(notificationServiceProvider);
  final ok = await container.read(cacheClearProvider.notifier).clear();
  if (ok && context.mounted) notifications.showSuccess(l10n.cacheCleared);
}

/// Shows a dialog to toggle the visibility of individual player control
/// buttons. Changes apply live via the player settings notifier.
///
/// The Picture-in-Picture switch ([AppLocalizations.showPip]) is Android-only:
/// it shows or hides the in-player PiP control and gates system PiP auto-enter.
void showPlayerControlsDialog(BuildContext context, WidgetRef ref) {
  final l10n = AppLocalizations.of(context)!;
  final notifier = ref.read(playerSettingsProvider.notifier);
  final settings =
      ref.read(playerSettingsProvider).asData?.value ?? const PlayerSettings();
  final includePip = defaultTargetPlatform == TargetPlatform.android;

  final isDesktop =
      !PlatformCapabilities.current.isTizen &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);
  final isTouch =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  String t(String english, String arabic) =>
      appText(context, english: english, arabic: arabic);

  // Every button the player can draw, each with its own switch. A button
  // that only exists on some devices is listed only there.
  final rows = <_PlayerControlPreference>[
        if (isTouch)
          (
            icon: Icons.lock_open_rounded,
            label: t('Lock button', 'زر القفل'),
            value: settings.showLock,
            set: notifier.setShowLock,
          ),
        (
          icon: Icons.skip_next_rounded,
          label: t('Previous and next episode', 'الحلقة السابقة والتالية'),
          value: settings.showEpisodeNav,
          set: notifier.setShowEpisodeNav,
        ),
        (
          icon: Icons.replay_10_rounded,
          label: t('Rewind and forward', 'الإرجاع والتقديم'),
          value: settings.showSeekButtons,
          set: notifier.setShowSeekButtons,
        ),
        (
          icon: Icons.speed_rounded,
          label: l10n.showPlaybackSpeed,
          value: settings.showPlaybackSpeed,
          set: notifier.setShowPlaybackSpeed,
        ),
        (
          icon: Icons.playlist_play_rounded,
          label: l10n.showEpisodes,
          value: settings.showEpisodes,
          set: notifier.setShowEpisodes,
        ),
        (
          icon: Icons.auto_awesome_rounded,
          label: t('Video upscaling button', 'زر تكبير الفيديو'),
          value: settings.showAnime4kButton,
          set: notifier.setShowAnime4kButton,
        ),
        (
          icon: Icons.aspect_ratio_rounded,
          label: l10n.showResize,
          value: settings.showResize,
          set: notifier.setShowResize,
        ),
        if (isTouch)
          (
            icon: Icons.screen_rotation_rounded,
            label: l10n.showRotate,
            value: settings.showRotate,
            set: notifier.setShowRotate,
          ),
        if (includePip)
          (
            icon: Icons.picture_in_picture_alt_rounded,
            label: l10n.showPip,
            value: settings.showPip,
            set: notifier.setShowPip,
          ),
        if (isDesktop)
          (
            icon: Icons.fullscreen_rounded,
            label: t('Fullscreen button', 'زر ملء الشاشة'),
            value: settings.showFullscreen,
            set: notifier.setShowFullscreen,
          ),
        if (isDesktop)
          (
            icon: Icons.keyboard_rounded,
            label: t('Key names under buttons', 'اسم المفتاح تحت الأزرار'),
            value: settings.showKeyHints,
            set: notifier.setShowKeyHints,
          ),
      ];
  showGlassDialog<void>(
    context: context,
    builder: (_) => _PlayerControlsDialog(
      rows: rows,
      title: l10n.playerControls,
      closeLabel: l10n.close,
    ),
  );
}

typedef _PlayerControlPreference = ({
  IconData icon,
  String label,
  bool value,
  Future<void> Function(bool) set,
});

typedef _PlayerControlDraft = ({bool value, bool pending, bool failed});

class _PlayerControlsDialog extends StatefulWidget {
  const _PlayerControlsDialog({
    required this.rows,
    required this.title,
    required this.closeLabel,
  });

  final List<_PlayerControlPreference> rows;
  final String title;
  final String closeLabel;

  @override
  State<_PlayerControlsDialog> createState() => _PlayerControlsDialogState();
}

class _PlayerControlsDialogState extends State<_PlayerControlsDialog> {
  late final List<ValueNotifier<_PlayerControlDraft>> _drafts;
  final _blocked = ValueNotifier(false);
  var _pendingCount = 0;

  @override
  void initState() {
    super.initState();
    _drafts = [
      for (final row in widget.rows)
        ValueNotifier((value: row.value, pending: false, failed: false)),
    ];
  }

  @override
  void dispose() {
    for (final draft in _drafts) {
      draft.dispose();
    }
    _blocked.dispose();
    super.dispose();
  }

  Future<void> _apply(int index, bool value, ModalRoute<dynamic> route) async {
    if (!mounted || !route.isCurrent) return;
    final draft = _drafts[index];
    final previous = draft.value;
    if (previous.pending || previous.value == value) return;
    _pendingCount++;
    draft.value = (value: value, pending: true, failed: false);
    _blocked.value = true;
    var failed = false;
    try {
      await widget.rows[index].set(value);
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    draft.value = (
      value: failed ? previous.value : value,
      pending: false,
      failed: failed,
    );
    _pendingCount--;
    _blocked.value = _pendingCount != 0;
  }

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context)!;
    final compact =
        MediaQuery.sizeOf(context).width < 380 ||
        MediaQuery.textScalerOf(context).scale(16) > 20;
    // A pending write changes one switch. Keep its siblings as a stable
    // child of the modal shell; only the first/last pending-write edges need
    // to change the Close button and PopScope.
    return ValueListenableBuilder<bool>(
      valueListenable: _blocked,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < widget.rows.length; i++)
            ValueListenableBuilder<_PlayerControlDraft>(
              valueListenable: _drafts[i],
              builder: (ctx, draft, _) => SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: compact ? null : Icon(widget.rows[i].icon),
                title: Text(widget.rows[i].label),
                subtitle: draft.failed || draft.pending
                    ? buildSettingsSaveFeedback(ctx, failed: draft.failed)
                    : null,
                value: draft.value,
                onChanged: draft.pending
                    ? null
                    : (value) => _apply(i, value, route),
              ),
            ),
        ],
      ),
      builder: (ctx, blocked, body) => PopScope<void>(
        canPop: !blocked,
        child: _buildSettingsOptionsDialog(
          title: widget.title,
          body: body!,
          actions: [
            TextButton(
              onPressed: blocked
                  ? null
                  : () {
                      if (mounted && route.isCurrent && _pendingCount == 0) {
                        Navigator.pop<void>(context);
                      }
                    },
              child: Text(widget.closeLabel),
            ),
          ],
        ),
      ),
    );
  }
}

/// Picks what playback does when the next episode is filler.
void showFillerBehaviourDialog(BuildContext context, WidgetRef ref) {
  final current =
      ref.read(playerSettingsProvider).asData?.value.fillerBehaviour ??
      FillerBehaviour.note;

  _showSettingChoice(
    context,
    title: appText(
      context,
      english: 'Skip filler episodes',
      arabic: 'تخطي حلقات الفلر',
    ),
    current: current,
    options: [
      for (final option in FillerBehaviour.values)
        _SettingChoice(
          option,
          switch (option) {
            FillerBehaviour.off => appText(
              context,
              english: 'Play them',
              arabic: 'تشغيلها',
            ),
            FillerBehaviour.note => appText(
              context,
              english: 'Tell me, with a skip button',
              arabic: 'تنبيهي مع زر تخطي',
            ),
            FillerBehaviour.skip => appText(
              context,
              english: 'Skip them',
              arabic: 'تخطيها',
            ),
          },
          help: option == FillerBehaviour.note
              ? appText(
                  context,
                  english: 'Shown on the next episode card',
                  arabic: 'على بطاقة الحلقة التالية',
                )
              : null,
        ),
    ],
    write: (value) =>
        ref.read(playerSettingsProvider.notifier).setFillerBehaviour(value),
  );
}
