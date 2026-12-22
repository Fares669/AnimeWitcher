import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/features/details/presentation/source_picker.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/source_picker_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _variants = [
  StreamResult(url: 'sub', source: 'PD عربي (عربي مترجم)', quality: '1080p'),
  StreamResult(url: 'dub', source: 'MF دبلجة (عربي مدبلج)', quality: '720p'),
  StreamResult(url: 'en', source: 'EN Prime (English sub)', quality: '1080p'),
  StreamResult(url: 'x', source: 'Other mirror', quality: '720p'),
];
const _title = 'الحلقة ١٥٨: الطريق الطويل إلى مملكة سبيد واللقاء الذي انتظرناه';

class _Picker {
  StreamResult? chosen;
  bool completed = false;

  Future<void> start(
    WidgetTester t, {
    String? title = _title,
    List<StreamResult> options = _variants,
    Future<List<StreamResult>>? pending,
    bool download = false,
    double scale = 1,
    Size size = const Size(390, 844),
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                chosen = await showStreamSourcePicker(
                  context,
                  options,
                  sourcesFuture: pending,
                  forDownload: download,
                  episodeLabel: title,
                );
                completed = true;
              },
              child: const Text('مصادر الحلقة'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('مصادر الحلقة'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }
}

void main() {
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets('C393 source failure does not display raw exception payload', (
    t,
  ) async {
    final gate = Completer<List<StreamResult>>();
    final picker = _Picker();
    await picker.start(t, pending: gate.future, options: const []);
    gate.completeError(
      StateError(
        'Provider returned malformed response at secret-fixture-endpoint',
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('secret-fixture-endpoint'), findsNothing);
    expect(find.text('تعذر تحميل مصادر التشغيل'), findsOneWidget);
    expect(
      t.widget<M3FeedbackPill>(find.byType(M3FeedbackPill)).type,
      ToastType.error,
    );
  });

  testWidgets(
    'C394 failed download source list identifies download and closes explicitly',
    (t) async {
      final gate = Completer<List<StreamResult>>();
      final picker = _Picker();
      await picker.start(
        t,
        pending: gate.future,
        options: const [],
        download: true,
      );
      gate.completeError(StateError('no download list'));
      await t.pumpAndSettle();
      expect(find.text('تعذر تحميل مصادر التنزيل'), findsOneWidget);
      await t.tap(find.text('إغلاق'));
      await t.pumpAndSettle();
      expect(picker.completed, isTrue);
      expect(picker.chosen, isNull);
      expect(find.text('مصادر الحلقة').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('C395 valid empty download list is not mislabeled as playback', (
    t,
  ) async {
    final picker = _Picker();
    await picker.start(t, options: const [], download: true);
    await t.pumpAndSettle();
    expect(find.text('لم يتم العثور على مصادر تنزيل.'), findsOneWidget);
    expect(find.text('لم يتم العثور على مصادر تشغيل.'), findsNothing);
    expect(
      t.widget<M3FeedbackPill>(find.byType(M3FeedbackPill)).type,
      ToastType.info,
    );
  });

  testWidgets(
    'C396 200% Arabic playback picker can scroll beyond a tall title',
    (t) async {
      final picker = _Picker();
      await picker.start(t, size: const Size(320, 420), scale: 2);
      expect(t.takeException(), isNull);
      await t.scrollUntilVisible(find.text('PD عربي'), 110);
      await t.pumpAndSettle();
      expect(find.text('PD عربي').hitTestable(), findsOneWidget);
      await t.tap(find.text('PD عربي'));
      await t.pumpAndSettle();
      expect(picker.chosen, same(_variants[0]));
    },
  );

  testWidgets(
    'C397 short landscape iOS picker can reach another audio language',
    (t) async {
      final picker = _Picker();
      await picker.start(
        t,
        size: const Size(650, 310),
        scale: 2,
        download: true,
      );
      expect(t.takeException(), isNull);
      final english = find.byKey(
        const ValueKey('source-picker-language-english'),
      );
      await t.scrollUntilVisible(english, 80);
      await t.pumpAndSettle();
      expect(english.hitTestable(), findsOneWidget);
      await t.tap(english.hitTestable());
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.text('EN Prime'), 90);
      await t.pumpAndSettle();
      expect(find.text('EN Prime').hitTestable(), findsOneWidget);
      await t.tap(find.text('EN Prime'));
      await t.pumpAndSettle();
      expect(picker.chosen, same(_variants[2]));
    },
  );

  testWidgets(
    'C398 short iOS waiting state lays out before available results',
    (t) async {
      final gate = Completer<List<StreamResult>>();
      final picker = _Picker();
      await picker.start(
        t,
        pending: gate.future,
        options: const [],
        size: const Size(315, 410),
        scale: 2,
      );
      expect(t.takeException(), isNull);
      // The title can fill the short viewport at 200%; make sure its
      // scrollable loading state is reachable before resolving the request.
      final loading = find.byKey(const ValueKey<int>(0));
      await t.scrollUntilVisible(loading, 100);
      expect(
        t.getRect(loading).overlaps(t.getRect(find.byType(CustomScrollView))),
        isTrue,
      );
      gate.complete(_variants);
      await t.pumpAndSettle();
      expect(find.byType(SourcePickerSkeletonGroup), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'C399 empty playback result remains distinct from a network failure',
    (t) async {
      final gate = Completer<List<StreamResult>>();
      final picker = _Picker();
      await picker.start(t, pending: gate.future, options: const []);
      gate.complete([]);
      await t.pumpAndSettle();
      expect(find.text('لم يتم العثور على مصادر تشغيل.'), findsOneWidget);
      expect(find.text('تعذر تحميل مصادر التشغيل'), findsNothing);
    },
  );

  testWidgets(
    'known sources stay selectable while another request is pending',
    (t) async {
      final gate = Completer<List<StreamResult>>();
      final picker = _Picker();
      await picker.start(
        t,
        pending: gate.future,
        options: const [_variantsFirst],
      );
      expect(find.byType(SourcePickerSkeletonGroup), findsNothing);
      expect(find.text('Mirror').hitTestable(), findsOneWidget);
      gate.complete(const [
        StreamResult(url: '2', source: 'New', quality: '720p'),
      ]);
      await t.pumpAndSettle();
      expect(find.text('Mirror'), findsNothing);
      expect(find.text('New').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('scrolling placeholder groups does not skip the first real row', (
    t,
  ) async {
    final gate = Completer<List<StreamResult>>();
    final picker = _Picker();
    await picker.start(
      t,
      title: 'الحلقة ١١',
      pending: gate.future,
      options: const [],
      size: const Size(300, 410),
    );
    final view = find.byType(CustomScrollView);
    await t.drag(view, const Offset(0, -240));
    await t.pump(const Duration(milliseconds: 150));
    final offset = t.state<ScrollableState>(find.byType(Scrollable)).position;
    expect(offset.pixels, greaterThan(0));
    gate.complete(const [
      _variantsFirst,
      StreamResult(url: '2', source: 'Fast', quality: '1080p'),
      StreamResult(url: '3', source: 'Third', quality: '480p'),
    ]);
    await t.pumpAndSettle();
    expect(find.text('1080p').hitTestable(), findsOneWidget);
    expect(find.text('Fast').hitTestable(), findsOneWidget);
    expect(
      t.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
      0,
    );
  });

  testWidgets('C400 closing before pending result does not select a source', (
    t,
  ) async {
    final gate = Completer<List<StreamResult>>();
    final picker = _Picker();
    await picker.start(t, pending: gate.future, options: const []);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    gate.complete(_variants);
    await t.pumpAndSettle();
    expect(picker.completed, isTrue);
    expect(picker.chosen, isNull);
    expect(find.text('PD عربي'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('C401 blank episode label does not hide generic sheet heading', (
    t,
  ) async {
    final picker = _Picker();
    await picker.start(t, title: '  ');
    expect(find.text('اختر المصدر'), findsOneWidget);
  });

  testWidgets(
    'C402 playback source arrow and download indication remain distinct',
    (t) async {
      final picker = _Picker();
      await picker.start(t, options: const [_variantsFirst]);
      expect(find.byIcon(Icons.play_circle_outline), findsOneWidget);
      expect(find.byIcon(Icons.file_download_outlined), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      final download = _Picker();
      await download.start(t, options: const [_variantsFirst], download: true);
      expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);
      expect(find.byIcon(Icons.play_circle_outline), findsNothing);
    },
  );
}

const _variantsFirst = StreamResult(
  url: '1',
  source: 'Mirror',
  quality: '720p',
);
