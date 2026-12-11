import 'dart:async';

import 'package:animewitcher/core/extensions/providers/witanime_support_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/witanime_report_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../home/presentation/discovery/phone_render.dart';
import '../../../support/witanime_report_journey.dart';

const _title =
    'الحلقة الثانية عشرة من الموسم الثاني: العودة إلى المدينة المنسية عبر الغابة المظلمة';
const _submit = 'إرسال البلاغ';
const _cancel = 'إلغاء';

Future<void> _phone(
  WidgetTester t, {
  Size size = const Size(360, 720),
  double scale = 1,
  String title = 'الحلقة الأولى',
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        witanimeSupportServiceProvider.overrideWithValue(
          ReportServiceFixture(() async => unavailableReport),
        ),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, navigator) => RepaintBoundary(
          key: phoneRegion,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: navigator!,
          ),
        ),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showWitanimeReportDialog(
                context,
                ref,
                title: title,
                targetUrl: reportTarget,
              ),
              child: const Text(openReportText),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await t.tap(find.text(openReportText));
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'a failed report service recovers without discarding the episode draft',
    (t) async {
      var attempts = 0;
      final service = ReportServiceFixture(() async {
        if (++attempts == 1) throw StateError('sensitive transport details');
        return okReport;
      });
      await openReport(t, service, fromEpisodeCard: true);
      await enterWrongEpisode(t);
      await t.tap(find.text(_submit));
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(t.takeException(), isNull);
      expect(find.textContaining('sensitive'), findsNothing);
      expect(find.text(_submit).hitTestable(), findsOneWidget);
      await t.tap(find.text(_submit));
      await t.pumpAndSettle();
      expect(service.submissions.length, 2);
      expect(service.submissions[1], service.submissions[0]);
      expect(service.submissions.last.details, draft);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
  testWidgets(
    'send and cancel in one frame cannot dismiss an unresolved report',
    (t) async {
      final pending = Completer<WitanimeSubmissionResult>();
      await openReport(t, ReportServiceFixture(() => pending.future));
      await t.tap(find.text(_submit));
      await t.tap(find.text(_cancel));
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(find.byType(AlertDialog), findsOneWidget);
      pending.complete(unavailableReport);
      await t.pumpAndSettle();
      expect(find.text(unavailableReport.message), findsOneWidget);
    },
  );
  testWidgets(
    'dismissal followed by a queued submit never sends a cancelled draft',
    (t) async {
      final service = ReportServiceFixture(() async => okReport);
      await openReport(t, service);
      await t.enterText(find.byType(TextField), draft);
      final submit = t.getCenter(find.text(_submit));
      await t.tap(find.text(_cancel));
      await t.tapAt(submit);
      await t.pumpAndSettle();
      expect(service.submissions, isEmpty);
      expect(find.text(openReportText), findsOneWidget);
    },
  );
  testWidgets(
    'pending submission announces what is happening and disables reason controls',
    (t) async {
      final pending = Completer<WitanimeSubmissionResult>();
      await openReport(t, ReportServiceFixture(() => pending.future));
      await t.tap(find.text(_submit));
      await t.pump();
      expect(
        t
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .semanticsLabel,
        'جارٍ إرسال البلاغ',
      );
      expect(
        t
            .widgetList<RadioListTile<WitanimeReportReason>>(
              find.byType(RadioListTile<WitanimeReportReason>),
            )
            .every((tile) => tile.enabled == false),
        isTrue,
      );
      pending.complete(unavailableReport);
      await t.pumpAndSettle();
      await t.tap(find.text('حلقة خاطئة'));
      await t.pump();
      expect(
        t
            .widget<RadioGroup<WitanimeReportReason>>(
              find.byType(RadioGroup<WitanimeReportReason>),
            )
            .groupValue,
        WitanimeReportReason.wrongEpisode,
      );
    },
  );
  testWidgets(
    'revising a rejected form clears feedback for the previous reason',
    (t) async {
      await openReport(t, ReportServiceFixture(() async => unavailableReport));
      await t.tap(find.text(_submit));
      await t.pumpAndSettle();
      expect(find.text(unavailableReport.message), findsOneWidget);
      await t.tap(find.text('حلقة خاطئة'));
      await t.pumpAndSettle();
      expect(find.text(unavailableReport.message), findsNothing);
      await t.tap(find.text(_submit));
      await t.pumpAndSettle();
      expect(find.text(unavailableReport.message), findsOneWidget);
      await t.enterText(find.byType(TextField), draft);
      await t.pump();
      expect(find.text(unavailableReport.message), findsNothing);
    },
  );
  testWidgets(
    'a long episode name leaves all reasons reachable on a short phone',
    (t) async {
      await _phone(t, size: const Size(568, 320), scale: 1.55, title: _title);
      expect(t.takeException(), isNull);
      final reason = find.text('حلقة خاطئة');
      await t.ensureVisible(reason);
      await t.pumpAndSettle();
      expect(reason.hitTestable(), findsOneWidget);
      await t.tap(reason);
      await t.pump();
      expect(
        t
            .widget<RadioGroup<WitanimeReportReason>>(
              find.byType(RadioGroup<WitanimeReportReason>),
            )
            .groupValue,
        WitanimeReportReason.wrongEpisode,
      );
      expect(find.text(_cancel).hitTestable(), findsOneWidget);
      await t.tap(find.text(_cancel));
      await t.pumpAndSettle();
      expect(find.text(openReportText), findsOneWidget);
    },
  );
  testWidgets(
    'failed report feedback is visible without hunting below the fold',
    (t) async {
      await _phone(t, size: const Size(360, 640), scale: 1.35);
      await t.tap(find.text(_submit));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await captureDiscovery(t, 'report-retry');
      final feedback = find.text(unavailableReport.message);
      debugPrint(
        'report failure center=${t.getCenter(feedback)} actions=${t.getRect(find.text(_submit))}',
      );
      expect(feedback.hitTestable(), findsOneWidget);
      expect(find.text(_submit).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'at 200 percent the optional note caption is readable before entry',
    (t) async {
      await _phone(t, size: const Size(320, 680), scale: 2);
      final field = find.byType(TextField);
      await t.ensureVisible(field);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await captureDiscovery(t, 'report-optional');
      final label = find.text('تفاصيل إضافية (اختياري)');
      expect(label, findsOneWidget);
      expect(t.getSize(label).height, greaterThan(45));
      await t.tap(field);
      await t.enterText(field, draft);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field).controller!.text, draft);
      expect(find.text(_cancel).hitTestable(), findsOneWidget);
    },
  );
}
