import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;

import '../../core/utils/window_controls_inset.dart';
import 'app_back_button.dart';
import 'apple_liquid_glass.dart';
import 'interface_effects_scope.dart';

/// The back button stays above the artwork; page actions scroll with the title.
PreferredSizeWidget buildDesktopArtworkBackBar(
  BuildContext context, {
  bool overDarkArtwork = false,
}) {
  final theme = Theme.of(context);
  final isDark = overDarkArtwork || theme.brightness == Brightness.dark;

  return PreferredSize(
    preferredSize: const Size.fromHeight(kToolbarHeight),
    child: AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: kToolbarHeight,
            // Only the back button captures pointer hits so scrolling hero
            // controls in the top-right corner remain directly tappable.
            child: Align(
              alignment: Alignment.centerLeft,
              child: appleUsesPersistentLiquidGlassHeader
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: EdgeInsets.only(
                        left:
                            AppBackButton.artworkInset +
                            windowControlsLeadingInset,
                      ),
                      // Keep the Back ripple from repainting the entire
                      // artwork scaffold during the card's return.
                      child: RepaintBoundary(
                        child: AppleLiquidGlassBackButton(
                          size: AppBackButton.defaultSize,
                          foregroundColor: overDarkArtwork
                              ? Colors.white
                              : theme.colorScheme.onSurface,
                          fallbackColor: isDark
                              ? Colors.black45
                              : Colors.white54,
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// A compact translucent header backdrop.
///
/// On Impeller this uses one captured backdrop with a two-pass separable
/// Gaussian shader. The sigma falls continuously from [maxSigma] at the top
/// edge to zero at the content edge, so there is no hard blur boundary.
///
/// Backends without shader image filters approximate the falloff with
/// small, non-overlapping backdrop bands.
class AppProgressiveHeaderBackdrop extends StatefulWidget {
  const AppProgressiveHeaderBackdrop({
    super.key,
    this.maxSigma = _defaultSigma,
    this.falloff = 1.2,
    this.blurEnabled,
    this.foregroundColor,
  });

  static const double _defaultSigma = 12;

  final double maxSigma;
  final double falloff;

  /// Skip the filter, not the contrast tint, over a known empty backdrop.
  /// Defaults to always filtering.
  final ValueListenable<bool>? blurEnabled;

  /// The header text or control color used to choose the opposite tint.
  final Color? foregroundColor;

  static final _darkTint = _softTint(Colors.black);
  static final _lightTint = _softTint(Colors.white);

  static LinearGradient _softTint(Color color) {
    // Smoothstep gives the fade a flat slope at both ends. Sample it once
    // per polarity so the gradient can be reused by every blurred header.
    const segments = 20;
    final stops = List<double>.generate(
      segments + 1,
      (i) => i / segments,
      growable: false,
    );
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: stops,
      colors: [
        for (final stop in stops)
          color.withValues(alpha: 0.86 * _tintFalloff(stop)),
      ],
    );
  }

  static double _tintFalloff(double y) {
    // Keep contrast at the top and start fading before the content edge.
    final t = ((y - 0.22) / 0.78).clamp(0.0, 1.0);
    return 1.0 - t * t * (3.0 - 2.0 * t);
  }

  static ui.FragmentProgram? _program;
  static Future<ui.FragmentProgram>? _loading;

  /// Loads the runtime effect once so the first visible header can use it.
  static Future<void> preload() async {
    if (_program != null || !ui.ImageFilter.isShaderFilterSupported) return;

    try {
      _program = await (_loading ??= ui.FragmentProgram.fromAsset(
        'shaders/progressive_header_blur.frag',
      ));
    } catch (error) {
      _loading = null;
      debugPrint(
        'progressive_header_blur.frag unavailable; using fixed blur: $error',
      );
    }
  }

  @override
  State<AppProgressiveHeaderBackdrop> createState() =>
      _AppProgressiveHeaderBackdropState();
}

class _AppProgressiveHeaderBackdropState
    extends State<AppProgressiveHeaderBackdrop> {
  ui.FragmentShader? _horizontalShader;
  ui.FragmentShader? _verticalShader;

  @override
  void initState() {
    super.initState();
    _makeShaders();
    if (_horizontalShader == null && ui.ImageFilter.isShaderFilterSupported) {
      AppProgressiveHeaderBackdrop.preload().then((_) {
        if (!mounted) return;
        setState(_makeShaders);
      });
    }
  }

  void _makeShaders() {
    final program = AppProgressiveHeaderBackdrop._program;
    if (program == null || _horizontalShader != null) return;
    _horizontalShader = program.fragmentShader();
    _verticalShader = program.fragmentShader();
  }

  @override
  void dispose() {
    _horizontalShader?.dispose();
    _verticalShader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // When the effects are off, keep the same opaque background as the
    // page. This covers the full existing header (including the status bar)
    // without filtering or drawing a gradient over the scrolling artwork.
    if (!InterfaceEffectsScope.blurEnabledOf(context)) {
      return IgnorePointer(
        child: ColoredBox(
          color: Theme.of(context).scaffoldBackgroundColor,
          child: const SizedBox.expand(),
        ),
      );
    }
    if (widget.maxSigma <= 0) return const SizedBox.expand();

    final foreground =
        widget.foregroundColor ?? Theme.of(context).colorScheme.onSurface;
    // At roughly 0.179 luminance, black and white offer equal contrast.
    final tint = foreground.computeLuminance() > 0.179
        ? AppProgressiveHeaderBackdrop._darkTint
        : AppProgressiveHeaderBackdrop._lightTint;
    final horizontal = _horizontalShader;
    final vertical = _verticalShader;
    final canUseShader =
        horizontal != null &&
        vertical != null &&
        ui.ImageFilter.isShaderFilterSupported;

    final blur = canUseShader
        ? _ProgressiveHeaderBlurLayer(
            horizontalShader: horizontal,
            verticalShader: vertical,
            maxSigma: widget.maxSigma,
            falloff: widget.falloff,
            devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
            child: const SizedBox.expand(),
          )
        : _ApproximateProgressiveBlur(sigma: widget.maxSigma);

    return IgnorePointer(
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (widget.blurEnabled case final enabled?)
              _HeaderBlurGate(enabled: enabled, child: blur)
            else
              blur,
            DecoratedBox(decoration: BoxDecoration(gradient: tint)),
          ],
        ),
      ),
    );
  }
}

// A scroll position may be restored while the viewport is being built.
// Read its signal at paint time, without scheduling a build during layout,
// adding a layer, or recreating shader state as we cross the top edge.
class _HeaderBlurGate extends SingleChildRenderObjectWidget {
  const _HeaderBlurGate({required this.enabled, required super.child});

  final ValueListenable<bool> enabled;

  @override
  _RenderHeaderBlurGate createRenderObject(BuildContext context) =>
      _RenderHeaderBlurGate(enabled);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHeaderBlurGate renderObject,
  ) {
    renderObject.enabled = enabled;
  }
}

