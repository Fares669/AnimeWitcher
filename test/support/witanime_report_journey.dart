import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_support_service.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/details/presentation/widgets/witanime_report_dialog.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'memory_storage_service.dart';

const openReportText = 'الإبلاغ عن الحلقة';
const reportTarget = 'https://witanime.site/watch/sample/3';
const draft = 'الترجمة متأخرة في هذه الحلقة';
const okReport = WitanimeSubmissionResult(
  accepted: true,
  requiresBrowserVerification: false,
  message: 'تم استلام البلاغ.',
);
const unavailableReport = WitanimeSubmissionResult(
  accepted: false,
  requiresBrowserVerification: false,
  message: 'تعذّر إرسال البلاغ مؤقتاً.',
);
final verificationReport = WitanimeSubmissionResult(
  accepted: false,
  requiresBrowserVerification: true,
  message: 'أكمل التحقق في الموقع.',
  fallbackUri: Uri.parse(reportTarget),
);

class ReportServiceFixture implements WitanimeSupportService {
  ReportServiceFixture(this.reply);
  final Future<WitanimeSubmissionResult> Function() reply;
  final submissions =
      <({String url, WitanimeReportReason reason, String details})>[];
  @override
  Future<WitanimeSubmissionResult> submitEpisodeReport({
    required String targetUrl,
    required WitanimeReportReason reason,
    String details = '',
  }) async {
    submissions.add((url: targetUrl, reason: reason, details: details));
    return reply();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _QuietNotifications extends NotificationService {
  @override
  void showToast({
    String? title,
    required String message,
    ToastType type = ToastType.info,
    IconData? icon,
    Widget? leading,
    Duration duration = NotificationService.defaultDuration,
    VoidCallback? onAction,
    String? actionLabel,
  }) {}
}

class _LocalStore extends MemoryStorageService {
  @override
  List<Map<String, dynamic>> getWatchHistory() => [];
  @override
  int getPosition(String url) => 0;
  @override
  int getEpisodePosition(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
  @override
  int getEpisodeDuration(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => [];
}

class _Files extends DownloadedFiles {
  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _Details extends DetailsController {
  @override
  DetailsState build(String itemUrl) => const DetailsState();
}

Future<void> openReport(
  WidgetTester t,
  ReportServiceFixture service, {
  Future<bool> Function(Uri)? launch,
  GlobalKey<NavigatorState>? navigator,
  bool fromEpisodeCard = false,
}) async {
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        if (fromEpisodeCard) ...[
          storageServiceProvider.overrideWithValue(_LocalStore()),
          downloadsProvider.overrideWith(_Downloads.new),
          watchHistoryProvider.overrideWith(_History.new),
          downloadedFilesProvider.overrideWith(_Files.new),
          detailsControllerProvider.overrideWith2((_) => _Details()),
        ],
        witanimeSupportServiceProvider.overrideWithValue(service),
        notificationServiceProvider.overrideWithValue(_QuietNotifications()),
      ],
      child: MaterialApp(
        navigatorKey: navigator,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: fromEpisodeCard
              ? Center(
                  child: EpisodeCard(
                    episode: Episode(
                      name: 'رحلة الربيع',
                      url: reportTarget,
                      episode: 3,
                      season: 1,
                    ),
                    parentItem: MultimediaItem(
                      title: 'الموسم الأول',
                      url: 'https://witanime.site/anime/sample',
                      posterUrl: '',
                      provider: WitanimeProvider.id,
                    ),
                  ),
                )
              : Consumer(
                  builder: (context, ref, _) => TextButton(
                    onPressed: () => showWitanimeReportDialog(
                      context,
                      ref,
                      title: 'الحلقة الثالثة',
                      targetUrl: reportTarget,
                      openLink: launch,
                    ),
                    child: const Text(openReportText),
                  ),
                ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await t.tap(
    fromEpisodeCard
        ? find.byTooltip('الإبلاغ عن مشكلة')
        : find.text(openReportText),
  );
  await t.pumpAndSettle();
}

Future<void> enterWrongEpisode(WidgetTester t) async {
  await t.tap(find.text('حلقة خاطئة'));
  await t.enterText(find.byType(TextField), draft);
  FocusManager.instance.primaryFocus?.unfocus();
  await t.pumpAndSettle();
}

/// A real presentation route: retain the reason/draft through a failed submit,
/// retry, then return to the episode's originating route after acceptance.
/// Only transport and notification delivery are replaced.
Future<void> failedReportRetryJourney(WidgetTester t) async {
  var attempts = 0;
  final service = ReportServiceFixture(
    () async => ++attempts == 1 ? unavailableReport : okReport,
  );
  await openReport(t, service, fromEpisodeCard: true);
  await enterWrongEpisode(t);
  await t.ensureVisible(find.text('إرسال البلاغ'));
  await t.tap(find.text('إرسال البلاغ'));
  await t.pumpAndSettle();
  // The transient app toast would already have expired.
  await t.pump(const Duration(seconds: 2));
  expect(find.text(unavailableReport.message), findsOneWidget);
  expect(t.widget<TextField>(find.byType(TextField)).controller!.text, draft);
  expect(service.submissions.single, (
    url: reportTarget,
    reason: WitanimeReportReason.wrongEpisode,
    details: draft,
  ));
  await t.ensureVisible(find.text('إرسال البلاغ'));
  await t.tap(find.text('إرسال البلاغ'));
  await t.pumpAndSettle();
  expect(find.byType(AlertDialog), findsNothing);
  expect(find.byType(EpisodeCard), findsOneWidget);
  expect(find.byTooltip('الإبلاغ عن مشكلة'), findsOneWidget);
  expect(service.submissions.length, 2);
  expect(service.submissions.last, service.submissions.first);
}
