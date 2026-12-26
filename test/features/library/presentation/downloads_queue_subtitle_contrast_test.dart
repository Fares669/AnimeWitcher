import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
// Match the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderParagraph, RenderRepaintBoundary;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/arabic_surface_capture.dart';

const _active = 'fixture:active';
const _paused = 'fixture:paused';
const _openDownloads = ValueKey<String>('open-downloads');
const _clearSelection = ValueKey<String>('downloads-clear-selection');
const _speed = '0×  40%';

class _Queue extends DownloadsNotifier {
  _Queue(this.english);

  final bool english;
  final pauseCalls = <String>[];

  @override
  Future<List<DownloadItem>> build() async => [
    for (final (id, number, title, name, status) in [
      (
        _active,
        8,
        english ? 'Train at dusk' : 'قطار المساء',
        english ? 'The city bridge' : 'جسر المدينة',
        TaskStatus.running,
      ),
      (
        _paused,
        3,
        english ? 'Tales of the sea' : 'حكايات البحر',
        english ? 'After the storm' : 'بعد العاصفة',
        TaskStatus.paused,
      ),
    ])
      DownloadItem(
        task: DownloadTaskPresentation(
          taskId: id,
          url: 'https://downloads.invalid/$id',
          filename: '$number.mp4',
        ),
        item: MultimediaItem(
          title: title,
          url: '$id-work',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
        ),
        episode: Episode(name: name, url: '$id-episode', episode: number),
        status: status,
        progress: .4,
        totalBytes: 123000000,
        activeConnections: 0,
        timestamp: number,
      ),
  ];

  @override
  Future<void> pauseDownload(String taskId) async => pauseCalls.add(taskId);
}

Finder _inRow(String id, Finder matching) =>
    find.descendant(of: find.byKey(ValueKey(id)), matching: matching);

/// Read each paragraph’s actual ink (including opacity) against an opaque
/// card pixel sampled beside its line, clear of glyphs and the selection ring.
Future<double> _queueTextContrast(
  WidgetTester t,
  Key surface,
  Finder label,
) async {
  final card = find.ancestor(of: label, matching: find.byType(Card));
  final scaffold = find.ancestor(of: label, matching: find.byType(Scaffold));
  final theme = Theme.of(t.element(label));
  final background = Color.alphaBlend(
    t.widget<Card>(card).color!,
    t.widget<Scaffold>(scaffold).backgroundColor ??
        theme.scaffoldBackgroundColor,
  );
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(surface));
  final sample = boundary.globalToLocal(
    Offset(t.getRect(card).right - 8, t.getCenter(label).dy),
  );
  final painted = (await t.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final offset = (sample.dy.floor() * image.width + sample.dx.floor()) * 4;
      return Color.fromARGB(
        pixels.getUint8(offset + 3),
        pixels.getUint8(offset),
        pixels.getUint8(offset + 1),
        pixels.getUint8(offset + 2),
      );
    } finally {
      image.dispose();
    }
  }))!;
  expect(painted.a, 1);
  for (final (actual, expected) in [
    (painted.r, background.r),
    (painted.g, background.g),
    (painted.b, background.b),
  ]) {
    expect(actual, closeTo(expected, 1.01 / 255));
  }
  final ink = t.renderObject<RenderParagraph>(label).text.style!.color!;
  final textLum = Color.alphaBlend(ink, painted).computeLuminance();
  final bgLum = painted.computeLuminance();
  final (lighter, darker) = textLum > bgLum
      ? (textLum, bgLum)
      : (bgLum, textLum);
  final ratio = (lighter + .05) / (darker + .05);
  debugPrint(
    'DOWNLOAD_QUEUE_TEXT ${t.widget<Text>(label).data}: ink=$ink backdrop=$painted contrast=${ratio.toStringAsFixed(2)}:1',
  );
  return ratio;
}