class _RenderHeaderBlurGate extends RenderProxyBox {
  _RenderHeaderBlurGate(this._enabled);

  ValueListenable<bool> _enabled;

  set enabled(ValueListenable<bool> value) {
    if (identical(value, _enabled)) return;
    if (attached) _enabled.removeListener(markNeedsPaint);
    _enabled = value;
    if (attached) _enabled.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _enabled.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _enabled.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_enabled.value) super.paint(context, offset);
  }
}

/// A local fallback for renderers without shader image filters. Non-overlapping
/// bands keep the filtered area bounded to one header and leave no full-strength
/// blur at its content edge. The last band is the unfiltered backdrop.
class _ApproximateProgressiveBlur extends StatelessWidget {
  const _ApproximateProgressiveBlur({required this.sigma});

  final double sigma;

  static const _edges = [0.0, 0.40, 0.60, 0.76, 0.88];
  static const _factors = [0.90, 0.61, 0.34, 0.13];

  // Reuse the immutable default falloff values across headers, without
  // retaining filters for arbitrary requested strengths.
  static final _defaultFilters = [
    for (final factor in _factors)
      _blur(AppProgressiveHeaderBackdrop._defaultSigma * factor),
  ];

  static ui.ImageFilter _blur(double sigma) =>
      ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);

  ui.ImageFilter _filter(int band) =>
      sigma == AppProgressiveHeaderBackdrop._defaultSigma
      ? _defaultFilters[band]
      : _blur(sigma * _factors[band]);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final height = constraints.maxHeight;
      return Stack(
        fit: StackFit.expand,
        children: [
          for (var i = 0; i < _factors.length; i++)
            Positioned(
              left: 0,
              right: 0,
              top: height * _edges[i],
              bottom: height * (1 - _edges[i + 1]),
              child: ClipRect(
                child: BackdropFilter(
                  filter: _filter(i),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
        ],
      );
    },
  );
}

