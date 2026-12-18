import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';

import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import '../manga_reader_settings.dart';

/// The reader's settings as Mihon lays them out: a card rising from the
/// foot of the screen with three tabs — the reading mode, the general
/// options and the custom filter — each a list of chip rows, checkboxes
/// and sliders, the same options in the same order as Mihon's.
///
/// The full list stays one tap away behind "all settings".
class MangaReaderSettingsPanel extends StatefulWidget {
  const MangaReaderSettingsPanel({
    super.key,
    required this.settings,
    required this.mode,
    required this.doublePage,
    required this.onMode,
    required this.onDoublePage,
    this.onUseDefaultDoublePage,
    required this.onUpdate,
    required this.onOpenAllSettings,
    this.initialTab = MangaReaderPanelTab.mode,
    this.modeIsDefault = false,
    this.onDefaultMode,
    this.orientation,
    this.onOrientation,
    this.showVolumeKeys = false,
    this.autoScroll,
    this.onAutoScrollChanged,
    this.onUseDefaultAutoScroll,
    this.touchDevice = true,
  });

  final MangaReaderSettings settings;

  /// The mode this manga is being read in, which can differ from the default.
  final MangaReaderMode mode;

  /// Whether two pages show side by side.
  final bool doublePage;

  final ValueChanged<MangaReaderMode> onMode;
  final ValueChanged<bool> onDoublePage;
  final VoidCallback? onUseDefaultDoublePage;
  final void Function(MangaReaderSettings Function(MangaReaderSettings))
  onUpdate;
  final VoidCallback onOpenAllSettings;

  /// The tab open first.
  final MangaReaderPanelTab initialTab;

  /// This manga reads in the default mode, and how to go back to it.
  final bool modeIsDefault;
  final VoidCallback? onDefaultMode;

  /// This manga's own turning, null for the default; and how to change it,
  /// null where the screen does not turn, as on a computer.
  final MangaReaderOrientation? orientation;
  final ValueChanged<MangaReaderOrientation?>? onOrientation;

  /// Offered where there are volume keys to read with.
  final bool showVolumeKeys;

  /// Auto-scroll is saved per manga, independently of the session pause.
  final ({bool enabled, double speed})? autoScroll;
  final void Function(bool enabled, double speed)? onAutoScrollChanged;
  final VoidCallback? onUseDefaultAutoScroll;

  /// A phone or tablet. A computer has no system bars to hide, no screen to
  /// keep awake while reading, and a right click for the page's actions, so
  /// those options are left out there.
  final bool touchDevice;

  @override
  State<MangaReaderSettingsPanel> createState() =>
      _MangaReaderSettingsPanelState();
}

/// Mihon's three tabs.
enum MangaReaderPanelTab { mode, general, filter }

/// The same mode turned the other way, or null when it has no direction.
MangaReaderMode? mangaReaderModeWithDirection(
  MangaReaderMode mode, {
  required bool rtl,
}) => switch (mode) {
  MangaReaderMode.pagedLtr || MangaReaderMode.pagedRtl =>
    rtl ? MangaReaderMode.pagedRtl : MangaReaderMode.pagedLtr,
  MangaReaderMode.horizontalContinuous ||
  MangaReaderMode.horizontalContinuousRtl =>
    rtl
        ? MangaReaderMode.horizontalContinuousRtl
        : MangaReaderMode.horizontalContinuous,
  _ => null,
};

/// A mode's name, as the reader has always called it.
String mangaReaderModeName(
  MangaReaderMode mode, {
  bool english = false,
}) => switch (mode) {
  MangaReaderMode.vertical => english ? 'Vertical' : 'عمودي',
  MangaReaderMode.pagedLtr => english ? 'Left to right' : 'من اليسار لليمين',
  MangaReaderMode.pagedRtl => english ? 'Right to left' : 'من اليمين لليسار',
  MangaReaderMode.verticalContinuous =>
    english ? 'Continuous vertical' : 'عمودي مستمر',
  MangaReaderMode.webtoon => english ? 'Webtoon' : 'ويب تون',
  MangaReaderMode.horizontalContinuous =>
    english ? 'Continuous horizontal' : 'أفقي مستمر',
  MangaReaderMode.horizontalContinuousRtl =>
    english ? 'Continuous horizontal (RTL)' : 'أفقي مستمر (RTL)',
};

