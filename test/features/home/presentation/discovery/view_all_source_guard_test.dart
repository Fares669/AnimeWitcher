import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
// Use the same Material facade as ViewAllScreen.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phone_render.dart';

const _retry = 'إعادة المحاولة';
const _anime = MultimediaContentType.anime;
const _manga = MultimediaContentType.manga;
const _native = 'https://animewitcher.com/watch/';

MultimediaItem _entry(
  int number, {
  String? name,
  String? url,
  String source = 'local-a',
  MultimediaContentType type = _anime,
  int? year,
  String? badge,
  Map<String, String>? headers,
}) => MultimediaItem(
  title: name ?? 'عنوان $number',
  url: url ?? '/collection/$number',
  posterUrl: '',
  provider: source,
  contentType: type,
  year: year,
  episodeBadge: badge,
  headers: headers,
);
List<MultimediaItem> _many(int count, {int first = 1}) => [
  for (var i = first; i < count + first; i++) _entry(i),
];
ProviderMediaPage _page(
  List<MultimediaItem> items, {
  int cursor = 0,
  bool more = false,
}) => ProviderMediaPage(items: items, nextOffset: cursor, hasMore: more);
Finder _card(String title) =>
    find.byWidgetPredicate((w) => w is MultimediaCard && w.title == title);
Finder get _cards => find.byType(MultimediaCard);
Finder get _grid => find.byType(GridView);
ScrollPosition _position(WidgetTester t) => t
    .state<ScrollableState>(
      find.descendant(of: _grid, matching: find.byType(Scrollable)),
    )
    .position;

class _Browse {
  _Browse(this.initial, {this.next, this.cursor});
  final List<MultimediaItem> initial;
  final int? cursor;
  final Future<ProviderMediaPage> Function(int)? next;
  final calls = <int>[];
  final picks = <MultimediaItem>[];
  late final ValueNotifier<ViewAllScreen> screen;

  Future<ProviderMediaPage> _load(int offset) async {
    calls.add(offset);
    return next!(offset);
  }

  ViewAllScreen build(List<MultimediaItem> items) => ViewAllScreen(
    title: 'أعمال الموسم',
    initialMediaList: items,
    category: ViewAllCategory.providerContent,
    forcePortrait: true,
    initialOffset: cursor,
    loadPage: next == null ? null : _load,
    onTap: picks.add,
  );

  Future<void> start(
    WidgetTester t, {
    Size size = const Size(390, 844),
    bool pending = false,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await useDiscoveryFonts(t);
    screen = ValueNotifier(build(initial));
    addTearDown(screen.dispose);
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        home: ValueListenableBuilder<ViewAllScreen>(
          valueListenable: screen,
          builder: (_, view, _) => view,
        ),
      ),
    );
    await t.pump();
    if (!pending) await t.pumpAndSettle();
  }

  Future<void> update(
    WidgetTester t,
    List<MultimediaItem> items, {
    bool pending = false,
  }) async {
    screen.value = build(items);
    await t.pump();
    await t.pump();
    if (!pending) await t.pumpAndSettle();
  }

  Future<void> finish(WidgetTester t) async {
    _position(t).jumpTo(_position(t).maxScrollExtent);
    await t.pumpAndSettle();
  }
}

