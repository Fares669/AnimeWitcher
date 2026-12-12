import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/library_lists.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

const _shelves = ['المفضلة 42', 'تمت قراءتها 9', 'أرغب بقراءتها 18'];
const _favoriteKey = ValueKey<String>('library-list-tab-favorite');
const _completedKey = ValueKey<String>('library-list-tab-completed');

Future<void> _open(
  WidgetTester tester, {
  required double scale,
  required ValueChanged<int> onTap,
}) async {
  tester.view.physicalSize = const Size(320, 560);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: AppTheme.createLightTheme(null),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: DefaultTabController(
        length: _shelves.length,
        child: Builder(
          builder: (context) => Scaffold(
            appBar: AppBar(
              bottom: libraryPhoneTabStrip(
                context,
                controller: DefaultTabController.of(context),
                shelves: [
                  (key: 'favorite', label: _shelves[0]),
                  (key: 'completed', label: _shelves[1]),
                  (key: 'planned', label: _shelves[2]),
                ],
                onTap: onTap,
              ),
            ),
            body: const TabBarView(
              children: [
                Center(child: Text('الأول')),
                Center(child: Text('الثاني')),
                Center(child: Text('الثالث')),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final favorites = find.byKey(_favoriteKey);
  final completed = find.byKey(_completedKey);
  final favoriteLabel = find.text(_shelves[0]);

  testWidgets('Library shelf text: Arabic label line fits at 320 percent', (
    t,
  ) async {
    final chosen = <int>[];
    await _open(t, scale: 3.2, onTap: chosen.add);
    expect(Directionality.of(t.element(favoriteLabel)), TextDirection.rtl);
    final line = t.renderObject<RenderParagraph>(favoriteLabel);
    final requested = line.getMaxIntrinsicHeight(line.size.width);
    final fitted = line.size.height;
    debugPrint(
      'LIBRARY_SHELF_LABEL scale=3.2 line=$fitted intrinsic=$requested',
    );
    expect(chosen, isEmpty);
    expect(line.didExceedMaxLines, isFalse);
    expect(fitted + .01, greaterThanOrEqualTo(requested));
    final tapRegion = find
        .ancestor(of: favorites, matching: find.byType(InkWell))
        .first;
    expect(t.getSize(tapRegion).height, greaterThanOrEqualTo(48));
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Library shelf text: normal text keeps the original strip and touch selection',
    (t) async {
      final chosen = <int>[];
      await _open(t, scale: 1, onTap: chosen.add);
      final bottom = t.widget<AppBar>(find.byType(AppBar)).bottom!;
      expect(bottom.preferredSize.height, 46);
      await t.ensureVisible(completed);
      await t.pumpAndSettle();
      await t.tap(completed.hitTestable());
      await t.pumpAndSettle();
      expect(chosen, [1]);
      expect(find.text('الثاني'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Library shelf text: keyboard can still switch shelves with large text',
    (t) async {
      final chosen = <int>[];
      await _open(t, scale: 3.2, onTap: chosen.add);
      bool focused() {
        final context = FocusManager.instance.primaryFocus?.context;
        final ink = context?.findAncestorWidgetOfExactType<InkWell>();
        return ink != null &&
            find
                .ancestor(of: completed, matching: find.byType(InkWell))
                .evaluate()
                .any((element) => identical(element.widget, ink));
      }

      for (var i = 0; i < 8 && !focused(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
      }
      expect(focused(), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(chosen, [1]);
      expect(find.text('الثاني'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