class _ProgressiveHeaderBlurLayer extends SingleChildRenderObjectWidget {
  const _ProgressiveHeaderBlurLayer({
    required this.horizontalShader,
    required this.verticalShader,
    required this.maxSigma,
    required this.falloff,
    required this.devicePixelRatio,
    required super.child,
  });

  final ui.FragmentShader horizontalShader;
  final ui.FragmentShader verticalShader;
  final double maxSigma;
  final double falloff;
  final double devicePixelRatio;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderProgressiveHeaderBlur(
        horizontalShader: horizontalShader,
        verticalShader: verticalShader,
        maxSigma: maxSigma,
        falloff: falloff,
        devicePixelRatio: devicePixelRatio,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderProgressiveHeaderBlur renderObject,
  ) {
    renderObject.update(
      horizontalShader: horizontalShader,
      verticalShader: verticalShader,
      maxSigma: maxSigma,
      falloff: falloff,
      devicePixelRatio: devicePixelRatio,
    );
  }
}

class _RenderProgressiveHeaderBlur extends RenderProxyBox {
  _RenderProgressiveHeaderBlur({
    required ui.FragmentShader horizontalShader,
    required ui.FragmentShader verticalShader,
    required double maxSigma,
    required double falloff,
    required double devicePixelRatio,
  }) : _horizontalShader = horizontalShader,
       _verticalShader = verticalShader,
       _maxSigma = maxSigma,
       _falloff = falloff,
       _devicePixelRatio = devicePixelRatio;

  ui.FragmentShader _horizontalShader;
  ui.FragmentShader _verticalShader;
  double _maxSigma;
  double _falloff;
  double _devicePixelRatio;

  void update({
    required ui.FragmentShader horizontalShader,
    required ui.FragmentShader verticalShader,
    required double maxSigma,
    required double falloff,
    required double devicePixelRatio,
  }) {
    if (identical(_horizontalShader, horizontalShader) &&
        identical(_verticalShader, verticalShader) &&
        _maxSigma == maxSigma &&
        _falloff == falloff &&
        _devicePixelRatio == devicePixelRatio) {
      return;
    }

    _horizontalShader = horizontalShader;
    _verticalShader = verticalShader;
    _maxSigma = maxSigma;
    _falloff = falloff;
    _devicePixelRatio = devicePixelRatio;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  BackdropFilterLayer? get layer => super.layer as BackdropFilterLayer?;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      layer = null;
      return;
    }

    final origin = localToGlobal(Offset.zero);
    _configureShader(_horizontalShader, axis: 0, origin: origin);
    _configureShader(_verticalShader, axis: 1, origin: origin);

    (layer ??= BackdropFilterLayer()).filter = ui.ImageFilter.compose(
      outer: ui.ImageFilter.shader(_verticalShader),
      inner: ui.ImageFilter.shader(_horizontalShader),
    );
    context.pushLayer(layer!, super.paint, offset);
  }

  void _configureShader(
    ui.FragmentShader shader, {
    required double axis,
    required Offset origin,
  }) {
    final dpr = _devicePixelRatio;
    // Flutter supplies uSize in slots 0–1. Write our uniforms directly so
    // neither shader pass allocates a temporary list during paint.
    shader
      ..setFloat(2, _maxSigma * dpr)
      ..setFloat(3, _falloff)
      ..setFloat(4, axis)
      ..setFloat(5, origin.dx * dpr)
      ..setFloat(6, origin.dy * dpr)
      ..setFloat(7, size.width * dpr)
      ..setFloat(8, size.height * dpr);
  }
}

/// Top padding that keeps initial scroll content below [AppPageAppBar]
/// while still allowing it to move underneath the translucent header.
double appPageHeaderContentTopInset(BuildContext context) =>
    MediaQuery.paddingOf(context).top + kToolbarHeight;

