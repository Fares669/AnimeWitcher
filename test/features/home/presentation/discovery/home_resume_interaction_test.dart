import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_section.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
// Exercise the same Material facade as the application.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phone_render.dart';

const _name = 'رحلة إلى المدينة';
const _heading = 'أكمل المشاهدة';
const _episode = 'الحلقة ١٢';
const _subtitle = 'لقاء على الجسر';
const _remove = 'حذف من أكمل المشاهدة';
const _clear = 'مسح الكل';
const _film = MultimediaContentType.movie;
const _live = MultimediaContentType.livestream;

HistoryItem _history({
  String name = _name,
  String source = 'mock-1',
  String? primary = _episode,
  String? subtitle = _subtitle,
  int? number = 12,
  String url = '/series/1',
  MultimediaContentType type = MultimediaContentType.anime,
  int position = 45,
}) => HistoryItem(
  item: MultimediaItem(
    title: name,
    provider: source,
    url: url,
    posterUrl: '',
    contentType: type,
    syncData: const {'englishTitle': 'Sky City'},
  ),
  position: position,
  duration: 100,
  timestamp: 0,
  episode: number,
  episodeTitle: subtitle,
  episodeServerName: primary,
  lastEpisodeUrl: '/episodes/$number',
);

List<HistoryItem> _series(int count, {String source = 'mock-1'}) => [
  for (var i = 1; i <= count; i++)
    _history(name: 'مسلسل $i', source: source, url: '/series/$i'),
];

class _Queue extends ContinueWatchingNotifier {
  final removed = <MultimediaItem>[];
  int clears = 0;
  Completer<void>? removal;
  Completer<void>? clear;

  @override
  List<HistoryItem> build() => const [];

  @override
  Future<void> removeForItem(MultimediaItem item) async {
    removed.add(item);
    await removal?.future;
  }

  @override
  Future<void> clearAllFor(String? providerId) async {
    clears++;
    await clear?.future;
  }
}

class _Launcher extends PlaybackLauncher {
  _Launcher(super.ref);
  final plays = <HistoryItem>[];
  Completer<void>? hold;
  @override
  Future<void> playFromContinueWatching(
    BuildContext context,
    HistoryItem history, {
    BuildContext? ownerContext,
    bool Function()? canContinue,
  }) async {
    plays.add(history);
    await hold?.future;
  }
}

class _Alerts extends NotificationService {
  final errors = <String>[];
  final successes = <String>[];
  @override
  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) => errors.add(message);
  @override
  void showSuccess(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) => successes.add(message);
}

final _cards = find.byType(ContinueWatchingCard);
final _firstCard = _cards.first;
Finder _label(String text) =>
    find.descendant(of: _firstCard, matching: find.text(text));
RenderParagraph _text(WidgetTester t, Finder label) =>
    t.renderObject<RenderParagraph>(
      find.descendant(of: label, matching: find.byType(RichText)),
    );
Finder _removeTile() => find.text(_remove).hitTestable();
Finder _confirmClear() => find.text(_clear).hitTestable().last;

Future<void> _pump(WidgetTester t) async {
  await t.pump();
  for (int i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 90));
  }
}

class _Rail {
  _Rail(List<HistoryItem> items) : feed = ValueNotifier(items);
  final ValueNotifier<List<HistoryItem>> feed;
  final queue = _Queue();
  final alerts = _Alerts();
  late _Launcher launcher;

