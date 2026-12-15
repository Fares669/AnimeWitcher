import 'dart:async';

// Follow the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/widgets/stream_source_priority_dialog.dart';
import 'package:animewitcher/features/settings/presentation/widgets/taskbar_customization_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';

import '../../../support/arabic_surface_capture.dart';

const _paint = ValueKey('reorder-locale-paint');
final _dialog = find.byType(AlertDialog);
final _save = find.descendant(of: _dialog, matching: find.byType(FilledButton));
Finder _row(String id) => find.byKey(ValueKey(id));
Finder _control(String id) =>
    find.descendant(of: _row(id), matching: find.byType(PopupMenuButton<int>));

String _spokenRank(WidgetTester t, Finder control) {
  final tooltip = t.widget<PopupMenuButton<int>>(control).tooltip!;
  return t.getSemantics(find.byTooltip(tooltip)).value;
}

enum _Editor { quality, server, taskbar }

class _InMemorySettings extends GeneralSettingsNotifier {
  final qualityWrites = <List<String>>[];
  int otherWrites = 0;
  Completer<void>? gate;

  @override
  GeneralSettings build() => const GeneralSettings();

  @override
  Future<void> setStreamQualityPriority(List<String> order) async {
    qualityWrites.add(List.of(order));
    await gate?.future;
  }

  @override
  Future<void> setStreamServerPriority(List<String> order) async {
    otherWrites++;
  }

  @override
  Future<void> setTaskbarPreferences(
    List<String> order,
    Set<String> hidden,
  ) async {
    otherWrites++;
  }
}

