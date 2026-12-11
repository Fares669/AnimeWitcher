import 'dart:async';

import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/settings/presentation/widgets/stream_source_priority_dialog.dart';
import 'package:animewitcher/features/settings/presentation/widgets/taskbar_customization_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  var orderWrites = 0;
  var hiddenWrites = 0;
  var priorityWrites = 0;
  Set<String>? storedHidden;
  List<String>? storedPriority;
  Completer<void>? priorityGate;

  @override
  Future<void> setTaskbarOrder(List<String> value) async => orderWrites++;
  @override
  Future<void> setHiddenTaskbarItems(Set<String> value) async {
    hiddenWrites++;
    storedHidden = Set.of(value);
  }

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    priorityWrites++;
    final gate = priorityGate;
    if (gate != null) await gate.future;
    storedPriority = List<String>.from(value as List);
  }
}

Future<_Storage> _open(
  WidgetTester tester, {
  bool taskbar = false,
  Set<String> hidden = const {},
  Size size = const Size(390, 844),
  double scale = 1,
  Brightness brightness = Brightness.dark,
}) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    tester.view.reset();
  });
  final storage = _Storage();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [storageServiceProvider.overrideWithValue(storage)],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(brightness: brightness, platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => taskbar
                    ? showTaskbarCustomizationDialog(
                        context,
                        ref,
                        defaultTaskbarOrderIds,
                        hidden,
                      )
                    : showStreamQualityPriorityDialog(context, ref, []),
                child: const Text('فتح'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('فتح'));
  await tester.pumpAndSettle();
  return storage;
}

Finder _switch(String id) => find.descendant(
  of: find.byKey(ValueKey(id)),
  matching: find.byType(Switch),
);

FilledButton _save(WidgetTester t, {String label = 'حفظ'}) =>
    t.widget<FilledButton>(find.widgetWithText(FilledButton, label));