void main() {
  setUpAll(loadArabicSurfaceFonts);

  for (final (palette, theme, english) in [
    ('dark', AppTheme.createDarkTheme(null), false),
    ('dark', AppTheme.createDarkTheme(null), true),
    ('light', AppTheme.createLightTheme(null), false),
    ('light', AppTheme.createLightTheme(null), true),
    ('ocean', AppTheme.createPaletteTheme(AppTheme.oceanPalette), false),
  ]) {
    testWidgets(
      'Queue work title and episode label stay readable on $palette (${english ? 'en' : 'ar'}) before and after selection',
      (t) async {
        t.view.physicalSize = const Size(390, 844);
        t.view.devicePixelRatio = 1;
        t.view.padding = const FakeViewPadding(top: 24, bottom: 20);
        t.platformDispatcher.textScaleFactorTestValue = 1;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final queue = _Queue(english);
        final locale = Locale(english ? 'en' : 'ar');
        final surface = GlobalKey();
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => Scaffold(
                body: Center(
                  child: Builder(
                    builder: (context) => TextButton(
                      key: _openDownloads,
                      onPressed: () => const DownloadsRoute().go(context),
                      child: Text(english ? 'Downloads' : 'التنزيلات'),
                    ),
                  ),
                ),
              ),
            ),
            GoRoute(
              path: '/downloads',
              builder: (context, state) =>
                  const DownloadsRoute().build(context, state),
            ),
          ],
        );
        addTearDown(router.dispose);
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              downloadsProvider.overrideWith(() => queue),
              downloadProgressProvider.overrideWith((_) => const {}),
              downloadManagerV2Provider.overrideWith(
                (_) => throw StateError('No real downloads in this test.'),
              ),
              deviceProfileProvider.overrideWith(
                (_) async => const DeviceProfile(),
              ),
            ],
            child: RepaintBoundary(
              key: surface,
              child: MaterialApp.router(
                routerConfig: router,
                debugShowCheckedModeBanner: false,
                locale: locale,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: theme,
              ),
            ),
          ),
        );
        await t.tap(find.byKey(_openDownloads));
        await t.pumpAndSettle();
        expect(find.byType(DownloadsScreen), findsOneWidget);
        final l10n = AppLocalizations.of(
          t.element(find.byType(DownloadsScreen)),
        )!;
        final active = find.byKey(const ValueKey(_active));
        final paused = find.byKey(const ValueKey(_paused));
        final activeElement = t.element(active);
        final pausedElement = t.element(paused);
        final title = _inRow(
          _active,
          find.text(english ? 'Train at dusk' : 'قطار المساء'),
        );
        final subtitle = _inRow(
          _active,
          find.text(
            english ? 'Episode 8: The city bridge' : 'حلقة 8: جسر المدينة',
          ),
        );
        final status = _inRow(_active, find.text(l10n.statusDownloading));
        final speed = _inRow(_active, find.text(_speed));
        final pause = _inRow(_active, find.byTooltip(l10n.pause));
        final delete = _inRow(_active, find.byTooltip(l10n.deleteDownload));
        final selected = _inRow(
          _active,
          find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.selected == true,
          ),
        );
        final otherSelected = _inRow(
          _paused,
          find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.selected == true,
          ),
        );
        final shots =
            'downloads-queue-contrast-$palette-${locale.languageCode}';

        expect(subtitle.hitTestable(), findsOneWidget);
        // Arabic text and tabs remain localized; queue cards intentionally keep
        // their poster-left physical order.
        expect(Localizations.localeOf(t.element(subtitle)), locale);
        final labelStyle = t.widget<Text>(subtitle).style!;
        expect(
          (
            labelStyle.fontSize,
            labelStyle.fontWeight,
            t.widget<Text>(subtitle).maxLines,
          ),
          (12, FontWeight.w600, 1),
        );
        expect(t.getTopLeft(subtitle).dy, greaterThan(t.getTopLeft(title).dy));
        final titleStyle = t.widget<Text>(title).style!;
        expect(
          (
            titleStyle.fontSize,
            titleStyle.fontWeight,
            t.widget<Text>(title).maxLines,
          ),
          (16, FontWeight.bold, 1),
        );
        if (theme.brightness == Brightness.dark) {
          expect(titleStyle.color, theme.colorScheme.primary);
        }
        final statusStyle = t.widget<Text>(status).style;
        final speedStyle = t.widget<Text>(speed).style;
        expect(pause.hitTestable(), findsOneWidget);
        expect(delete.hitTestable(), findsOneWidget);
        final ordinary = await _queueTextContrast(t, surface, subtitle);
        final ordinaryTitle = await _queueTextContrast(t, surface, title);
        await captureArabicSurface(t, surface, '$shots-normal');

        await t.longPress(title.hitTestable());
        await t.pumpAndSettle();
        expect(selected, findsOneWidget);
        expect(otherSelected, findsNothing);
        expect(t.element(active), same(activeElement));
        expect(t.element(paused), same(pausedElement));
        expect(subtitle.hitTestable(), findsOneWidget);
        expect(t.widget<Text>(subtitle).style, labelStyle);
        expect(t.widget<Text>(title).style, titleStyle);
        expect(t.widget<Text>(status).style, statusStyle);
        expect(t.widget<Text>(speed).style, speedStyle);
        expect(pause, findsNothing);
        expect(delete, findsNothing);
        final tinted = await _queueTextContrast(t, surface, subtitle);
        final tintedTitle = await _queueTextContrast(t, surface, title);
        await captureArabicSurface(t, surface, '$shots-selected');

        await t.tap(find.byKey(_clearSelection).hitTestable());
        await t.pumpAndSettle();
        expect(selected, findsNothing);
        expect(pause.hitTestable(), findsOneWidget);
        expect(delete.hitTestable(), findsOneWidget);
        expect(queue.pauseCalls, isEmpty);
        await t.tap(pause);
        await t.pumpAndSettle();
        expect(queue.pauseCalls, [_active]);
        expect(router.routeInformationProvider.value.uri.path, '/downloads');
        expect(t.takeException(), isNull);
        expect(
          [ordinary, tinted],
          everyElement(greaterThanOrEqualTo(4.5)),
          reason: 'Unselected and selected 12sp episode label',
        );
        expect(
          [ordinaryTitle, tintedTitle],
          everyElement(greaterThanOrEqualTo(4.5)),
          reason: 'Unselected and selected 16sp work title',
        );
      },
      variant: const TargetPlatformVariant(<TargetPlatform>{
        TargetPlatform.iOS,
      }),
    );
  }
}