Future<_InMemorySettings> _open(
  WidgetTester tester,
  _Editor editor, {
  String language = 'en',
  Size size = const Size(390, 760),
  double scale = 1.5,
  bool light = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final prefs = _InMemorySettings();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [generalSettingsProvider.overrideWith(() => prefs)],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: Locale(language),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme:
            (light
                    ? AppTheme.createLightTheme(null)
                    : AppTheme.createDarkTheme(null))
                .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => RepaintBoundary(
          key: _paint,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: true,
            ),
            child: child!,
          ),
        ),
        home: Consumer(
          builder: (context, ref, child) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => switch (editor) {
                  _Editor.quality => showStreamQualityPriorityDialog(
                    context,
                    ref,
                    const [],
                  ),
                  _Editor.server => showStreamServerPriorityDialog(
                    context,
                    ref,
                    const [],
                  ),
                  _Editor.taskbar => showTaskbarCustomizationDialog(
                    context,
                    ref,
                    defaultTaskbarOrderIds,
                    const {'search', 'manga', 'library', 'downloads'},
                  ),
                },
                child: const Text('Open fixture'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open fixture'));
  await tester.pumpAndSettle();
  expect(_dialog, findsOneWidget);
  return prefs;
}

bool _visible(String text) =>
    find.text(text).hitTestable().evaluate().isNotEmpty;
String _buttonText(WidgetTester t, Finder button) => t
    .widget<Text>(find.descendant(of: button, matching: find.byType(Text)))
    .data!;
Finder _cancel() =>
    find.descendant(of: _dialog, matching: find.byType(TextButton));

void main() {
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'F10K-046 English quality editor localizes the entire retry journey',
    (t) async {
      final prefs = await _open(t, _Editor.quality);
      final initialCopy = <Object?>[
        _visible('Quality priority'),
        _visible('Drag a handle or use its menu. Highest priority goes first.'),
        _buttonText(t, _cancel()),
        _buttonText(t, _save),
      ];
      final grip = _control('stream-priority-2160p');
      final gripCopy = (
        t.widget<PopupMenuButton<int>>(grip).tooltip,
        _spokenRank(t, grip),
      );
      expect(Directionality.of(t.element(_dialog)), TextDirection.ltr);
      await t.tap(grip);
      await t.pumpAndSettle();
      final menu = find.byType(PopupMenuItem<int>);
      expect(
        t.widgetList<PopupMenuItem<int>>(menu).map((item) => item.enabled),
        [false, true],
      );
      final menuCopy = t
          .widgetList<Text>(
            find.descendant(of: menu, matching: find.byType(Text)),
          )
          .map((text) => text.data)
          .toList();
      await t.tap(menu.last);
      await t.pumpAndSettle();
      expect(
        t.getTopLeft(_row('stream-priority-1080p')).dy,
        lessThan(t.getTopLeft(_row('stream-priority-2160p')).dy),
      );
      expect(prefs.qualityWrites, isEmpty);
      final movedRank = _spokenRank(t, grip);
      final gates = prefs.gate = Completer<void>();
      await t.tap(_save);
      await t.pumpAndSettle();
      final savingCopy = _buttonText(t, _save);
      expect(t.widget<FilledButton>(_save).onPressed, isNull);
      gates.completeError(StateError('in-memory write rejected'));
      await t.pumpAndSettle();
      await captureArabicSurface(t, _paint, 'quality-en-failure');
      final failureCopy = _visible('Couldn’t save. Try again.');
      final multiple = find.byKey(const ValueKey('stream-priority-متعدد'));
      expect(multiple, findsOneWidget);
      final multipleCopy = find
          .descendant(of: multiple, matching: find.text('Multiple qualities'))
          .evaluate()
          .isNotEmpty;
      prefs.gate = null;
      await t.tap(_save);
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(
        prefs.qualityWrites,
        List.filled(2, ['1080p', '2160p', '720p', '480p', '360p', 'متعدد']),
      );
      expect(t.takeException(), isNull);
      debugPrint(
        'F10K-046 copy initial=$initialCopy grip=$gripCopy menu=$menuCopy '
        'moved=$movedRank pending=$savingCopy error=$failureCopy multiple=$multipleCopy',
      );
      expect(
        [
          ...initialCopy,
          gripCopy,
          menuCopy,
          movedRank,
          savingCopy,
          failureCopy,
          multipleCopy,
        ],
        [
          true,
          true,
          'Cancel',
          'Save',
          ('Reorder 2160p', '1 of 6'),
          ['Move up', 'Move down'],
          '2 of 6',
          'Saving…',
          true,
          true,
        ],
        reason: 'The English editor, assistive names, and recovery use one language.',
      );
    },
  );

  testWidgets(
    'F10K-046 English server editor retains the actual code and Cancel',
    (t) async {
      final prefs = await _open(
        t,
        _Editor.server,
        size: const Size(680, 440),
        scale: 1.5,
      );
      final grip = _control('stream-priority-PD');
      await captureArabicSurface(t, _paint, 'server-en-ready');
      final labels = [
        _visible('Server priority'),
        _visible('PD'),
        t.widget<PopupMenuButton<int>>(grip).tooltip,
        _buttonText(t, _cancel()),
      ];
      await t.tap(_cancel());
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(prefs.otherWrites, 0);
      expect(
        labels,
        [true, true, 'Reorder PD', 'Cancel'],
        reason:
            'English server chrome uses English without translating its code.',
      );
    },
  );

  testWidgets('F10K-046 English navigation editor explains its protected tab', (
    t,
  ) async {
    final prefs = await _open(
      t,
      _Editor.taskbar,
      size: const Size(360, 650),
      scale: 1.75,
      light: true,
    );
    final home = _row('home');
    final toggle = find.descendant(of: home, matching: find.byType(Switch));
    expect(t.widget<Switch>(toggle).onChanged, isNull);
    expect(t.widget<Switch>(toggle).value, isTrue);
    await captureArabicSurface(t, _paint, 'taskbar-en-ready');
    final labels = [
      _visible('Customize navigation'),
      _visible('Last visible tab'),
      _visible('Drag a handle or use its menu. Keep at least one tab visible.'),
      _buttonText(t, _cancel()),
      _buttonText(t, _save),
    ];
    await t.tap(_cancel());
    await t.pumpAndSettle();
    expect(_dialog, findsNothing);
    expect(prefs.otherWrites, 0);
    expect(t.takeException(), isNull);
    expect(
      labels,
      [true, true, true, 'Cancel', 'Save'],
      reason: 'The protected navigation tab and the dialog are readable in English.',
    );
  });

  testWidgets(
    'F10K-046 original Arabic editor readout and cancel are unchanged',
    (t) async {
      final prefs = await _open(t, _Editor.quality, language: 'ar');
      final grip = _control('stream-priority-2160p');
      await captureArabicSurface(t, _paint, 'quality-ar-ready');
      expect(Directionality.of(t.element(_dialog)), TextDirection.rtl);
      expect(_visible('أولوية الجودة'), isTrue);
      expect(_visible('2160p'), isTrue);
      expect(t.widget<PopupMenuButton<int>>(grip).tooltip, 'ترتيب 2160p');
      expect(_spokenRank(t, grip), '1 من 6');
      expect(_buttonText(t, _save), 'حفظ');
      expect(_buttonText(t, _cancel()), 'إلغاء');
      await t.tap(_cancel());
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(prefs.qualityWrites, isEmpty);
    },
  );
}