class _MangaReaderSettingsPanelState extends State<MangaReaderSettingsPanel> {
  late MangaReaderPanelTab _tab = widget.initialTab;
  // Retain offsets between tabs, but not when the panel is closed and reopened.
  final _tabStorage = PageStorageBucket();
  final _focus = FocusScopeNode(debugLabel: 'Manga reader settings');
  final _tabAnchors = <MangaReaderPanelTab, GlobalKey>{
    for (final tab in MangaReaderPanelTab.values) tab: GlobalKey(),
  };
  (double, double, TextDirection, MangaReaderPanelTab)? _tabStripLayout;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant MangaReaderSettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab) _tab = widget.initialTab;
  }

  ColorScheme get _colors => Theme.of(context).colorScheme;

  bool get _english => appUsesEnglish(context);

  String _t(String en, String ar) => _english ? en : ar;

  void _update(MangaReaderSettings Function(MangaReaderSettings) change) =>
      widget.onUpdate(change);

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.75;
    return FocusScope(
      node: _focus,
      includeSemantics: false,
      child: Material(
        key: const ValueKey<String>('manga-reader-settings-panel'),
        color: _colors.surfaceContainerHigh,
        elevation: 8,
        shadowColor: Colors.black,
        borderRadius: BorderRadius.circular(28),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 640, maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // Keep tab ink from repainting the sheet and the reader. Include
              // the divider so the ink surface doesn't clip the ripple at a
              // fractional tab edge.
              RepaintBoundary(
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _tabs(context),
                      Divider(height: 1, color: _colors.outlineVariant),
                    ],
                  ),
                ),
              ),
              Flexible(
                child: PageStorage(
                  bucket: _tabStorage,
                  child: SingleChildScrollView(
                    key: PageStorageKey<MangaReaderPanelTab>(_tab),
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                    child: switch (_tab) {
                      MangaReaderPanelTab.mode => _modeTab(),
                      MangaReaderPanelTab.general => _generalTab(),
                      MangaReaderPanelTab.filter => _filterTab(),
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _revealActiveTab() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final anchor = _tabAnchors[_tab]?.currentContext;
      if (anchor == null) return;
      final strip = Scrollable.maybeOf(anchor, axis: Axis.horizontal);
      final target = anchor.findRenderObject();
      final viewport = RenderAbstractViewport.maybeOf(target);
      if (strip == null || target == null || viewport == null) return;

      final position = strip.position;
      if (!position.hasContentDimensions ||
          position.isScrollingNotifier.value) {
        return;
      }
      // Move only enough to reveal the active tab, without requesting focus
      // or resetting the vertical position of the settings panel.
      final start = viewport.getOffsetToReveal(target, 0).offset;
      final end = viewport.getOffsetToReveal(target, 1).offset;
      final offset = (end > start ? start : position.pixels.clamp(end, start))
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((position.pixels - offset).abs() > 0.5) position.jumpTo(offset);
    });
  }

  Widget _tabs(BuildContext context) {
    final tabs = <(MangaReaderPanelTab, String)>[
      (MangaReaderPanelTab.mode, _t('Reading mode', 'وضع القراءة')),
      (MangaReaderPanelTab.general, _t('General', 'عام')),
      (MangaReaderPanelTab.filter, _t('Custom filter', 'فلتر مخصص')),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final em = MediaQuery.textScalerOf(context).scale(15);
        // Give a long Arabic label enough room for a whole word instead of
        // breaking its joined letters. At the largest system scales even this
        // cannot fit: retain full words and allow horizontal tab traversal.
        final scroll = box.maxWidth < em * 9.5;
        final weighted = box.maxWidth < em * 13.5;
        final layout = scroll
            ? (box.maxWidth, em, Directionality.of(context), _tab)
            : null;
        // Don't undo manual browsing after an unrelated settings rebuild.
        if (layout != null && layout != _tabStripLayout) _revealActiveTab();
        _tabStripLayout = layout;
        final bar = Semantics(
          role: SemanticsRole.tabBar,
          container: true,
          explicitChildNodes: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final (tab, label) in tabs)
                if (scroll)
                  Padding(
                    key: _tabAnchors[tab],
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: _tabButton(tab, label),
                  )
                else
                  Expanded(
                    flex: weighted
                        ? switch (tab) {
                            MangaReaderPanelTab.mode => 4,
                            MangaReaderPanelTab.general => 2,
                            MangaReaderPanelTab.filter => 5,
                          }
                        : 1,
                    child: _tabButton(tab, label),
                  ),
            ],
          ),
        );
        return scroll
            ? SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: bar,
              )
            : bar;
      },
    );
  }

  Widget _tabButton(MangaReaderPanelTab tab, String label) => MergeSemantics(
    key: ValueKey<String>('manga-reader-panel-tab-${tab.name}'),
    child: InkWell(
      onTap: () => setState(() => _tab = tab),
      child: Semantics(
        role: SemanticsRole.tab,
        selected: _tab == tab,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: kMinInteractiveDimension,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 12, 2, 9),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: _tab == tab ? FontWeight.bold : FontWeight.w600,
                    color: _colors.onSurface,
                  ),
                ),
              ),
              _TabUnderline(
                color: _tab == tab ? _colors.primary : Colors.transparent,
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  // ── Building blocks, as Mihon's sheet has them ─────────────────────────

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 10),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: TextStyle(
          color: _colors.onSurface,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );

  Widget _subheading(String text) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 10),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: TextStyle(
          color: _colors.onSurfaceVariant,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );

  Widget _chips<T>({
    required List<(T, String)> options,
    required bool Function(T) isSelected,
    required String keyPrefix,
    required String Function(T) keyOf,
    required ValueChanged<T> onSelected,
    String? semanticsGroup,
  }) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: <Widget>[
      for (final (value, label) in options)
        FilterChip(
          key: ValueKey<String>('manga-reader-$keyPrefix-${keyOf(value)}'),
          label: Text(
            label,
            semanticsLabel: semanticsGroup == null
                ? null
                : '$semanticsGroup: $label',
          ),
          selected: isSelected(value),
          showCheckmark: true,
          checkmarkColor: _colors.onSurface,
          onSelected: (_) => onSelected(value),
        ),
    ],
  );

  Widget _check({
    required String keyName,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => CheckboxListTile(
    key: ValueKey<String>('manga-reader-switch-$keyName'),
    dense: true,
    contentPadding: EdgeInsets.zero,
    controlAffinity: ListTileControlAffinity.leading,
    title: Text(label, style: const TextStyle(fontSize: 15)),
    value: value,
    onChanged: (next) => onChanged(next ?? false),
  );

  Widget _sliderCaption(String label) {
    const style = TextStyle(fontSize: 15);
    if (label.contains(' ')) return Text(label, style: style);
    // Let longer captions wrap between words. If a single unbreakable word
    // still cannot fit at large type sizes, keep its joined glyphs together.
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text(label, style: style, softWrap: false, maxLines: 1),
    );
  }

  /// Mihon's slider row: the name and the value above, the slider under.
  Widget _slider({
    required String keyName,
    required String label,
    required double value,
    required double min,
    required double max,
    String Function(int)? format,
    required ValueChanged<double> onChanged,
    int? divisions,
  }) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ExcludeSemantics(
          // The slider itself exposes the name and the exact value and units.
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              _sliderCaption(label),
              Text(
                format?.call(value.round()) ?? value.round().toString(),
                style: TextStyle(fontSize: 14, color: _colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
        Slider(
          key: ValueKey<String>('manga-reader-slider-$keyName'),
          label: label,
          semanticFormatterCallback: (v) =>
              format?.call(v.round()) ?? v.round().toString(),
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions ?? (max - min).round(),
          onChanged: onChanged,
        ),
      ],
    ),
  );

  // ── Reading mode ───────────────────────────────────────────────────────

  String _orientationLabel(MangaReaderOrientation value) => switch (value) {
    MangaReaderOrientation.free => _t('Free', 'حر'),
    MangaReaderOrientation.portrait => _t('Portrait', 'طولي'),
    MangaReaderOrientation.landscape => _t('Landscape', 'عرضي'),
    MangaReaderOrientation.lockedPortrait => _t('Locked portrait', 'طولي مقفل'),
    MangaReaderOrientation.lockedLandscape => _t(
      'Locked landscape',
      'عرضي مقفل',
    ),
    MangaReaderOrientation.reversePortrait => _t(
      'Reverse portrait',
      'طولي مقلوب',
    ),
  };

  Widget _modeTab() {
    final settings = widget.settings;
    final mode = widget.mode;
    final strip = mode.isContinuous;
    final auto = widget.autoScroll;
    final setAuto = widget.onAutoScrollChanged;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _heading(_t('For this series', 'لهذه السلسلة')),
        _subheading(_t('Reading mode', 'وضع القراءة')),
        _chips<MangaReaderMode?>(
          options: <(MangaReaderMode?, String)>[
            if (widget.onDefaultMode != null)
              (null, _t('Default', 'الافتراضي')),
            for (final value in MangaReaderMode.values)
              (value, mangaReaderModeName(value, english: _english)),
          ],
          isSelected: (value) => value == null
              ? widget.modeIsDefault
              : !widget.modeIsDefault && value == mode,
          keyPrefix: 'choice-mode',
          keyOf: (value) => value?.name ?? 'default',
          onSelected: (value) {
            if (value == null) {
              widget.onDefaultMode?.call();
            } else if (value != mode || widget.modeIsDefault) {
              widget.onMode(value);
            }
          },
        ),
        if (widget.onOrientation != null) ...<Widget>[
          _subheading(_t('Rotation', 'دوران الشاشة')),
          _chips<MangaReaderOrientation?>(
            options: <(MangaReaderOrientation?, String)>[
              (
                null,
                '${_t('Default', 'الافتراضي')}: '
                    '${_orientationLabel(settings.defaultOrientation)}',
              ),
              for (final value in MangaReaderOrientation.values)
                (value, _orientationLabel(value)),
            ],
            isSelected: (value) => value == widget.orientation,
            keyPrefix: 'orientation',
            keyOf: (value) => value?.name ?? 'default',
            onSelected: (value) => widget.onOrientation?.call(value),
          ),
        ],
        _heading(
          strip ? _t('Long strip', 'شريط طويل') : _t('Pager', 'الصفحات'),
        ),
        // Tap zones are for touch; a computer turns pages with the wheel and
        // the keys.
        if (widget.touchDevice) ...<Widget>[
          _subheading(_t('Tap zones', 'مناطق اللمس')),
          _check(
            keyName: 'use-tap-zones',
            label: _t('Use page tap zones', 'استخدام مناطق النقر'),
            value: settings.usePageTapZones,
            onChanged: (value) =>
                _update((s) => s.copyWith(usePageTapZones: value)),
          ),
          if (!settings.usePageTapZones)
            Text(
              'النقر يفتح أدوات القارئ أو يخفيها.',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: _colors.onSurfaceVariant),
            )
          else ...<Widget>[
            _chips<int>(
              options: <(int, String)>[
                for (var option = 0; option <= 5; option++)
                  (option, mangaReaderNavigationLayoutName(option)),
              ],
              isSelected: (value) => settings.navigationLayout == value,
              keyPrefix: 'tap-zones',
              keyOf: (value) => '$value',
              onSelected: (value) =>
                  _update((s) => s.copyWith(navigationLayout: value)),
            ),
            _subheading(_t('Invert tap zones', 'عكس مناطق اللمس')),
            _chips<int>(
              options: <(int, String)>[
                for (var option = 0; option <= 3; option++)
                  (option, mangaReaderTapInversionName(option)),
              ],
              isSelected: (value) => settings.tappingInversion == value,
              keyPrefix: 'invert-taps',
              keyOf: (value) => '$value',
              onSelected: (value) =>
                  _update((s) => s.copyWith(tappingInversion: value)),
            ),
          ],
        ],
        if (strip) ...<Widget>[
          if (auto != null && setAuto != null) ...<Widget>[
            _check(
              keyName: 'auto-scroll',
              label: _t('Auto-scroll', 'التمرير التلقائي'),
              value: auto.enabled,
              onChanged: (value) => setAuto(value, auto.speed),
            ),
            if (auto.enabled)
              _slider(
                keyName: 'auto-scroll-speed',
                label: _t('Auto-scroll speed', 'سرعة التمرير التلقائي'),
                value: auto.speed,
                min: 2,
                max: 30,
                onChanged: (speed) => setAuto(true, speed),
              ),
            if (widget.onUseDefaultAutoScroll != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey<String>(
                    'manga-reader-auto-scroll-global',
                  ),
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  onPressed: widget.onUseDefaultAutoScroll,
                  child: Text(
                    _t(
                      'Use default auto-scroll',
                      'استخدام إعداد التمرير العام',
                    ),
                  ),
                ),
              ),
          ],
          ..._stripOptions(settings),
        ] else
          ..._pagerOptions(settings),
      ],
    );
  }

  List<Widget> _stripOptions(MangaReaderSettings settings) => <Widget>[
    _slider(
      keyName: 'side-padding',
      label: _t('Side padding', 'الهامش الجانبي'),
      value: settings.webtoonSidePadding.toDouble(),
      min: 0,
      // Match the saved setting and full reader settings. Each step is 1%.
      max: 50,
      format: (v) => '$v%',
      onChanged: (value) =>
          _update((s) => s.copyWith(webtoonSidePadding: value.round())),
    ),
    _check(
      keyName: 'crop',
      label: _t('Crop borders', 'قص الحواف'),
      value: settings.cropBorders,
      onChanged: (value) => _update((s) => s.copyWith(cropBorders: value)),
    ),
    _check(
      keyName: 'split-wide',
      label: _t('Split wide pages', 'تقسيم الصفحات العريضة'),
      value: settings.splitWidePages,
      onChanged: (value) => _update((s) => s.copyWith(splitWidePages: value)),
    ),
    _check(
      keyName: 'rotate-wide',
      label: _t('Rotate wide pages to fit', 'تدوير الصفحات العريضة لتناسب'),
      value: settings.dualPageRotateToFit,
      onChanged: (value) =>
          _update((s) => s.copyWith(dualPageRotateToFit: value)),
    ),
    _check(
      keyName: 'double-tap-zoom',
      label: _t('Double tap to zoom', 'نقرتان للتكبير'),
      value: settings.webtoonDoubleTapZoomEnabled,
      onChanged: (value) =>
          _update((s) => s.copyWith(webtoonDoubleTapZoomEnabled: value)),
    ),
    _check(
      keyName: 'disable-zoom-out',
      label: _t('Disable zoom out', 'تعطيل التصغير'),
      value: settings.webtoonDisableZoomOut,
      onChanged: (value) =>
          _update((s) => s.copyWith(webtoonDisableZoomOut: value)),
    ),
    _check(
      keyName: 'page-gaps',
      label: _t('Gaps between pages', 'فواصل بين الصفحات'),
      value: settings.showPageGaps,
      onChanged: (value) => _update((s) => s.copyWith(showPageGaps: value)),
    ),
  ];

  List<Widget> _pagerOptions(MangaReaderSettings settings) => <Widget>[
    _subheading(_t('Scale type', 'مقياس الصورة')),
    _chips<MangaReaderScaleType>(
      options: <(MangaReaderScaleType, String)>[
        (MangaReaderScaleType.fitScreen, _t('Fit screen', 'ملء الشاشة')),
        (MangaReaderScaleType.stretch, _t('Stretch', 'تمديد')),
        (MangaReaderScaleType.fitWidth, _t('Fit width', 'ملاءمة العرض')),
        (MangaReaderScaleType.fitHeight, _t('Fit height', 'ملاءمة الارتفاع')),
        (
          MangaReaderScaleType.originalSize,
          _t('Original size', 'الحجم الأصلي'),
        ),
        (MangaReaderScaleType.smartFit, _t('Smart fit', 'ملاءمة ذكية')),
      ],
      isSelected: (value) => settings.scaleType == value,
      keyPrefix: 'choice-fit',
      keyOf: (value) => value.name,
      onSelected: (value) => _update((s) => s.copyWith(scaleType: value)),
    ),
    _subheading(_t('Zoom start position', 'موضع بدء التكبير')),
    _chips<int>(
      options: <(int, String)>[
        for (var option = 0; option <= 2; option++)
          (option, mangaReaderZoomStartName(option)),
      ],
      isSelected: (value) => settings.zoomStartPosition == value,
      keyPrefix: 'zoom-start',
      keyOf: (value) => '$value',
      onSelected: (value) =>
          _update((s) => s.copyWith(zoomStartPosition: value)),
    ),
    const SizedBox(height: 8),
    _check(
      keyName: 'crop',
      label: _t('Crop borders', 'قص الحواف'),
      value: settings.cropBorders,
      onChanged: (value) => _update((s) => s.copyWith(cropBorders: value)),
    ),
    _check(
      keyName: 'landscape-zoom',
      label: _t('Zoom landscape image', 'تكبير الصور العريضة'),
      value: settings.landscapeZoom,
      onChanged: (value) => _update((s) => s.copyWith(landscapeZoom: value)),
    ),
    _check(
      keyName: 'navigate-pan',
      label: _t(
        'Pan wide images when tapping',
        'تحريك الصور العريضة عند النقر',
      ),
      value: settings.navigateToPan,
      onChanged: (value) => _update((s) => s.copyWith(navigateToPan: value)),
    ),
    _check(
      keyName: 'double-page',
      label: _t('Two pages side by side', 'صفحتان جنبًا إلى جنب'),
      value: widget.doublePage,
      onChanged: widget.onDoublePage,
    ),
    if (widget.onUseDefaultDoublePage != null)
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton(
          key: const ValueKey<String>('manga-reader-double-page-global'),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: widget.onUseDefaultDoublePage,
          child: Text(
            _t(
              'Use default double-page setting',
              'استخدام إعداد الصفحتين العام',
            ),
          ),
        ),
      ),
    _check(
      keyName: 'split-wide',
      label: _t('Split wide pages', 'تقسيم الصفحات العريضة'),
      value: settings.splitWidePages,
      onChanged: (value) => _update((s) => s.copyWith(splitWidePages: value)),
    ),
    if (settings.splitWidePages || widget.doublePage)
      _check(
        keyName: 'invert-double',
        label: _t('Invert split pages', 'عكس ترتيب الصفحات المقسومة'),
        value: settings.dualPageInvert,
        onChanged: (value) => _update((s) => s.copyWith(dualPageInvert: value)),
      ),
    _check(
      keyName: 'rotate-wide',
      label: _t('Rotate wide pages to fit', 'تدوير الصفحات العريضة لتناسب'),
      value: settings.dualPageRotateToFit,
      onChanged: (value) =>
          _update((s) => s.copyWith(dualPageRotateToFit: value)),
    ),
    if (settings.dualPageRotateToFit)
      _check(
        keyName: 'rotate-wide-invert',
        label: _t(
          'Flip orientation of rotated pages',
          'قلب اتجاه الصفحات المدورة',
        ),
        value: settings.dualPageRotateToFitInvert,
        onChanged: (value) =>
            _update((s) => s.copyWith(dualPageRotateToFitInvert: value)),
      ),
  ];

  // ── General ────────────────────────────────────────────────────────────

  Widget _generalTab() {
    final settings = widget.settings;
    // The same colours can affect the background or the page-change flash.
    // Keep the visual labels short, but identify each setting when spoken.
    final backgroundHeading = _t('Background color', 'لون الخلفية');
    final flashHeading = _t('Flash with', 'لون الوميض');
    const navigatorModes = <MangaReaderMode>[
      MangaReaderMode.pagedLtr,
      MangaReaderMode.pagedRtl,
      MangaReaderMode.vertical,
      MangaReaderMode.webtoon,
      MangaReaderMode.verticalContinuous,
      MangaReaderMode.horizontalContinuous,
      MangaReaderMode.horizontalContinuousRtl,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _heading(backgroundHeading),
        _chips<MangaReaderBackground>(
          semanticsGroup: backgroundHeading,
          options: <(MangaReaderBackground, String)>[
            (MangaReaderBackground.black, _t('Black', 'أسود')),
            (MangaReaderBackground.grey, _t('Gray', 'رمادي')),
            (MangaReaderBackground.white, _t('White', 'أبيض')),
            (MangaReaderBackground.automatic, _t('Auto', 'تلقائي')),
          ],
          isSelected: (value) => settings.background == value,
          keyPrefix: 'choice-background',
          keyOf: (value) => value.name,
          onSelected: (value) => _update((s) => s.copyWith(background: value)),
        ),
        const SizedBox(height: 8),
        _check(
          keyName: 'page-number',
          label: _t('Show page number', 'إظهار رقم الصفحة'),
          value: settings.showPageNumber,
          onChanged: (value) =>
              _update((s) => s.copyWith(showPageNumber: value)),
        ),
        _heading(
          _t('Use vertical chapter navigator in', 'استخدام المتصفح العمودي في'),
        ),
        _chips<MangaReaderMode>(
          options: <(MangaReaderMode, String)>[
            for (final value in navigatorModes)
              (value, mangaReaderModeName(value, english: _english)),
          ],
          isSelected: settings.usesVerticalBar,
          keyPrefix: 'vertical-bar',
          keyOf: (value) => value.name,
          onSelected: (value) => _update((s) {
            final modes = <MangaReaderMode>{...s.verticalBarModes};
            if (!modes.remove(value)) modes.add(value);
            return s.copyWith(verticalBarModes: modes);
          }),
        ),
        const SizedBox(height: 8),
        _check(
          keyName: 'vertical-bar-left',
          label: _t(
            'Place vertical navigator on the left side',
            'وضع المتصفح العمودي على اليسار',
          ),
          value: settings.verticalBarLeft,
          onChanged: (value) =>
              _update((s) => s.copyWith(verticalBarLeft: value)),
        ),
        _slider(
          keyName: 'vertical-bar-height',
          label: _t('Vertical navigator height', 'ارتفاع المتصفح العمودي'),
          value: settings.verticalBarHeight.toDouble(),
          min: 50,
          max: 100,
          divisions: 10,
          format: (v) => '$v%',
          onChanged: (value) =>
              _update((s) => s.copyWith(verticalBarHeight: value.round())),
        ),
        if (widget.touchDevice) ...<Widget>[
          _check(
            keyName: 'fullscreen',
            label: _t('Fullscreen', 'ملء الشاشة'),
            value: settings.fullScreen,
            onChanged: (value) => _update((s) => s.copyWith(fullScreen: value)),
          ),
          _check(
            keyName: 'keep-on',
            label: _t('Keep screen on', 'إبقاء الشاشة مضاءة'),
            value: settings.keepScreenOn,
            onChanged: (value) =>
                _update((s) => s.copyWith(keepScreenOn: value)),
          ),
        ],
        _check(
          keyName: 'show-mode',
          label: _t('Show reading mode', 'إظهار وضع القراءة'),
          value: settings.showReadingMode,
          onChanged: (value) =>
              _update((s) => s.copyWith(showReadingMode: value)),
        ),
        if (widget.touchDevice)
          _check(
            keyName: 'tap-overlay',
            label: _t('Show tap zones overlay', 'إظهار مناطق اللمس عند الفتح'),
            value: settings.showNavigationOverlayOnStart,
            onChanged: (value) =>
                _update((s) => s.copyWith(showNavigationOverlayOnStart: value)),
          ),
        _check(
          keyName: 'animate',
          label: _t('Animate page transitions', 'تحريك الانتقال بين الصفحات'),
          value: settings.animatePageTransitions,
          onChanged: (value) =>
              _update((s) => s.copyWith(animatePageTransitions: value)),
        ),
        _check(
          keyName: 'flash',
          label: _t('Flash on page change', 'وميض عند تغيير الصفحة'),
          value: settings.flashOnPageChange,
          onChanged: (value) =>
              _update((s) => s.copyWith(flashOnPageChange: value)),
        ),
        if (settings.flashOnPageChange) ...<Widget>[
          _slider(
            keyName: 'flash-duration',
            label: _t('Flash duration', 'مدة الوميض'),
            value: settings.flashDurationMs.toDouble(),
            min: 50,
            max: 500,
            divisions: 9,
            format: (v) => _t('$v ms', '$v مللي ثانية'),
            onChanged: (value) =>
                _update((s) => s.copyWith(flashDurationMs: value.round())),
          ),
          _slider(
            keyName: 'flash-interval',
            label: _t('Flash every', 'الوميض كل'),
            value: settings.flashInterval.toDouble(),
            min: 1,
            max: 10,
            format: (v) => _t('$v ${v == 1 ? 'page' : 'pages'}', '$v صفحات'),
            onChanged: (value) =>
                _update((s) => s.copyWith(flashInterval: value.round())),
          ),
          _subheading(flashHeading),
          _chips<int>(
            semanticsGroup: flashHeading,
            options: <(int, String)>[
              (0, _t('Black', 'أسود')),
              (1, _t('White', 'أبيض')),
              (2, _t('Dim white', 'أبيض خافت')),
            ],
            isSelected: (value) => settings.flashColor == value,
            keyPrefix: 'flash-color',
            keyOf: (value) => '$value',
            onSelected: (value) =>
                _update((s) => s.copyWith(flashColor: value)),
          ),
          const SizedBox(height: 8),
        ],
        if (widget.showVolumeKeys) ...<Widget>[
          _check(
            keyName: 'volume-keys',
            label: _t('Volume keys', 'أزرار الصوت'),
            value: settings.readWithVolumeKeys,
            onChanged: (value) =>
                _update((s) => s.copyWith(readWithVolumeKeys: value)),
          ),
          if (settings.readWithVolumeKeys)
            _check(
              keyName: 'volume-keys-inverted',
              label: _t('Invert volume keys', 'عكس أزرار الصوت'),
              value: settings.readWithVolumeKeysInverted,
              onChanged: (value) =>
                  _update((s) => s.copyWith(readWithVolumeKeysInverted: value)),
            ),
        ],
        const SizedBox(height: 4),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const ValueKey<String>('manga-reader-all-settings'),
            onPressed: widget.onOpenAllSettings,
            icon: const Icon(Icons.settings_rounded, size: 18),
            label: Text(_t('All reader settings', 'كل إعدادات القارئ')),
          ),
        ),
      ],
    );
  }

  // ── Custom filter ──────────────────────────────────────────────────────

  Widget _filterTab() {
    final settings = widget.settings;
    final argb = settings.colorFilterValue;
    int channel(int shift) => (argb >> shift) & 0xFF;
    int withChannel(int color, int shift, int value) =>
        (color & ~(0xFF << shift)) | ((value & 0xFF) << shift);
    String opacityPercent(int alpha) {
      // Keep neighbouring 8-bit values distinct in the visual and spoken
      // percentage, without changing any channel's stored precision.
      final tenths = (alpha * 1000 / 255).round();
      final whole = tenths ~/ 10;
      final tenth = tenths % 10;
      return tenth == 0 ? '$whole%' : '$whole.$tenth%';
    }

    Widget channelSlider(
      String keyName,
      String label,
      int shift, {
      String Function(int)? format,
    }) => _slider(
      keyName: keyName,
      label: label,
      format: format,
      value: channel(shift).toDouble(),
      min: 0,
      max: 255,
      onChanged: (value) => _update(
        (s) => s.copyWith(
          colorFilterValue: withChannel(
            s.colorFilterValue,
            shift,
            value.round(),
          ),
        ),
      ),
    );
    String blendLabel(MangaReaderColorBlend blend) => switch (blend) {
      MangaReaderColorBlend.normal => _t('Default', 'الافتراضي'),
      MangaReaderColorBlend.multiply => _t('Multiply', 'ضرب'),
      MangaReaderColorBlend.screen => _t('Screen', 'تفتيح الشاشة'),
      MangaReaderColorBlend.overlay => _t('Overlay', 'تراكب'),
      MangaReaderColorBlend.lighten => _t('Lighten', 'تفتيح'),
      MangaReaderColorBlend.darken => _t('Darken', 'تغميق'),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: 8),
        _check(
          keyName: 'custom-brightness',
          label: _t('Custom brightness', 'سطوع مخصص'),
          value: settings.customBrightness,
          onChanged: (value) =>
              _update((s) => s.copyWith(customBrightness: value)),
        ),
        if (settings.customBrightness)
          _slider(
            keyName: 'brightness',
            label: _t('Brightness', 'السطوع'),
            value: settings.brightness.toDouble(),
            min: -75,
            max: 0,
            onChanged: (value) =>
                _update((s) => s.copyWith(brightness: value.round())),
          ),
        _check(
          keyName: 'color-filter',
          label: _t('Custom color filter', 'فلتر لون مخصص'),
          value: settings.colorFilter,
          onChanged: (value) => _update((s) => s.copyWith(colorFilter: value)),
        ),
        if (settings.colorFilter) ...<Widget>[
          channelSlider('tint-r', _t('Red', 'أحمر'), 16),
          channelSlider('tint-g', _t('Green', 'أخضر'), 8),
          channelSlider('tint-b', _t('Blue', 'أزرق'), 0),
          channelSlider(
            'tint-strength',
            _t('Tint opacity', 'عتامة الفلتر'),
            24,
            format: opacityPercent,
          ),
          _subheading(_t('Color filter blend mode', 'طريقة مزج الفلتر')),
          _chips<MangaReaderColorBlend>(
            options: <(MangaReaderColorBlend, String)>[
              for (final blend in MangaReaderColorBlend.values)
                (blend, blendLabel(blend)),
            ],
            isSelected: (value) => settings.colorFilterMode == value,
            keyPrefix: 'blend',
            keyOf: (value) => value.name,
            onSelected: (value) =>
                _update((s) => s.copyWith(colorFilterMode: value)),
          ),
          const SizedBox(height: 8),
        ],
        _check(
          keyName: 'grayscale',
          label: _t('Grayscale', 'تدرج رمادي'),
          value: settings.grayscale,
          onChanged: (value) => _update((s) => s.copyWith(grayscale: value)),
        ),
        _check(
          keyName: 'inverted',
          label: _t('Inverted', 'ألوان معكوسة'),
          value: settings.invertedColors,
          onChanged: (value) =>
              _update((s) => s.copyWith(invertedColors: value)),
        ),
      ],
    );
  }
}

