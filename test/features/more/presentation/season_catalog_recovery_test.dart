import 'dart:async';
import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/more/presentation/seasons_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoScrollBehavior;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../home/presentation/discovery/phone_render.dart';

const _current = 'صيف عام 2026';
const _historic = 'ربيع عام 2022';
const _archive = 'المواسم الأخرى';
const _empty = 'لا توجد أعمال في الموسم الحالي';
const _more = 'تحميل المزيد';
const _again = 'إعادة المحاولة';

ProviderSeasonConfig _config({String current = _current}) =>
    ProviderSeasonConfig(
      past: 'ربيع عام 2026',
      current: current,
      next: 'خريف عام 2026',
    );

MultimediaItem _item(String title) => MultimediaItem(
  title: title,
  url: 'https://fixture.invalid/${Uri.encodeComponent(title)}',
  posterUrl: '',
);

ProviderMediaPage _rows(
  List<String> labels, {
  int offset = 0,
  bool more = false,
}) => ProviderMediaPage(
  items: labels.map(_item).toList(),
  nextOffset: offset,
  hasMore: more,
);

class _CountedItems extends ListBase<MultimediaItem> {
  int reads = 0;
  @override
  int get length => 1;
  @override
  set length(int value) => throw UnsupportedError('read only');
  @override
  MultimediaItem operator [](int i) {
    reads++;
    return _item('متقاعد');
  }

  @override
  void operator []=(int i, MultimediaItem value) =>
      throw UnsupportedError('read only');
}

class _Catalogue extends WitanimeProvider {
  _Catalogue({this.config, this.archive, this.page})
    : super(
        (uri, {cancelToken}) async => throw StateError('Unexpected transport'),
      );
  final FutureOr<ProviderSeasonConfig> Function(int)? config;
  final FutureOr<List<String>> Function(int)? archive;
  final FutureOr<ProviderMediaPage> Function(String, int, int)? page;
  final seasons = <String>[];
  final offsets = <int>[];
  int configReads = 0;
  int archiveReads = 0;

  @override
  Future<ProviderSeasonConfig> getSeasonConfig() async {
    configReads++;
    return config?.call(configReads) ?? _config();
  }

  @override
  Future<List<String>> getAllSeasons({bool refresh = false}) async {
    archiveReads++;
    return archive?.call(archiveReads) ?? const [_historic];
  }

  @override
  Future<ProviderMediaPage> getSeasonPage(
    String season, {
    int offset = 0,
    int limit = 30,
  }) async {
    offsets.add(offset);
    seasons.add(season);
    return page?.call(season, offset, offsets.length) ?? _rows(['عمل $season']);
  }
}

class _Selection extends ActiveProvider {
  _Selection(this.provider);
  final _Catalogue provider;
  @override
  AnimeWitcherProvider? build() => provider;
  void choose(_Catalogue next) => state = next;
}

