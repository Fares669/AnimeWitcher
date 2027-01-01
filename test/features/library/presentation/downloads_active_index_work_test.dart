import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride, debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/haptic_probe.dart';

const _frame = ValueKey('active-download-index-frame');
const _entry = 'فتح قائمة التنزيلات';
const _count = 400;
final _list = find.byKey(const PageStorageKey('downloads-active-scroll'));
final _dock = find.byKey(const ValueKey('downloads-selection-bar'));
final _clear = find.byKey(const ValueKey('downloads-clear-selection'));
final _bulk = find.byKey(const ValueKey('downloads-pause-resume-all'));

String _id(int index) => 'queue-fixture-$index';
String _title(int index) => 'عنوان ${index.toString().padLeft(3, '0')}';
Finder _row(String id) => find.byKey(ValueKey<String>(id));
Finder _titleIn(String id, String title) =>
    find.descendant(of: _row(id), matching: find.text(title));
Finder _checked(String id) => find.descendant(
  of: _row(id),
  matching: find.byIcon(Icons.check_circle_rounded),
);

DownloadItem _item(
  int index, {
  String? id,
  String? logical,
  String? title,
}) => DownloadItem(
  task: DownloadTaskPresentation(
    taskId: id ?? _id(index),
    url: 'https://fixture.invalid/$index.mp4',
    filename: 'fixture-$index.mp4',
  ),
  item: MultimediaItem(
    title: title ?? _title(index),
    url: 'fixture:series-$index',
    posterUrl: '',
    contentType: MultimediaContentType.anime,
  ),
  episode: Episode(
    name: 'رحلة القمر',
    url: 'fixture:episode-$index',
    episode: 1,
  ),
  logicalId: logical ?? 'logical-fixture-$index',
  trackingUrl: 'fixture:episode-$index',
  status: TaskStatus.paused,
  progress: 0.4,
  totalBytes: 123000000,
  timestamp: index,
);

class _VirtualIndexRow extends DownloadItem {
  _VirtualIndexRow(DownloadItem row)
    : liveId = row.id,
      super(
        task: row.task,
        item: row.item,
        episode: row.episode,
        logicalId: row.logicalId,
        trackingUrl: row.trackingUrl,
        status: row.status,
        progress: row.progress,
        totalBytes: row.totalBytes,
        timestamp: row.timestamp,
      );

  String liveId;

  @override
  String get id => liveId;
}

class _Queue extends DownloadsNotifier {
  _Queue(this.initial);
  final List<DownloadItem> initial;
  final resumed = <String>[];
  Completer<void>? resumeHold;

  @override
  Future<List<DownloadItem>> build() async => initial;

  void replace(List<DownloadItem> rows) => state = AsyncData(rows);

  @override
  Future<void> resumeDownload(String taskId) async {
    resumed.add(taskId);
    await resumeHold?.future;
  }

  @override
  Future<void> pauseDownload(String taskId) =>
      throw StateError('No pause in this fixture');

  @override
  Future<void> removeDownload(DownloadItem item) =>
      throw StateError('No file removal in this fixture');

  @override
  Future<bool> removeDownloads(List<DownloadItem> items) =>
      throw StateError('No file removal in this fixture');
}

class _Fixture {
  _Fixture(List<DownloadItem> rows) : queue = _Queue(rows);

  final _Queue queue;
  final trace = <Map<String, Object?>>[];