/// Use with [AppPageAppBar.adaptive] in a scaffold that extends its body
/// behind the toolbar. Both use the same height at accessibility text sizes.
double appPageAdaptiveHeaderContentTopInset(BuildContext context) =>
    MediaQuery.paddingOf(context).top + _adaptiveToolbarHeight(context);

TextStyle _pageTitleStyle(ThemeData theme) =>
    (theme.appBarTheme.titleTextStyle ??
            theme.textTheme.titleLarge ??
            const TextStyle())
        .copyWith(
          color:
              theme.appBarTheme.foregroundColor ?? theme.colorScheme.onSurface,
          fontWeight: FontWeight.bold,
        );

double _adaptiveToolbarHeight(BuildContext context) {
  final style = _pageTitleStyle(Theme.of(context));
  final scaler = MediaQuery.textScalerOf(context);
  // Keep the normal toolbar geometry and avoid text layout in the usual case.
  if (scaler.scale(style.fontSize ?? 22) <= 32) return kToolbarHeight;

  final line = TextPainter(
    text: TextSpan(text: 'عنوان الصفحة', style: style),
    textDirection: TextDirection.rtl,
    textScaler: scaler,
    maxLines: 1,
  )..layout();
  final height = (line.height + 12).ceilToDouble();
  line.dispose();
  return height.clamp(kToolbarHeight, double.infinity);
}

double _pageTitleClearance(
  bool canPop,
  bool hasActions,
  double? actionClearance,
) =>
    windowControlsSymmetricInset +
    (hasActions ? (actionClearance ?? 120.0) : (canPop ? 56.0 : 16.0));

/// Standard conventional page chrome.
///
/// The title is physically centred in the viewport rather than centred in the
/// space left over by navigation/actions. Back is always on the physical left.
class AppPageAppBar extends StatelessWidget implements PreferredSizeWidget {
  const AppPageAppBar({
    super.key,
    required this.title,
    this.canPop = true,
    this.onBack,
    this.actions = const <Widget>[],
    this.titleKey,
    this.titleActionClearance,
    this.toolbarHeight = kToolbarHeight,
  }) : _titleDirection = TextDirection.rtl,
       _titleMaxLines = 1,
       _titleBelowToolbar = false;

  AppPageAppBar.adaptive(
    BuildContext context, {
    super.key,
    required this.title,
    this.canPop = true,
    this.onBack,
    this.actions = const <Widget>[],
    this.titleKey,
    this.titleActionClearance,
  }) : toolbarHeight = _adaptiveToolbarHeight(context),
       _titleDirection = TextDirection.rtl,
       _titleMaxLines = 1,
       _titleBelowToolbar = false;

  /// Measure the actual title in its pane. Keep the usual centered title and
  /// physical Back. When two full lines cannot fit alongside the controls,
  /// give the heading a separate row as the compact Settings page does.
  factory AppPageAppBar.fittingTitle(
    BuildContext context, {
    required String title,
    required double paneWidth,
    required bool canPop,
    VoidCallback? onBack,
    List<Widget> actions = const [],
    double? titleActionClearance,
    TextDirection? titleDirection,
  }) {
    final direction = titleDirection ?? Directionality.of(context);
    final usableWidth = paneWidth - MediaQuery.paddingOf(context).horizontal;
    final clearance = _pageTitleClearance(
      canPop,
      actions.isNotEmpty,
      titleActionClearance,
    );
    final theme = Theme.of(context);
    final titleStyle = _pageTitleStyle(theme);
    // Scaffold's Material supplies bodyMedium to the overlay's Text. The
    // painter must inherit the same line height/spacing or the larger glyphs
    // can extend underneath the toolbar even when their measured box fits.
    final measuredStyle =
        (theme.textTheme.bodyMedium?.merge(titleStyle) ?? titleStyle).copyWith(
          height: MediaQuery.maybeLineHeightScaleFactorOverrideOf(context),
          letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
          wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
        );
    final painter =
        TextPainter(
          text: TextSpan(text: title, style: measuredStyle),
          textAlign: TextAlign.center,
          textDirection: direction,
          locale: Localizations.maybeLocaleOf(context),
          textScaler: MediaQuery.textScalerOf(context),
          textHeightBehavior: DefaultTextHeightBehavior.maybeOf(context),
          maxLines: 2,
          ellipsis: '…',
        )..layout(
          maxWidth: (usableWidth - 2 * clearance).clamp(1.0, double.infinity),
        );

    final belowToolbar = painter.didExceedMaxLines;
    if (belowToolbar) {
      painter
        ..maxLines = null
        ..ellipsis = null
        ..layout(maxWidth: (usableWidth - 32).clamp(1.0, double.infinity));
    }
    final titleHeight = (painter.height + 12).ceilToDouble();
    final lineCount = painter.computeLineMetrics().length;
    painter.dispose();
    return AppPageAppBar._fitted(
      direction,
      lineCount == 0 ? 1 : lineCount,
      belowToolbar,
      title: title,
      canPop: canPop,
      onBack: onBack,
      actions: actions,
      titleActionClearance: titleActionClearance,
      toolbarHeight: belowToolbar
          ? kToolbarHeight + titleHeight
          : titleHeight.clamp(kToolbarHeight, double.infinity),
    );
  }