// Only the color changes. Rebuilding a Container on each tick also lays
// out the enclosing tab strip and the sheet underneath it.
class _TabUnderline extends ImplicitlyAnimatedWidget {
  const _TabUnderline({required this.color, required super.duration});

  final Color color;

  @override
  _TabUnderlineState createState() => _TabUnderlineState();
}

class _TabUnderlineState extends ImplicitlyAnimatedWidgetState<_TabUnderline> {
  ColorTween? _color;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _color = visitor(
      _color,
      widget.color,
      (dynamic value) => ColorTween(begin: value as Color),
    ) as ColorTween?;
  }

  late final _underline = CustomPaint(
    size: const Size(64, 3),
    painter: _UnderlinePainter(_color!.animate(animation)),
  );

  @override
  Widget build(BuildContext context) => _underline;
}

class _UnderlinePainter extends CustomPainter {
  _UnderlinePainter(this.color) : super(repaint: color);

  final Animation<Color?> color;
  final Paint _ink = Paint();
  RRect _shape = RRect.zero;

  @override
  void paint(Canvas canvas, Size size) {
    if (_shape.width != size.width || _shape.height != size.height) {
      _shape = const BorderRadius.vertical(top: Radius.circular(3))
          .toRRect(Offset.zero & size);
    }
    final value = color.value!;
    if (value.a != 0) canvas.drawRRect(_shape, _ink..color = value);
  }

  @override
  bool hitTest(Offset position) => _shape.contains(position);

  @override
  bool shouldRepaint(_UnderlinePainter oldDelegate) =>
      color != oldDelegate.color;
}
