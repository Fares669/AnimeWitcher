import 'dart:async';

import 'package:animewitcher/features/details/presentation/widgets/animewitcher_report_dialog.dart';
import 'package:animewitcher/shared/widgets/glass_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> openForm(
  WidgetTester tester, {
  required Future<void> Function(String) submit,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showGlassDialog<bool>(
              context: context,
              barrierDismissible: false,
              builder: (_) =>
                  AnimeWitcherReportDialog(title: 'مثال', submit: submit),
            ),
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
