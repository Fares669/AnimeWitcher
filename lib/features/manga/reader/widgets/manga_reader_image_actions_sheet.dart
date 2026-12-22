import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';

class MangaReaderImageActionsSheet extends StatelessWidget {
  const MangaReaderImageActionsSheet({
    super.key,
    required this.onSetCover,
    required this.onShare,
    required this.onSave,
  });
  final VoidCallback onSetCover;
  final VoidCallback onShare;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) => M3ToastBottomClearance(
    positionChanges: ModalRoute.of(context)?.animation,
    child: _buildContent(context),
  );

  Widget _buildContent(BuildContext context) => SafeArea(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final scaledLabel = MediaQuery.textScalerOf(context).scale(14);
        // Three column buttons are comfortable at regular sizes. Reflow them
        // rather than squeezing Arabic glyphs into narrow vertical strips.
        final stack = constraints.maxWidth / 3 < 34 + scaledLabel * 4;
        final english = appUsesEnglish(context);
        final items = [
          (
            Icons.image_outlined,
            english ? 'Set as cover' : 'تعيين كغلاف',
            onSetCover,
          ),
          (Icons.share_outlined, english ? 'Share' : 'مشاركة', onShare),
          (Icons.save_outlined, english ? 'Save' : 'حفظ', onSave),
        ];
        final buttons = <Widget>[];
        for (final (icon, label, action) in items) {
          final button = TextButton(
            onPressed: action,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: stack
                ? Row(
                    children: [
                      Icon(icon),
                      const SizedBox(width: 12),
                      Flexible(child: Text(label)),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon),
                      const SizedBox(height: 6),
                      Text(label, textAlign: TextAlign.center),
                    ],
                  ),
          );
          buttons.add(stack ? button : Expanded(child: button));
        }
        return SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: stack
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: buttons,
                )
              : Row(children: buttons),
        );
      },
    ),
  );
}
