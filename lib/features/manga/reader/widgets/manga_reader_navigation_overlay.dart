// Adapted from Mangayomi's ReaderNavigationOverlay (Apache-2.0).
// See docs/third_party/MANGAYOMI_READER_NOTICE.md.
import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';

import 'package:flutter/services.dart';

class MangaReaderNavigationOverlay extends StatelessWidget {
  const MangaReaderNavigationOverlay({
    super.key,
    required this.navigationLayout,
    required this.tappingInversion,
    required this.isRtl,
    required this.onClose,
    this.focusNode,
  });

  final int navigationLayout;
  final int tappingInversion;
  final bool isRtl;
  final VoidCallback onClose;
  final FocusNode? focusNode;

  bool get _invertHorizontal => tappingInversion == 1 || tappingInversion == 3;
  bool get _invertVertical => tappingInversion == 2 || tappingInversion == 3;

  static const _menuColor = Color(0xCC95818D);
  static const _prevColor = Color(0xCCFF7733);
  static const _nextColor = Color(0xCC84E296);

  static const _labelSize = 18.0;

  BoxDecoration _zoneDecoration(Color color) => BoxDecoration(
    color: color,
    border: Border.all(color: Colors.black26, width: 0.5),
  );

  Widget _label(String text, {Color? marker}) {
    final title = Text(
      text,
      maxLines: 1,
      style: const TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w600,
        fontSize: _labelSize,
      ),
    );
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: DecoratedBox(
        // Give each label consistent contrast over the underlying manga.
        decoration: const ShapeDecoration(
          color: Color(0xE0202024),
          shape: StadiumBorder(),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: marker == null
              ? title
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: marker,
                        shape: BoxShape.circle,
                      ),
                      child: const SizedBox.square(dimension: 8),
                    ),
                    const SizedBox(width: 6),
                    title,
                  ],
                ),
        ),
      ),
    );
  }

  String _word(BuildContext context, String arabic) => appText(
    context,
    arabic: arabic,
    english: switch (arabic) {
      'التالي' => 'Next',
      'السابق' => 'Previous',
      _ => 'Menu',
    },
  );

  Widget _zone(BuildContext context, Color color, String text) => Container(
    decoration: _zoneDecoration(color),
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: _label(_word(context, text)),
      ),
    ),
  );

  (Color, String) get _horizontalLeft =>
      isRtl ? (_nextColor, 'التالي') : (_prevColor, 'السابق');
  (Color, String) get _horizontalRight =>
      isRtl ? (_prevColor, 'السابق') : (_nextColor, 'التالي');
  (Color, String) get _left =>
      _invertHorizontal ? _horizontalRight : _horizontalLeft;
  (Color, String) get _right =>
      _invertHorizontal ? _horizontalLeft : _horizontalRight;

  (Color, String) get _top =>
      _invertVertical ? (_nextColor, 'التالي') : (_prevColor, 'السابق');
  (Color, String) get _bottom =>
      _invertVertical ? (_prevColor, 'السابق') : (_nextColor, 'التالي');

  // Describe the same physical zones to readers who cannot see the colors.
  // They are explanatory, not separate actions: one tap closes the guide.
  String _guideHint(BuildContext context) {
    final left = _word(context, _left.$2);
    final right = _word(context, _right.$2);
    final top = _word(context, _top.$2);
    final bottom = _word(context, _bottom.$2);
    if (appUsesEnglish(context)) {
      return switch (navigationLayout) {
        1 => 'Top left: $left. Bottom right: $right. Elsewhere: Menu.',
        2 => 'Top: Menu. Bottom left: $left. Bottom right: $right.',
        3 => 'Left edge: $left. Right edge: $right. Center: Menu.',
        4 => 'Left third: $left. Right third: $right. Center: Menu.',
        5 => 'Tap anywhere to show the reader controls.',
        _ =>
          'Top: $top. Bottom: $bottom. Middle left: $left. Middle right: $right. Center: Menu.',
      };
    }
    return switch (navigationLayout) {
      1 =>
        'أعلى اليسار: ${_left.$2}. أسفل اليمين: ${_right.$2}. '
            'بقية الشاشة: القائمة.',
      2 =>
        'أعلى الشاشة: القائمة. أسفل اليسار: ${_left.$2}. '
            'أسفل اليمين: ${_right.$2}.',
      3 =>
        'الحافة اليسرى: ${_left.$2}. الحافة اليمنى: ${_right.$2}. '
            'وسط الشاشة: القائمة.',
      4 =>
        'الثلث الأيسر: ${_left.$2}. الثلث الأيمن: ${_right.$2}. '
            'وسط الشاشة: القائمة.',
      5 => 'اللمس يُظهر أدوات القارئ',
      _ =>
        'أعلى الشاشة: ${_top.$2}. أسفل الشاشة: ${_bottom.$2}. '
            'منتصف اليسار: ${_left.$2}. منتصف اليمين: ${_right.$2}. '
            'وسط الشاشة: القائمة.',
    };
  }

  @override
  Widget build(BuildContext context) {
    final dismiss = FocusableActionDetector(
      focusNode: focusNode,
      includeFocusSemantics: false,
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onClose();
            return null;
          },
        ),
      },
      child: Semantics(
        container: true,
        button: true,
        label: appText(
          context,
          english: 'Close tap zone guide',
          arabic: 'إغلاق دليل مناطق اللمس',
        ),
        hint: _guideHint(context),
        onTap: onClose,
        onDismiss: onClose,
        child: ExcludeSemantics(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onClose,
            child: switch (navigationLayout) {
              1 => _lShaped(context),
              2 => _kindle(context),
              3 => _edge(),
              4 => _rightAndLeft(context),
              5 => SizedBox.expand(
                child: _zone(context, _menuColor, 'القائمة'),
              ),
              _ => _default(context),
            },
          ),
        ),
      ),
    );
    return BlockSemantics(
      // A painted and semantic barrier alone leaves Tab free to focus the
      // reader's background controls. Keep traversal on dismissal until the
      // guide closes, then the reader can restore its normal focus.
      child: FocusScope(
        debugLabel: 'Manga reader tap zone guide',
        includeSemantics: false,
        child: dismiss,
      ),
    );
  }

  // Order cells by physical tap coordinates; labels keep the interface locale.
  Widget _default(BuildContext context) {
    return Stack(
      children: <Widget>[
        Row(
          textDirection: TextDirection.ltr,
          children: <Widget>[
            Expanded(flex: 2, child: _zone(context, _left.$1, _left.$2)),
            Expanded(flex: 2, child: _zone(context, _menuColor, 'القائمة')),
            Expanded(flex: 2, child: _zone(context, _right.$1, _right.$2)),
          ],
        ),
        Column(
          children: <Widget>[
            Expanded(flex: 2, child: _zone(context, _top.$1, _top.$2)),
            const Expanded(flex: 5, child: SizedBox.shrink()),
            Expanded(flex: 2, child: _zone(context, _bottom.$1, _bottom.$2)),
          ],
        ),
      ],
    );
  }

  Widget _lShaped(BuildContext context) {
    return Column(
      children: <Widget>[
        Expanded(
          child: Row(
            textDirection: TextDirection.ltr,
            children: <Widget>[
              Expanded(child: _zone(context, _left.$1, _left.$2)),
              Expanded(flex: 2, child: _zone(context, _menuColor, 'القائمة')),
            ],
          ),
        ),
        Expanded(flex: 2, child: _zone(context, _menuColor, 'القائمة')),
        Expanded(
          child: Row(
            textDirection: TextDirection.ltr,
            children: <Widget>[
              Expanded(flex: 2, child: _zone(context, _menuColor, 'القائمة')),
              Expanded(child: _zone(context, _right.$1, _right.$2)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kindle(BuildContext context) => Column(
    children: <Widget>[
      Expanded(child: _zone(context, _menuColor, 'القائمة')),
      Expanded(
        flex: 3,
        child: Row(
          textDirection: TextDirection.ltr,
          children: <Widget>[
            Expanded(child: _zone(context, _left.$1, _left.$2)),
            Expanded(child: _zone(context, _right.$1, _right.$2)),
          ],
        ),
      ),
    ],
  );

  Widget _edge() => LayoutBuilder(
    builder: (context, constraints) {
      final insets = MediaQuery.paddingOf(context);
      final readableWidth =
          24 + MediaQuery.textScalerOf(context).scale(_labelSize) * 4;
      if (constraints.maxWidth / 7 >= readableWidth && insets.horizontal == 0) {
        return Row(
          textDirection: TextDirection.ltr,
          children: <Widget>[
            Expanded(child: _zone(context, _left.$1, _left.$2)),
            Expanded(flex: 5, child: _zone(context, _menuColor, 'القائمة')),
            Expanded(child: _zone(context, _right.$1, _right.$2)),
          ],
        );
      }

      // Keep the 1:5:1 map exact, but let its legend use the full safe width.
      // Each side's colored marker ties the label back to its narrow strip.
      Widget legend(Color color, String text) => Expanded(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: _label(_word(context, text), marker: color),
          ),
        ),
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          Row(
            textDirection: TextDirection.ltr,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: DecoratedBox(decoration: _zoneDecoration(_left.$1)),
              ),
              Expanded(
                flex: 5,
                child: DecoratedBox(decoration: _zoneDecoration(_menuColor)),
              ),
              Expanded(
                child: DecoratedBox(decoration: _zoneDecoration(_right.$1)),
              ),
            ],
          ),
          SafeArea(
            child: Row(
              textDirection: TextDirection.ltr,
              children: [
                legend(_left.$1, _left.$2),
                legend(_menuColor, 'القائمة'),
                legend(_right.$1, _right.$2),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _rightAndLeft(BuildContext context) => Row(
    textDirection: TextDirection.ltr,
    children: <Widget>[
      Expanded(child: _zone(context, _left.$1, _left.$2)),
      Expanded(child: _zone(context, _menuColor, 'القائمة')),
      Expanded(child: _zone(context, _right.$1, _right.$2)),
    ],
  );
}
