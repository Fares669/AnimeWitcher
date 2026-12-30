import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/localized_text.dart';
import 'account_crop_raster.dart';
import 'account_crop_rgba.dart';

const double _minimumCropScale = 0.2;
const double _initialCropScale = 0.88;

Future<Uint8List?> showAnimeWitcherAccountImageCropper(
  BuildContext context, {
  required Uint8List bytes,
  required AnimeWitcherProfileImageKind kind,
}) {
  // The route builder can outlive the decode. Capture an owner whose bytes
  // are released once the editor has the native frame it actually uses.
  final input = _AccountCropInput(bytes);
  return Navigator.of(context).push<Uint8List>(
    MaterialPageRoute<Uint8List>(
      fullscreenDialog: true,
      builder: (_) =>
          _AnimeWitcherAccountImageCropScreen(input: input, kind: kind),
    ),
  );
}

class _AccountCropInput {
  _AccountCropInput(this.bytes);

  Uint8List? bytes;
}

class _AnimeWitcherAccountImageCropScreen extends StatefulWidget {
  const _AnimeWitcherAccountImageCropScreen({
    required this.input,
    required this.kind,
  });

  final _AccountCropInput input;
  final AnimeWitcherProfileImageKind kind;

  @override
  State<_AnimeWitcherAccountImageCropScreen> createState() =>
      _AnimeWitcherAccountImageCropScreenState();
}