  Future<void> open(WidgetTester t) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousHighlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(420, 1020);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      t.view.reset();
      t.platformDispatcher.clearTextScaleFactorTestValue();
      debugDefaultTargetPlatformOverride = previousPlatform;
      FocusManager.instance.highlightStrategy = previousHighlight;
    });
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => queue),
          downloadProgressProvider.overrideWith((_) => const {}),
          downloadManagerV2Provider.overrideWith(
            (_) => throw StateError('No transport in this fixture.'),
          ),
          deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null),
          builder: (_, child) => RepaintBoundary(key: _frame, child: child),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => const DownloadsScreen(),
                    ),
                  ),
                  child: const Text(_entry),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text(_entry));
    await t.pumpAndSettle();
    expect(find.byType(DownloadsScreen), findsOneWidget);
    expect(_list, findsOneWidget);
    expect(_titleIn(_id(0), _title(0)).hitTestable(), findsOneWidget);
    expect(_titleIn(_id(1), _title(1)).hitTestable(), findsOneWidget);
    expect(_row(_id(_count - 1)), findsNothing);
  }

  SliverChildDelegate delegate(WidgetTester t) =>
      t.widget<ListView>(_list).childrenDelegate;

  ScrollPosition position(WidgetTester t) =>
      t.state<ScrollableState>(
        find.descendant(of: _list, matching: find.byType(Scrollable)).first,
      ).position;

  Finder resume(WidgetTester t, String id) {
    final l10n = AppLocalizations.of(t.element(find.byType(DownloadsScreen)))!;
    // Find the actual button, not the RawTooltip in its implementation:
    // the same finder is used to inspect and invoke its onPressed callback.
    return find.descendant(
      of: _row(id),
      matching: find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == l10n.resume,
      ),
    );
  }

  Future<void> phase(String name, Future<void> Function() action) async {
    await action();
    debugPrintSynchronously('C50_ACTIVE_INDEX_PHASE $name');
  }

  Future<void> capture(WidgetTester t, String phase) async {
    final hasList = _list.evaluate().isNotEmpty;
    final scroll = hasList ? position(t) : null;
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    final sha = (await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        )).toString();
      } finally {
        image.dispose();
      }
    }))!;
    trace.add({
      'phase': phase,
      'list': hasList ? '${t.getRect(_list)}' : null,
      'pixels': scroll?.pixels,
      'max': scroll?.maxScrollExtent,
      'dock': _dock.evaluate().isNotEmpty ? '${t.getRect(_dock)}' : null,
      'rows': [
        for (final index in [0, 1, 2])
          if (_row(_id(index)).hitTestable().evaluate().isNotEmpty)
            [index, '${t.getRect(_row(_id(index)))}',
             _checked(_id(index)).evaluate().isNotEmpty,
             _focusInside(t, _row(_id(index)))],
      ],
      'commands': [...queue.resumed],
      'frame': sha,
    });
  }
}

