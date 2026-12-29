import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Rebuild the watch page when the active backend gains or loses its first
/// frame. Resolution changes still reach the renderer and controls directly.
class EpisodeFrameReadinessBuilder extends StatefulWidget {
  const EpisodeFrameReadinessBuilder({
    super.key,
    required this.videoViewSize,
    required this.hasMediaKitFrame,
    required this.builder,
  });

  final ValueListenable<Size>? videoViewSize;
  final bool hasMediaKitFrame;
  final Widget Function(BuildContext context, bool hasFrame) builder;

  @override
  State<EpisodeFrameReadinessBuilder> createState() =>
      _EpisodeFrameReadinessBuilderState();
}

class _EpisodeFrameReadinessBuilderState
    extends State<EpisodeFrameReadinessBuilder> {
  bool _videoViewReady = false;

  bool get _hasVideoViewFrame => widget.videoViewSize?.value.isEmpty == false;

  @override
  void initState() {
    super.initState();
    _videoViewReady = _hasVideoViewFrame;
    widget.videoViewSize?.addListener(_onSizeChanged);
  }

  @override
  void didUpdateWidget(covariant EpisodeFrameReadinessBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.videoViewSize, widget.videoViewSize)) return;
    oldWidget.videoViewSize?.removeListener(_onSizeChanged);
    _videoViewReady = _hasVideoViewFrame;
    widget.videoViewSize?.addListener(_onSizeChanged);
  }

  void _onSizeChanged() {
    final ready = _hasVideoViewFrame;
    if (_videoViewReady == ready) return;
    setState(() => _videoViewReady = ready);
  }

  @override
  void dispose() {
    widget.videoViewSize?.removeListener(_onSizeChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    widget.videoViewSize == null ? widget.hasMediaKitFrame : _videoViewReady,
  );
}
