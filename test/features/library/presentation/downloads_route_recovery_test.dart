import 'dart:async';

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/window_controls_inset.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/shared/widgets/underline_segment_tabs.dart';
// Follow the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';

// Exercise the screen, tabs, pushed routes and Riverpod invalidation without
// starting any transport, storage, playback, file or artwork operation.
class _LocalQueue extends DownloadsNotifier {
  int builds = 0;
  Completer<List<DownloadItem>>? gate;
  @override
  Future<List<DownloadItem>> build() async {
    builds++;
    return gate?.future ?? Future.value(const <DownloadItem>[]);
  }

  void fail() => state = AsyncError(
    StateError('synthetic queue failure'),
    StackTrace.current,
  );
  void recover() => state = const AsyncData(<DownloadItem>[]);
}

const _boundary = ValueKey('downloads-recovery-frame');
const _failed = 'تعذر عرض قائمة التنزيلات';
const _archiveFailed = 'تعذر عرض التنزيلات المكتملة';
const _archive = 'المكتملة';
const _title = 'التنزيلات';
const _empty = 'لا توجد تنزيلات بعد';
final _button = find.widgetWithText(FilledButton, 'إعادة المحاولة');

Future<_LocalQueue> _open(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool light = false,
  bool failure = true,
  bool archive = false,
  ValueNotifier<bool>? visible,
  VoidCallback? onMenu,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  final theme = light
      ? AppTheme.createLightTheme(null)
      : AppTheme.createDarkTheme(null);
  final queue = _LocalQueue();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(() => queue),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
      child: RepaintBoundary(
        key: _boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => ColoredBox(
                        color: theme.scaffoldBackgroundColor,
                        child: AppSideMenuScope(
                          open: onMenu ?? () {},
                          child: visible == null
                              ? const DownloadsScreen()
                              : ValueListenableBuilder<bool>(
                                  valueListenable: visible,
                                  builder: (_, active, child) => TickerMode(
                                    enabled: active,
                                    child: child!,
                                  ),
                                  child: const DownloadsScreen(),
                                ),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('فتح التنزيلات'),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('فتح التنزيلات'));
  await t.pumpAndSettle();
  expect(queue.builds, 1);
  if (archive) {
    await t.tap(find.text(_archive));
    await t.pumpAndSettle();
  }
  if (failure) {
    queue.fail();
    await t.pumpAndSettle();
    expect(find.text(archive ? _archiveFailed : _failed), findsOneWidget);
  }
  return queue;
}

Future<NavigatorState> _cover(WidgetTester t) async {
  final nav = Navigator.of(t.element(find.byType(DownloadsScreen)));
  unawaited(
    nav.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('صفحة تالية')),
      ),
    ),
  );
  await t.pumpAndSettle();
  return nav;
}

