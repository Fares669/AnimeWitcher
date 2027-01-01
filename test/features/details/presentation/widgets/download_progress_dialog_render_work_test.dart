import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
import 'package:animewitcher/core/utils/file_size_formatter.dart';
import 'package:animewitcher/features/details/presentation/widgets/download_progress_dialog.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('DOWNLOAD_PROGRESS_DIALOG_WORK_STOCK');
const _ticks = 60;
const _logical = 'selected-logical';
const _title = 'Episode 42 • الحلقة';
const _frame = ValueKey('progress-dialog-work-frame');
const _open = ValueKey('open-progress-dialog');
const _size = 9000000;

class _Commands extends DownloadsNotifier {
  final calls = <String>[];
  Completer<void>? pending;
  bool reject = false;

  @override
  Future<List<DownloadItem>> build() async => const [];

  Future<void> _command(String name, String taskId) async {
    calls.add('$name:$taskId');
    if (reject) throw StateError('Fixture command rejected');
    if (pending case final held?) await held.future;
  }

  @override
  Future<void> pauseDownload(String taskId) => _command('pause', taskId);
  @override
  Future<void> resumeDownload(String taskId) => _command('resume', taskId);
  @override
  Future<void> retryDownload(String taskId) => _command('retry', taskId);
}

class _Observer extends NavigatorObserver {
  final popped = <Route<dynamic>>[];

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    popped.add(route);
    super.didPop(route, previousRoute);
  }
}

DownloadProgressData _data(
  String taskId,
  double progress, {
  TaskStatus status = TaskStatus.running,
  int? pages,
  int? totalPages,
}) => DownloadProgressData(
  taskId: taskId,
  progress: progress,
  status: status,
  totalSize: _size,
  completedPages: pages,
  totalPages: totalPages,
);

class _Fixture {
  _Fixture(this.wide);

  final bool wide;
  final commands = _Commands();
  final notifications = NotificationService();
  final observer = _Observer();
  final frames = <String>[];
  late final ProviderContainer container;
  Map<String, DownloadProgressData> rows = {
    _logical: _data('task-a', .2),
    'sibling': _data('sibling-task', .1),
  };

  final dialog = find.byType(DownloadProgressDialog);
  final surface = find.byType(Dialog);
  Finder get meter => find.descendant(
    of: dialog, matching: find.byType(LinearProgressIndicator),
  );
  Finder get buttons => find.descendant(
    of: dialog, matching: find.byType(TextButton),
  );
  Finder text(String label) => find.descendant(
    of: dialog, matching: find.text(label),
  );
  Finder button(String label) => find.descendant(
    of: dialog, matching: find.widgetWithText(TextButton, label),
  );
  AppLocalizations labels(WidgetTester t) => AppLocalizations.of(t.element(dialog))!;

