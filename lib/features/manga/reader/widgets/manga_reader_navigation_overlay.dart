// Adapted from Mangayomi's ReaderNavigationOverlay (Apache-2.0).
// See docs/third_party/MANGAYOMI_READER_NOTICE.md.
import 'package:flutter/material.dart';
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

  Widget _zone(Color color, String text) => Container(
    decoration: BoxDecoration(
      color: color,
      border: Border.all(color: Colors.black26, width: 0.5),
    ),
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: DecoratedBox(
            // The underlying manga can be bright white or black. Give each
            // label a consistent contrast without making the whole zone opaque.
            decoration: const ShapeDecoration(
              color: Color(0xE0202024),
              shape: StadiumBorder(),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Text(
                text,
                maxLines: 1,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                  fontSize: 18,
                ),
              ),
            ),
          ),
        ),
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

  @override
  Widget build(BuildContext context) => BlockSemantics(
    child: FocusableActionDetector(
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
        label: 'إغلاق دليل مناطق اللمس',
        hint: navigationLayout == 5
            ? 'اللمس يُظهر أدوات القارئ'
            : 'دليل لمناطق الانتقال وأدوات القارئ',
        onTap: onClose,
        onDismiss: onClose,
        child: ExcludeSemantics(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onClose,
            child: switch (navigationLayout) {
              1 => _lShaped(),
              2 => _kindle(),
              3 => _edge(),
              4 => _rightAndLeft(),
              5 => SizedBox.expand(child: _zone(_menuColor, 'القائمة')),
              _ => _default(),
            },
          ),
        ),
      ),
    ),
  );

  // Order cells by physical tap coordinates; labels keep the interface locale.
  Widget _default() {
    final top = _invertVertical
        ? (_nextColor, 'التالي')
        : (_prevColor, 'السابق');
    final bottom = _invertVertical
        ? (_prevColor, 'السابق')
        : (_nextColor, 'التالي');
    return Stack(
      children: <Widget>[
        Row(
          textDirection: TextDirection.ltr,
          children: <Widget>[
            Expanded(flex: 2, child: _zone(_left.$1, _left.$2)),
            Expanded(flex: 2, child: _zone(_menuColor, 'القائمة')),
            Expanded(flex: 2, child: _zone(_right.$1, _right.$2)),
          ],
        ),
        Column(
          children: <Widget>[
            Expanded(flex: 2, child: _zone(top.$1, top.$2)),
            const Expanded(flex: 5, child: SizedBox.shrink()),
            Expanded(flex: 2, child: _zone(bottom.$1, bottom.$2)),
          ],
        ),
      ],
    );
  }

  Widget _lShaped() {
    return Column(
      children: <Widget>[
        Expanded(
          child: Row(
            textDirection: TextDirection.ltr,
            children: <Widget>[
              Expanded(child: _zone(_left.$1, _left.$2)),
              Expanded(flex: 2, child: _zone(_menuColor, 'القائمة')),
            ],
          ),
        ),
        Expanded(flex: 2, child: _zone(_menuColor, 'القائمة')),
        Expanded(
          child: Row(
            textDirection: TextDirection.ltr,
            children: <Widget>[
              Expanded(flex: 2, child: _zone(_menuColor, 'القائمة')),
              Expanded(child: _zone(_right.$1, _right.$2)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kindle() => Column(
    children: <Widget>[
      Expanded(child: _zone(_menuColor, 'القائمة')),
      Expanded(
        flex: 3,
        child: Row(
          textDirection: TextDirection.ltr,
          children: <Widget>[
            Expanded(child: _zone(_left.$1, _left.$2)),
            Expanded(child: _zone(_right.$1, _right.$2)),
          ],
        ),
      ),
    ],
  );

  Widget _edge() => Row(
    textDirection: TextDirection.ltr,
    children: <Widget>[
      Expanded(child: _zone(_left.$1, _left.$2)),
      Expanded(flex: 5, child: _zone(_menuColor, 'القائمة')),
      Expanded(child: _zone(_right.$1, _right.$2)),
    ],
  );

  Widget _rightAndLeft() => Row(
    textDirection: TextDirection.ltr,
    children: <Widget>[
      Expanded(child: _zone(_left.$1, _left.$2)),
      Expanded(child: _zone(_menuColor, 'القائمة')),
      Expanded(child: _zone(_right.$1, _right.$2)),
    ],
  );
}