class _AnimeWitcherAccountImageCropScreenState
    extends State<_AnimeWitcherAccountImageCropScreen> {
  ui.Image? _image;
  late Size _maximumCropSize;
  Object? _decodeError;
  bool _saving = false;

  Offset _cropCenter = const Offset(0.5, 0.5);
  double _cropScale = _initialCropScale;
  final _cropPanChanges = ValueNotifier<int>(0);

  Rect? _activeImageRect;
  Rect? _activeCropRect;
  Rect? _gestureImageRect;
  Rect? _gestureCropRect;
  bool _gestureActive = false;
  bool _resizingFromHandle = false;
  double _gestureStartRadius = 0;
  late Offset _gestureStartCenter;
  late Offset _gestureStartFocalPoint;
  late double _gestureStartScale;

  bool get _isAvatar => widget.kind == AnimeWitcherProfileImageKind.avatar;

  double get _targetAspectRatio => _isAvatar ? 1 : 7 / 4;

  @override
  void initState() {
    super.initState();
    unawaited(_decodeImage());
  }

  @override
  void dispose() {
    _cropPanChanges.dispose();
    _image?.dispose();
    super.dispose();
  }

  Future<void> _decodeImage() async {
    final bytes = widget.input.bytes;
    if (bytes == null) return;
    if (mounted) {
      setState(() {
        _decodeError = null;
        _image = null;
      });
    }

    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      if (!mounted) {
        buffer.dispose();
        return;
      }
      // Same default target and buffer ownership as instantiateImageCodec.
      final codec = await ui.instantiateImageCodecWithSize(buffer);
      try {
        if (!mounted) return;
        final frame = await codec.getNextFrame();
        if (!mounted) {
          frame.image.dispose();
          return;
        }
        // Only failures offer another decode of the picked bytes.
        widget.input.bytes = null;
        setState(() {
          _image = frame.image;
          _maximumCropSize = _maximumNormalizedCropSize(frame.image);
          _cropCenter = const Offset(0.5, 0.5);
          _cropScale = _initialCropScale;
        });
      } finally {
        codec.dispose();
      }
    } catch (error) {
      if (mounted) setState(() => _decodeError = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final image = _image;
    return PopScope<Uint8List>(
      canPop: !_saving,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: switch ((_isAvatar, _saving)) {
          (true, false) => const _AccountCropAppBar(isAvatar: true),
          (true, true) => const _AccountCropAppBar(
            isAvatar: true,
            saving: true,
          ),
          (false, false) => const _AccountCropAppBar(),
          (false, true) => const _AccountCropAppBar(saving: true),
        },
        body: SafeArea(
          top: false,
          child: image == null
              ? _buildLoadingOrFailure(colors)
              : LayoutBuilder(
                  builder: (context, bounds) {
                    // The photo stays in place while larger instructions and
                    // controls can scroll. A short phone in landscape otherwise
                    // spends most of its height on the controls.
                    final canvas = Expanded(
                      child: _buildCropCanvas(image, colors),
                    );
                    final sideBySide =
                        bounds.maxWidth >= 520 &&
                        bounds.maxHeight < 380 &&
                        bounds.maxWidth > bounds.maxHeight * 1.4;
                    final panelWidth = sideBySide
                        ? math.min(380.0, bounds.maxWidth * 0.48)
                        : bounds.maxWidth;
                    final panel = SingleChildScrollView(
                      primary: false,
                      child: _buildControls(panelWidth),
                    );
                    if (sideBySide) {
                      return Row(
                        children: [
                          canvas,
                          SizedBox(width: panelWidth, child: panel),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        canvas,
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: bounds.maxHeight * .56,
                          ),
                          child: panel,
                        ),
                      ],
                    );
                  },
                ),
        ),
      ),
    );
  }

  Widget _buildLoadingOrFailure(ColorScheme colors) {
    if (_decodeError == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.broken_image_outlined, size: 52, color: colors.error),
            const SizedBox(height: 14),
            Text(
              appText(
                context,
                english: 'The selected image could not be opened.',
                arabic: 'تعذّر فتح الصورة المحددة.',
              ),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
              onPressed: () => unawaited(_decodeImage()),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                appText(
                  context,
                  english: 'Try again',
                  arabic: 'إعادة المحاولة',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCropCanvas(ui.Image image, ColorScheme colors) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final imageRect = _resolveImageRect(image, constraints);
        _activeImageRect = imageRect;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onScaleStart: _saving ? null : _onScaleStart,
          onScaleUpdate: _saving ? null : _onScaleUpdate,
          onDoubleTap: _saving ? null : _resetCrop,
          child: Semantics(
            label: appText(
              context,
              english: 'Movable and resizable image crop frame',
              arabic: 'إطار تحديد صورة قابل للتحريك وتغيير الحجم',
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Slider/gesture ticks change only the crop overlay. Keep the
                // already filtered source picture out of those paint passes.
                RepaintBoundary(
                  child: CustomPaint(
                    painter: _AccountCropBackground(image, imageRect),
                  ),
                ),
                ValueListenableBuilder<int>(
                  valueListenable: _cropPanChanges,
                  builder: (_, __, ___) {
                    final normalizedCrop = _normalizedCropRect();
                    final cropRect = Rect.fromLTWH(
                      imageRect.left + normalizedCrop.left * imageRect.width,
                      imageRect.top + normalizedCrop.top * imageRect.height,
                      normalizedCrop.width * imageRect.width,
                      normalizedCrop.height * imageRect.height,
                    );
                    _activeCropRect = cropRect;
                    return CustomPaint(
                      painter: _AccountImageCropPainter(
                        cropRect: cropRect,
                        isCircle: _isAvatar,
                        accentColor: colors.primary,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildControls(double panelWidth) {
    final ratioText = _isAvatar ? '1:1' : '7:4';
    final stackActions =
        panelWidth < 330 || MediaQuery.textScalerOf(context).scale(14) > 18;
    final reset = OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white38,
        side: const BorderSide(color: Colors.white54),
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
      onPressed: _saving ? null : _resetCrop,
      icon: const Icon(Icons.restart_alt_rounded),
      label: Text(
        appText(context, english: 'Reset', arabic: 'إعادة الضبط'),
        textAlign: TextAlign.center,
      ),
    );
    final useImage = FilledButton.icon(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
      onPressed: _saving ? null : _finishCrop,
      icon: _saving
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            )
          : const Icon(Icons.check_rounded),
      label: Text(
        appText(context, english: 'Use image', arabic: 'استخدام الصورة'),
        textAlign: TextAlign.center,
      ),
    );
    return ColoredBox(
      color: Colors.black,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              appText(
                context,
                english: 'Drag the frame to move it. Pinch or use the slider to resize it.',
                arabic:
                    'حرّك إطار التحديد، وكبّره أو صغّره '
                    'بإصبعين أو باستخدام الشريط.',
              ),
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white.withValues(alpha: 0.78)),
            ),
            const SizedBox(height: 4),
            Text(
              ratioText,
              textDirection: TextDirection.ltr,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            Row(
              children: [
                _sizeButton(increase: false),
                Expanded(
                  child: Slider(
                    min: _minimumCropScale,
                    max: 1,
                    value: _cropScale,
                    semanticFormatterCallback: (v) => '${(v * 100).round()}%',
                    onChanged: _saving
                        ? null
                        : (value) => _updateCrop(_cropCenter, value),
                  ),
                ),
                _sizeButton(increase: true),
              ],
            ),
            if (stackActions)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [useImage, const SizedBox(height: 8), reset],
              )
            else
              Row(
                children: [
                  Expanded(child: reset),
                  const SizedBox(width: 12),
                  Expanded(child: useImage),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _sizeButton({required bool increase}) {
    final atLimit = increase
        ? _cropScale >= 1
        : _cropScale <= _minimumCropScale;
    return IconButton(
      color: Colors.white,
      disabledColor: Colors.white38,
      tooltip: increase
          ? appText(context, english: 'Enlarge frame', arabic: 'تكبير الإطار')
          : appText(context, english: 'Shrink frame', arabic: 'تصغير الإطار'),
      icon: Icon(increase ? Icons.add_rounded : Icons.remove_rounded),
      onPressed: _saving || atLimit
          ? null
          : () => _updateCrop(
              _cropCenter,
              (_cropScale + (increase ? .05 : -.05)).clamp(
                _minimumCropScale,
                1.0,
              ),
            ),
    );
  }

  Rect _resolveImageRect(ui.Image image, BoxConstraints constraints) {
    final availableWidth = math.max(1.0, constraints.maxWidth - 24);
    final availableHeight = math.max(1.0, constraints.maxHeight - 20);
    final fitScale = math.min(
      availableWidth / image.width,
      availableHeight / image.height,
    );
    final displaySize = Size(image.width * fitScale, image.height * fitScale);
    return Rect.fromCenter(
      center: Offset(constraints.maxWidth / 2, constraints.maxHeight / 2),
      width: displaySize.width,
      height: displaySize.height,
    );
  }

  Size _maximumNormalizedCropSize(ui.Image image) {
    final sourceAspect = image.width / image.height;
    if (sourceAspect > _targetAspectRatio) {
      return Size(_targetAspectRatio / sourceAspect, 1);
    }
    return Size(1, sourceAspect / _targetAspectRatio);
  }

  Rect _normalizedCropRect() {
    final maximum = _maximumCropSize;
    final size = Size(maximum.width * _cropScale, maximum.height * _cropScale);
    final center = _clampCropCenter(_cropCenter, _cropScale);
    return Rect.fromCenter(
      center: center,
      width: size.width,
      height: size.height,
    );
  }

  Offset _clampCropCenter(Offset center, double scale) {
    final maximum = _maximumCropSize;
    final halfWidth = maximum.width * scale / 2;
    final halfHeight = maximum.height * scale / 2;
    return Offset(
      center.dx.clamp(halfWidth, 1 - halfWidth).toDouble(),
      center.dy.clamp(halfHeight, 1 - halfHeight).toDouble(),
    );
  }

  void _onScaleStart(ScaleStartDetails details) {
    final cropRect = _activeCropRect;
    _gestureActive =
        cropRect?.inflate(18).contains(details.localFocalPoint) ?? false;
    if (!_gestureActive || cropRect == null) return;
    _gestureImageRect = _activeImageRect;
    _gestureCropRect = cropRect;
    _gestureStartCenter = _cropCenter;
    _gestureStartFocalPoint = details.localFocalPoint;
    _gestureStartScale = _cropScale;
    _gestureStartRadius = (details.localFocalPoint - cropRect.center).distance;
    // A fixed 34 dp radius swallows the centre of a small avatar. Keep
    // the centre draggable even at the smallest frame size.
    final grabRadius = math.min(34.0, cropRect.shortestSide * .32);
    _resizingFromHandle = _cropHandlePoints(
      cropRect,
    ).any((point) => (details.localFocalPoint - point).distance <= grabRadius);
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    final imageRect = _gestureImageRect;
    final gestureCropRect = _gestureCropRect;
    if (!_gestureActive ||
        imageRect == null ||
        imageRect.isEmpty ||
        gestureCropRect == null) {
      return;
    }
    var gestureScale = details.scale;
    if (_resizingFromHandle && _gestureStartRadius > 0) {
      gestureScale =
          (details.localFocalPoint - gestureCropRect.center).distance /
          _gestureStartRadius;
    }
    final nextScale = math.min(
      1.0,
      math.max(_minimumCropScale, _gestureStartScale * gestureScale),
    );
    final focalDelta = details.localFocalPoint - _gestureStartFocalPoint;
    final nextCenter = _resizingFromHandle
        ? _gestureStartCenter
        : _gestureStartCenter +
              Offset(
                focalDelta.dx / imageRect.width,
                focalDelta.dy / imageRect.height,
              );
    _updateCrop(nextCenter, nextScale);
  }

  void _updateCrop(Offset center, double scale) {
    if (!mounted || _saving) return;
    final clampedCenter = _clampCropCenter(center, scale);
    // Pointer updates can continue once the crop has reached its limit.
    if (scale == _cropScale && clampedCenter == _cropCenter) return;
    if (scale == _cropScale) {
      // A one-finger pan moves only the overlay. The slider, title, action
      // semantics and source viewport still have exactly the same inputs.
      _cropCenter = clampedCenter;
      _cropPanChanges.value++;
      return;
    }
    setState(() {
      _cropScale = scale;
      _cropCenter = clampedCenter;
    });
  }

  List<Offset> _cropHandlePoints(Rect cropRect) {
    if (_isAvatar) {
      return <Offset>[
        Offset(cropRect.center.dx, cropRect.top),
        Offset(cropRect.right, cropRect.center.dy),
        Offset(cropRect.center.dx, cropRect.bottom),
        Offset(cropRect.left, cropRect.center.dy),
      ];
    }
    return <Offset>[
      cropRect.topLeft,
      cropRect.topRight,
      cropRect.bottomLeft,
      cropRect.bottomRight,
    ];
  }

  void _resetCrop() {
    if (!mounted || _saving) return;
    setState(() {
      _cropCenter = const Offset(0.5, 0.5);
      _cropScale = _initialCropScale;
    });
  }

  Future<void> _finishCrop() async {
    // The disabled button is built next frame. Ignore a second submit that
    // arrived before that frame, instead of starting another native raster.
    if (_saving) return;
    final image = _image;
    if (image == null) return;
    setState(() => _saving = true);
    try {
      final normalized = _normalizedCropRect();
      final source = Rect.fromLTWH(
        normalized.left * image.width,
        normalized.top * image.height,
        normalized.width * image.width,
        normalized.height * image.height,
      );
      final targetWidth = _isAvatar ? 720 : 1400;
      final targetHeight = _isAvatar ? 720 : 800;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImageRect(
        image,
        source,
        Rect.fromLTWH(0, 0, targetWidth.toDouble(), targetHeight.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      final rendered = await rasterizeAccountCropPicture(
        picture,
        targetWidth,
        targetHeight,
      );
      late final Uint8List pixels;
      try {
        // The system can remove the route during native rasterization.
        // Release the returned frame without producing unused upload bytes.
        if (!mounted) return;
        final data = await rendered.toByteData(
          format: kIsWeb
              ? ui.ImageByteFormat.png
              : ui.ImageByteFormat.rawStraightRgba,
        );
        if (data == null) {
          throw const FormatException('Could not encode image.');
        }
        pixels = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
      } finally {
        rendered.dispose();
      }
      if (!mounted) return;
      final result = await compute(_encodeAccountCrop, <String, Object>{
        'bytes': pixels,
        'kind': widget.kind.name,
        if (!kIsWeb) ...{'width': targetWidth, 'height': targetHeight},
      });
      if (!mounted) return;
      final route = ModalRoute.of<Uint8List>(context);
      if (route == null || !route.isActive) return;
      if (route.isCurrent) {
        Navigator.of(context).pop(result);
      } else {
        Navigator.of(context).removeRoute(route, result);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      notificationServiceOf(context).showError(
        appText(
          context,
          english: 'The selected part could not be saved. Try again.',
          arabic: 'تعذّر حفظ الجزء المحدد. حاول مرة أخرى.',
        ),
      );
    }
  }
}

// Crop slider and gesture samples don't change the title or close action.
// Keep this independent of the editor's live viewport state and controllers.
final class _AccountCropAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  const _AccountCropAppBar({this.isAvatar = false, this.saving = false});

  final bool isAvatar;
  final bool saving;

  // Preserve AppBar's theme-aware preferred-height marker for Scaffold.
  static final _stockPreferredSize = AppBar().preferredSize;

  @override
  Size get preferredSize => _stockPreferredSize;

  @override
  Widget build(BuildContext context) => AppBar(
    automaticallyImplyLeading: false,
    backgroundColor: Colors.black,
    foregroundColor: Colors.white,
    title: Text(
      appText(
        context,
        english: isAvatar ? 'Crop account picture' : 'Crop cover',
        arabic: isAvatar ? 'قص صورة الحساب' : 'قص الغلاف',
      ),
      style: const TextStyle(color: Colors.white),
    ),
    actions: [
      IconButton(
        tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
        color: Colors.white,
        disabledColor: Colors.white38,
        onPressed: saving ? null : () => Navigator.of(context).pop(),
        icon: const Icon(Icons.close_rounded),
      ),
    ],
  );
}

class _AccountCropBackground extends CustomPainter {
  const _AccountCropBackground(this.image, this.imageRect);

  final ui.Image image;
  final Rect imageRect;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.black);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      imageRect,
      Paint()..filterQuality = FilterQuality.high,
    );
  }

  @override
  bool shouldRepaint(covariant _AccountCropBackground oldDelegate) =>
      oldDelegate.image != image || oldDelegate.imageRect != imageRect;
}

class _AccountImageCropPainter extends CustomPainter {
  const _AccountImageCropPainter({
    required this.cropRect,
    required this.isCircle,
    required this.accentColor,
  });

  final Rect cropRect;
  final bool isCircle;
  final Color accentColor;

  // Canvas records each paint synchronously. Reuse the stroke/handle styles
  // across crop frames; set the current theme colour just before drawing.
  static final _dimmingPaint = Paint()
    ..color = Colors.black.withValues(alpha: 0.68);
  static final _gridPaint = Paint()
    ..color = Colors.white.withValues(alpha: 0.38)
    ..strokeWidth = 1;
  static final _borderPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3;
  static final _circleHandlePaint = Paint();
  static final _cornerHandlePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 5
    ..strokeCap = StrokeCap.square;

  @override
  void paint(Canvas canvas, Size size) {
    final cropMask = isCircle
        ? RRect.fromRectAndRadius(
            cropRect,
            Radius.elliptical(cropRect.width / 2, cropRect.height / 2),
          )
        : RRect.fromRectAndRadius(cropRect, Radius.zero);
    canvas.drawDRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.zero),
      cropMask,
      _dimmingPaint,
    );

    canvas.save();
    if (isCircle) {
      canvas.clipPath(Path()..addOval(cropRect));
    } else {
      canvas.clipRect(cropRect);
    }
    for (var index = 1; index < 3; index++) {
      final fraction = index / 3;
      canvas.drawLine(
        Offset(cropRect.left + cropRect.width * fraction, cropRect.top),
        Offset(cropRect.left + cropRect.width * fraction, cropRect.bottom),
        _gridPaint,
      );
      canvas.drawLine(
        Offset(cropRect.left, cropRect.top + cropRect.height * fraction),
        Offset(cropRect.right, cropRect.top + cropRect.height * fraction),
        _gridPaint,
      );
    }
    canvas.restore();

    final borderPaint = _borderPaint..color = accentColor;
    if (isCircle) {
      canvas.drawOval(cropRect, borderPaint);
      final handlePaint = _circleHandlePaint..color = accentColor;
      for (final point in <Offset>[
        Offset(cropRect.center.dx, cropRect.top),
        Offset(cropRect.right, cropRect.center.dy),
        Offset(cropRect.center.dx, cropRect.bottom),
        Offset(cropRect.left, cropRect.center.dy),
      ]) {
        canvas.drawCircle(point, 5, handlePaint);
      }
    } else {
      canvas.drawRect(cropRect, borderPaint);
      _drawCornerHandles(
        canvas,
        cropRect,
        _cornerHandlePaint..color = accentColor,
      );
    }
  }

  void _drawCornerHandles(Canvas canvas, Rect rect, Paint handlePaint) {
    const length = 20.0;
    canvas
      ..drawLine(
        rect.topLeft,
        rect.topLeft + const Offset(length, 0),
        handlePaint,
      )
      ..drawLine(
        rect.topLeft,
        rect.topLeft + const Offset(0, length),
        handlePaint,
      )
      ..drawLine(
        rect.topRight,
        rect.topRight + const Offset(-length, 0),
        handlePaint,
      )
      ..drawLine(
        rect.topRight,
        rect.topRight + const Offset(0, length),
        handlePaint,
      )
      ..drawLine(
        rect.bottomLeft,
        rect.bottomLeft + const Offset(length, 0),
        handlePaint,
      )
      ..drawLine(
        rect.bottomLeft,
        rect.bottomLeft + const Offset(0, -length),
        handlePaint,
      )
      ..drawLine(
        rect.bottomRight,
        rect.bottomRight + const Offset(-length, 0),
        handlePaint,
      )
      ..drawLine(
        rect.bottomRight,
        rect.bottomRight + const Offset(0, -length),
        handlePaint,
      );
  }

  @override
  bool shouldRepaint(covariant _AccountImageCropPainter oldDelegate) {
    return oldDelegate.cropRect != cropRect ||
        oldDelegate.isCircle != isCircle ||
        oldDelegate.accentColor != accentColor;
  }
}

Uint8List _encodeAccountCrop(Map<String, Object> request) {
  final raw = request['bytes'];
  final kind = request['kind']?.toString();
  if (raw is! Uint8List) throw const FormatException('Missing image bytes.');
  final width = request['width'];
  final height = request['height'];
  final decoded = width is int && height is int
      ? accountCropImageFromRgba(raw, width, height)
      : img.decodeImage(raw);
  if (decoded == null) throw const FormatException('Invalid image.');
  final isAvatar = kind == AnimeWitcherProfileImageKind.avatar.name;
  return img.encodeJpg(decoded, quality: isAvatar ? 84 : 82);
}