Future<void> _pump(WidgetTester t) async {
  for (int i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<_Selection> _open(
  WidgetTester t,
  _Catalogue catalogue, {
  bool settle = true,
  bool bounce = false,
  Size size = const Size(390, 844),
  double scale = 1,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  final selection = _Selection(catalogue);
  await t.pumpWidget(
    ProviderScope(
      overrides: [activeProviderProvider.overrideWith(() => selection)],
      child: MaterialApp(
        scrollBehavior: bounce ? const CupertinoScrollBehavior() : null,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => RepaintBoundary(
          key: phoneRegion,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
        home: const SeasonsScreen(),
      ),
    ),
  );
  if (settle) {
    await t.pumpAndSettle();
  } else {
    await _pump(t);
  }
  return selection;
}

Future<void> _tab(WidgetTester t, String label, {bool settle = true}) async {
  final text = find.text(label);
  if (text.hitTestable().evaluate().isEmpty) {
    await t.ensureVisible(text.first);
    await t.pump();
  }
  await t.tap(text.hitTestable().first);
  if (settle) {
    await t.pumpAndSettle();
  } else {
    await _pump(t);
  }
}

Finder _year(int year) => find.byKey(ValueKey('other-season-year-$year'));
Finder _season(int year, String title) => find.descendant(
  of: find.ancestor(of: _year(year), matching: find.byType(Column)).first,
  matching: find.widgetWithText(FilledButton, title),
);

Finder get _continue => find
    .byWidgetPredicate(
      (w) =>
          w is IconButton && w.tooltip == _more || w is Text && w.data == _more,
    )
    .hitTestable();
Finder get _retry => find
    .byWidgetPredicate(
      (w) =>
          w is IconButton && w.tooltip == _again ||
          w is Text && w.data == _again,
    )
    .hitTestable();

Future<void> _end(WidgetTester t, {double before = 1}) async {
  final grid = find
      .descendant(
        of: find.byType(CustomScrollView).hitTestable().first,
        matching: find.byType(Scrollable),
      )
      .first;
  final pos = t.state<ScrollableState>(grid).position;
  pos.jumpTo(pos.maxScrollExtent - before);
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'A season refresh failure stays in the page instead of escaping the callback',
    (t) async {
      final api = _Catalogue(
        config: (i) {
          if (i == 2) throw StateError('offline');
          return _config();
        },
      );
      await _open(t, api);
      final refresh = t.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator).hitTestable().first,
      );
      unawaited(refresh.show());
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(_retry, findsOneWidget);
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(api.configReads, 3);
      expect(find.text('عمل $_current').hitTestable(), findsWidgets);
    },
  );
  testWidgets('Repeated bootstrap Retry taps start one configuration request', (
    t,
  ) async {
    final hold = Completer<ProviderSeasonConfig>();
    final api = _Catalogue(
      config: (i) {
        if (i == 1) throw StateError('offline');
        return hold.future;
      },
    );
    await _open(t, api);
    await t.tap(_retry);
    await t.tap(_retry);
    hold.complete(_config());
    await t.pumpAndSettle();
    expect(api.configReads, 2);
    expect(api.seasons, [_current]);
  });
  testWidgets(
    'Replacing a season provider within one package reloads the current tab',
    (t) async {
      final old = _Catalogue();
      final selected = await _open(t, old);
      final next = _Catalogue(page: (_, _, _) => _rows(['البديل']));
      selected.choose(next);
      await t.pumpAndSettle();
      expect(next.seasons, [_current]);
      expect(find.text('عمل $_current'), findsNothing);
      expect(find.text('البديل').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'A missing current season offers config reload without requesting a blank name',
    (t) async {
      final api = _Catalogue(
        config: (i) => _config(current: i == 1 ? '  ' : _current),
      );
      await _open(t, api);
      expect(api.seasons, isEmpty);
      expect(find.text(_empty), findsNothing);
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(api.configReads, 2);
      expect(api.seasons, [_current]);
    },
  );
  testWidgets(
    'An unavailable season does not claim that its catalogue is empty',
    (t) async {
      final api = _Catalogue(
        page: (_, _, i) {
          if (i == 1) throw StateError('offline');
          return _rows(['عاد العرض']);
        },
      );
      await _open(t, api);
      expect(find.text(_empty), findsNothing);
      expect(find.text('تعذر تحميل أعمال الموسم'), findsOneWidget);
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(api.configReads, 1);
      expect(api.offsets, [0, 0]);
      expect(find.text('عاد العرض').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'A stalled first page is retried rather than looped or labelled empty',
    (t) async {
      final api = _Catalogue(
        page: (_, _, i) =>
            i == 1 ? _rows([], more: true) : _rows(['عاد العرض']),
      );
      await _open(t, api);
      expect(_retry, findsOneWidget);
      expect(_continue, findsNothing);
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(api.offsets, [0, 0]);
      expect(find.text('عاد العرض').hitTestable(), findsWidgets);
    },
  );
  testWidgets('A short season page advances once even on a double tap', (
    t,
  ) async {
    final hold = Completer<ProviderMediaPage>();
    final api = _Catalogue(
      page: (_, offset, _) =>
          offset == 0 ? _rows(['الأول'], offset: 12, more: true) : hold.future,
    );
    await _open(t, api);
    expect(_continue, findsOneWidget);
    await t.tap(_continue);
    await t.tap(_continue);
    hold.complete(_rows(['الثاني']));
    await t.pumpAndSettle();
    expect(api.offsets, [0, 12]);
    expect(find.text('الأول').hitTestable(), findsWidgets);
    expect(find.text('الثاني').hitTestable(), findsWidgets);
    expect(_continue, findsNothing);
  });
  testWidgets(
    'Empty filtered pages can continue to the first visible season title',
    (t) async {
      final api = _Catalogue(
        page: (_, offset, _) =>
            offset == 0 ? _rows([], offset: 11, more: true) : _rows(['متاح']),
      );
      await _open(t, api);
      expect(find.text(_empty), findsNothing);
      await t.tap(_continue);
      await t.pumpAndSettle();
      expect(api.offsets, [0, 11]);
      expect(find.text('متاح').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'An empty season continuation resumes its failed cursor instead of rebooting',
    (t) async {
      final api = _Catalogue(
        page: (_, offset, i) {
          if (offset == 0) return _rows([], offset: 11, more: true);
          if (i == 2) throw StateError('offline');
          return _rows(['متاح']);
        },
      );
      await _open(t, api);
      await t.tap(_continue);
      await t.pumpAndSettle();
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(api.offsets, [0, 11, 11]);
      expect(api.configReads, 1);
      expect(find.text('متاح').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'A backwards continuation cursor cannot replace a working season page',
    (t) async {
      final api = _Catalogue(
        page: (_, offset, i) {
          if (offset == 0) {
            return _rows(
              [for (int j = 0; j < 28; j++) 'عمل $j'],
              offset: 28,
              more: true,
            );
          }
          if (i == 2) return _rows(['مكرر خاطئ'], offset: 14, more: true);
          return _rows(['صحيح']);
        },
      );
      await _open(t, api);
      await _end(t);
      expect(_retry, findsOneWidget);
      expect(find.text('مكرر خاطئ'), findsNothing);
      await _end(t, before: 6);
      expect(api.offsets, [0, 28]);
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(api.offsets, [0, 28, 28]);
    },
  );
  testWidgets(
    'A terminal season page can still return a zero cursor without losing its titles',
    (t) async {
      final api = _Catalogue(page: (_, _, _) => _rows(['النهاية']));
      await _open(t, api);
      expect(find.text('النهاية').hitTestable(), findsWidgets);
      expect(_continue, findsNothing);
      expect(_retry, findsNothing);
    },
  );
  testWidgets('A closed season route does not inspect a late page payload', (
    t,
  ) async {
    final hold = Completer<ProviderMediaPage>();
    final api = _Catalogue(page: (_, _, _) => hold.future);
    await _open(t, api, settle: false);
    expect(api.seasons, [_current]);
    await t.pumpWidget(const SizedBox.shrink());
    final rows = _CountedItems();
    hold.complete(
      ProviderMediaPage(items: rows, nextOffset: 1, hasMore: false),
    );
    await _pump(t);
    expect(rows.reads, 0);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'A pushed archive result keeps its loading row below the page header',
    (t) async {
      final hold = Completer<ProviderMediaPage>();
      final api = _Catalogue(
        page: (name, _, _) => name == _historic ? hold.future : _rows(['موسم']),
      );
      await _open(t, api);
      await _tab(t, _archive);
      await t.tap(_season(2022, 'ربيع').hitTestable());
      await _pump(t);
      expect(api.seasons.last, _historic);
      final bar = find.byType(AppPageAppBar);
      final loader = find.byType(AnimePosterShimmer).first;
      expect(
        t.getTopLeft(loader).dy,
        greaterThanOrEqualTo(t.getBottomLeft(bar).dy),
      );
      hold.complete(_rows(['عنوان']));
      await t.pumpAndSettle();
      expect(find.text('عنوان').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'An empty archive can be pulled to recover newly published years',
    (t) async {
      final api = _Catalogue(
        archive: (i) => i == 1 ? const [] : const [_historic],
      );
      await _open(t, api);
      await _tab(t, _archive);
      final empty = find.text('لا توجد مواسم أخرى');
      expect(empty, findsOneWidget);
      await t.drag(empty, const Offset(0, 395));
      await t.pumpAndSettle();
      expect(api.archiveReads, 2);
      expect(_year(2022).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'Repeated archive labels announce their own years and keep disabled slots disabled',
    (t) async {
      final api = _Catalogue(
        archive: (_) => const [_historic, 'ربيع عام 2023'],
      );
      await _open(t, api);
      await _tab(t, _archive);
      expect(find.bySemanticsLabel(_historic), findsOneWidget);
      expect(find.bySemanticsLabel('ربيع عام 2023'), findsOneWidget);
      final unavailable = _season(2022, 'شتاء');
      expect(t.widget<FilledButton>(unavailable).onPressed, isNull);
      await t.tap(unavailable.hitTestable());
      await t.pumpAndSettle();
      expect(api.seasons, [_current]);
    },
  );
  testWidgets('Archive years identify each group as an accessible heading', (
    t,
  ) async {
    final api = _Catalogue();
    await _open(t, api);
    await _tab(t, _archive);
    expect(
      t.getSemantics(_year(2022)),
      isSemantics(
        label: '2022',
        isHeader: true,
        textDirection: TextDirection.rtl,
      ),
    );
  });
  testWidgets(
    'Large archive labels keep their actual glyph width and RTL order',
    (t) async {
      final api = _Catalogue(
        archive: (_) => const [
          _historic,
          'صيف عام 2022',
          'شتاء عام 2022',
          'خريف عام 2022',
        ],
      );
      await _open(t, api, size: const Size(335, 770), scale: 2);
      await _tab(t, _archive);
      await captureDiscovery(t, 'season-buttons');
      final first = _season(2022, 'شتاء');
      final spring = _season(2022, 'ربيع');
      expect(t.getCenter(first).dx, greaterThan(t.getCenter(spring).dx));
      final text = find.descendant(
        of: _season(2022, 'خريف'),
        matching: find.byType(RichText),
      );
      final paragraph = t.renderObject<RenderParagraph>(text.first);
      final glyphWidth =
          paragraph.localToGlobal(Offset(paragraph.size.width, 0)).dx -
          paragraph.localToGlobal(Offset.zero).dx;
      expect(glyphWidth, closeTo(paragraph.size.width, .5));
      expect(t.takeException(), isNull);
      await t.tap(spring.hitTestable());
      await t.pumpAndSettle();
      expect(api.seasons, [_current, _historic]);
    },
  );
  testWidgets(
    'Rapid archive taps push one result route and one back returns to the list',
    (t) async {
      final api = _Catalogue();
      await _open(t, api);
      await _tab(t, _archive);
      final target = t.getCenter(_season(2022, 'ربيع').hitTestable());
      await t.tapAt(target);
      await t.tapAt(target);
      await t.pumpAndSettle();
      expect(api.seasons, [_current, _historic]);
      await t.tap(find.byType(AppBackButton).hitTestable());
      await t.pumpAndSettle();
      expect(_year(2022).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'The visible season title uses its own script and keeps the grid RTL',
    (t) async {
      const label = '2026: Winter (Part 1)';
      final api = _Catalogue(config: (_) => _config(current: label));
      await _open(t, api);
      final text = find.descendant(
        of: find.text(label),
        matching: find.byType(RichText),
      );
      expect(
        t.renderObject<RenderParagraph>(text).textDirection,
        TextDirection.ltr,
      );
      expect(
        Directionality.of(t.element(find.text('الحالي'))),
        TextDirection.rtl,
      );
    },
  );
  testWidgets(
    'An initial season read announces the actual season until the first reply',
    (t) async {
      final hold = Completer<ProviderMediaPage>();
      final api = _Catalogue(page: (_, _, _) => hold.future);
      await _open(t, api, settle: false);
      expect(
        find.bySemanticsLabel('جارٍ تحميل أعمال $_current'),
        findsOneWidget,
      );
      hold.complete(_rows([]));
      await t.pumpAndSettle();
      expect(find.bySemanticsLabel('جارٍ تحميل أعمال $_current'), findsNothing);
      expect(find.text(_empty).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'The season setup error and Retry fit a shallow pane with 200 percent text',
    (t) async {
      final api = _Catalogue(
        config: (i) {
          if (i == 1) throw StateError('offline');
          return _config();
        },
      );
      await _open(t, api, size: const Size(640, 245), scale: 2);
      expect(t.takeException(), isNull);
      final retry = find.text(_again);
      await t.ensureVisible(retry);
      await t.pumpAndSettle();
      await t.tap(retry.hitTestable());
      await t.pumpAndSettle();
      expect(api.configReads, 2);
    },
  );
  testWidgets(
    'A published season can be pulled again from inside the pushed year result',
    (t) async {
      final api = _Catalogue(page: (label, _, i) => _rows(['$label - $i']));
      await _open(t, api);
      await _tab(t, _archive);
      await t.tap(_season(2022, 'ربيع').hitTestable());
      await t.pumpAndSettle();
      await t.drag(find.text('$_historic - 2').first, const Offset(0, 450));
      await t.pumpAndSettle();
      expect(api.seasons, [_current, _historic, _historic]);
      expect(find.text('$_historic - 3').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'A short season grid does not append during a Cupertino refresh bounce',
    (t) async {
      final api = _Catalogue(
        page: (_, offset, _) => offset == 0
            ? _rows(['الأول'], offset: 10, more: true)
            : _rows(['الثاني']),
      );
      await _open(t, api, bounce: true);
      await t.drag(find.text('الأول').first, const Offset(0, 395));
      await t.pumpAndSettle();
      expect(api.configReads, 2);
      expect(api.offsets, [0, 0]);
    },
  );
  testWidgets(
    'A provider reload retires the pushed archive view and its delayed response',
    (t) async {
      final hold = Completer<ProviderMediaPage>();
      final api = _Catalogue(
        page: (name, _, _) =>
            name == _historic ? hold.future : _rows(['القديم']),
      );
      final current = _Catalogue(page: (_, _, _) => _rows(['البديل']));
      final pick = await _open(t, api);
      await _tab(t, _archive);
      await t.tap(_season(2022, 'ربيع').hitTestable());
      await _pump(t);
      pick.choose(current);
      await _pump(t);
      hold.complete(_rows(['نتيجة متقاعدة']));
      await t.pumpAndSettle();
      expect(find.text('نتيجة متقاعدة'), findsNothing);
      expect(
        current.seasons.where((label) => label == _historic),
        hasLength(1),
      );
      expect(find.text('البديل').hitTestable(), findsWidgets);
    },
  );
  testWidgets(
    'A failed historical season refresh keeps the known rows and retries the same year',
    (t) async {
      final api = _Catalogue(
        page: (name, _, i) {
          if (i == 3) throw StateError('offline');
          return _rows(['عمل $i']);
        },
      );
      await _open(t, api);
      await _tab(t, _archive);
      await t.tap(_season(2022, 'ربيع').hitTestable());
      await t.pumpAndSettle();
      await t.drag(find.text('عمل 2').first, const Offset(0, 395));
      await t.pumpAndSettle();
      expect(find.text('عمل 2').hitTestable(), findsWidgets);
      expect(find.textContaining('النتائج السابقة'), findsOneWidget);
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(api.seasons, [_current, _historic, _historic, _historic]);
      expect(find.text('عمل 4').hitTestable(), findsWidgets);
      expect(find.text('عمل 2'), findsNothing);
    },
  );
  testWidgets(
    'A short archive retry in landscape clears the header and remains reachable',
    (t) async {
      final api = _Catalogue(
        page: (name, _, i) {
          if (i == 2) throw StateError('offline');
          return _rows(['اشتغل']);
        },
      );
      await _open(t, api);
      await _tab(t, _archive);
      await t.tap(_season(2022, 'ربيع').hitTestable());
      await t.pumpAndSettle();
      t.view.physicalSize = const Size(620, 220);
      await t.pumpAndSettle();
      final warning = find.byIcon(Icons.cloud_off_rounded);
      expect(
        t.getTopLeft(warning).dy,
        greaterThanOrEqualTo(t.getBottomLeft(find.byType(AppPageAppBar)).dy),
      );
      await t.ensureVisible(find.text(_again));
      await t.pumpAndSettle();
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(api.seasons, [_current, _historic, _historic]);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'A continuation error identifies the affected season rather than falling silent',
    (t) async {
      final api = _Catalogue(
        page: (_, offset, _) {
          if (offset == 0) {
            return _rows(
              [for (int i = 0; i < 30; i++) 'عنوان $i'],
              offset: 30,
              more: true,
            );
          }
          throw StateError('offline');
        },
      );
      await _open(t, api);
      await _end(t);
      expect(_retry, findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('.*إعادة المحاولة.*$_current')),
        findsOneWidget,
      );
      expect(api.offsets, [0, 30]);
    },
  );
}
