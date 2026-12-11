import 'dart:async';

import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _quality = 'الجودة';
const _size = 'الحجم';
const _back = 'رجوع إلى إعدادات المشغّل';

void main() {
  testWidgets('979 keyboard quality opener moves focus to the submenu Back', (
    tester,
  ) async {
    final session = await _mount(tester);
    await session.open(_quality);
    expect(session.backFocus().hasPrimaryFocus, isTrue);
    expect(find.text('Source 0'), findsOneWidget);
  });

  testWidgets('980 Escape returns to quality trigger without closing gear', (
    tester,
  ) async {
    final session = await _mount(tester);
    await session.open(_quality);
    await session.key(LogicalKeyboardKey.escape);
    expect(find.text('Source 0'), findsNothing);
    expect(session.controlFocus(_quality).hasPrimaryFocus, isTrue);
    expect(session.outerEscapes, 0);
  });

  testWidgets('981 keyboard source selection dispatches once and restores focus', (
    tester,
  ) async {
    final session = await _mount(tester);
    await session.open(_quality);
    session.controlFocus('Source 2').requestFocus();
    await tester.pump();
    await session.key(LogicalKeyboardKey.enter);
    expect(session.sources, [2]);
    expect(session.controlFocus(_quality).hasPrimaryFocus, isTrue);
  });

  testWidgets('982 keyboard size selection preserves the chosen viewport mode', (
    tester,
  ) async {
    final session = await _mount(tester);
    await session.open(_size);
    session.controlFocus('Zoom display').requestFocus();
    await tester.pump();
    await session.key(LogicalKeyboardKey.enter);
    expect(session.sizes, [1]);
    expect(find.text('Zoom display'), findsOneWidget);
    expect(session.controlFocus(_size).hasPrimaryFocus, isTrue);
  });

  testWidgets('983 quality context replacement does not strand keyboard focus', (
    tester,
  ) async {
    final pending = Completer<List<PlayerPanelChoice>>();
    final session = await _mount(tester, resolve: (_, _) => pending.future);
    await session.open(_quality, spin: true);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    session.episode.value++;
    await tester.pumpAndSettle();
    pending.complete([PlayerPanelChoice(label: 'stale-only', selected: false, onTap: () {})]);
    await tester.pumpAndSettle();
    expect(find.text('stale-only'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(session.controlFocus(_quality).hasPrimaryFocus, isTrue);
  });

  testWidgets('984 keyboard Retry keeps focus while a new lookup is pending', (
    tester,
  ) async {
    final pending = Completer<List<PlayerPanelChoice>>();
    final session = await _mount(
      tester,
      resolve: (attempt, _) => attempt == 1
          ? Future<List<PlayerPanelChoice>>.error(StateError('fixture failure'))
          : pending.future,
    );
    await session.open(_quality);
    final retry = find.byType(TextButton);
    final inPanel = find.descendant(
      of: find.byType(PlayerSettingsPanel),
      matching: retry,
    );
    expect(inPanel, findsOneWidget);
    Focus.of(tester.element(find.descendant(
      of: inPanel,
      matching: find.byType(Text),
    ).first)).requestFocus();
    await tester.pump();
    await session.key(LogicalKeyboardKey.enter, spin: true);
    expect(session.fetches, 2);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(session.backFocus().hasPrimaryFocus, isTrue);
    pending.complete(session.options());
    await tester.pumpAndSettle();
    expect(find.text('Source 0'), findsOneWidget);
  });

  testWidgets('985 Tab navigation stays in the opened settings scope', (
    tester,
  ) async {
    final session = await _mount(tester);
    session.controlFocus(_quality).requestFocus();
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await session.key(LogicalKeyboardKey.tab);
      expect(session.outside.hasPrimaryFocus, isFalse);
    }
    expect(find.text(_quality), findsOneWidget);
    expect(session.fetches, 0);
  });

  testWidgets('986 long quality list scrolls to the focused choice before use', (
    tester,
  ) async {
    final session = await _mount(tester, count: 32);
    await session.open(_quality);
    final first = session.controlFocus('Source 0');
    final last = session.controlFocus('Source 31');
    first.requestFocus();
    await tester.pumpAndSettle();
    for (var i = 0; i < 35 && !last.hasPrimaryFocus; i++) {
      await session.key(LogicalKeyboardKey.tab);
    }
    expect(last.hasPrimaryFocus, isTrue);
    expect(find.text('Source 31').hitTestable(), findsOneWidget);
    expect(session.sources, isEmpty);
    await session.key(LogicalKeyboardKey.enter);
    expect(session.sources, [31]);
  });

  testWidgets('987 Escape on main gear still reaches the player route', (
    tester,
  ) async {
    final session = await _mount(tester);
    session.controlFocus(_quality).requestFocus();
    await tester.pump();
    await session.key(LogicalKeyboardKey.escape);
    expect(session.outerEscapes, 1);
    expect(session.fetches, 0);
  });

  testWidgets('988 the keyboard Back action returns to its size trigger', (
    tester,
  ) async {
    final session = await _mount(tester);
    await session.open(_size);
    session.backFocus().requestFocus();
    await tester.pump();
    await session.key(LogicalKeyboardKey.enter);
    expect(find.text('Zoom display'), findsNothing);
    expect(session.controlFocus(_size).hasPrimaryFocus, isTrue);
    expect(session.sizes, isEmpty);
  });
}

typedef _SourceResolver = Future<List<PlayerPanelChoice>> Function(
  int attempt,
  _Session state,
);

class _Session {
  _Session(this.tester, this.count, this.resolve);

  final WidgetTester tester;
  final int count;
  final _SourceResolver? resolve;
  final outside = FocusNode(debugLabel: 'outside-fixture');
  final episode = ValueNotifier(1);
  final size = ValueNotifier(0);
  final sources = <int>[];
  final sizes = <int>[];
  var outerEscapes = 0;
  var fetches = 0;

  List<PlayerPanelChoice> options() => [
    for (var i = 0; i < count; i++)
      PlayerPanelChoice(
        label: 'Source $i',
        selected: i == 0,
        onTap: () => sources.add(i),
      ),
  ];

  Future<List<PlayerPanelChoice>> load() {
    fetches++;
    return resolve?.call(fetches, this) ?? Future.value(options());
  }

  FocusNode controlFocus(String label) =>
      Focus.of(tester.element(find.text(label)));

  FocusNode backFocus() => Focus.of(tester.element(find.descendant(
    of: find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.label == _back,
    ),
    matching: find.byType(Text),
  ).first));

  Future<void> key(LogicalKeyboardKey key, {bool spin = false}) async {
    await tester.sendKeyEvent(key);
    if (spin) {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    } else {
      await tester.pumpAndSettle();
    }
  }

  Future<void> open(String label, {bool spin = false}) async {
    controlFocus(label).requestFocus();
    await tester.pumpAndSettle();
    await key(LogicalKeyboardKey.enter, spin: spin);
  }
}

