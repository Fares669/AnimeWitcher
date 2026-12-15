import 'dart:async';

import 'package:animewitcher/core/extensions/providers/witanime_support_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/witanime_report_journey.dart';

void main() {
  testWidgets(
    'C129 repeated submit before the next build sends only one report',
    (t) async {
      final p = Completer<WitanimeSubmissionResult>();
      final service = ReportServiceFixture(() => p.future);
      await openReport(t, service);
      final button = find.text('إرسال البلاغ');
      await t.tap(button);
      await t.tap(button);
      await t.pump();
      expect(service.submissions.length, 1);
      p.complete(okReport);
      await t.pumpAndSettle();
    },
  );
  testWidgets(
    'C130 back does not dismiss a report while its request is unresolved',
    (t) async {
      final nav = GlobalKey<NavigatorState>();
      final p = Completer<WitanimeSubmissionResult>();
      await openReport(t, ReportServiceFixture(() => p.future), navigator: nav);
      await t.tap(find.text('إرسال البلاغ'));
      await t.pump();
      await nav.currentState!.maybePop();
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.byType(AlertDialog), findsOneWidget);
      p.complete(okReport);
      await t.pumpAndSettle();
      expect(find.text(openReportText), findsOneWidget);
    },
  );
  testWidgets(
    'C131 failed browser opening leaves the reason and draft available for retry',
    (t) async {
      final urls = <Uri>[];
      var attempts = 0;
      final service = ReportServiceFixture(
        () async => ++attempts == 1 ? verificationReport : okReport,
      );
      await openReport(
        t,
        service,
        launch: (uri) async {
          urls.add(uri);
          return false;
        },
      );
      await enterWrongEpisode(t);
      await t.tap(find.text('إرسال البلاغ'));
      await t.pumpAndSettle();
      expect(urls, [Uri.parse(reportTarget)]);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        draft,
      );
      await t.tap(find.text('إرسال البلاغ'));
      await t.pumpAndSettle();
      expect(service.submissions[1], service.submissions[0]);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
  testWidgets(
    'C132 missing platform browser recovers from a thrown launcher and re-enables cancel',
    (t) async {
      await openReport(
        t,
        ReportServiceFixture(() async => verificationReport),
        launch: (_) async => throw MissingPluginException('browser missing'),
      );
      await t.tap(find.text('إرسال البلاغ'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(t.takeException(), isNull);
      expect(find.text('تعذر فتح موقع Witanime.'), findsOneWidget);
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
  testWidgets(
    'a delayed accepted response never pops a different route above its dialog',
    (t) async {
      final nav = GlobalKey<NavigatorState>();
      final p = Completer<WitanimeSubmissionResult>();
      await openReport(t, ReportServiceFixture(() => p.future), navigator: nav);
      await t.tap(find.text('إرسال البلاغ'));
      await t.pump();
      unawaited(
        nav.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('إشعار مختلف')),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      p.complete(okReport);
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      await t.pump(const Duration(milliseconds: 450));
      final coveringPage = find.text('إشعار مختلف');
      expect(coveringPage, findsOneWidget);
      expect(ModalRoute.of(t.element(coveringPage))!.isCurrent, isTrue);
      nav.currentState!.pop();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(openReportText), findsOneWidget);
    },
  );
  testWidgets(
    'C133 covered report never steals focus by launching an external browser',
    (t) async {
      final nav = GlobalKey<NavigatorState>();
      final reply = Completer<WitanimeSubmissionResult>();
      final opened = <Uri>[];
      await openReport(
        t,
        ReportServiceFixture(() => reply.future),
        navigator: nav,
        launch: (uri) async {
          opened.add(uri);
          return true;
        },
      );
      await t.tap(find.text('إرسال البلاغ'));
      await t.pump();
      unawaited(
        nav.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('إشعار مختلف')),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      reply.complete(verificationReport);
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(opened, isEmpty);
      expect(find.text('إشعار مختلف'), findsOneWidget);
      nav.currentState!.pop();
      await t.pumpAndSettle();
      expect(find.text(verificationReport.message), findsOneWidget);
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(find.text(openReportText), findsOneWidget);
    },
  );
  testWidgets(
    'C134 real report route shows persistent failure and commits the same draft on retry',
    failedReportRetryJourney,
  );
}