  Future<void> start(
    WidgetTester t, {
    double width = 390,
    double height = 844,
    double scale = 1,
    bool bright = false,
  }) async {
    t.view.physicalSize = Size(width, height);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(alerts.dispose);
    addTearDown(feed.dispose);
    await useDiscoveryFonts(t);
    final theme = AppTheme.createDarkTheme(null);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          activeProviderProvider.overrideWithValue(null),
          continueWatchingProvider.overrideWith(() => queue),
          notificationServiceProvider.overrideWithValue(alerts),
          playbackLauncherProvider.overrideWith(
            (ref) => launcher = _Launcher(ref),
          ),
        ],
        child: MaterialApp(
          theme: theme.copyWith(
            platform: TargetPlatform.iOS,
            colorScheme: bright
                ? theme.colorScheme.copyWith(surfaceContainer: Colors.white)
                : null,
          ),
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: RepaintBoundary(
                key: phoneRegion,
                child: ColoredBox(
                  color: theme.scaffoldBackgroundColor,
                  child: ValueListenableBuilder<List<HistoryItem>>(
                    valueListenable: feed,
                    builder: (context, items, _) =>
                        ContinueWatchingSection(title: _heading, items: items),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await _pump(t);
    final scope = ProviderScope.containerOf(
      t.element(find.byType(ContinueWatchingSection)),
      listen: false,
    );
    scope.read(playbackLauncherProvider);
  }

  ScrollController scroll(WidgetTester t) =>
      t.widget<PagedRail>(find.byType(PagedRail)).controller!;
  void jump(WidgetTester t, int index) => scroll(t)
      .jumpTo(t.widget<PagedRail>(find.byType(PagedRail)).itemExtent * index);

  Future<void> actions(WidgetTester t) async {
    await t.longPress(_firstCard);
    await _pump(t);
    expect(_removeTile(), findsOneWidget);
  }

  Future<void> removing(WidgetTester t) async {
    queue.removal = Completer<void>();
    await actions(t);
    await t.tap(_removeTile());
    await _pump(t);
    expect(queue.removed, hasLength(1));
  }
}

Future<double> _contrast(
  WidgetTester t,
  Finder label, {
  bool badge = false,
}) async {
  final panel = find.byKey(phoneRegion);
  final boundary = t.renderObject<RenderRepaintBoundary>(panel);
  final origin = t.getTopLeft(panel);
  final x =
      ((badge ? t.getRect(label).left - 3 : t.getRect(_firstCard).left + 7) -
              origin.dx)
          .round();
  final y = (t.getCenter(label).dy - origin.dy).round();
  final foreground = t.widget<Text>(label).style!.color!;
  final color = (await t.runAsync(() async {
    final frame = await boundary.toImage();
    try {
      final rgba = (await frame.toByteData())!;
      final at = (y * frame.width + x) * 4;
      return Color.fromARGB(
        rgba.getUint8(at + 3),
        rgba.getUint8(at),
        rgba.getUint8(at + 1),
        rgba.getUint8(at + 2),
      );
    } finally {
      frame.dispose();
    }
  }))!;
  final a = Color.alphaBlend(foreground, color).computeLuminance() + .05;
  final b = color.computeLuminance() + .05;
  return a > b ? a / b : b / a;
}

void main() {
  testWidgets(
    'Home resume: An Arabic title keeps the proper reading direction in film and series captions',
    (t) async {
      final h = _Rail([
        _history(type: _film, number: null, primary: null, subtitle: null),
      ]);
      await h.start(t);
      expect(_text(t, _label(_name)).textDirection, TextDirection.rtl);
      h.feed.value = [_history()];
      await _pump(t);
      expect(_text(t, _label(_name)).textDirection, TextDirection.rtl);
    },
  );
  testWidgets(
    'Home resume: Foreign source labels preserve their spelling, punctuation and reading order',
    (t) async {
      const era = '  Episode 0002.50  ';
      const story = '2: Evening in the City.';
      final h = _Rail([_history(primary: era, subtitle: story)]);
      await h.start(t);
      expect(_text(t, _label(era)).textDirection, TextDirection.ltr);
      expect(_text(t, _label(story)).textDirection, TextDirection.ltr);
      await t.tap(_label(era));
      await _pump(t);
      expect(h.launcher.plays.single.episodeServerName, era);
    },
  );
  testWidgets(
    'Home resume: A film with stale episodic metadata does not lose its actual title',
    (t) async {
      final h = _Rail([_history(type: _film)]);
      await h.start(t);
      expect(_label(_name).hitTestable(), findsOneWidget);
      expect(_label(_episode), findsNothing);
      expect(_label(_subtitle), findsNothing);
      await t.tap(_firstCard);
      await _pump(t);
      expect(h.launcher.plays.single.item.contentType, _film);
    },
  );
  testWidgets(
    'Home resume: Empty translated film names recover the available catalogue title',
    (t) async {
      final h = _Rail([
        _history(
          type: _film,
          name: ' ',
          primary: null,
          subtitle: null,
          number: null,
        ),
      ]);
      await h.start(t);
      expect(_label('Sky City').hitTestable(), findsOneWidget);
      await t.tap(_label('Sky City'));
      await _pump(t);
      expect(h.launcher.plays.single.item.url, '/series/1');
    },
  );
  testWidgets(
    'Home resume: A provider repeating the work name as a subtitle only shows it once',
    (t) async {
      final h = _Rail([_history(subtitle: _name)]);
      await h.start(t);
      expect(_label(_name), findsOneWidget);
      expect(_label(_episode), findsOneWidget);
    },
  );
  testWidgets(
    'Home resume: At three times Arabic text the full three-line block and progress remain inside the card',
    (t) async {
      final h = _Rail([_history(name: 'المدينة', subtitle: 'اللقاء')]);
      await h.start(t, scale: 3);
      await captureDiscovery(t, 'resume-3x');
      final bounds = t.getRect(_firstCard);
      final first = t.getRect(_label('المدينة'));
      final last = t.getRect(_label('اللقاء'));
      final marker = t.getRect(find.byType(LinearProgressIndicator));
      expect(first.top - bounds.top, greaterThanOrEqualTo(8));
      expect(last.bottom, lessThanOrEqualTo(marker.top - 4));
      expect(t.takeException(), isNull);
      await t.tap(_label('المدينة'));
      await _pump(t);
      expect(h.launcher.plays.single.episode, 12);
    },
  );
  testWidgets(
    'Home resume: Narrow split views fully expose one poster and snap cleanly to the second',
    (t) async {
      final h = _Rail(_series(3));
      await h.start(t, width: 270);
      await captureDiscovery(t, 'resume-narrow');
      final first = t.getRect(_firstCard);
      expect(first.left, greaterThanOrEqualTo(16));
      expect(first.right, lessThanOrEqualTo(254));
      await t.timedDragFrom(
        first.center,
        const Offset(206, 0),
        const Duration(milliseconds: 620),
      );
      await t.pumpAndSettle();
      final second = find.text('مسلسل 2').hitTestable();
      expect(second, findsOneWidget);
      await t.tap(second);
      await _pump(t);
      expect(h.launcher.plays.single.item.url, '/series/2');
    },
  );
  testWidgets(
    'Home resume: Bright art cannot wash out the series name and supporting text',
    (t) async {
      final h = _Rail([_history()]);
      await h.start(t, bright: true, scale: 1.6);
      await captureDiscovery(t, 'resume-bright');
      final ratios = [
        for (final text in [_name, _episode, _subtitle])
          await _contrast(t, _label(text)),
      ];
      debugPrint('resume caption contrast=$ratios');
      expect(ratios, everyElement(greaterThanOrEqualTo(4.5)));
    },
  );
  testWidgets(
    'Home resume: The bottom scrim blends smoothly into bright art without a hard line',
    (t) async {
      final h = _Rail([_history(subtitle: null)]);
      await h.start(t, bright: true);
      await captureDiscovery(t, 'resume-scrim-smooth');
      final panel = find.byKey(phoneRegion);
      final boundary = t.renderObject<RenderRepaintBoundary>(panel);
      final origin = t.getTopLeft(panel);
      final card = t.getRect(_firstCard);
      final x = (card.left + 7 - origin.dx).round();
      final topY = (card.top + 8 - origin.dy).round();
      final bottomY = (card.bottom - 8 - origin.dy).round();
      final channels = (await t.runAsync(() async {
        final frame = await boundary.toImage();
        try {
          final rgba = (await frame.toByteData())!;
          return [
            for (var y = topY; y <= bottomY; y++)
              rgba.getUint8((y * frame.width + x) * 4),
          ];
        } finally {
          frame.dispose();
        }
      }))!;
      var maxDrop = 0;
      for (var i = 1; i < channels.length; i++) {
        final drop = channels[i - 1] - channels[i];
        if (drop > maxDrop) maxDrop = drop;
      }
      // Keep the upper art bright while fading gradually into the dark bottom.
      expect(channels.first, greaterThanOrEqualTo(195));
      expect(channels.last, lessThanOrEqualTo(40));
      // A smooth multi-stop scrim drops at most a few levels per logical pixel;
      // a sharp edge over 20dp drops 8+ levels per pixel.
      expect(maxDrop, lessThanOrEqualTo(3));
      for (final text in [_name, _episode]) {
        expect(await _contrast(t, _label(text)), greaterThanOrEqualTo(4.5));
      }
    },
  );
  testWidgets(
    'Home resume: Small live text remains readable against its badge',
    (t) async {
      final h = _Rail([_history(type: _live)]);
      await h.start(t);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      final badge = _label('مباشر');
      final ratio = await _contrast(t, badge, badge: true);
      debugPrint('home live contrast=$ratio');
      expect(ratio, greaterThanOrEqualTo(4.5));
    },
  );
  testWidgets(
    'Home resume: A screen-reader button opens the saved episode and still exposes long press',
    (t) async {
      final h = _Rail([_history()]);
      await h.start(t);
      final node = t.getSemantics(_firstCard);
      final data = node.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(data.hasAction(SemanticsAction.longPress), isTrue);
      node.owner!.performAction(node.id, SemanticsAction.tap);
      await _pump(t);
      expect(h.launcher.plays.single.lastEpisodeUrl, '/episodes/12');
    },
  );
  testWidgets(
    'Home resume: The action sheet has a heading that follows the selected title language',
    (t) async {
      const title = '2026: New Summer.';
      final h = _Rail([_history(name: title)]);
      await h.start(t);
      await h.actions(t);
      final header = find.text(title).hitTestable();
      expect(header, findsOneWidget);
      expect(_text(t, header).textDirection, TextDirection.ltr);
      expect(
        t.getSemantics(header).getSemanticsData().flagsCollection.isHeader,
        isTrue,
      );
    },
  );
  testWidgets(
    'Home resume: Narrow preview menus wrap large accessibility labels without losing any action',
    (t) async {
      final h = _Rail([_history(name: 'المدينة', subtitle: 'اللقاء')]);
      await h.start(t, width: 320, scale: 2.5);
      await h.actions(t);
      final artwork = t.getRect(find.byKey(const ValueKey('continue-preview-episode-art')));
      final menu = t.getRect(find.byKey(const ValueKey('continue-preview-actions')));
      expect(menu.right, closeTo(artwork.right, .1));
      expect(menu.width, lessThanOrEqualTo(artwork.width + .1));
      expect(menu.bottom, lessThan(844));
      var wraps = false;
      for (final label in ['فتح الحلقة', 'عرض التفاصيل', _remove]) {
        final finder = find.text(label).hitTestable();
        expect(finder, findsOneWidget);
        final paragraph = t.renderObject<RenderParagraph>(finder);
        final painter = TextPainter(
          text: paragraph.text,
          textDirection: paragraph.textDirection,
          textScaler: paragraph.textScaler,
          textAlign: paragraph.textAlign,
        )..layout(maxWidth: paragraph.size.width);
        try {
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(paragraph.size.height + 1, greaterThanOrEqualTo(painter.height));
          wraps = wraps || painter.computeLineMetrics().length > 1;
        } finally {
          painter.dispose();
        }
      }
      expect(wraps, isTrue);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Home resume: The removal action names the affected title and does not target a sibling',
    (t) async {
      final h = _Rail(_series(2));
      await h.start(t);
      await h.actions(t);
      final action = t.getSemantics(_removeTile());
      expect(
        action.getSemanticsData().label,
        contains('حذف مسلسل 1 من أكمل المشاهدة'),
      );
      action.owner!.performAction(action.id, SemanticsAction.tap);
      await _pump(t);
      expect(h.queue.removed.single.url, '/series/1');
      expect(h.launcher.plays, isEmpty);
    },
  );
  testWidgets(
    'Home resume: Clear all specifies this rail before opening confirmation',
    (t) async {
      final h = _Rail(_series(2));
      await h.start(t);
      final clear = find.text(_clear).hitTestable();
      expect(
        t.getSemantics(clear).getSemanticsData().label,
        contains(_heading),
      );
      await t.tap(clear);
      await _pump(t);
      await t.tap(find.text('إلغاء').hitTestable());
      await _pump(t);
      expect(h.queue.clears, 0);
    },
  );
  testWidgets(
    'Home resume: Delayed clearing shows a single announced busy state and returns to idle',
    (t) async {
      final h = _Rail(_series(2));
      await h.start(t);
      h.queue.clear = Completer<void>();
      await t.tap(find.text(_clear).hitTestable());
      await _pump(t);
      await t.tap(_confirmClear());
      await _pump(t);
      expect(h.queue.clears, 1);
      expect(find.bySemanticsLabel(RegExp('جارٍ مسح')), findsOneWidget);
      h.queue.clear!.complete();
      await _pump(t);
      expect(find.bySemanticsLabel(RegExp('جارٍ مسح')), findsNothing);
      expect(find.text(_clear).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'Home resume: A pending removal prevents competing playback and a failed save restores access',
    (t) async {
      final h = _Rail([_history()]);
      await h.start(t);
      await h.removing(t);
      final preview = find.byKey(const ValueKey('continue-watching-preview'));
      // While saving, neither outside taps nor system Back nor playback
      // actions can dismiss the lock and race a competing resume.
      await t.tapAt(const Offset(2, 2));
      await _pump(t);
      expect(preview, findsOneWidget);
      await Navigator.of(t.element(preview)).maybePop();
      await _pump(t);
      expect(preview, findsOneWidget);
      await t.tapAt(t.getCenter(find.text('فتح الحلقة')));
      await _pump(t);
      expect(h.launcher.plays, isEmpty);
      h.queue.removal!.completeError(StateError('synthetic rejection'));
      await _pump(t);
      expect(h.alerts.errors, hasLength(1));
      expect(preview, findsNothing);
      expect(_firstCard.hitTestable(), findsOneWidget);
      await t.tap(_firstCard);
      await _pump(t);
      expect(h.launcher.plays.single.lastEpisodeUrl, '/episodes/12');
    },
  );
  testWidgets(
    'Home resume: Unexpected launch failure is friendly, scoped and retryable',
    (t) async {
      final h = _Rail([_history()]);
      await h.start(t);
      h.launcher.hold = Completer<void>();
      await t.tap(_firstCard);
      await _pump(t);
      h.launcher.hold!.completeError(StateError('mock-account-identifier'));
      await _pump(t);
      expect(t.takeException(), isNull);
      expect(h.alerts.errors, hasLength(1));
      expect(
        h.alerts.errors.single,
        isNot(contains('mock-account-identifier')),
      );
      h.launcher.hold = null;
      await t.tap(_firstCard);
      await _pump(t);
      expect(h.launcher.plays, hasLength(2));
    },
  );
  testWidgets(
    'Home resume: Rapid repeated taps while opening still coalesce into one launcher call',
    (t) async {
      final h = _Rail([_history()]);
      await h.start(t);
      h.launcher.hold = Completer<void>();
      await t.tap(_firstCard);
      await t.tap(_firstCard);
      await _pump(t);
      expect(h.launcher.plays, hasLength(1));
      h.launcher.hold!.complete();
      await _pump(t);
    },
  );
  testWidgets(
    'Home resume: Equal links in different providers cannot share the pending-open lock',
    (t) async {
      final h = _Rail([_history()]);
      await h.start(t);
      final first = h.launcher.hold = Completer<void>();
      await t.tap(_firstCard);
      await _pump(t);
      h.feed.value = [_history(source: 'mock-B', name: 'البديل')];
      await _pump(t);
      h.launcher.hold = null;
      await t.tap(_label('البديل').hitTestable());
      await _pump(t);
      first.complete();
      await _pump(t);
      expect(h.launcher.plays.map((entry) => entry.item.provider), [
        'mock-1',
        'mock-B',
      ]);
    },
  );
  testWidgets(
    'Home resume: A phone only mounts the visible cards and a short lookahead',
    (t) async {
      final h = _Rail(_series(90));
      await h.start(t);
      debugPrint(
        'home resume initial mounted=${find.byType(ContinueWatchingCard, skipOffstage: false).evaluate().length}',
      );
      expect(
        find
            .byType(ContinueWatchingCard, skipOffstage: false)
            .evaluate()
            .length,
        lessThanOrEqualTo(4),
      );
      h.jump(t, 55);
      await _pump(t);
      expect(find.text('مسلسل 56').hitTestable(), findsOneWidget);
      await t.tap(find.text('مسلسل 56').hitTestable());
      await _pump(t);
      expect(h.launcher.plays.single.item.url, '/series/56');
    },
  );
  testWidgets(
    'Home resume: A provider switch starts the fresh queue at its first card',
    (t) async {
      final h = _Rail(_series(10));
      await h.start(t);
      h.jump(t, 5);
      await _pump(t);
      expect(find.text('مسلسل 6').hitTestable(), findsOneWidget);
      h.feed.value = _series(10, source: 'mock-B');
      await _pump(t);
      expect(h.scroll(t).offset, 0);
      expect(find.text('مسلسل 1').hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'Home resume: A progress-only refresh keeps the viewer on the chosen card',
    (t) async {
      final h = _Rail(_series(10));
      await h.start(t);
      h.jump(t, 5);
      await _pump(t);
      final before = h.scroll(t).offset;
      final updated = _series(10);
      updated[5] = _history(name: 'مسلسل 6', url: '/series/6', position: 70);
      h.feed.value = updated;
      await _pump(t);
      expect(h.scroll(t).offset, before);
      final card = find.ancestor(
        of: find.text('مسلسل 6').hitTestable(),
        matching: find.byType(ContinueWatchingCard),
      );
      final bar = find.descendant(
        of: card,
        matching: find.byType(LinearProgressIndicator),
      );
      expect(t.widget<LinearProgressIndicator>(bar).value, 0.70);
    },
  );
  testWidgets(
    'Home resume: A sole phone card cannot scroll into a phantom trailing gutter',
    (t) async {
      final h = _Rail([_history()]);
      await h.start(t, width: 320);
      expect(h.scroll(t).position.maxScrollExtent, 0);
      expect(t.getSize(_firstCard).width, 280);
    },
  );
  void bump(WidgetTester t, {bool profile = false}) {
    final context = t.element(find.byType(ContinueWatchingSection));
    ProviderScope.containerOf(context, listen: false)
        .read(accountDataRevisionProvider.notifier)
        .bump(fromProfileUpdate: profile);
  }

  Future<void> startClear(WidgetTester t) async {
    await t.tap(find.text(_clear).hitTestable());
    await _pump(t);
    expect(_confirmClear(), findsOneWidget);
  }

  Future<void> confirm(WidgetTester t) async {
    await t.tap(_confirmClear());
    await _pump(t);
  }

  testWidgets(
    'Resume ownership: An old confirmation cannot erase the newly active history',
    (t) async {
      final h = _Rail(_series(2));
      await h.start(t);
      await startClear(t);
      bump(t);
      h.feed.value = _series(2, source: 'mock-B');
      await _pump(t);
      await confirm(t);
      expect(h.queue.clears, 0);
      expect(h.alerts.successes, isEmpty);
      await startClear(t);
      await confirm(t);
      expect(h.queue.clears, 1);
    },
  );

  testWidgets(
    'Resume ownership: A stale sheet cannot remove a matching URL from another account',
    (t) async {
      final h = _Rail(_series(2));
      await h.start(t);
      await h.actions(t);
      bump(t);
      await _pump(t);
      await t.tap(_removeTile());
      await _pump(t);
      expect(h.queue.removed, isEmpty);
      await h.actions(t);
      await t.tap(_removeTile());
      await _pump(t);
      expect(h.queue.removed.single.url, '/series/1');
    },
  );

  testWidgets(
    'Resume ownership: A successful delayed deletion cannot disclose a previous profile title',
    (t) async {
      const title = 'العنوان الخاص';
      final h = _Rail([_history(name: title)]);
      await h.start(t);
      await h.removing(t);
      bump(t);
      h.feed.value = [_history(name: 'عمل آخر')];
      await _pump(t);
      h.queue.removal!.complete();
      await _pump(t);
      expect(h.alerts.successes, isEmpty);
      expect(h.alerts.errors, isEmpty);
      expect(_label('عمل آخر').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'Resume ownership: A rejected clear cannot send a misleading failure to the next account',
    (t) async {
      final h = _Rail(_series(2));
      await h.start(t);
      h.queue.clear = Completer<void>();
      await startClear(t);
      await confirm(t);
      expect(h.queue.clears, 1);
      bump(t);
      h.queue.clear!.completeError(StateError('mock previous account'));
      await _pump(t);
      expect(h.alerts.errors, isEmpty);
      expect(find.text(_clear).hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Resume ownership: Clearing an old queue requires a new confirmation after more works arrive',
    (t) async {
      final h = _Rail(_series(2));
      await h.start(t);
      await startClear(t);
      h.feed.value = _series(3);
      await _pump(t);
      await confirm(t);
      expect(h.queue.clears, 0);
      expect(h.alerts.errors.single, isNotEmpty);
      await startClear(t);
      await confirm(t);
      expect(h.queue.clears, 1);
    },
  );

  testWidgets(
    'Resume ownership: A freshened episode for the same work does not break clear approval',
    (t) async {
      final h = _Rail(_series(2));
      await h.start(t);
      await startClear(t);
      h.feed.value = [
        _history(name: 'مسلسل 2', url: '/series/2', number: 25),
        _history(name: 'مسلسل 1'),
      ];
      await _pump(t);
      await confirm(t);
      expect(h.queue.clears, 1);
      expect(h.alerts.errors, isEmpty);
    },
  );

  testWidgets(
    'Resume ownership: A profile image refresh need not discard a valid removal',
    (t) async {
      final h = _Rail(_series(2));
      await h.start(t);
      await h.actions(t);
      bump(t, profile: true);
      await t.tap(_removeTile());
      await _pump(t);
      expect(h.queue.removed.single.url, '/series/1');
      expect(h.alerts.successes.single, contains('مسلسل 1'));
    },
  );

  testWidgets(
    'Resume ownership: A second profile edit cannot reauthorize an already invalidated action',
    (t) async {
      final h = _Rail(_series(2));
      await h.start(t);
      await h.actions(t);
      bump(t);
      bump(t, profile: true);
      await t.tap(_removeTile());
      await _pump(t);
      expect(h.queue.removed, isEmpty);
    },
  );
}
