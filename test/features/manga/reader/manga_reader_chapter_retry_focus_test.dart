import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_chapter_transition_page.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _output = String.fromEnvironment('READER_RETRY_TEST_OUTPUT');
const _chapter = MangaChapter(
  id: 'fixture-12',
  mangaId: 'fixture',
  url: '',
  name: 'الفصل 12: البداية',
);
const _next = MangaChapter(
  id: 'fixture-13',
  mangaId: 'fixture',
  url: '',
  name: 'الفصل 13: الوادي',
);
const _newNext = MangaChapter(
  id: 'fixture-14',
  mangaId: 'fixture',
  url: '',
  name: 'الفصل 14: النهر',
);
const _readyInk = 'الفصل التالي';
const _retryInk = 'تعذر التحميل. إعادة المحاولة';
const _pendingLabel = 'جارٍ تحميل الفصل التالي: الفصل 13: الوادي';
const _retryLabel = 'إعادة محاولة تحميل الفصل التالي: الفصل 13: الوادي';
final _action = find.byKey(
  const ValueKey<String>('manga-reader-next-chapter-transition'),
);

class _Fixture {
  final previous = FocusNode(debugLabel: 'Previous fixture control');
  final next = FocusNode(debugLabel: 'Following fixture control');
  final boundary = GlobalKey();
  final state = ValueNotifier((
    handoff: MangaReaderChapterHandoffState.ready,
    target: _next,
  ));
  int requests = 0;
  int outsideCalls = 0;

  Future<void> mount(WidgetTester tester, {required bool compact}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = compact
        ? const Size(320, 540)
        : const Size(720, 460);
    addTearDown(tester.view.reset);
    addTearDown(previous.dispose);
    addTearDown(next.dispose);
    addTearDown(state.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: compact
            ? AppTheme.createDarkTheme(null)
            : AppTheme.createLightTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(compact ? 2 : 1)),
          child: child!,
        ),
        home: Scaffold(
          body: RepaintBoundary(
            key: boundary,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  TextButton(
                    focusNode: previous,
                    onPressed: () => outsideCalls++,
                    child: const Text('الزر السابق'),
                  ),
                  ValueListenableBuilder(
                    valueListenable: state,
                    builder: (context, value, _) => MangaReaderChapterDivider(
                      currentChapter: _chapter,
                      nextChapter: value.target,
                      mangaName: 'حكاية تجريبية',
                      handoff: value.handoff,
                      onContinue:
                          value.handoff ==
                              MangaReaderChapterHandoffState.loading
                          ? null
                          : () {
                              requests++;
                              state.value = (
                                handoff: MangaReaderChapterHandoffState.loading,
                                target: value.target,
                              );
                            },
                    ),
                  ),
                  TextButton(
                    focusNode: next,
                    onPressed: () => outsideCalls++,
                    child: const Text('الزر التالي'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  bool actionFocused(WidgetTester tester, String visibleText) =>
      Focus.of(tester.element(find.text(visibleText))).hasPrimaryFocus;

  Future<void> focusNextChapter(WidgetTester tester) async {
    previous.requestFocus();
    await tester.pump();
    await _key(tester, LogicalKeyboardKey.tab);
    expect(actionFocused(tester, _readyInk), isTrue);
  }

  Future<void> fail(WidgetTester tester, {MangaChapter? target}) async {
    state.value = (
      handoff: MangaReaderChapterHandoffState.failed,
      target: target ?? state.value.target,
    );
    await tester.pumpAndSettle();
  }

  Future<void> capture(String name) async {
    if (_output.isEmpty) return;
    final surface =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await surface.toImage(pixelRatio: 2);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_output/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  }
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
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

  for (final compact in [true, false]) {
    final view = compact ? 'compact' : 'wide';
    testWidgets(
      'R10K-060 $view keyboard can retry precisely the failed next chapter',
      (tester) async {
        final fixture = _Fixture();
        await fixture.mount(tester, compact: compact);
        await fixture.focusNextChapter(tester);
        await _key(tester, LogicalKeyboardKey.enter);
        expect(fixture.requests, 1);
        expect(find.bySemanticsLabel(_pendingLabel), findsOneWidget);
        expect(_action, findsNothing);
        await tester.runAsync(() => fixture.capture('pending-$view'));

        await fixture.fail(tester);
        expect(find.bySemanticsLabel(_retryLabel), findsOneWidget);
        expect(_action.hitTestable(), findsOneWidget);
        final owned = fixture.actionFocused(tester, _retryInk);
        await tester.runAsync(() => fixture.capture('failed-$view'));
        await _key(tester, LogicalKeyboardKey.enter);
        debugPrint(
          'reader_chapter_retry $view focused=$owned '
          'requests=${fixture.requests} outside=${fixture.outsideCalls}',
        );
        expect(
          (owned, fixture.requests, fixture.outsideCalls),
          (true, 2, 0),
          reason: 'READER_NEXT_CHAPTER_RETRY_KEYBOARD_HANDOFF',
        );
        expect(find.bySemanticsLabel(_pendingLabel), findsOneWidget);
        await _key(tester, LogicalKeyboardKey.enter);
        expect(fixture.requests, 2, reason: 'the pending state cannot retry');
        expect(fixture.outsideCalls, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Chapter retry control: no focus steal on automatic loading', (
    tester,
  ) async {
    final fixture = _Fixture();
    await fixture.mount(tester, compact: true);
    fixture.next.requestFocus();
    await tester.pump();
    fixture.state.value = (
      handoff: MangaReaderChapterHandoffState.loading,
      target: _next,
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(_pendingLabel), findsOneWidget);
    expect(fixture.next.hasPrimaryFocus, isTrue);
    await fixture.fail(tester);
    expect(fixture.next.hasPrimaryFocus, isTrue);
    expect(fixture.requests, 0);
    await tester.runAsync(() => fixture.capture('automatic-control'));
    await tester.tap(_action);
    await tester.pumpAndSettle();
    expect(fixture.requests, 1);
  });

  testWidgets(
    'Chapter retry control: moving away keeps focus and permits re-entry',
    (tester) async {
      final fixture = _Fixture();
      await fixture.mount(tester, compact: false);
      await fixture.focusNextChapter(tester);
      await _key(tester, LogicalKeyboardKey.enter);
      await _key(tester, LogicalKeyboardKey.tab);
      expect(fixture.next.hasPrimaryFocus, isTrue);
      await fixture.fail(tester);
      expect(fixture.next.hasPrimaryFocus, isTrue);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await _key(tester, LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(fixture.actionFocused(tester, _retryInk), isTrue);
      await _key(tester, LogicalKeyboardKey.enter);
      expect(fixture.requests, 2);
      expect(fixture.outsideCalls, 0);
    },
  );

  testWidgets(
    'Chapter retry control: a different target must not inherit focus',
    (tester) async {
      final fixture = _Fixture();
      await fixture.mount(tester, compact: false);
      await fixture.focusNextChapter(tester);
      await _key(tester, LogicalKeyboardKey.enter);
      await fixture.fail(tester, target: _newNext);
      expect(fixture.actionFocused(tester, _retryInk), isFalse);
      expect(
        find.bySemanticsLabel(
          'إعادة محاولة تحميل الفصل التالي: الفصل 14: النهر',
        ),
        findsOneWidget,
      );
      expect(fixture.requests, 1);
    },
  );
}
