import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/source_picker.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _open(
  WidgetTester tester, {
  required ValueNotifier<Locale> locale,
  required bool forDownload,
  List<StreamResult> sources = const [],
  Future<List<StreamResult>>? pending,
  ValueChanged<StreamResult?>? onPicked,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ValueListenableBuilder<Locale>(
      valueListenable: locale,
      builder: (context, language, _) => MaterialApp(
        locale: language,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                final selected = await showStreamSourcePicker(
                  context,
                  sources,
                  sourcesFuture: pending,
                  forDownload: forDownload,
                );
                onPicked?.call(selected);
              },
              child: const Text('OPEN'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('OPEN'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('source picker switches locale while preserving typed sources', (
    tester,
  ) async {
    final locale = ValueNotifier(const Locale('ar'));
    addTearDown(locale.dispose);
    final arabicSub = StreamResult(
      url: 'https://fixture.invalid/sub',
      source: 'مزود أصلي (عربي مترجم)',
    );
    final arabicDub = StreamResult(
      url: 'https://fixture.invalid/dub',
      source: 'مزود ثان (عربي مدبلج)',
      quality: 'HD',
    );
    final englishDub = StreamResult(
      url: 'https://fixture.invalid/en',
      source: 'Original English server (English dub)',
      quality: 'FHD',
    );
    StreamResult? chosen;
    await _open(
      tester,
      locale: locale,
      forDownload: false,
      sources: [arabicSub, arabicDub, englishDub],
      onPicked: (value) => chosen = value,
    );
    expect(find.text('اختر المصدر'), findsOneWidget);
    expect(find.text('العربية'), findsOneWidget);
    expect(find.text('غير معروف'), findsOneWidget);

    locale.value = const Locale('en');
    await tester.pumpAndSettle();
    for (final label in [
      'Choose a source',
      'Arabic',
      'English',
      'Subtitled',
      'Dubbed',
      'Unknown quality',
      'مزود أصلي',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(find.text('1080p'), findsOneWidget);
    await tester.tap(find.text('Original English server'));
    await tester.pumpAndSettle();
    expect(chosen, same(englishDub));
    expect(tester.takeException(), isNull);
  });

  for (final download in [true, false]) {
    testWidgets('localizes a failed source request for download=$download', (
      tester,
    ) async {
      final locale = ValueNotifier(const Locale('en'));
      addTearDown(locale.dispose);
      final pending = Completer<List<StreamResult>>();
      await _open(
        tester,
        locale: locale,
        forDownload: download,
        pending: pending.future,
      );
      pending.completeError(
        StateError('fixture excludes upstream diagnostics'),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          download
              ? 'Could not load download sources'
              : 'Could not load playback sources',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('fixture excludes'), findsNothing);
      locale.value = const Locale('ar');
      await tester.pumpAndSettle();
      expect(
        find.text(
          download ? 'تعذر تحميل مصادر التنزيل' : 'تعذر تحميل مصادر التشغيل',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
