import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/widgets/custom_widgets.dart';
import '../../../../shared/widgets/glass_dialog.dart';
import '../../../../core/account/account_providers.dart';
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

import '../cache_provider.dart';
import '../../../../core/services/download_concurrency.dart';
import '../../../../core/services/download_parallel.dart';

import 'package:animewitcher/core/services/notification_service.dart';

/// Redistribution notices belong under About, not among playback controls.
/// No license text is read when the app, About, or video settings opens.
Future<void> showComponentLicenses(BuildContext context) {
  final strings = AppLocalizations.of(context)!;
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
  String? copyStatus;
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
            String message;
            try {
              await Clipboard.setData(ClipboardData(text: license!));
              message = 'تم نسخ نص الترخيص';
            } catch (_) {
              message = 'تعذّر النسخ. جرّب مرة ثانية.';
            } finally {
              copying = false;
            }
            if (context.mounted) update(() => copyStatus = message);
          }

          return AlertDialog(
            key: const ValueKey('component-licenses-dialog'),
            scrollable: true,
            title: Text(strings.componentLicenses),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (loading)
                    const Center(child: CircularProgressIndicator())
                  else if (hasDocument)
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: SelectableText(license!),
                    )
                  else
                    Text(strings.componentLicenseUnavailable),
                  if (copyStatus case final message?) ...[
                    const SizedBox(height: 8),
                    Semantics(liveRegion: true, child: Text(message)),
                  ],
                ],
              ),
            ),
            actions: [
              if (hasDocument)
                TextButton(onPressed: copy, child: const Text('نسخ الترخيص')),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(strings.close),
              ),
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
  final settings = ref.read(generalSettingsProvider);
  final write = ref.read(generalSettingsProvider.notifier).setDefaultHomeScreen;
  final options = visibleTaskbarDestinations(
    settings.taskbarOrder,
    settings.hiddenTaskbarItems,
  );
  final selected = options.any((item) => item.route == current)
      ? current
      : options.first.route;
  String? pending;
  bool saveFailed = false;

  showGlassDialog<void>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (context, setState) {
        Future<void> save(String? value) async {
          if (value == null || value == selected || pending != null) return;
          setState(() {
            pending = value;
            saveFailed = false;
          });
          try {
            await write(value);
            if (context.mounted) Navigator.of(context).pop<void>();
          } catch (_) {
            if (!context.mounted) return;
            setState(() {
              pending = null;
              saveFailed = true;
            });
          }
        }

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
                  if (pending != null || saveFailed)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        saveFailed
                            ? 'تعذّر حفظ صفحة البداية. جرّب مرة ثانية.'
                            : 'جارٍ حفظ صفحة البداية…',
                        style: saveFailed
                            ? TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              )
                            : null,
                      ),
                    ),
                  for (final option in options)
                    RadioListTile<String>(
                      title: Text(option.label(l10n)),
                      value: option.route,
                      enabled: pending == null,
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: pending != null
                    ? null
                    : () => Navigator.pop<void>(context),
                child: Text(l10n.cancel),
              ),
            ],
          ),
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

/// Formats readahead seconds for display (e.g. "5 min", "10 min").
String formatReadahead(int seconds, AppLocalizations l10n) {
  return '${seconds ~/ 60} ${l10n.min}';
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

/// Shows a discrete slider for the seek duration. Moving the thumb is only a
/// preview; the setting is committed when Save is pressed.
void showDurationDialog(BuildContext context, WidgetRef ref, int current) {
  final l10n = AppLocalizations.of(context)!;
  var selectedIndex = _closestSeekDurationIndex(current);

  showGlassDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setState) {
        final selected = kSeekDurationOptions[selectedIndex];
        return AlertDialog(
          surfaceTintColor: Colors.transparent,
          scrollable: true,
          title: Text(l10n.selectSeekDuration),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatSeekDuration(selected, l10n),
                  key: const ValueKey('seek-duration-value'),
                  style: Theme.of(ctx).textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                CustomSlider(
                  key: const ValueKey('seek-duration-slider'),
                  semanticFormatterCallback: (v) =>
                      formatSeekDuration(kSeekDurationOptions[v.round()], l10n),
                  value: selectedIndex.toDouble(),
                  min: 0,
                  max: (kSeekDurationOptions.length - 1).toDouble(),
                  divisions: kSeekDurationOptions.length - 1,
                  step: 1.0,
                  onChanged: (value) =>
                      setState(() => selectedIndex = value.round()),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop<void>(ctx),
              child: Text(
                l10n.cancel,
                style: TextStyle(
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            CustomButton(
              isPrimary: true,
              onPressed: () async {
                await ref
                    .read(playerSettingsProvider.notifier)
                    .setSeekDuration(kSeekDurationOptions[selectedIndex]);
                if (ctx.mounted) Navigator.pop<void>(ctx);
              },
              child: Text(l10n.save),
            ),
          ],
        );
      },
    ),
  );
}

