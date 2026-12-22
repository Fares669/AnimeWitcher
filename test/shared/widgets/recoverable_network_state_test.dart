import 'dart:async';

import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/recoverable_network_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const family = 'Readex Pro';
  setUpAll(() async {
    final font = FontLoader(family);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double scale = 1,
    bool offline = false,
    VoidCallback? downloads,
    required Future<void> Function() retry,
  }) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(fontFamily: family),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: RecoverableNetworkState(
            onRetry: retry,
            isOffline: offline,
            onOpenDownloads: downloads,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a failed source does not diagnose no internet; RTL actions work',
    (tester) async {
      var retries = 0;
      var downloads = 0;
      await open(
        tester,
        retry: () async {
          retries++;
        },
        downloads: () {
          downloads++;
        },
      );

      final context = tester.element(find.byType(RecoverableNetworkState));
      expect(Directionality.of(context), TextDirection.rtl);
      expect(
        find.descendant(
          of: find.byType(M3FeedbackPill),
          matching: find.text('تعذّر تحميل المحتوى'),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.sync_problem_rounded), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsNothing);
      expect(find.textContaining('اتصال'), findsNothing);
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      expect(
        position.maxScrollExtent,
        0,
        reason: 'short content must not add bottom-only padding scroll',
      );

      await tester.tap(find.text('إعادة المحاولة'));
      await tester.pump();
      expect(retries, 1);
      await tester.tap(find.text('التنزيلات'));
      await tester.pump();
      expect(downloads, 1);
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, 420),
      );
      await tester.pumpAndSettle();
      expect(retries, 2);
    },
  );

  testWidgets(
    'explicit offline state stays actionable without an unavailable Downloads route',
    (tester) async {
      await open(tester, retry: () async {}, offline: true);
      expect(find.text('تعذر الاتصال بالإنترنت'), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.textContaining('التنزيلات'), findsNothing);
      expect(find.text('إعادة المحاولة').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('Retry and pull-to-refresh never re-enter a held request', (
    tester,
  ) async {
    var retries = 0;
    final held = Completer<void>();
    await open(
      tester,
      retry: () {
        retries++;
        return held.future;
      },
    );
    final retry = find.text('إعادة المحاولة');
    await tester.tap(retry);
    await tester.pump();
    await tester.tap(retry);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, 420));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(retries, 1);
    final disabledButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'إعادة المحاولة'),
    );
    expect(disabledButton.onPressed, isNull);

    held.complete();
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retries, 2);
  });

  for (final size in [const Size(320, 568), const Size(568, 260)]) {
    testWidgets(
      'both actions stay reachable at ${size.width}×${size.height} with large Arabic text',
      (tester) async {
        var downloads = 0;
        var retries = 0;
        await open(
          tester,
          size: size,
          scale: 2,
          retry: () async {
            retries++;
          },
          downloads: () {
            downloads++;
          },
        );
        for (final text in ['إعادة المحاولة', 'التنزيلات']) {
          final target = find.text(text);
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          expect(target.hitTestable(), findsOneWidget);
          await tester.tap(target);
          await tester.pumpAndSettle();
        }
        expect(downloads, 1);
        expect(retries, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