  const AppPageAppBar._fitted(
    this._titleDirection,
    this._titleMaxLines,
    this._titleBelowToolbar, {
    required this.title,
    required this.canPop,
    required this.onBack,
    required this.actions,
    required this.titleActionClearance,
    required this.toolbarHeight,
  }) : titleKey = null;

  final String title;
  final bool canPop;
  final VoidCallback? onBack;
  final List<Widget> actions;
  final Key? titleKey;

  /// A route with a known, narrower action can reserve only what it needs.
  /// Unknown/variable toolbar actions retain the standard broad clearance.
  final double? titleActionClearance;
  final double toolbarHeight;
  final TextDirection _titleDirection;
  final int _titleMaxLines;
  final bool _titleBelowToolbar;

  @override
  Size get preferredSize => Size.fromHeight(toolbarHeight);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final appBarTitleStyle = _pageTitleStyle(theme);
    final titleColor = appBarTitleStyle.color!;
    final pop = onBack ?? () => Navigator.of(context).maybePop();
    final leadingInset = windowControlsLeadingInset;
    final titleClearance = _titleBelowToolbar
        ? 16.0
        : _pageTitleClearance(canPop, actions.isNotEmpty, titleActionClearance);
    final titleRowHeight = _titleBelowToolbar
        ? toolbarHeight - kToolbarHeight
        : 0.0;
    final hasWindowControlsGap = actions.any(
      (action) => action is WindowControlsGap,
    );

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          AppBar(
            toolbarHeight: _titleBelowToolbar ? kToolbarHeight : toolbarHeight,
            bottom: _titleBelowToolbar
                ? PreferredSize(
                    preferredSize: Size.fromHeight(titleRowHeight),
                    child: SizedBox(height: titleRowHeight),
                  )
                : null,
            automaticallyImplyLeading: false,
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            shadowColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            flexibleSpace: AppProgressiveHeaderBackdrop(
              foregroundColor: titleColor,
            ),
            leadingWidth: canPop && !appleUsesPersistentLiquidGlassHeader
                ? 56 + leadingInset
                : null,
            leading: canPop && !appleUsesPersistentLiquidGlassHeader
                ? Padding(
                    padding: EdgeInsets.only(left: leadingInset),
                    child: AppBackButton(onPressed: pop),
                  )
                : null,
            actions: <Widget>[
              ...actions,
              if (!hasWindowControlsGap) const WindowControlsGap(),
            ],
          ),
          Positioned.fill(
            child: SafeArea(
              bottom: false,
              child: IgnorePointer(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    titleClearance,
                    _titleBelowToolbar ? kToolbarHeight : 0,
                    titleClearance,
                    0,
                  ),
                  child: Center(
                    child: ApplePersistentGlassHeaderScope(
                      enabled: canPop,
                      onBack: pop,
                      child: Directionality(
                        textDirection: _titleDirection,
                        child: Semantics(
                          header: true,
                          child: Text(
                            title,
                            key: titleKey,
                            maxLines: _titleMaxLines,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: appBarTitleStyle,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