/// Shows a dialog to pick the default resize mode.
void showResizeDialog(BuildContext context, WidgetRef ref, String current) {
  final l10n = AppLocalizations.of(context)!;
  final options = <Map<String, String>>[
    {'label': l10n.fit, 'value': 'Fit'},
    {'label': l10n.zoom, 'value': 'Zoom'},
    {'label': l10n.stretch, 'value': 'Stretch'},
  ];
  showGlassDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      surfaceTintColor: Colors.transparent,
      title: Text(l10n.defaultResizeMode),
      content: RadioGroup<String>(
        groupValue: current,
        onChanged: (val) {
          if (val == null) return;
          ref.read(playerSettingsProvider.notifier).setDefaultResizeMode(val);
          Navigator.pop<void>(ctx);
        },
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: options.map((e) {
              return RadioListTile<String>(
                title: Text(e['label']!),
                value: e['value']!,
              );
            }).toList(),
          ),
        ),
      ),
    ),
  );
}

/// Arabic label for the concurrent-download setting (app ships Arabic-only).
String downloadConcurrencyTitle() => 'عدد التحميلات المتزامنة';

/// Subtitle/value shown on the Settings tile, e.g. "1 في نفس الوقت".
String downloadConcurrencySubtitle(int count) =>
    '${clampDownloadConcurrency(count)} في نفس الوقت';

String _downloadConcurrencyDialogValue(int count) {
  final normalized = clampDownloadConcurrency(count);
  return normalized == 1
      ? 'تحميل واحد في نفس الوقت'
      : '$normalized تحميلات في نفس الوقت';
}

/// Pick how many episode downloads may transfer at once. The setting is only
/// committed when Save is pressed, matching SkyStream's slider interaction.
void showDownloadConcurrencyDialog(
  BuildContext context,
  WidgetRef ref,
  int current,
) {
  final l10n = AppLocalizations.of(context)!;
  var selected = clampDownloadConcurrency(current);

  showGlassDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        surfaceTintColor: Colors.transparent,
        scrollable: true,
        title: Text(downloadConcurrencyTitle()),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _downloadConcurrencyDialogValue(selected),
                key: const ValueKey('download-concurrency-value'),
                style: Theme.of(ctx).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              CustomSlider(
                key: const ValueKey('download-concurrency-slider'),
                semanticFormatterCallback: (v) =>
                    _downloadConcurrencyDialogValue(v.round()),
                value: selected.toDouble(),
                min: kDownloadConcurrencyMin.toDouble(),
                max: kDownloadConcurrencyMax.toDouble(),
                divisions: kDownloadConcurrencyMax - kDownloadConcurrencyMin,
                step: 1.0,
                onChanged: (value) => setState(() => selected = value.round()),
              ),
              const SizedBox(height: 4),
              Text(
                'يحدد عدد الحلقات التي يمكن تنزيلها معًا قبل وضع البقية في الانتظار.',
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop<void>(ctx),
            child: Text(
              l10n.cancel,
              style: TextStyle(
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          CustomButton(
            isPrimary: true,
            onPressed: () async {
              await ref
                  .read(generalSettingsProvider.notifier)
                  .setDownloadConcurrency(selected);
              if (ctx.mounted) Navigator.pop<void>(ctx);
            },
            child: Text(l10n.save),
          ),
        ],
      ),
    ),
  );
}

String downloadPartsTitle() => 'اتصالات التنزيل';

String downloadPartsSubtitle(int value) {
  final normalized = normalizeDownloadPartPreference(value);
  if (normalized == kDownloadPartsAuto) return 'تلقائي';
  if (normalized == 1) return 'اتصال واحد';
  return '$normalized اتصالات';
}

String _downloadPartsDialogValue(int value) {
  final normalized = normalizeDownloadPartPreference(value);
  if (normalized == kDownloadPartsAuto) return 'تلقائي';
  if (normalized == 1) return 'اتصال واحد';
  return '$normalized اتصالات متوازية';
}

