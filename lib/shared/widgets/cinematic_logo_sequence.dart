import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/services/anime_clear_logo_candidates.dart';
import '../../core/services/anime_logo_settings.dart';
import '../../core/utils/localized_text.dart';

typedef CinematicLogoImageBuilder = Widget Function(
  BuildContext context,
  String url,
  VoidCallback decoded,
  VoidCallback failed,
);

/// Tries the next ranked source only after the current source answered and
/// its candidates failed to display. No HEAD check, speculative fetching, or
/// second image download is needed: the actual UI decoder supplies the result.
class CinematicLogoSequence extends ConsumerWidget {
  const CinematicLogoSequence({
    super.key,
    required this.work,
    required this.plan,
    required this.imageBuilder,
    required this.fallback,
    this.fallbackPending = false,
    this.showTvdbCredit = true,
    this.onDecoded,
    this.onUnavailable,
  });

  final AnimeClearLogoWork work;
  final AnimeClearLogoPlan plan;
  final CinematicLogoImageBuilder imageBuilder;
  final WidgetBuilder fallback;
  final bool fallbackPending;

  // Details can omit the floating link without changing the source or
  // image decoding. The Home caption retains its existing credit.
  final bool showTvdbCredit;
  final ValueChanged<String>? onDecoded;
  final VoidCallback? onUnavailable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(animeClearLogoSessionProvider(work));
    return _LogoAttempts(
      key: ObjectKey(session.revision),
      session: session,
      sources: plan.sources,
      imageBuilder: imageBuilder,
      fallback: fallback,
      fallbackPending: fallbackPending,
      showTvdbCredit: showTvdbCredit,
      onDecoded: onDecoded,
      onUnavailable: onUnavailable,
    );
  }
}

class _LogoAttempts extends StatefulWidget {
  const _LogoAttempts({
    required super.key,
    required this.session,
    required this.sources,
    required this.imageBuilder,
    required this.fallback,
    required this.fallbackPending,
    required this.showTvdbCredit,
    required this.onDecoded,
    required this.onUnavailable,
  });

  final AnimeClearLogoSession session;
  final List<AnimeLogoSource> sources;
  final CinematicLogoImageBuilder imageBuilder;
  final WidgetBuilder fallback;
  final bool fallbackPending;
  final bool showTvdbCredit;
  final ValueChanged<String>? onDecoded;
  final VoidCallback? onUnavailable;

  @override
  State<_LogoAttempts> createState() => _LogoAttemptsState();
}

class _LogoAttemptsState extends State<_LogoAttempts> {
  static const _attemptLimit = Duration(seconds: 15);
  static const _imageLimit = Duration(seconds: 5);

  Timer? _deadline;
  Timer? _imageDeadline;
  late final Iterator<AnimeLogoSource> _sources;
  Iterator<String>? _sourceUrls;
  final _tried = <String>{};
  AnimeLogoSource? _activeSource;
  String? _candidate;
  bool _settled = false;
  bool _decoded = false;
  bool _expired = false;
  bool _advanceQueued = false;

  @override
  void initState() {
    super.initState();
    _sources = widget.sources.iterator;
    _deadline = Timer(_attemptLimit, () => _finish(expired: true));
    // Defer provider access until this mounted leaf exists, outside the
    // building provider's call stack. Do not start work for a removed leaf.
    scheduleMicrotask(() => unawaited(_advance()));
  }

  void _stopTimers() {
    _deadline?.cancel();
    _imageDeadline?.cancel();
    _deadline = null;
    _imageDeadline = null;
  }

  void _finish({bool expired = false}) {
    if (!mounted || _settled) return;
    _stopTimers();
    setState(() {
      _candidate = null;
      _expired = expired;
      _settled = true;
    });
    widget.onUnavailable?.call();
  }

  Future<void> _advance() async {
    while (mounted && !_settled) {
      final iterator = _sourceUrls;
      if (iterator != null && iterator.moveNext()) {
        final next = iterator.current;
        if (!_tried.add(next)) continue;
        _imageDeadline?.cancel();
        setState(() => _candidate = next);
        _imageDeadline = Timer(_imageLimit, () => _failed(next));
        return;
      }
      if (!_sources.moveNext()) {
        _finish();
        return;
      }
      if (_candidate != null) setState(() => _candidate = null);
      final source = _sources.current;
      final urls = await widget.session.candidates(source);
      if (!mounted || _settled) return;
      _activeSource = source;
      _sourceUrls = urls.iterator;
    }
  }

  void _failed(String url) {
    if (!mounted ||
        (_settled && !_decoded) ||
        _candidate != url ||
        _advanceQueued) {
      return;
    }
    if (_decoded) {
      // A new display size can request a differently decoded image. If
      // that real request fails, continue from the same cursor instead of
      // losing the caption permanently. The candidate is never retried.
      _decoded = false;
      _settled = false;
      _deadline ??= Timer(_attemptLimit, () => _finish(expired: true));
    }
    _imageDeadline?.cancel();
    _advanceQueued = true;
    // Image.errorBuilder can run during build. Defer the widget state
    // transition, but ensure duplicate failures cannot skip a provider.
    scheduleMicrotask(() {
      if (!mounted || _settled || _candidate != url) return;
      _advanceQueued = false;
      unawaited(_advance());
    });
  }

  void _ready(String url) {
    if (!mounted || _settled || _candidate != url || _advanceQueued) return;
    _stopTimers();
    _settled = true;
    _decoded = true;
    widget.onDecoded?.call(url);
    if (widget.showTvdbCredit && _activeSource == AnimeLogoSource.tvdb) {
      // frameBuilder may run during build. Keep the decoded image mounted,
      // and add the source credit on the next frame.
      scheduleMicrotask(() {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _stopTimers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final url = _candidate;
    if (url == null) {
      return _settled && (_expired || !widget.fallbackPending)
          ? widget.fallback(context)
          : const SizedBox.shrink();
    }
    return Stack(
      alignment: Alignment.center,
      children: [
        KeyedSubtree(
          key: ValueKey(url),
          child: widget.imageBuilder(
            context,
            url,
            () => _ready(url),
            () => _failed(url),
          ),
        ),
        if (widget.showTvdbCredit &&
            _decoded &&
            _activeSource == AnimeLogoSource.tvdb)
          const PositionedDirectional(
            end: 0,
            bottom: 0,
            child: _TvdbLogoCredit(),
          ),
      ],
    );
  }
}

class _TvdbLogoCredit extends StatelessWidget {
  const _TvdbLogoCredit();

  @override
  Widget build(BuildContext context) {
    final label = appText(
      context,
      english: 'Logo provided by TheTVDB',
      arabic: 'الشعار من TheTVDB',
    );
    return Tooltip(
      message: label,
      child: Semantics(
        link: true,
        label: label,
        excludeSemantics: true,
        child: Material(
          color: Colors.black87,
          borderRadius: BorderRadius.circular(4),
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: () async {
              try {
                await launchUrl(
                  Uri.https('thetvdb.com', '/'),
                  mode: LaunchMode.externalApplication,
                );
              } catch (_) {
                // A missing browser must not affect the title or artwork.
              }
            },
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 5, vertical: 3),
              child: Text(
                'TheTVDB',
                style: TextStyle(color: Colors.white, fontSize: 10),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