bool _focusInside(WidgetTester t, Finder finder) {
  if (finder.evaluate().length != 1) return false;
  final element = t.element(finder);
  final focus = FocusManager.instance.primaryFocus?.context;
  var inside = identical(focus, element);
  focus?.visitAncestorElements((ancestor) {
    if (identical(ancestor, element)) inside = true;
    return !inside;
  });
  return inside;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('same 400-row snapshot reuses active queue key reconciliation', (t) async {
    final rows = List<DownloadItem>.unmodifiable([
      for (var i = 0; i < _count; i++) _item(i),
    ]);
    final f = _Fixture(rows);
    await f.open(t);
    final scroll = f.position(t);
    final first = t.element(_row(_id(0)));
    final second = t.element(_row(_id(1)));
    final firstRect = t.getRect(_row(_id(0)));
    final secondRect = t.getRect(_row(_id(1)));
    // Warm the actual delegate's lookup before measuring repeated *natural*
    // sliver reconciliation. ListView.separated counts separators too.
    final originalDelegate = f.delegate(t);
    expect(originalDelegate.findIndexByKey(ValueKey(_id(0))), 0);
    expect(originalDelegate.findIndexByKey(ValueKey(_id(_count - 1))), 2 * (_count - 1));
    expect(originalDelegate.findIndexByKey(const ValueKey('not a task')), isNull);
    await f.capture(t, 'initial');

    final haptics = recordHapticVibrations();
    await f.phase('enter-selection', () async {
      await t.longPress(_titleIn(_id(0), _title(0)).hitTestable());
      await t.pumpAndSettle();
    });
    expect(haptics, [nativeLongPressImpact]);
    expect(_dock.hitTestable(), findsOneWidget);
    expect(find.text('1 محدد').hitTestable(), findsOneWidget);
    expect(_checked(_id(0)), findsOneWidget);
    expect(t.element(_row(_id(0))), same(first));
    expect(t.element(_row(_id(1))), same(second));
    await f.capture(t, 'selected-one');

    await f.phase('toggle-selection', () async {
      for (var i = 0; i < 16; i++) {
        final on = i.isEven;
        await t.tap(_titleIn(_id(1), _title(1)).hitTestable());
        await t.pumpAndSettle();
        expect(find.text(on ? '2 محدد' : '1 محدد').hitTestable(), findsOneWidget);
        expect(_checked(_id(0)), findsOneWidget);
        expect(_checked(_id(1)), on ? findsOneWidget : findsNothing);
        expect(t.element(_row(_id(0))), same(first));
        expect(t.element(_row(_id(1))), same(second));
        expect(f.position(t), same(scroll));
        expect(f.position(t).pixels, 0);
        expect(_row(_id(_count - 1)), findsNothing);
        if (i < 4 || i >= 14) await f.capture(t, 'toggle-$i');
      }
    });
    expect(
      haptics.where((signal) => signal == nativeLongPressImpact),
      hasLength(1),
    );
    await f.phase('clear-selection', () async {
      await t.tap(_clear.hitTestable());
      await t.pumpAndSettle();
    });
    expect(_dock, findsNothing);
    expect(t.element(_row(_id(0))), same(first));
    expect(t.element(_row(_id(1))), same(second));
    expect(t.getRect(_row(_id(0))), firstRect);
    expect(t.getRect(_row(_id(1))), secondRect);
    await f.capture(t, 'cleared');

    // Real paused-row action. Hold it across the repaint and admit neither
    // a double click on the old control nor a click on the now-disabled one.
    final held = f.queue.resumeHold = Completer<void>();
    final resume = f.resume(t, _id(0));
    expect(resume.hitTestable(), findsOneWidget);
    final resumePoint = t.getCenter(resume);
    await f.phase('control-start', () async {
      await t.tapAt(resumePoint);
      await t.tapAt(resumePoint);
      await t.pumpAndSettle();
      expect(f.queue.resumed, [_id(0)]);
      expect(t.widget<IconButton>(resume).onPressed, isNull);
    });
    await f.capture(t, 'resume-held');
    await f.phase('control-duplicate', () async {
      await t.tapAt(t.getCenter(resume));
      await t.pumpAndSettle();
      expect(f.queue.resumed, [_id(0)]);
    });
    await f.phase('control-finish', () async {
      held.complete();
      await t.pumpAndSettle();
      expect(t.widget<IconButton>(resume).onPressed, isNotNull);
    });
    f.queue.resumeHold = null;
    expect(f.queue.resumed, [_id(0)]);
    await f.capture(t, 'resume-released');

    // Reordered authoritative snapshot reuses an ID for a different logical
    // target. Old delegate and old button must still have their own identity.
    final earlierDelegate = f.delegate(t);
    expect(earlierDelegate.findIndexByKey(ValueKey(_id(0))), 0);
    final staleAction = t.widget<IconButton>(resume).onPressed!;
    final replacement = _item(0, logical: 'replacement-target', title: 'عنوان بديل');
    final reordered = List<DownloadItem>.unmodifiable([
      rows[1], replacement, ...rows.skip(2),
    ]);
    await f.phase('new-snapshot', () async {
      f.queue.replace(reordered);
      staleAction(); // Previously displayed button, before replacement paints.
      await t.pumpAndSettle();
      expect(f.queue.resumed, [_id(0)]);
    });
    expect(t.element(_row(_id(0))), same(first));
    expect(t.element(_row(_id(1))), same(second));
    expect(t.getTopLeft(_row(_id(1))).dy, lessThan(t.getTopLeft(_row(_id(0))).dy));
    expect(_titleIn(_id(0), replacement.item.title), findsOneWidget);
    final freshDelegate = f.delegate(t);
    expect(freshDelegate.findIndexByKey(ValueKey(_id(0))), 2);
    expect(freshDelegate.findIndexByKey(ValueKey(_id(1))), 0);
    expect(earlierDelegate.findIndexByKey(ValueKey(_id(0))), 0);
    expect(earlierDelegate.findIndexByKey(ValueKey(_id(1))), 2);
    expect(f.position(t), same(scroll));
    await f.capture(t, 'reordered');

    // A new actual row action still addresses the replacement task, while
    // its retired action cannot address it through the reused ID.
    await t.tap(f.resume(t, _id(0)).hitTestable());
    await t.pumpAndSettle();
    expect(f.queue.resumed, [_id(0), _id(0)]);

    // Exercise the real large-text short-pane header relocation with the
    // same data. Reuse only the base row index, never another header offset.
    t.view.physicalSize = const Size(672, 430);
    t.platformDispatcher.textScaleFactorTestValue = 2.2;
    await t.pumpAndSettle();
    expect(find.descendant(of: _list, matching: _bulk), findsNothing);
    final fixedHeader = f.delegate(t);
    expect(fixedHeader.findIndexByKey(ValueKey(_id(1))), 0);
    await f.capture(t, 'large-type-fixed-header');
    t.view.viewInsets = const FakeViewPadding(bottom: 120);
    await t.pumpAndSettle();
    expect(find.descendant(of: _list, matching: _bulk), findsOneWidget);
    final scrollingHeader = f.delegate(t);
    expect(scrollingHeader.findIndexByKey(ValueKey(_id(1))), 2);
    expect(scrollingHeader.findIndexByKey(ValueKey(_id(0))), 4);
    expect(fixedHeader.findIndexByKey(ValueKey(_id(1))), 0);
    await f.capture(t, 'large-type-scrolling-header');
    t.view.resetViewInsets();
    t.view.physicalSize = const Size(420, 1020);
    t.platformDispatcher.clearTextScaleFactorTestValue();
    await t.pumpAndSettle();
    expect(find.descendant(of: _list, matching: _bulk), findsNothing);
    final beforeDuplicate = f.delegate(t);
    expect(beforeDuplicate.findIndexByKey(ValueKey(_id(_count - 2))), 2 * (_count - 2));

    // Two far-offscreen ordinary task IDs can coincide across distinct
    // logical records. Keep the original *last* index without ever mounting
    // duplicate element keys or issuing an action for these rows.
    f.queue.replace(List<DownloadItem>.unmodifiable([
      ...reordered.take(_count - 1),
      _item(_count - 1, id: _id(_count - 2)),
    ]));
    await t.pumpAndSettle();
    final duplicate = f.delegate(t);
    expect(duplicate.estimatedChildCount, 2 * _count - 1);
    expect(duplicate.findIndexByKey(ValueKey(_id(_count - 2))), 2 * (_count - 1));
    expect(beforeDuplicate.findIndexByKey(ValueKey(_id(_count - 2))), 2 * (_count - 2));
    expect(duplicate.findIndexByKey(ValueKey(_id(_count - 1))), isNull);
    expect(_row(_id(_count - 2)), findsNothing);
    await f.capture(t, 'duplicate-tail');

    f.queue.replace(const []);
    await t.pumpAndSettle();
    final l10n = AppLocalizations.of(t.element(find.byType(DownloadsScreen)))!;
    expect(find.text(l10n.noDownloadsYet).hitTestable(), findsOneWidget);
    expect(_list, findsNothing);
    await f.capture(t, 'empty');
    f.queue.replace(rows);
    await t.pumpAndSettle();
    expect(f.delegate(t).findIndexByKey(ValueKey(_id(_count - 1))), 2 * (_count - 1));
    expect(_titleIn(_id(0), _title(0)).hitTestable(), findsOneWidget);
    await f.capture(t, 'repopulated');

    // The existing keyboard shortcut moves focus from the nested Resume
    // control to its own row before selection removes that control.
    final keyboardAction = f.resume(t, _id(1));
    for (var i = 0; i < 25 && !_focusInside(t, keyboardAction); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
    }
    expect(_focusInside(t, keyboardAction), isTrue);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    try {
      await t.sendKeyEvent(LogicalKeyboardKey.f10);
    } finally {
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    }
    await t.pumpAndSettle();
    expect(find.text('1 محدد').hitTestable(), findsOneWidget);
    expect(_checked(_id(1)), findsOneWidget);
    expect(_focusInside(t, _row(_id(1))), isTrue);
    expect(keyboardAction, findsNothing);
    await f.capture(t, 'keyboard-selected');
    await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await t.pumpAndSettle();
    expect(_dock, findsNothing);
    expect(_focusInside(t, _row(_id(1))), isTrue);
    await f.capture(t, 'keyboard-cleared');
    expect(f.queue.resumed, [_id(0), _id(0)]);
    expect(t.takeException(), isNull);
    debugPrintSynchronously('C50_ACTIVE_INDEX_TRACE ${jsonEncode(f.trace)}');
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets('virtual task IDs retain the original fresh delegate lookup', (t) async {
    final virtual = _VirtualIndexRow(_item(_count - 1));
    final f = _Fixture(List<DownloadItem>.unmodifiable([
      for (var i = 0; i < _count - 1; i++) _item(i),
      virtual,
    ]));
    await f.open(t);
    final old = f.delegate(t);
    final last = _id(_count - 1);
    expect(old.findIndexByKey(ValueKey(last)), 2 * (_count - 1));
    await f.capture(t, 'virtual-before');
    virtual.liveId = 'live-tail-id';
    await f.phase('virtual-refresh', () async {
      await t.longPress(_titleIn(_id(0), _title(0)).hitTestable());
      await t.pumpAndSettle();
    });
    final latest = f.delegate(t);
    expect(latest.findIndexByKey(const ValueKey('live-tail-id')), 2 * (_count - 1));
    expect(latest.findIndexByKey(ValueKey(last)), isNull);
    expect(old.findIndexByKey(ValueKey(last)), 2 * (_count - 1));
    expect(old.findIndexByKey(const ValueKey('live-tail-id')), isNull);
    expect(find.text('1 محدد').hitTestable(), findsOneWidget);
    expect(_row('live-tail-id'), findsNothing);
    await f.capture(t, 'virtual-after');
    expect(f.queue.resumed, isEmpty);
    expect(t.takeException(), isNull);
    debugPrintSynchronously('C50_ACTIVE_INDEX_VIRTUAL_TRACE ${jsonEncode(f.trace)}');
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
