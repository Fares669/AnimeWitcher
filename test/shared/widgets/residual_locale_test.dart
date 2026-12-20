import 'package:animewitcher/core/data/models/github_release.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/providers/update_provider.dart';
import 'package:animewitcher/core/utils/anime3rb_verification_copy.dart';
import 'package:animewitcher/core/widgets/update_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:animewitcher/shared/widgets/custom_bottom_nav.dart';
import 'package:animewitcher/shared/widgets/episode_filler_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child, String language) => MaterialApp(
  locale: Locale(language),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  home: child,
);

void main() {
  testWidgets('wide dock News switches both tooltip and spoken label', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    var newsTaps = 0;
    final dock = Scaffold(
      bottomNavigationBar: CustomBottomNavBar(
        currentBranchIndex: TaskbarDestination.home.branchIndex,
        destinations: const [TaskbarDestination.home],
        onTap: (_) {},
        onNews: () => newsTaps++,
      ),
    );
    try {
      await t.pumpWidget(_app(dock, 'ar'));
      expect(find.byTooltip('الأخبار'), findsOneWidget);
      expect(find.bySemanticsLabel('الأخبار'), findsOneWidget);
      await t.pumpWidget(_app(dock, 'en'));
      await t.pumpAndSettle();
      expect(find.byTooltip('News'), findsOneWidget);
      expect(find.bySemanticsLabel('News'), findsOneWidget);
      expect(find.bySemanticsLabel('الأخبار'), findsNothing);
      await t.tap(find.byTooltip('News'));
      expect(newsTaps, 1);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('catalog first-page and paging retry follow the app language', (
    t,
  ) async {
    var retries = 0;
    final firstPage = Scaffold(
      body: CatalogBody(
        topInset: 0,
        itemCount: 0,
        itemBuilder: (_, _) => const SizedBox.shrink(),
        errorMessage: 'Fixture catalog error',
        onRetry: () async {
          retries++;
        },
      ),
    );
    await t.pumpWidget(_app(firstPage, 'en'));
    expect(find.text('Fixture catalog error'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(retries, 1);
    await t.pumpWidget(_app(firstPage, 'ar'));
    await t.pumpAndSettle();
    expect(find.text('إعادة المحاولة'), findsOneWidget);

    final paging = Scaffold(
      body: CatalogBody(
        topInset: 0,
        itemCount: 1,
        itemBuilder: (_, _) => const SizedBox.shrink(),
        footer: CatalogFooter.retry,
        onRetry: () async {
          retries++;
        },
      ),
    );
    await t.pumpWidget(_app(paging, 'en'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Retry'), findsOneWidget);
    await t.tap(find.byTooltip('Retry'));
    expect(retries, 2);
    await t.pumpWidget(_app(paging, 'ar'));
    await t.pumpAndSettle();
    expect(find.byTooltip('إعادة المحاولة'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('shared episode filler badge respects a live locale change', (
    t,
  ) async {
    final scaffold = Scaffold(body: Center(child: buildEpisodeFillerBadge()));
    await t.pumpWidget(_app(scaffold, 'ar'));
    expect(find.text('فلر'), findsOneWidget);
    await t.pumpWidget(_app(scaffold, 'en'));
    await t.pumpAndSettle();
    expect(find.text('Filler'), findsOneWidget);
    expect(find.text('فلر'), findsNothing);
  });

  testWidgets('mocked update outcomes translate without invoking the updater', (
    t,
  ) async {
    final release = GithubRelease(
      tagName: 'v0.0.0-fixture',
      htmlUrl: 'https://updates.example.invalid',
      body: 'ملاحظات الإصدار كما وردت',
      assets: const [],
      prerelease: false,
    );
    Widget render(UpdateState state, String language) => ProviderScope(
      key: ObjectKey(state),
      overrides: [updateControllerProvider.overrideWithBuild((_, _) => state)],
      child: _app(UpdateDialog(release: release), language),
    );
    final cases = <UpdateFailure, String>{
      UpdateFailure.checkFailed: 'Could not check for updates.',
      UpdateFailure.installPermissionDenied: 'Installation permission denied.',
      UpdateFailure.installFailed: 'Could not open the installer.',
      UpdateFailure.assetUnavailable:
          'No update file is available for this device.',
      UpdateFailure.downloadFailed: 'Could not download the update.',
    };
    for (final (failure, english) in cases.entries.map(
      (e) => (e.key, e.value),
    )) {
      final fake = UpdateError('رسالة الخطأ الأصلية', failure: failure);
      await t.pumpWidget(render(fake, 'en'));
      await t.pumpAndSettle();
      expect(find.textContaining(english), findsOneWidget);
      expect(find.textContaining(fake.message), findsNothing);
      await t.pumpWidget(render(fake, 'ar'));
      await t.pumpAndSettle();
      expect(find.textContaining(fake.message), findsOneWidget);
      expect(find.textContaining(english), findsNothing);
    }
    await t.pumpWidget(render(UpdateInitial(), 'en'));
    await t.pumpAndSettle();
    expect(find.text('ملاحظات الإصدار كما وردت'), findsOneWidget);
    expect(find.text('Update now'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('verification copy resolves both host panels without a WebView', (
    t,
  ) async {
    final scaffold = Scaffold(
      body: Builder(
        builder: (context) {
          final site = anime3rbVerificationCopy(
            context,
            Anime3rbVerificationSection.site,
          );
          final player = anime3rbVerificationCopy(
            context,
            Anime3rbVerificationSection.player,
          );
          return Column(
            children: [
              Text(site.title),
              Text(site.subtitle),
              Text(player.title),
              Text(player.subtitle),
              const SizedBox(height: 8),
              IconButton(
                tooltip: site.reload,
                onPressed: () {},
                icon: const Icon(Icons.refresh),
              ),
              IconButton(
                tooltip: player.close,
                onPressed: () {},
                icon: const Icon(Icons.close),
              ),
            ],
          );
        },
      ),
    );
    await t.pumpWidget(_app(scaffold, 'en'));
    expect(find.text('Verify Anime3rb'), findsOneWidget);
    expect(find.text('Verify Vid3rb'), findsOneWidget);
    expect(
      find.text('Complete verification to load playback and download servers.'),
      findsOneWidget,
    );
    expect(find.byTooltip('Reload'), findsOneWidget);
    expect(find.byTooltip('Close'), findsOneWidget);
    await t.pumpWidget(_app(scaffold, 'ar'));
    await t.pumpAndSettle();
    expect(find.text('التحقق من Anime3rb'), findsOneWidget);
    expect(find.text('التحقق من مشغّل Vid3rb'), findsOneWidget);
    expect(find.byTooltip('إعادة التحميل'), findsOneWidget);
    expect(find.byTooltip('إغلاق'), findsOneWidget);
    expect(
      anime3rbVerificationCopy(null, Anime3rbVerificationSection.site).title,
      'التحقق من Anime3rb',
    );
  });
}