Future<_Session> _mount(
  WidgetTester tester, {
  int count = 4,
  _SourceResolver? resolve,
}) async {
  final session = _Session(tester, count, resolve);
  addTearDown(session.outside.dispose);
  addTearDown(session.episode.dispose);
  addTearDown(session.size.dispose);
  await tester.pumpWidget(MaterialApp(
    locale: const Locale('ar'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Focus(
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            session.outerEscapes++;
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Align(
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListenableBuilder(
                listenable: Listenable.merge([session.episode, session.size]),
                builder: (_, _) => PlayerSettingsPanel(
                  showAnime4k: false,
                  anime4kMode: Anime4kMode.off,
                  onAnime4kMode: (_) {},
                  showResize: true,
                  resizeIndex: session.size.value,
                  resizeLabels: const ['Fit display', 'Zoom display'],
                  onResize: (value) {
                    session.sizes.add(value);
                    session.size.value = value;
                  },
                  showSpeed: false,
                  speed: 1,
                  maxSpeed: 3,
                  onSpeed: (_) {},
                  qualityLabel: 'Current source',
                  qualityContext: session.episode.value,
                  loadQualityChoices: session.load,
                ),
              ),
              TextButton(
                focusNode: session.outside,
                onPressed: () {},
                child: const Text('Outside player gear'),
              ),
            ],
          ),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return session;
}
