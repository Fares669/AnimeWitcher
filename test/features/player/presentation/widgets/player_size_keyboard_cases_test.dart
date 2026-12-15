import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _size = 'الحجم';
const _zoom = 'تكبير مع ملء الشاشة';
const _stretch = 'تمديد الصورة';
const _back = 'رجوع إلى إعدادات المشغّل';

void main() {
  group('picture size chooser', () {
    testWidgets('P568 Escape after touch and Tab restores the Size row', (
      tester,
    ) async {
      final s = await _SizeChooser.mount(tester);
      await s.openByTouch();
      await s.key(LogicalKeyboardKey.tab);
      expect(s.inPanel, isTrue);
      await s.key(LogicalKeyboardKey.escape);

      expect(find.text(_stretch), findsNothing);
      expect(s.dismissals, 0);
      expect(s.changes, isEmpty);
      final returned = s.focus(_size).hasPrimaryFocus;
      debugPrint(
        'SIZE_P568 keyboard returns to Size=$returned, gear dismissals=${s.dismissals}',
      );
      expect(returned, isTrue);
    });

    testWidgets('P569 confirming the current Zoom does not reapply it', (
      tester,
    ) async {
      final s = await _SizeChooser.mount(tester, active: 1);
      await s.openByTouch();
      for (var i = 0; i < 6 && !s.focus(_zoom).hasPrimaryFocus; i++) {
        await s.key(LogicalKeyboardKey.tab);
      }
      expect(s.focus(_zoom).hasPrimaryFocus, isTrue);
      await s.key(LogicalKeyboardKey.enter);

      expect(find.text(_stretch), findsNothing);
      expect(find.text(_zoom), findsOneWidget);
      expect(s.dismissals, 0);
      debugPrint('SIZE_P569 active Zoom callbacks=${s.changes}');
      expect(s.changes, isEmpty);
    });

    testWidgets(
      'P570 touch-only Back still leaves Size unselected by keyboard',
      (tester) async {
        final s = await _SizeChooser.mount(tester);
        await s.openByTouch();
        await tester.tap(find.bySemanticsLabel(_back));
        await tester.pumpAndSettle();

        expect(find.text(_stretch), findsNothing);
        expect(s.dismissals, 0);
        expect(s.changes, isEmpty);
        final returned = s.focus(_size).hasPrimaryFocus;
        debugPrint('SIZE_P570 touch-only Back focuses Size=$returned');
        expect(returned, isFalse);
      },
    );
  });
}

class _SizeChooser {
  _SizeChooser(this.tester, int active) : active = ValueNotifier(active);
  final WidgetTester tester;
  final ValueNotifier<int> active;
  final changes = <int>[];
  int dismissals = 0;

  static Future<_SizeChooser> mount(
    WidgetTester tester, {
    int active = 0,
  }) async {
    final s = _SizeChooser(tester, active);
    addTearDown(s.active.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: ValueListenableBuilder<int>(
              valueListenable: s.active,
              builder: (context, selection, _) => PlayerSettingsPanel(
                showAnime4k: false,
                anime4kMode: Anime4kMode.off,
                onAnime4kMode: (_) {},
                showResize: true,
                resizeIndex: selection,
                resizeLabels: const ['احتواء الصورة', _zoom, _stretch],
                onResize: (next) {
                  s.changes.add(next);
                  s.active.value = next;
                },
                showSpeed: false,
                speed: 1,
                maxSpeed: 3,
                onSpeed: (_) {},
                onDismiss: () => s.dismissals++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(s.focus('الصورة').hasPrimaryFocus, isTrue);
    return s;
  }

  FocusNode focus(String label) => Focus.of(tester.element(find.text(label)));

  bool get inPanel =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<PlayerSettingsPanel>() !=
      null;

  Future<void> openByTouch() async {
    await tester.tap(find.text(_size));
    await tester.pumpAndSettle();
    expect(find.text(_stretch), findsOneWidget);
  }

  Future<void> key(LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }
}