/// 0 is Auto, followed by every manual connection count from 1 through 16.
/// The backend already uses the same range; this changes only the picker UX.
void showDownloadPartsDialog(BuildContext context, WidgetRef ref, int current) {
  final l10n = AppLocalizations.of(context)!;
  var selected = normalizeDownloadPartPreference(current);

  showGlassDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        surfaceTintColor: Colors.transparent,
        scrollable: true,
        title: Text(downloadPartsTitle()),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _downloadPartsDialogValue(selected),
                key: const ValueKey('download-parts-value'),
                style: Theme.of(ctx).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              CustomSlider(
                key: const ValueKey('download-parts-slider'),
                semanticFormatterCallback: (v) =>
                    _downloadPartsDialogValue(v.round()),
                value: selected.toDouble(),
                min: kDownloadPartsAuto.toDouble(),
                max: kDownloadPartsMax.toDouble(),
                divisions: kDownloadPartsMax - kDownloadPartsAuto,
                step: 1.0,
                onChanged: (value) => setState(() => selected = value.round()),
              ),
              const SizedBox(height: 4),
              Text(
                selected == kDownloadPartsAuto
                    ? 'تلقائي يختار عدد الاتصالات حسب حجم الملف ودعم الخادم لطلبات Range.'
                    : 'يحدد الحد الأقصى لاتصالات الحلقة الواحدة. التقسيم يعمل فقط عندما يدعم الخادم Range.',
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop<void>(ctx),
            child: Text(
              l10n.cancel,
              style: TextStyle(
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          CustomButton(
            isPrimary: true,
            onPressed: () async {
              await ref
                  .read(generalSettingsProvider.notifier)
                  .setDownloadParallelParts(selected);
              if (ctx.mounted) Navigator.pop<void>(ctx);
            },
            child: Text(l10n.save),
          ),
        ],
      ),
    ),
  );
}

String downloadNotificationsTitle() => 'إشعارات التنزيل';

String downloadNotificationsSubtitle(DownloadNotificationPrefs prefs) {
  if (prefs.noneEnabled) return 'معطّلة';
  if (prefs.allEnabled) return 'مفعّلة';
  return 'مخصصة';
}