void main() {
  setUpAll(loadArabicSurfaceFonts);
  group('Downloads route recovery', () {
    testWidgets(
      'Covering and resuming an untouched failure keeps the original retry actionable',
      (t) async {
        final n = await _open(t);
        final nav = await _cover(t);
        nav.pop();
        await t.pumpAndSettle();
        expect(n.builds, 1);
        expect(_button, findsOneWidget);
        await t.tap(_button);
        await t.pumpAndSettle();
        expect(n.builds, 2);
      },
    );
    testWidgets(
      'A delayed queue Retry cannot reload an already restored list before repaint',
      (t) async {
        final n = await _open(t);
        final retry = t.widget<FilledButton>(_button).onPressed!;
        n.recover();
        retry();
        await t.pumpAndSettle();
        expect(n.builds, 1);
        expect(find.text(_empty), findsOneWidget);
      },
    );
    testWidgets(
      'A newly reported queue error invalidates the previous recovery gesture',
      (t) async {
        final n = await _open(t);
        final retry = t.widget<FilledButton>(_button).onPressed!;
        n.fail();
        await t.pumpAndSettle();
        retry();
        await t.pumpAndSettle();
        expect(n.builds, 1);
        await t.tap(_button);
        await t.pumpAndSettle();
        expect(n.builds, 2);
      },
    );
    testWidgets(
      'A retry from the archive cannot reload the queue after a tab switch',
      (t) async {
        final n = await _open(t, archive: true);
        final retry = t.widget<FilledButton>(_button).onPressed!;
        await t.tap(find.text(_title));
        await t.pumpAndSettle();
        retry();
        await t.pumpAndSettle();
        expect(n.builds, 1);
        expect(find.text(_failed), findsOneWidget);
        await t.tap(_button);
        await t.pumpAndSettle();
        expect(n.builds, 2);
      },
    );
    testWidgets(
      'A pushed route owns input until Back returns to the error pane',
      (t) async {
        final n = await _open(t);
        final retry = t.widget<FilledButton>(_button).onPressed!;
        final nav = await _cover(t);
        retry();
        await t.pumpAndSettle();
        expect(n.builds, 1);
        nav.pop();
        await t.pumpAndSettle();
        expect(n.builds, 1);
        expect(_button, findsOneWidget);
        await t.tap(_button);
        await t.pumpAndSettle();
        expect(n.builds, 2);
        expect(find.text(_empty), findsOneWidget);
      },
    );
    testWidgets('Hidden shell branches cannot force an archive reload', (
      t,
    ) async {
      final shown = ValueNotifier(true);
      addTearDown(shown.dispose);
      final n = await _open(t, archive: true, visible: shown);
      final retry = t.widget<FilledButton>(_button).onPressed!;
      shown.value = false;
      await t.pumpAndSettle();
      retry();
      await t.pumpAndSettle();
      expect(n.builds, 1);
      shown.value = true;
      await t.pumpAndSettle();
      expect(n.builds, 1);
      expect(_button, findsOneWidget);
      await t.tap(_button);
      await t.pumpAndSettle();
      expect(find.text('لا توجد تنزيلات مكتملة'), findsOneWidget);
    });
    testWidgets(
      'A gesture deferred until after the page pops never touches a disposed WidgetRef',
      (t) async {
        final n = await _open(t);
        final retry = t.widget<FilledButton>(_button).onPressed!;
        Navigator.of(t.element(_button)).pop();
        await t.pumpAndSettle();
        expect(retry, returnsNormally);
        expect(t.takeException(), isNull);
        expect(n.builds, 1);
      },
    );
    testWidgets(
      'Repeated activation during a delayed reload does not restart the active operation',
      (t) async {
        final n = await _open(t);
        final retry = t.widget<FilledButton>(_button).onPressed!;
        n.gate = Completer();
        await t.tap(_button);
        await t.pump();
        await t.pump(const Duration(milliseconds: 120));
        expect(n.builds, 2);
        retry();
        await t.pump();
        n.gate!.complete([]);
        await t.pumpAndSettle();
        expect(n.builds, 2);
        expect(find.text(_empty), findsOneWidget);
      },
    );
    testWidgets(
      'A retry immediately after a second activation in the same frame is single-flight',
      (t) async {
        final n = await _open(t);
        final retry = t.widget<FilledButton>(_button).onPressed!;
        retry();
        retry();
        await t.pumpAndSettle();
        expect(n.builds, 2);
        expect(find.text(_empty), findsOneWidget);
      },
    );
    testWidgets(
      'A load failure is announced without announcing the synthetic exception',
      (t) async {
        await _open(t);
        final status = t.getSemantics(find.text(_failed));
        expect(status.flagsCollection.isLiveRegion, isTrue);
        expect(status.label, _failed);
        expect(status.label, isNot(contains('synthetic')));
        expect(t.getSemantics(_button).flagsCollection.isButton, isTrue);
      },
    );
    testWidgets(
      'Arabic archive recovery is spoken RTL even though poster cards stay on the left',
      (t) async {
        await _open(t, archive: true);
        final status = t.getSemantics(find.text(_archiveFailed));
        expect(status.textDirection, TextDirection.rtl);
        expect(status.flagsCollection.isLiveRegion, isTrue);
        expect(
          Directionality.of(t.element(find.byType(TabBarView))),
          TextDirection.rtl,
        );
      },
    );
    testWidgets(
      'A shell switched away from a failed archive has no live status',
      (t) async {
        final shown = ValueNotifier(true);
        addTearDown(shown.dispose);
        await _open(t, archive: true, visible: shown);
        shown.value = false;
        await t.pumpAndSettle();
        expect(
          t
              .getSemantics(find.text(_archiveFailed))
              .flagsCollection
              .isLiveRegion,
          isFalse,
        );
      },
    );
    testWidgets(
      'The light selected tab clears the contrast target without repainting the retry control',
      (t) async {
        await _open(t, light: true);
        await captureArabicSurface(t, _boundary, 'queue-tabs-light');
        final bar = t.widget<TabBar>(find.byType(TabBar));
        final background = Theme.of(t.element(find.byType(DownloadsScreen)))
            .scaffoldBackgroundColor;
        expect(bar.labelColor, bar.indicatorColor);
        expect(
          (background.computeLuminance() + .05) /
              (bar.labelColor!.computeLuminance() + .05),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          Theme.of(t.element(_button)).colorScheme.primary,
          AppTheme.createLightTheme(null).colorScheme.primary,
        );
        await t.tap(find.text(_archive));
        await t.pumpAndSettle();
        expect(find.text(_archiveFailed), findsOneWidget);
      },
    );
    testWidgets(
      'The tablet title reserves a full line at 300 percent without covering the tabs',
      (t) async {
        await _open(t, size: const Size(920, 800), scale: 3, light: true);
        await captureArabicSurface(t, _boundary, 'queue-heading-wide');
        final heading = find.text(_title).first;
        final render = t.renderObject<RenderParagraph>(heading);
        final full = TextPainter(
          text: render.text,
          textDirection: TextDirection.rtl,
          textScaler: render.textScaler,
        )..layout(maxWidth: render.size.width);
        addTearDown(full.dispose);
        expect(render.size.height, greaterThanOrEqualTo(full.height - .5));
        expect(
          t.getBottomLeft(heading).dy,
          lessThanOrEqualTo(t.getTopLeft(find.byType(FilterStyleTabBar)).dy),
        );
        await t.tap(_button);
        await t.pumpAndSettle();
        expect(find.text(_empty), findsOneWidget);
      },
    );
    testWidgets(
      'Wide downloads has a unique heading separate from its first tab',
      (t) async {
        await _open(t, size: const Size(1024, 768), failure: false);
        expect(
          t.getSemantics(find.text(_title).first).flagsCollection.isHeader,
          isTrue,
        );
        expect(
          t.getSemantics(find.text(_title).last).flagsCollection.isHeader,
          isFalse,
        );
      },
    );
    testWidgets(
      'The phone keeps the complete Arabic titles at large type beside the drawer',
      (t) async {
        var menus = 0;
        await _open(
          t,
          size: const Size(320, 725),
          scale: 2.2,
          light: true,
          failure: false,
          onMenu: () => menus++,
        );
        await captureArabicSurface(t, _boundary, 'queue-tabs-phone');
        for (final label in [_title, _archive]) {
          final text = t.renderObject<RenderParagraph>(find.text(label));
          expect(text.didExceedMaxLines, isFalse, reason: label);
          final full = TextPainter(
            text: text.text,
            textDirection: TextDirection.rtl,
            textScaler: text.textScaler,
            maxLines: 1,
          )..layout();
          addTearDown(full.dispose);
          expect(text.size.width, greaterThanOrEqualTo(full.width - .5));
        }
        await t.tap(find.byKey(const ValueKey('app-side-menu-button')));
        await t.pumpAndSettle();
        expect(menus, 1);
        await t.tap(find.text(_archive));
        await t.pumpAndSettle();
        expect(find.text('لا توجد تنزيلات مكتملة'), findsOneWidget);
      },
    );
    testWidgets(
      'Wide glyphs keep both equal tab targets reachable without scrolling',
      (t) async {
        await _open(t, size: const Size(300, 680), scale: 3, failure: false);
        final strip = t.getRect(find.byType(FilterStyleTabBar));
        final first = find.text(_title);
        final last = find.text(_archive);
        for (final label in [first, last]) {
          expect(label.hitTestable(), findsOneWidget);
          expect(t.getTopLeft(label).dx, greaterThanOrEqualTo(strip.left - .5));
          expect(t.getTopRight(label).dx, lessThanOrEqualTo(strip.right + .5));
        }
        expect(t.getCenter(first).dx, greaterThan(strip.center.dx));
        expect(t.getCenter(last).dx, lessThan(strip.center.dx));
        await t.tap(last);
        await t.pumpAndSettle();
        expect(find.text('لا توجد تنزيلات مكتملة'), findsOneWidget);
        await t.tap(first);
        await t.pumpAndSettle();
        expect(find.text(_empty), findsOneWidget);
      },
    );
    testWidgets(
      'Large-type tablet tab captions have room for ascenders and descenders',
      (t) async {
        await _open(t, size: const Size(920, 800), scale: 3, failure: false);
        final label = find.text(_archive);
        final render = t.renderObject<RenderParagraph>(label);
        final full = TextPainter(
          text: render.text,
          textDirection: TextDirection.rtl,
          textScaler: render.textScaler,
        )..layout(maxWidth: render.size.width);
        addTearDown(full.dispose);
        expect(render.size.height, greaterThanOrEqualTo(full.height - .5));
        await t.tap(label);
        await t.pumpAndSettle();
        expect(find.text('لا توجد تنزيلات مكتملة'), findsOneWidget);
      },
    );
    testWidgets(
      'A narrow enlarged Windows title bar remains below the caption reservation',
      (t) async {
        debugWindowControlsInsetOverride = 128;
        addTearDown(() => debugWindowControlsInsetOverride = null);
        await _open(
          t,
          size: const Size(480, 640),
          scale: 2.5,
          light: true,
          failure: false,
        );
        final strip = find.byType(FilterStyleTabBar);
        expect(t.getTopRight(strip).dx, lessThanOrEqualTo(352));
        expect(t.getSize(find.byType(TabBarView)).width, 480);
        for (final label in [_title, _archive]) {
          final text = t.renderObject<RenderParagraph>(find.text(label));
          expect(text.didExceedMaxLines, isFalse, reason: label);
          final full = TextPainter(
            text: text.text,
            textDirection: TextDirection.rtl,
            textScaler: text.textScaler,
            maxLines: 1,
          )..layout();
          addTearDown(full.dispose);
          expect(text.size.width, greaterThanOrEqualTo(full.width - .5));
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  });
}
