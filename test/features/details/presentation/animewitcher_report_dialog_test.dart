import 'dart:async';

import 'package:animewitcher/features/details/presentation/widgets/animewitcher_report_dialog.dart';
import 'package:animewitcher/shared/widgets/glass_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> openForm(
  WidgetTester tester, {
  required Future<void> Function(String) submit,
  GlobalKey<NavigatorState>? navigatorKey,
  ValueChanged<bool?>? onResult,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: navigatorKey,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final result = await showGlassDialog<bool>(
                context: context,
                barrierDismissible: false,
                builder: (_) =>
                    AnimeWitcherReportDialog(title: 'مثال', submit: submit),
              );
              onResult?.call(result);
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  const coverLabel = 'شاشة وصلت أثناء إرسال البلاغ';

  Future<void> sendWhileCovered(
    WidgetTester tester,
    GlobalKey<NavigatorState> nav,
  ) async {
    await tester.enterText(
      find.byType(TextField),
      'الصورة المعروضة غير مناسبة',
    );
    await tester.tap(find.text('إرسال البلاغ'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    unawaited(
      nav.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text(coverLabel))),
        ),
      ),
    );
    // The ink spinner behind the cover keeps pumping until it's offstage.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(coverLabel).hitTestable(), findsOneWidget);
  }

  testWidgets(
    'C482 background report success closes only the submitted form and delivers its result',
    (tester) async {
      final pending = Completer<void>();
      final nav = GlobalKey<NavigatorState>();
      final results = <bool?>[];
      await openForm(
        tester,
        submit: (_) => pending.future,
        navigatorKey: nav,
        onResult: results.add,
      );
      await sendWhileCovered(tester, nav);
      pending.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(coverLabel).hitTestable(), findsOneWidget);
      expect(results, [
        true,
      ], reason: 'successful background report returns its actual result');
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text('open').hitTestable(), findsOneWidget);
      expect(
        find.byType(AnimeWitcherReportDialog, skipOffstage: false),
        findsNothing,
      );
    },
  );

  testWidgets(
    'C483 successful native report returns true without covering routes',
    (tester) async {
      final pending = Completer<void>();
      final results = <bool?>[];
      await openForm(
        tester,
        submit: (_) => pending.future,
        onResult: results.add,
      );
      await tester.enterText(
        find.byType(TextField),
        'الصورة المعروضة غير مناسبة',
      );
      await tester.tap(find.text('إرسال البلاغ'));
      await tester.pump();
      expect(results, isEmpty);
      pending.complete();
      await tester.pumpAndSettle();
      expect(results, [true]);
      expect(find.text('open').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'C484 a covered failed report returns to its own editable unsent draft',
    (tester) async {
      final pending = Completer<void>();
      final nav = GlobalKey<NavigatorState>();
      final results = <bool?>[];
      await openForm(
        tester,
        submit: (_) => pending.future,
        navigatorKey: nav,
        onResult: results.add,
      );
      await sendWhileCovered(tester, nav);
      pending.completeError(StateError('fixture request failed'));
      await tester.pumpAndSettle();
      expect(find.text(coverLabel).hitTestable(), findsOneWidget);
      expect(results, isEmpty);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.enabled, isTrue);
      expect(field.controller!.text, 'الصورة المعروضة غير مناسبة');
      expect(find.text('تعذّر إرسال البلاغ. حاول مرة أخرى.'), findsOneWidget);
    },
  );

  testWidgets(
    'C485 a removed native report ignores completion without dismissing the current screen',
    (tester) async {
      final pending = Completer<void>();
      final nav = GlobalKey<NavigatorState>();
      final results = <bool?>[];
      await openForm(
        tester,
        submit: (_) => pending.future,
        navigatorKey: nav,
        onResult: results.add,
      );
      final route = ModalRoute.of<bool>(
        tester.element(find.byType(AnimeWitcherReportDialog)),
      )!;
      await sendWhileCovered(tester, nav);
      nav.currentState!.removeRoute(route);
      await tester.pumpAndSettle();
      pending.complete();
      await tester.pumpAndSettle();
      expect(results, [null]);
      expect(find.text(coverLabel).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'RTL glass form validates, sends only once, and waits for confirmation',
    (tester) async {
      final pending = Completer<void>();
      final sent = <String>[];
      await openForm(
        tester,
        submit: (text) {
          sent.add(text);
          return pending.future;
        },
      );
      expect(find.byType(GlassDialogTheme), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.byType(TextField))),
        TextDirection.rtl,
      );
      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(find.text('إرسال البلاغ'));
      await tester.pump();
      expect(find.text('اكتب وصفًا للمشكلة قبل الإرسال.'), findsOneWidget);
      expect(sent, isEmpty);
      await tester.enterText(find.byType(TextField), '  الصورة خاطئة   ');
      await tester.tap(find.text('إرسال البلاغ'));
      await tester.tap(find.text('إرسال البلاغ'));
      await tester.pump();
      expect(sent, ['الصورة خاطئة']);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'إلغاء'))
            .onPressed,
        isNull,
      );
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byType(AnimeWitcherReportDialog), findsOneWidget);
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.byType(AnimeWitcherReportDialog), findsNothing);
    },
  );

  testWidgets(
    'failure preserves the draft for retry and cancel sends nothing',
    (tester) async {
      final sent = <String>[];
      await openForm(
        tester,
        submit: (text) async {
          sent.add(text);
          if (sent.length == 1) throw StateError('offline');
        },
      );
      await tester.enterText(find.byType(TextField), 'الفصول لا تظهر');
      await tester.tap(find.text('إرسال البلاغ'));
      await tester.pumpAndSettle();
      expect(find.text('تعذّر إرسال البلاغ. حاول مرة أخرى.'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'الفصول لا تظهر',
      );
      await tester.tap(find.text('إرسال البلاغ'));
      await tester.pumpAndSettle();
      expect(sent, ['الفصول لا تظهر', 'الفصول لا تظهر']);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'cancel this');
      await tester.tap(find.text('إلغاء'));
      await tester.pumpAndSettle();
      expect(find.byType(AnimeWitcherReportDialog), findsNothing);
      expect(sent, hasLength(2));
    },
  );
}
