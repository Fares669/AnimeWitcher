/// When the next episode arrives, in a short line that can wrap on phones.
///
/// The page used to carry four boxes counting days, hours, minutes and
/// seconds. Nobody reads a page for the seconds, and four numbers took a
/// band of the page to say one thing. This says it the way a person would:
/// six days, or eighteen hours, or forty minutes — whichever unit the wait
/// is actually measured in.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/airing_time.dart';
import '../../../../core/utils/localized_text.dart';
import 'details_hero_actions.dart';
import '../../../../shared/widgets/apple_liquid_glass.dart';

export '../../../../core/utils/airing_time.dart' show formatNextAiringWait;

const Key kNextAiringChipKey = Key('next-airing-chip');

/// A short relative wait with the exact local date available on long press.
class NextAiringChip extends StatefulWidget {
  const NextAiringChip({super.key, required this.nextAiring});

  final NextAiring nextAiring;

  /// Omit the chip and its layout gap when the provider has no usable date.
  static NextAiringChip? forSchedule(NextAiring? schedule) =>
      schedule == null || airingInstantFromUnixTime(schedule.unixTime) == null
      ? null
      : NextAiringChip(nextAiring: schedule);

  @override
  State<NextAiringChip> createState() => _NextAiringChipState();
}

class _NextAiringChipState extends State<NextAiringChip>
    with WidgetsBindingObserver {
  Timer? _timer;
  Duration? _visibleWait;
  bool? _routeVisible;
  late bool _appVisible;

  DateTime? _airingDate;

  void _readDeadline() {
    _airingDate = airingInstantFromUnixTime(widget.nextAiring.unixTime);
  }

  @override
  void initState() {
    super.initState();
    _readDeadline();
    final binding = WidgetsBinding.instance;
    _appVisible = _isAppVisible(binding.lifecycleState);
    binding.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The app's retained navigator branches and Flutter's fully covered
    // overlays disable their ticker subtree. A non-opaque route stays live.
    final visible = TickerMode.valuesOf(context).enabled;
    if (_routeVisible == visible) return;
    _routeVisible = visible;
    _restart(notify: false);
  }

  @override
  void didUpdateWidget(covariant NextAiringChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nextAiring.unixTime != widget.nextAiring.unixTime) {
      _readDeadline();
      _restart(notify: false);
    }
  }

  // Inactive windows can still be visible, for example when another desktop
  // window holds focus. Only hide the polling when the app itself is hidden.
  static bool _isAppVisible(AppLifecycleState? state) => switch (state) {
    AppLifecycleState.hidden ||
    AppLifecycleState.paused ||
    AppLifecycleState.detached => false,
    _ => true,
  };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = _isAppVisible(state);
    if (visible == _appVisible) return;
    _appVisible = visible;
    _restart(notify: true);
  }

  Duration _calculateRemaining() {
    final date = _airingDate;
    if (date == null) return Duration.zero;
    final difference = date.difference(DateTime.now().toUtc());
    return difference.isNegative ? Duration.zero : difference;
  }

  // Keep the displayed bucket independent of the locale. Polls can compare
  // it without formatting text, and a language change can render it anew.
  static Duration? _waitFor(Duration remaining) => switch (remaining) {
    Duration.zero => null,
    Duration(inDays: final days) when days > 0 => Duration(days: days),
    Duration(inHours: final hours) when hours > 0 => Duration(hours: hours),
    Duration(inMinutes: final minutes) when minutes > 0 => Duration(
      minutes: minutes,
    ),
    // A positive value in the last-minute bucket is distinct from expiry.
    _ => const Duration(seconds: 1),
  };

  static String _englishWait(Duration wait) {
    String unit(int count, String singular) =>
        '$count $singular${count == 1 ? '' : 's'}';

    return switch (wait) {
      Duration(inDays: final days) when days > 0 => unit(days, 'day'),
      Duration(inHours: final hours) when hours > 0 => unit(hours, 'hour'),
      Duration(inMinutes: final minutes) when minutes > 0 => unit(
        minutes,
        'minute',
      ),
      _ => 'under a minute',
    };
  }

  void _restart({required bool notify}) {
    _timer?.cancel();
    _timer = null;
    if (!_appVisible || _routeVisible != true) return;

    // Don't subtract the time we were hidden or latch the last displayed
    // value: wall-clock changes and a replacement deadline still apply.
    final remaining = _calculateRemaining();
    final wait = _waitFor(remaining);
    if (notify && wait != _visibleWait) {
      setState(() => _visibleWait = wait);
    } else {
      _visibleWait = wait;
    }
    _schedule(remaining);
  }

  void _schedule(Duration remaining) {
    if (remaining == Duration.zero) return;
    final interval = remaining.inMinutes >= 1
        ? const Duration(seconds: 30)
        : const Duration(seconds: 1);
    _timer = Timer(interval, () {
      if (!mounted) return;
      _timer = null;
      final remaining = _calculateRemaining();
      final wait = _waitFor(remaining);
      // Keep polling on the same cadence for the release transition, but
      // don't rebuild the glass chip for a label that hasn't changed.
      if (wait != _visibleWait) setState(() => _visibleWait = wait);
      _schedule(remaining);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final date = _airingDate?.toLocal();
    if (date == null) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    // The episode number is left out: the catalog does not always carry one
    // for the episode still to come, and "الحلقة 0" is worse than saying
    // plainly that the next one is on its way.
    final label = switch ((appUsesEnglish(context), _visibleWait)) {
      (true, null) => 'Next episode is out',
      (false, null) => 'الحلقة القادمة متاحة',
      (true, final Duration wait) => 'Next episode in ${_englishWait(wait)}',
      (false, final Duration wait) =>
        'الحلقة القادمة بعد ${formatNextAiringWait(wait)}',
    };

    final strings = MaterialLocalizations.of(context);
    final localTime = strings.formatTimeOfDay(
      TimeOfDay.fromDateTime(date),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return Tooltip(
      key: kNextAiringChipKey,
      message: '${strings.formatFullDate(date)} • $localTime',
      child: AppleLiquidGlassSurface(
        borderRadius: BorderRadius.circular(kDetailsHeroActionHeight / 2),
        // The poster can be dark or bright independent of the app theme.
        // Stabilize text contrast without adding a backdrop blur.
        fallbackBlur: false,
        fallbackColor: theme.brightness == Brightness.dark
            ? const Color(0xA6000000)
            : const Color(0xA6FFFFFF),
        fallbackBorder: BorderSide(
          color: colors.onSurfaceVariant.withValues(alpha: 0.12),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.schedule_rounded, size: 17, color: colors.onSurface),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.start,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.onSurface,
                    fontWeight: FontWeight.w600,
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