void showDownloadNotificationsDialog(BuildContext context, WidgetRef ref) {
  var prefs = ref.read(generalSettingsProvider).downloadNotifications;
  final write = ref
      .read(generalSettingsProvider.notifier)
      .setDownloadNotificationPrefs;
  var applying = false;
  var updateFailed = false;
  final l10n = AppLocalizations.of(context)!;

  showGlassDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setState) {
        Future<void> apply(DownloadNotificationPrefs next) async {
          if (applying) return;
          setState(() {
            applying = true;
            updateFailed = false;
          });
          try {
            await write(next);
            if (!context.mounted) return;
            setState(() {
              prefs = next;
              applying = false;
            });
          } catch (_) {
            if (!context.mounted) return;
            setState(() {
              applying = false;
              updateFailed = true;
            });
          }
        }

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
          title: Text(downloadNotificationsTitle()),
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
                            ? 'جارٍ تحديث الإشعارات…'
                            : 'تعذّر تحديث الإشعارات. جرّب مرة ثانية.',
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
                  title: const Text('كل الإشعارات'),
                  subtitle: Text('مفعّلة: $enabledCount من 5'),
                  value: prefs.allEnabled,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyAll(val)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.play_arrow_rounded),
                  title: const Text('البدء'),
                  value: prefs.running,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyWith(running: val)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.check_circle_rounded),
                  title: const Text('الانتهاء'),
                  value: prefs.complete,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyWith(complete: val)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.pause_rounded),
                  title: const Text('الإيقاف'),
                  value: prefs.paused,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyWith(paused: val)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.cancel_rounded),
                  title: const Text('الإلغاء'),
                  value: prefs.canceled,
                  onChanged: applying
                      ? null
                      : (val) => apply(prefs.copyWith(canceled: val)),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.error_outline_rounded),
                  title: const Text('التوقف أو الفشل'),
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
              onPressed: () => Navigator.pop<void>(ctx),
              child: Text(
                l10n.close,
                style: TextStyle(
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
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
  var selectedMinutes = (current / 60).round().clamp(1, 20).toInt();

  showGlassDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setState) {
        final selectedSeconds = selectedMinutes * 60;
        return AlertDialog(
          surfaceTintColor: Colors.transparent,
          scrollable: true,
          title: Text(l10n.selectBufferDepth),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatReadahead(selectedSeconds, l10n),
                  key: const ValueKey('buffer-depth-value'),
                  style: Theme.of(ctx).textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                CustomSlider(
                  key: const ValueKey('buffer-depth-slider'),
                  semanticFormatterCallback: (v) =>
                      formatReadahead(v.round() * 60, l10n),
                  value: selectedMinutes.toDouble(),
                  min: 1,
                  max: 20,
                  divisions: 19,
                  step: 1.0,
                  onChanged: (value) =>
                      setState(() => selectedMinutes = value.round()),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop<void>(ctx),
              child: Text(
                l10n.cancel,
                style: TextStyle(
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            CustomButton(
              isPrimary: true,
              onPressed: () async {
                await ref
                    .read(playerSettingsProvider.notifier)
                    .setReadaheadSeconds(selectedMinutes * 60);
                if (ctx.mounted) Navigator.pop<void>(ctx);
              },
              child: Text(l10n.save),
            ),
          ],
        );
      },
    ),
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

  showGlassDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      surfaceTintColor: Colors.transparent,
      title: Text(l10n.defaultPlayer),
      content: SingleChildScrollView(
        child: RadioGroup<String?>(
          groupValue: currentPlayerId,
          onChanged: (val) {
            ref.read(playerSettingsProvider.notifier).setPreferredPlayer(val);
            Navigator.pop<void>(context);
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(l10n.internalPlayer),
                subtitle: Text(l10n.builtInPlayer),
                leading: const Radio<String?>(value: null),
                trailing: const Icon(Icons.play_circle_filled_rounded),
                onTap: () {
                  ref
                      .read(playerSettingsProvider.notifier)
                      .setPreferredPlayer(null);
                  Navigator.pop<void>(context);
                },
              ),
              const Divider(),
              ...platformPlayers.map((player) {
                return ListTile(
                  title: Text(player.displayName),
                  leading: Radio<String?>(value: player.id),
                  trailing: Icon(player.icon),
                  onTap: () {
                    ref
                        .read(playerSettingsProvider.notifier)
                        .setPreferredPlayer(player.id);
                    Navigator.pop<void>(context);
                  },
                );
              }),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop<void>(context),
          child: Text(
            l10n.cancel,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    ),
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
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;
  final isTouch =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  String t(String english, String arabic) =>
      appText(context, english: english, arabic: arabic);

  // Every button the player can draw, each with its own switch. A button
  // that only exists on some devices is listed only there.
  final rows =
      <
        ({
          IconData icon,
          String label,
          bool value,
          Future<void> Function(bool) set,
        })
      >[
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
  final values = [for (final row in rows) row.value];
  showGlassDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setState) {
        return AlertDialog(
          surfaceTintColor: Colors.transparent,
          title: Text(l10n.playerControls),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < rows.length; i++)
                  SwitchListTile(
                    secondary: Icon(rows[i].icon),
                    title: Text(rows[i].label),
                    value: values[i],
                    onChanged: (val) {
                      rows[i].set(val);
                      setState(() => values[i] = val);
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop<void>(ctx),
              child: Text(
                l10n.close,
                style: TextStyle(
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// Picks what playback does when the next episode is filler.
void showFillerBehaviourDialog(BuildContext context, WidgetRef ref) {
  final current =
      ref.read(playerSettingsProvider).asData?.value.fillerBehaviour ??
      FillerBehaviour.note;

  showGlassDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      surfaceTintColor: Colors.transparent,
      title: Text(
        appText(
          context,
          english: 'Skip filler episodes',
          arabic: 'تخطي حلقات الفلر',
        ),
      ),
      content: RadioGroup<FillerBehaviour>(
        groupValue: current,
        onChanged: (value) {
          if (value == null) return;
          ref.read(playerSettingsProvider.notifier).setFillerBehaviour(value);
          Navigator.pop<void>(context);
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final option in FillerBehaviour.values)
              ListTile(
                title: Text(switch (option) {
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
                }),
                subtitle: Text(switch (option) {
                  FillerBehaviour.off => appText(
                    context,
                    english: 'Filler is played like any other episode',
                    arabic: 'تُشغّل حلقات الفلر كغيرها',
                  ),
                  FillerBehaviour.note => appText(
                    context,
                    english: 'The next-episode card says so and offers the episode after it',
                    arabic: 'تظهر ملاحظة على بطاقة الحلقة التالية مع الانتقال إلى ما بعدها',
                  ),
                  FillerBehaviour.skip => appText(
                    context,
                    english: 'Playback continues at the next story episode',
                    arabic: 'يكمل التشغيل عند أول حلقة من القصة',
                  ),
                }),
                leading: Radio<FillerBehaviour>(value: option),
                onTap: () {
                  ref
                      .read(playerSettingsProvider.notifier)
                      .setFillerBehaviour(option);
                  Navigator.pop<void>(context);
                },
              ),
          ],
        ),
      ),
    ),
  );
}