void main() {
  testWidgets(
    'View All source: Equal relative paths from separate catalogues do not drop a work',
    (t) async {
      final b = _Browse([
        _entry(1),
        _entry(1, source: 'local-b', name: 'العمل الآخر'),
      ]);
      await b.start(t);
      expect(_cards, findsNWidgets(2));
      await t.tap(_card('العمل الآخر').hitTestable());
      expect(b.picks.single.provider, 'local-b');
    },
  );
  testWidgets(
    'View All source: Anime and manga using the same source slug remain separately actionable',
    (t) async {
      final b = _Browse([
        _entry(1),
        _entry(1, type: _manga, name: 'الفصل الأول'),
      ]);
      await b.start(t);
      expect(_cards, findsNWidgets(2));
      await t.tap(_card('الفصل الأول').hitTestable());
      expect(b.picks.single.contentType, _manga);
    },
  );
  testWidgets(
    'View All source: First-party aliases still collapse without losing the canonical selection',
    (t) async {
      final b = _Browse([
        _entry(1, url: '${_native}xyz'),
        _entry(2, url: 'https://www.animewitcher.com/watch/%78yz?episode=2'),
        _entry(3, url: '${_native}other/../xyz'),
      ]);
      await b.start(t);
      expect(_cards, findsOneWidget);
      await t.tap(_cards);
      expect(b.picks.single.url, '${_native}xyz');
    },
  );
  testWidgets(
    'View All source: A different network origin cannot mask a first-party work',
    (t) async {
      final b = _Browse([
        _entry(1, url: '${_native}same'),
        _entry(2, url: 'https://animewitcher.com:8443/watch/same'),
      ]);
      await b.start(t);
      expect(_cards, findsNWidgets(2));
      await t.tap(_card('عنوان 2'));
      expect(b.picks.single.url, contains(':8443/'));
    },
  );
  testWidgets(
    'View All source: An opaque link resembling a native index cannot consume the native entry',
    (t) async {
      final b = _Browse([
        _entry(1, url: 'animewitcher:watch:abcd'),
        _entry(2, url: '${_native}abcd'),
      ]);
      await b.start(t);
      expect(_cards, findsNWidgets(2));
      await t.tap(_card('عنوان 2'));
      expect(b.picks.single.url, '${_native}abcd');
    },
  );
  testWidgets(
    'View All source: Every continuation page uses the same scoped catalogue identity',
    (t) async {
      final b = _Browse(
        [_entry(1)],
        cursor: 50,
        next: (offset) async => _page([
          _entry(1, name: 'النسخة المكررة'),
          _entry(1, name: 'عنوان مختلف', source: 'local-b'),
        ]),
      );
      await b.start(t);
      expect(b.calls, [50]);
      expect(_card('النسخة المكررة'), findsNothing);
      expect(_card('عنوان مختلف'), findsOneWidget);
      await t.tap(_card('عنوان مختلف'));
      expect(b.picks.single.provider, 'local-b');
    },
  );
  testWidgets(
    'View All source: A route change during a poster press cannot dispatch the replacement catalogue',
    (t) async {
      final b = _Browse([_entry(1)]);
      await b.start(t);
      final down = await t.startGesture(t.getCenter(_cards));
      await t.pump(const Duration(milliseconds: 35));
      await b.update(t, [_entry(1, source: 'local-b')], pending: true);
      await down.up();
      await t.pumpAndSettle();
      expect(b.picks, isEmpty);
      await t.tap(_cards);
      expect(b.picks.single.provider, 'local-b');
    },
  );
  testWidgets(
    'View All source: A typed manga replacement updates the previously mounted anime destination',
    (t) async {
      final b = _Browse([_entry(1)]);
      await b.start(t);
      await b.update(t, [_entry(1, type: _manga)]);
      await t.tap(_cards);
      expect(b.picks.single.contentType, _manga);
      expect(t.widget<MultimediaCard>(_cards).manga, isTrue);
    },
  );
  testWidgets(
    'View All source: A corrected release year is painted even when catalogue equality ignores it',
    (t) async {
      final b = _Browse([_entry(1, year: 2021)]);
      await b.start(t);
      final before = t.widget<MultimediaCard>(_cards).year;
      expect(before, 2021);
      await b.update(t, [_entry(1, year: 2024)]);
      expect(t.widget<MultimediaCard>(_cards).year, 2024);
      expect(find.text('2021'), findsNothing);
    },
  );
  testWidgets(
    'View All source: A metadata update during a valid press hands off the refreshed request context',
    (t) async {
      final b = _Browse([
        _entry(1, headers: const {'X-Mock': 'old'}),
      ]);
      await b.start(t);
      final down = await t.startGesture(t.getCenter(_cards));
      await t.pump(const Duration(milliseconds: 30));
      await b.update(t, [
        _entry(1, headers: const {'X-Mock': 'current'}),
      ], pending: true);
      await down.up();
      await t.pumpAndSettle();
      expect(b.picks.single.headers, {'X-Mock': 'current'});
    },
  );
  testWidgets(
    'View All source: Correcting a shelf title preserves a loaded terminal page',
    (t) async {
      final b = _Browse(
        [_entry(1)],
        cursor: 4,
        next: (_) async => _page([_entry(2), _entry(3)]),
      );
      await b.start(t);
      expect(b.calls, [4]);
      await b.update(t, [_entry(1, name: 'عنوان منقح')]);
      expect(b.calls, [4]);
      expect(_card('عنوان منقح'), findsOneWidget);
      expect(_card('عنوان 3'), findsOneWidget);
      await t.tap(_card('عنوان 3'));
      expect(b.picks.single.url, '/collection/3');
    },
  );
  testWidgets(
    'View All source: A pending request already covers an episode badge refresh',
    (t) async {
      final pending = Completer<ProviderMediaPage>();
      final b = _Browse(
        [_entry(1, badge: 'حلقة ١')],
        cursor: 12,
        next: (_) => pending.future,
      );
      await b.start(t, pending: true);
      expect(b.calls, [12]);
      await b.update(t, [_entry(1, badge: 'حلقة ٢')], pending: true);
      pending.complete(_page([_entry(2)]));
      await t.pumpAndSettle();
      expect(b.calls, [12]);
      expect(t.widget<MultimediaCard>(_card('عنوان 1')).episodeBadge, 'حلقة ٢');
      expect(_card('عنوان 2'), findsOneWidget);
    },
  );
  testWidgets(
    'View All source: An offline failure is not silently retried when a display name changes',
    (t) async {
      var offline = true;
      final b = _Browse(
        [_entry(1)],
        cursor: 17,
        next: (offset) async {
          if (offline) throw StateError('private diagnostic');
          return _page([_entry(2)]);
        },
      );
      await b.start(t);
      expect(find.text(_retry).hitTestable(), findsOneWidget);
      await b.update(t, [_entry(1, name: 'العنوان المحدث')]);
      expect(b.calls, [17]);
      expect(find.textContaining('diagnostic'), findsNothing);
      offline = false;
      await t.tap(find.text(_retry).hitTestable());
      await t.pumpAndSettle();
      expect(b.calls, [17, 17]);
      expect(_card('عنوان 2'), findsOneWidget);
    },
  );
  testWidgets(
    'View All source: Editing catalogue metadata does not send a deep browser back to the beginning',
    (t) async {
      final b = _Browse(_many(90));
      await b.start(t);
      final position = _position(t);
      position.jumpTo(1270);
      await t.pumpAndSettle();
      final offset = position.pixels;
      expect(offset, greaterThan(0));
      final next = _many(90);
      next[5] = _entry(6, badge: 'حلقة ٣');
      await b.update(t, next);
      expect(_position(t).pixels, offset);
    },
  );
  testWidgets(
    'View All source: Updating repeated seed aliases cannot overwrite a continuation row',
    (t) async {
      final b = _Browse(
        [_entry(1), _entry(1, name: 'نسخة'), _entry(2)],
        cursor: 7,
        next: (_) async => _page([_entry(3)]),
      );
      await b.start(t);
      await b.update(t, [
        _entry(1, name: 'التحديث'),
        _entry(1, name: 'منسوخ'),
        _entry(2, year: 2024),
      ]);
      expect(_card('التحديث'), findsOneWidget);
      expect(_card('منسوخ'), findsNothing);
      expect(t.widget<MultimediaCard>(_card('عنوان 2')).year, 2024);
      expect(_card('عنوان 3'), findsOneWidget);
      expect(b.calls, [7]);
    },
  );
  testWidgets(
    'View All source: Removing rows from the initial source retires an unrelated continuation',
    (t) async {
      final b = _Browse(
        _many(2),
        cursor: 5,
        next: (offset) async => _page([_entry(offset)]),
      );
      await b.start(t);
      expect(b.calls, [5]);
      await b.update(t, [_entry(9)]);
      expect(b.calls, [5, 5]);
      expect(_card('عنوان 1'), findsNothing);
      expect(_card('عنوان 9'), findsOneWidget);
    },
  );
  testWidgets(
    'View All source: Expanding a short viewport fetches a continuation when scrolling becomes impossible',
    (t) async {
      final b = _Browse(
        _many(6),
        cursor: 11,
        next: (_) async => _page([_entry(7)]),
      );
      await b.start(t, size: const Size(390, 420));
      expect(b.calls, isEmpty);
      expect(_position(t).maxScrollExtent, greaterThan(0));
      t.view.physicalSize = const Size(390, 1000);
      await t.pumpAndSettle();
      expect(b.calls, [11]);
      expect(_card('عنوان 7').hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'View All source: A larger screen cannot restart a failed source without explicit retry',
    (t) async {
      final b = _Browse(
        _many(2),
        cursor: 13,
        next: (_) async => throw StateError('offline mock'),
      );
      await b.start(t);
      expect(b.calls, [13]);
      t.view.physicalSize = const Size(390, 1000);
      await t.pumpAndSettle();
      expect(b.calls, [13]);
      expect(find.text(_retry).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'View All source: Negative cursors cannot be sent to a provider',
    (t) async {
      final b = _Browse([], cursor: -8, next: (_) async => _page([_entry(1)]));
      await b.start(t);
      expect(b.calls, [0]);
      expect(_cards, findsOneWidget);
    },
  );
  testWidgets(
    'View All source: A terminal page can supply titles without inventing a continuation cursor',
    (t) async {
      final b = _Browse(
        _many(1),
        cursor: 71,
        next: (_) async => _page([_entry(2)]),
      );
      await b.start(t);
      expect(b.calls, [71]);
      expect(_cards, findsNWidgets(2));
      expect(find.text(_retry), findsNothing);
    },
  );
  testWidgets(
    'View All source: After a deep metadata edit the next page continues from its last cursor',
    (t) async {
      final b = _Browse(
        _many(24),
        cursor: 34,
        next: (offset) async {
          if (offset == 34) {
            return _page(_many(30, first: 25), cursor: 68, more: true);
          }
          return _page([_entry(55)], cursor: 69);
        },
      );
      await b.start(t);
      await b.finish(t);
      expect(b.calls, [34]);
      final updated = _many(24);
      updated[0] = _entry(1, name: 'نسخة محررة');
      await b.update(t, updated);
      await b.finish(t);
      expect(b.calls, [34, 68]);
      expect(_card('عنوان 55'), findsOneWidget);
    },
  );
}
