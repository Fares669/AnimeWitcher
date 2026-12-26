import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/batch_download_confirmation.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/debug_shots.dart';
import '../../../../support/test_fonts.dart';

const _surface = ValueKey('batch-confirmation-preview');
const _open = 'Open batch confirmation';
const _first = 'https://files.example.test/ep-01.mp4';
const _second = 'https://files.example.test/ep-02.mp4';
const _long =
    'https://files.example.test/ep-02.mp4?variant=1080&sig=fixture-token';

Future<void> _openDialog(
  WidgetTester tester, {
  required Future<String?> Function(int, bool Function()) resolve,
  required ValueChanged<List<String?>?> onClosed,
  VoidCallback? onProbeClosed,
  int count = 2,
  Locale locale = const Locale('en'),
}) async {
  await tester.pumpWidget(
    ProviderScope(
      child: RepaintBoundary(
        key: _surface,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: locale,
          theme: AppTheme.darkThemeFor(AppThemeStyle.ocean, null),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () async {
                    final ar = locale.languageCode == 'ar';
                    onClosed(
                      await showBatchDownloadConfirmation<String>(
                        context,
                        summary: ar
                            ? 'تنزيل $count حلقة بالترتيب التصاعدي\nالسيرفر: PD — الجودة: 1080'
                            : 'Download $count episodes in order\nServer: PD · Quality: 1080p',
                        episodeLabels: List.generate(
                          count,
                          (i) => ar ? 'الحلقة ${i + 1}' : 'Episode ${i + 1}',
                        ),
                        resolve: resolve,
                        urlOf: (value) => value,
                        onClosed: onProbeClosed,
                      ),
                    );
                  },
                  child: const Text(_open),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text(_open));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'resolves rows, retries only a failed link and returns exact URLs',
    (tester) async {
      final firstPending = Completer<String>();
      final attempts = <int>[];
      List<String?>? accepted;
      await _openDialog(
        tester,
        resolve: (index, _) async {
          attempts.add(index);
          if (index == 0) return firstPending.future;
          return attempts.where((i) => i == 1).length == 1 ? null : _long;
        },
        onClosed: (result) => accepted = result,
      );

      expect(find.text('Extracting link…'), findsOneWidget);
      expect(find.text('Could not extract link'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      expect(accepted, isNull);

      firstPending.complete(_first);
      await tester.pumpAndSettle();
      expect(find.text(_first), findsOneWidget);
      expect(find.text('Download 1 ready'), findsOneWidget);
      await tester.tap(find.byTooltip('Retry'));
      await tester.pumpAndSettle();
      expect(find.text(_long), findsOneWidget);
      expect(attempts, [0, 1, 1]);
      expect(accepted, isNull);

      String? copied;
      var failClipboard = false;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          if (failClipboard) {
            throw PlatformException(code: 'fixture-clipboard-error');
          }
          copied = (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final copy = find.byTooltip('Copy download link').last;
      final notifications = notificationServiceOf(tester.element(copy));
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(copied, _long);
      expect(notifications.toasts.single.type, ToastType.success);
      expect(notifications.toasts.single.message, 'Link copied');
      expect(find.byType(SnackBar), findsNothing);
      notifications.clearToasts();

      failClipboard = true;
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(notifications.toasts.single.type, ToastType.error);
      expect(
        notifications.toasts.single.message,
        'Could not copy the download link',
      );
      notifications.clearToasts();

      await tester.tap(find.text('Download now'));
      await tester.pumpAndSettle();
      expect(accepted, [_first, _long]);
      expect(attempts, [0, 1, 1]);
    },
  );

  for (final closeMethod in ['Cancel', 'barrier', 'removal']) {
    testWidgets(
      'batch $closeMethod retires only its pending links once',
      (tester) async {
        final pending = Completer<String>();
        final activeChecks = <bool Function()>[];
        var closed = false;
        var probeCloses = 0;
        await _openDialog(
          tester,
          count: 10,
          resolve: (index, isOpen) {
            activeChecks.add(isOpen);
            return pending.future;
          },
          onProbeClosed: () {
            probeCloses++;
            expect(activeChecks.every((isOpen) => isOpen()), isFalse);
          },
          onClosed: (result) {
            expect(result, isNull);
            closed = true;
          },
        );
        expect(activeChecks, hasLength(4));
        expect(activeChecks.every((isOpen) => isOpen()), isTrue);
        if (closeMethod == 'barrier') {
          await tester.tapAt(const Offset(5, 5));
        } else if (closeMethod == 'removal') {
          final route = ModalRoute.of(tester.element(find.byType(AlertDialog)))!;
          route.navigator!.removeRoute(route);
        } else {
          await tester.tap(find.text('Cancel'));
        }
        await tester.pumpAndSettle();
        expect(closed, isTrue);
        expect(probeCloses, 1);
        expect(activeChecks.every((isOpen) => isOpen()), isFalse);
        pending.complete(_second);
        await tester.pumpAndSettle();
        expect(activeChecks, hasLength(4));
        expect(probeCloses, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'shows Arabic episode links at phone width and can save the view',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final shots = debugShotDirectory();
      if (shots != null) {
        await tester.runAsync(() async {
          await TestFonts.loadFamily(AppTheme.appFontFamily, [
            for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
              'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
          ]);
          await TestFonts.loadFamily('MaterialIcons', [
            TestFonts.materialFont('MaterialIcons-Regular.otf'),
          ]);
        });
      }
      await _openDialog(
        tester,
        count: 5,
        locale: const Locale('ar'),
        resolve: (index, _) async =>
            'https://files.example.test/ep-0${index + 1}.mp4',
        onClosed: (_) {},
      );

      expect(find.text('روابط التنزيل'), findsOneWidget);
      expect(find.text('الحلقة 1'), findsOneWidget);
      expect(find.text(_first), findsOneWidget);
      final urlText = tester.widget<Text>(find.text(_first));
      expect(urlText.textDirection, TextDirection.ltr);
      expect(tester.takeException(), isNull);

      if (shots != null) {
        await tester.runAsync(() async {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(_surface),
          );
          final shot = await boundary.toImage(pixelRatio: 2);
          try {
            final png = (await shot.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            File('${shots.path}/batch_download_confirmation.png')
                .writeAsBytesSync(png.buffer.asUint8List());
          } finally {
            shot.dispose();
          }
        });
      }

      await tester.scrollUntilVisible(
        find.text('الحلقة 5'),
        90,
        scrollable: find.byType(Scrollable),
      );
      expect(find.text('https://files.example.test/ep-05.mp4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