Future<void> _reorderFirst(WidgetTester tester) async {
  // Drive the framework's actual onReorderItem contract. Drag hit testing and
  // keyboard traversal are exercised separately via pointer and key events.
  tester
      .widget<ReorderableListView>(find.byType(ReorderableListView))
      .onReorderItem!(0, 1);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    '1035 legacy all-hidden taskbar reflects the real Home fallback',
    (t) async {
      final storage = await _open(
        t,
        taskbar: true,
        hidden: defaultTaskbarOrderIds.toSet(),
      );
      expect(t.widget<Switch>(_switch('home')).value, isTrue);
      expect(storage.hiddenWrites, 0);
      await t.tap(find.text('حفظ'));
      await t.pumpAndSettle();
      expect(storage.storedHidden, {'search', 'manga', 'library', 'downloads'});
    },
  );

  testWidgets(
    '1036 last visible destination cannot be hidden until another is enabled',
    (t) async {
      await _open(
        t,
        taskbar: true,
        hidden: const {'search', 'manga', 'library', 'downloads'},
      );
      expect(t.widget<Switch>(_switch('home')).onChanged, isNull);
      expect(find.text('آخر عنصر ظاهر'), findsOneWidget);
      await t.tap(_switch('search'));
      await t.pumpAndSettle();
      expect(t.widget<Switch>(_switch('home')).onChanged, isNotNull);
    },
  );

  testWidgets(
    '1037 editing then canceling does not write or change the next taskbar draft',
    (t) async {
      final storage = await _open(t, taskbar: true);
      await t.tap(_switch('home'));
      await t.pumpAndSettle();
      expect(t.widget<Switch>(_switch('home')).value, isFalse);
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(storage.hiddenWrites + storage.orderWrites, 0);
      await t.tap(find.text('فتح'));
      await t.pumpAndSettle();
      expect(t.widget<Switch>(_switch('home')).value, isTrue);
    },
  );

  testWidgets('1038 taskbar drag grip padded corner is pointer-reachable', (
    t,
  ) async {
    await _open(t, taskbar: true);
    final grip = find.byType(ReorderableDragStartListener).first;
    final hit = t.getTopLeft(grip) + const Offset(2, 2);
    final render = t.renderObject<RenderBox>(grip);
    expect(
      t
          .hitTestOnBinding(hit)
          .path
          .any((entry) => identical(entry.target, render)),
      isTrue,
    );
  });

  testWidgets(
    '1039 keyboard-only reorder of quality moves and saves by identity',
    (t) async {
      final storage = await _open(t);
      final grip = find.byTooltip('ترتيب 2160p');
      expect(grip, findsOneWidget);
      final expected = t.element(grip);
      bool focusInGrip() {
        bool match = false;
        FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
          if (e == expected) match = true;
          return !match;
        });
        return match;
      }

      for (var i = 0; i < 10 && !focusInGrip(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
      }
      expect(focusInGrip(), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      final actions = t
          .widgetList<PopupMenuItem<int>>(find.byType(PopupMenuItem<int>))
          .toList();
      expect(actions.map((entry) => entry.enabled), [false, true]);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.text('نقل لأسفل'), findsNothing);
      expect(
        t.getTopLeft(find.text('1080p')).dy,
        lessThan(t.getTopLeft(find.text('2160p')).dy),
      );
      expect(storage.priorityWrites, 0);
      await t.tap(find.text('حفظ'));
      await t.pumpAndSettle();
      expect(storage.storedPriority!.take(2), ['1080p', '2160p']);
    },
  );

  testWidgets('1040 a clean priority form does not allow a redundant write', (
    t,
  ) async {
    final storage = await _open(t);
    expect(_save(t).onPressed, isNull);
    expect(storage.priorityWrites, 0);
    expect(find.text('إلغاء').hitTestable(), findsOneWidget);
  });

  testWidgets('1041 repeat Save while pending starts only one storage write', (
    t,
  ) async {
    final storage = await _open(t);
    await _reorderFirst(t);
    final gate = storage.priorityGate = Completer<void>();
    final position = t.getCenter(find.text('حفظ'));
    await t.tapAt(position);
    await t.tapAt(position);
    await t.pumpAndSettle();
    expect(storage.priorityWrites, 1);
    expect(_save(t, label: 'جارٍ الحفظ…').onPressed, isNull);
    gate.complete();
    await t.pumpAndSettle();
    expect(find.text('فتح').hitTestable(), findsOneWidget);
  });

  testWidgets('1042 platform Back cannot abandon a pending preference write', (
    t,
  ) async {
    final storage = await _open(t);
    await _reorderFirst(t);
    final gate = storage.priorityGate = Completer<void>();
    await t.tap(find.text('حفظ'));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('أولوية الجودة').hitTestable(), findsOneWidget);
    gate.complete();
    await t.pumpAndSettle();
    expect(find.text('فتح').hitTestable(), findsOneWidget);
  });

  testWidgets(
    '1043 failed write keeps edited priority with an actionable retry',
    (t) async {
      final storage = await _open(t);
      await _reorderFirst(t);
      final gate = storage.priorityGate = Completer<void>();
      await t.tap(find.text('حفظ'));
      await t.pump();
      gate.completeError(StateError('fixture storage unavailable'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('تعذّر الحفظ. جرّب مرة ثانية.'), findsOneWidget);
      expect(
        t.getTopLeft(find.text('1080p')).dy,
        lessThan(t.getTopLeft(find.text('2160p')).dy),
      );
      storage.priorityGate = null;
      await t.tap(find.text('حفظ'));
      await t.pumpAndSettle();
      expect(storage.priorityWrites, 2);
      expect(storage.storedPriority!.take(2), ['1080p', '2160p']);
    },
  );

  testWidgets('1044 touch drag reorders independently from tap-to-menu', (
    t,
  ) async {
    final storage = await _open(t);
    final grip = find.byType(ReorderableDragStartListener).first;
    final offset =
        t.getCenter(find.text('1080p')).dy - t.getCenter(grip).dy + 18;
    final drag = await t.startGesture(t.getCenter(grip));
    await drag.moveBy(const Offset(0, 20));
    await t.pumpAndSettle();
    await drag.moveBy(Offset(0, offset));
    await t.pumpAndSettle();
    await drag.up();
    await t.pumpAndSettle();
    expect(find.text('نقل لأسفل'), findsNothing);
    expect(
      t.getTopLeft(find.text('1080p')).dy,
      lessThan(t.getTopLeft(find.text('2160p')).dy),
    );
    const original = ['2160p', '1080p', '720p', '480p', '360p', 'متعدد'];
    final visibleOrder = List<String>.of(original)
      ..sort(
        (a, b) => t
            .getTopLeft(find.text(a))
            .dy
            .compareTo(t.getTopLeft(find.text(b)).dy),
      );
    expect(visibleOrder.where((entry) => entry != '2160p'), original.skip(1));
    expect(visibleOrder.indexOf('2160p'), greaterThan(0));
    await t.tap(find.text('حفظ'));
    await t.pumpAndSettle();
    expect(storage.storedPriority, visibleOrder);
  });

  testWidgets(
    '1045 compact light taskbar editor keeps actions above its scrolling rows',
    (t) async {
      await _open(
        t,
        taskbar: true,
        size: const Size(620, 325),
        scale: 2,
        brightness: Brightness.light,
      );
      final last = _switch('downloads');
      await t.scrollUntilVisible(
        last,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(last.hitTestable(), findsOneWidget);
      expect(find.text('إلغاء').hitTestable(), findsOneWidget);
      expect(
        t.getRect(last).bottom,
        lessThan(t.getRect(find.text('إلغاء')).top),
      );
    },
  );
}