  Future<void> mount(WidgetTester t) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousHighlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = wide ? TargetPlatform.android : TargetPlatform.iOS;
    FocusManager.instance.highlightStrategy = wide
        ? FocusHighlightStrategy.alwaysTraditional
        : FocusHighlightStrategy.alwaysTouch;
    t.view.physicalSize = wide ? const Size(1280, 720) : const Size(390, 844);
    t.view.devicePixelRatio = 1;
    container = ProviderContainer(overrides: [
      downloadProgressProvider.overrideWith((_) => rows),
      downloadsProvider.overrideWith(() => commands),
      notificationServiceProvider.overrideWithValue(notifications),
    ]);
    addTearDown(() {
      container.dispose();
      notifications.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = previousPlatform;
      FocusManager.instance.highlightStrategy = previousHighlight;
    });
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: Locale(wide ? 'en' : 'ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
        navigatorObservers: [observer],
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              navigationMode: wide ? NavigationMode.directional : NavigationMode.traditional,
            ),
            child: child!,
          ),
        ),
        home: Scaffold(body: Center(child: Builder(
          builder: (context) => TextButton(
            key: _open,
            onPressed: () => DownloadProgressDialog.show(context, _title, _logical),
            child: const Text('Open transfer'),
          ),
        ))),
      ),
    ));
    await t.pumpAndSettle();
    await open(t);
  }

  Future<void> open(WidgetTester t) async {
    await t.tap(find.byKey(_open));
    await t.pumpAndSettle();
    expect(dialog, findsOneWidget);
  }

  Future<void> publish(WidgetTester t, DownloadProgressData? data, {bool settle = false}) async {
    rows = {...rows};
    if (data == null) {
      rows.remove(_logical);
    } else {
      rows[_logical] = data;
    }
    container.invalidate(downloadProgressProvider);
    await t.pump(const Duration(milliseconds: 16));
    if (settle) await t.pumpAndSettle();
  }

  Future<FocusNode> focusButton(WidgetTester t, String label) async {
    final node = Focus.of(t.element(text(label)));
    node.requestFocus();
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(node));
    return node;
  }

  Future<void> activate(WidgetTester t, String label) async {
    expect(button(label), findsOneWidget);
    if (wide) {
      await focusButton(t, label);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
    } else {
      await t.tap(button(label));
    }
    await t.pumpAndSettle();
  }

  Future<void> capture(WidgetTester t) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    frames.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      } finally {
        image.dispose();
      }
    }))!);
  }

  Set<RenderObject> renderNodes() => {
    for (final element in find.descendant(
      of: dialog,
      matching: find.byWidgetPredicate((_) => true, skipOffstage: false),
      skipOffstage: false,
    ).evaluate())
      if (element is RenderObjectElement) element.renderObject,
  };

  void expectVideo(WidgetTester t, double? fraction) {
    expect(t.widget<LinearProgressIndicator>(meter).value, fraction);
    expect(text(fraction == null ? '--%' : '${(fraction * 100).toInt()}%'), findsOneWidget);
    expect(text(fraction == null
        ? '-- / ${formatFileSize(_size)}'
        : formatDownloadSizePair(totalBytes: _size, progress: fraction, fractionDigits: 2)), findsOneWidget);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await font.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  for (final wide in [false, true]) {
    testWidgets('selected download progress repaints live rows without rebuilding static chrome wide=$wide', (t) async {
      final f = _Fixture(wide);
      await f.mount(t);
      final l10n = f.labels(t);
      final route = ModalRoute.of(t.element(f.dialog))!;
      expect(t.widget<Text>(f.text(l10n.downloading)).textDirection,
        wide ? TextDirection.ltr : TextDirection.rtl);
      expect(t.widget<Text>(f.text(_title)).textDirection, TextDirection.rtl);
      expect(f.buttons, findsNWidgets(3));
      f.expectVideo(t, .2);
      final focus = await f.focusButton(t, l10n.pause);
      final initialMeter = t.widget<LinearProgressIndicator>(f.meter);
      // A sibling update stays a no-op for the entire real dialog.
      f.rows = {...f.rows, 'sibling': _data('sibling-task', .7)};
      f.container.invalidate(downloadProgressProvider);
      await t.pumpAndSettle();
      expect(t.widget<LinearProgressIndicator>(f.meter), same(initialMeter));

      final rootElement = t.element(f.dialog);
      final surfaceElement = t.element(f.surface);
      final headingElement = t.element(f.text(l10n.downloading));
      final titleElement = t.element(f.text(_title));
      final meterElement = t.element(f.meter);
      final buttonElements = f.buttons.evaluate().toSet();
      final originalNodes = f.renderNodes();
      final surfaceRect = t.getRect(f.surface);
      final actionRect = t.getRect(f.button(l10n.pause));
      final geometry = <Object>[];
      void sampleGeometry() {
        List<double> rect(Rect r) => [r.left, r.top, r.width, r.height];
        geometry.add([
          rect(t.getRect(f.surface)), rect(t.getRect(f.meter)),
          rect(t.getRect(f.text(l10n.downloading))), rect(t.getRect(f.text(_title))),
          for (final label in [l10n.cancel, l10n.pause, l10n.close]) rect(t.getRect(f.button(label))),
        ]);
      }
      sampleGeometry();
      await f.capture(t);
      var roots = 0, surfaces = 0, headings = 0, titles = 0, actions = 0;
      var meters = 0, totalBuilds = 0, consumers = 0, paints = 0;
      final previousBuild = debugOnRebuildDirtyWidget;
      final previousPaint = debugOnProfilePaint;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previousBuild?.call(element, builtOnce);
        if (identical(element, rootElement)) roots++;
        if (identical(element, surfaceElement)) surfaces++;
        if (identical(element, headingElement)) headings++;
        if (identical(element, titleElement)) titles++;
        if (buttonElements.contains(element)) actions++;
        if (identical(element, meterElement)) meters++;
        if (identical(element, rootElement) ||
            element.findAncestorWidgetOfExactType<DownloadProgressDialog>() != null) {
          totalBuilds++;
          if (element.widget is Consumer) consumers++;
        }
      };
      debugOnProfilePaint = (node) {
        previousPaint?.call(node);
        if (originalNodes.contains(node)) paints++;
      };
      try {
        for (var tick = 1; tick <= _ticks; tick++) {
          final fraction = .2 + tick * .005;
          await f.publish(t, _data('task-a', fraction));
          f.expectVideo(t, fraction);
          expect(ModalRoute.of(t.element(f.dialog)), same(route));
          expect(t.element(f.dialog), same(rootElement));
          expect(t.element(f.surface), same(surfaceElement));
          expect(t.element(f.meter), same(meterElement));
          expect(f.buttons.evaluate(), unorderedEquals(buttonElements));
          expect(f.renderNodes(), unorderedEquals(originalNodes));
          expect(t.getRect(f.surface), surfaceRect);
          expect(t.getRect(f.button(l10n.pause)), actionRect);
          expect(FocusManager.instance.primaryFocus, same(focus));
          expect(f.commands.calls, isEmpty);
          sampleGeometry();
          if (tick % 10 == 0) await f.capture(t);
        }
      } finally {
        debugOnRebuildDirtyWidget = previousBuild;
        debugOnProfilePaint = previousPaint;
      }

      expect(roots, _stock ? _ticks : 0);
      expect(surfaces, _stock ? _ticks : 0);
      expect(headings, _stock ? _ticks : 0);
      expect(titles, _stock ? _ticks : 0);
      expect(actions, _stock ? _ticks * 3 : 0);
      expect(meters, _ticks);
      expect(consumers, _stock ? 0 : _ticks * 2);
      expect(f.frames.toSet(), hasLength(7));
      expect(geometry, hasLength(_ticks + 1));
      final geometryDigest = sha256.convert(utf8.encode(jsonEncode(geometry))).toString();
      debugPrint('DOWNLOAD_PROGRESS_DIALOG_WORK stock=$_stock wide=$wide ticks=$_ticks '
        'root=$roots dialog=$surfaces heading=$headings title=$titles actions=$actions '
        'meter=$meters consumers=$consumers total_builds=$totalBuilds paint_visits=$paints '
        'render_nodes=${originalNodes.length} geometry=$geometryDigest');

      // A replacement task alone must refresh the action owner and meter.
      final previousMeter = t.widget<LinearProgressIndicator>(f.meter);
      await f.publish(t, _data('task-b', .2 + _ticks * .005), settle: true);
      expect(t.widget<LinearProgressIndicator>(f.meter), isNot(same(previousMeter)));
      expect(FocusManager.instance.primaryFocus, same(focus));
      expect(ModalRoute.of(t.element(f.dialog)), same(route));
      final held = Completer<void>();
      f.commands.pending = held;
      await f.activate(t, l10n.pause);
      expect(f.commands.calls, ['pause:task-b']);
      expect(t.widget<TextButton>(f.button(l10n.pause)).onPressed, isNull);
      expect(t.widget<TextButton>(f.button(l10n.cancel)).onPressed, isNull);
      await f.publish(t, _data('task-b', .65));
      f.expectVideo(t, .65);
      expect(t.widget<TextButton>(f.button(l10n.pause)).onPressed, isNull);
      await f.capture(t);
      held.complete();
      f.commands.pending = null;
      await t.pumpAndSettle();
      expect(t.widget<TextButton>(f.button(l10n.pause)).onPressed, isNotNull);

      await f.publish(t, _data('task-b', .65, status: TaskStatus.paused), settle: true);
      expect(f.text(l10n.downloadPaused), findsOneWidget);
      f.commands.reject = true;
      await f.activate(t, l10n.resume);
      expect(f.commands.calls.last, 'resume:task-b');
      expect(f.notifications.toasts, hasLength(1));
      expect(t.widget<TextButton>(f.button(l10n.resume)).onPressed, isNotNull);
      f.commands.reject = false;
      f.notifications.clearToasts();
      await f.activate(t, l10n.resume);
      expect(f.commands.calls, ['pause:task-b', 'resume:task-b', 'resume:task-b']);
      await f.capture(t);

      await f.publish(t, _data('task-c', .1, status: TaskStatus.failed), settle: true);
      await f.activate(t, l10n.retry);
      expect(f.commands.calls.last, 'retry:task-c');
      expect(ModalRoute.of(t.element(f.dialog)), same(route));
      await f.capture(t);

      // Unknown manga total is an indeterminate meter, not invented bytes.
      await f.publish(t, _data('task-c', .25, pages: 5));
      await t.pump(const Duration(milliseconds: 80));
      expect(t.widget<LinearProgressIndicator>(f.meter).value, isNull);
      expect(f.text('--%'), findsOneWidget);
      expect(f.text('5/? ${wide ? 'pages' : 'صفحة'}'), findsOneWidget);
      await f.capture(t);
      await f.publish(t, _data('task-c', .25, pages: 5, totalPages: 20), settle: true);
      expect(t.widget<LinearProgressIndicator>(f.meter).value, .25);
      expect(f.text('5/20 ${wide ? 'pages' : 'صفحة'}'), findsOneWidget);
      await f.capture(t);

      await f.publish(t, _data('task-c', -1));
      await t.pump(const Duration(milliseconds: 80));
      f.expectVideo(t, null);
      await f.capture(t);
      await f.publish(t, _data('task-c', 1.2, status: TaskStatus.complete), settle: true);
      f.expectVideo(t, 1);
      expect(f.text(l10n.statusFinished), findsOneWidget);
      expect(f.buttons, findsOneWidget);
      expect(f.button(l10n.cancel), findsNothing);
      await f.capture(t);
      await f.activate(t, l10n.close);
      expect(f.dialog, findsNothing);
      expect(f.observer.popped, [route]);
      expect(find.byKey(_open), findsOneWidget);

      // A removed selected task must close only its own newly opened route.
      await f.publish(t, _data('task-d', .4), settle: true);
      await f.open(t);
      final second = ModalRoute.of(t.element(f.dialog))!;
      await f.publish(t, null, settle: true);
      expect(f.dialog, findsNothing);
      expect(f.observer.popped, [route, second]);
      expect(find.byKey(_open), findsOneWidget);
      expect(f.commands.calls, ['pause:task-b', 'resume:task-b', 'resume:task-b', 'retry:task-c']);
      expect(t.takeException(), isNull);
      debugPrint('DOWNLOAD_PROGRESS_DIALOG_FRAMES stock=$_stock wide=$wide '
        'count=${f.frames.length} frames=${f.frames.join(",")} commands=${f.commands.calls.join(",")}');
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}
