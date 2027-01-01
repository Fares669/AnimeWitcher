import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/widgets/custom_list_add_picker.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/poster_plate.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('CUSTOM_PICKER_ROW_WORK_BASELINE');
const _frame = ValueKey('custom-picker-row-work-frame');
const _open = ValueKey('custom-picker-row-work-open');
const _query = ValueKey('custom-list-title-query');
const _add = 'إضافة';
const _retry = 'إعادة المحاولة';

MultimediaItem _item(int id) => MultimediaItem(
  title: 'حارس السماء $id',
  url: 'https://catalog.invalid/anime/$id',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  year: 2020 + id,
);

Finder _row(MultimediaItem item) => find.byKey(ValueKey((false, item.url)));
Finder _inside(MultimediaItem item, Finder matching) =>
    find.descendant(of: _row(item), matching: matching);
Finder _action(MultimediaItem item, String label) =>
    _inside(item, find.widgetWithText(FilledButton, label));

bool _focused(Finder finder) {
  final wanted = finder.evaluate().single;
  var found = false;
  final context = FocusManager.instance.primaryFocus?.context;
  if (identical(context, wanted)) return true;
  context?.visitAncestorElements((ancestor) {
    found = identical(ancestor, wanted);
    return !found;
  });
  return found;
}

Future<void> _tabTo(WidgetTester t, Finder finder) async {
  for (var i = 0; i < 12 && !_focused(finder); i++) {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
  }
  expect(_focused(finder), isTrue);
}

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(
        bytes.offsetInBytes,
        bytes.lengthInBytes,
      )).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

class _Fixture {
  final rows = [for (var i = 0; i < 4; i++) _item(i)];
  final replacement = _item(4);
  final owner = ValueNotifier(true);
  final scale = ValueNotifier(1.0);
  final membership = <String>{};
  final writes = <MultimediaItem>[];
  final replies = <Completer<bool>>[];
  final queries = <String>[];

  Future<void> mount(WidgetTester t, {required bool reduced}) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousHighlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(900, 800);
    addTearDown(() {
      owner.dispose();
      scale.dispose();
      t.view.reset();
      FocusManager.instance.highlightStrategy = previousHighlight;
      debugDefaultTargetPlatformOverride = previousPlatform;
    });
    await t.pumpWidget(ProviderScope(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.linux),
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: ValueListenableBuilder<double>(
            valueListenable: scale,
            child: child,
            builder: (context, value, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: reduced,
                navigationMode: NavigationMode.traditional,
                textScaler: TextScaler.linear(value),
              ),
              child: child!,
            ),
          ),
        ),
        home: Scaffold(body: Builder(
          builder: (context) => Center(child: FilledButton(
            key: _open,
            onPressed: () => unawaited(showCustomListAddPicker(
              context,
              listTitle: 'قائمة المساء',
              ownerActive: owner,
              containsTitle: (item) => membership.contains(item.url),
              onAdd: (item) {
                writes.add(item);
                final result = Completer<bool>();
                replies.add(result);
                return result.future;
              },
              search: (query, {required kind, required offset, required limit,
                required cancelToken}) async {
                expect(kind, CustomListSearchKind.anime);
                expect(offset, 0);
                expect(limit, 30);
                queries.add(query);
                return ProviderMediaPage(
                  items: query == 'بديل' ? [replacement] : rows,
                  nextOffset: 0,
                  hasMore: false,
                );
              },
            )),
            child: const Text('اختر أعمالاً'),
          )),
        )),
      ),
    ));
    await t.tap(find.byKey(_open));
    await t.pumpAndSettle();
    await search(t, 'حارس');
    expect(Directionality.of(t.element(_row(rows.first))), TextDirection.rtl);
    for (final item in rows) {
      expect(_row(item), findsOneWidget);
      expect(_action(item, _add).hitTestable(), findsOneWidget);
      expect(_inside(item, find.byType(PosterPlate)), findsOneWidget);
      expect(_inside(item, find.text(item.title)), findsOneWidget);
    }
  }

  Future<void> search(WidgetTester t, String name) async {
    await t.enterText(find.byKey(_query), name);
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(queries.last, name);
  }
}

// Each edge checks real unchanged mounted rows, not a synthetic model. The
// stock sliver updates their row configurations even though no authority or
// display input changed. Count their existing PosterPlate/Text builds.
class _Trace {
  _Trace(this.fixture);
  final _Fixture fixture;
  final samples = <(int, int, int, int)>[];

  Future<void> step(
    WidgetTester t, {
    required Set<int> changed,
    required Future<void> Function() action,
  }) async {
    final unchanged = [
      for (var i = 0; i < fixture.rows.length; i++)
        if (!changed.contains(i)) fixture.rows[i],
    ];
    final rows = {for (final item in unchanged) t.element(_row(item))};
    final posters = {
      for (final item in unchanged)
        t.element(_inside(item, find.byType(PosterPlate))),
    };
    final titles = {
      for (final item in unchanged)
        t.element(_inside(item, find.text(item.title))),
    };
    final geometry = {
      for (final item in unchanged) item: t.getRect(_row(item)),
    };
    expect(rows, hasLength(unchanged.length));
    expect(posters, hasLength(unchanged.length));
    expect(titles, hasLength(unchanged.length));
    var rowBuilds = 0, posterBuilds = 0, titleBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (rows.contains(element)) rowBuilds++;
      if (posters.contains(element)) posterBuilds++;
      if (titles.contains(element)) titleBuilds++;
    };
    try {
      await action();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    samples.add((unchanged.length, rowBuilds, posterBuilds, titleBuilds));
    // The membership resolution/row updates still happen. What changes is
    // the actual recursive work under unaffected row states.
    expect(rowBuilds, unchanged.length);
    expect(posterBuilds, _stock ? unchanged.length : 0);
    expect(titleBuilds, _stock ? unchanged.length : 0);
    for (final item in unchanged) {
      expect(rows, contains(t.element(_row(item))));
      expect(posters, contains(t.element(_inside(item, find.byType(PosterPlate)))));
      expect(titles, contains(t.element(_inside(item, find.text(item.title)))));
      expect(t.getRect(_row(item)), geometry[item]);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await fonts.load();
    await (FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final reduced in [false, true]) {
    testWidgets('picker repeated adds retain unchanged real row presentation (reduced=$reduced)', (t) async {
      final f = _Fixture();
      await f.mount(t, reduced: reduced);
      final trace = _Trace(f);
      final frames = <String>[await _pixels(t)];
      Future<void> observe(Set<int> changed, Future<void> Function() action) async {
        await trace.step(t, changed: changed, action: action);
        frames.add(await _pixels(t));
      }
      Future<void> pendingFrame() async {
        await t.pump();
        // No pumpAndSettle while the original indeterminate indicator runs.
        await t.pump(const Duration(milliseconds: 240));
      }
      await observe({0}, () async {
        final button = _action(f.rows[0], _add);
        await t.tap(button);
        await t.tap(button);
        await pendingFrame();
      });
      expect(f.writes, [f.rows[0]]);
      expect(_inside(f.rows[0], find.text('جارٍ الإضافة…')), findsOneWidget);
      await observe({0}, () async {
        f.replies[0].complete(true);
        await t.pumpAndSettle();
      });
      expect(_inside(f.rows[0], find.text('مضاف')), findsOneWidget);

      await observe({1}, () async {
        await t.tap(_action(f.rows[1], _add));
        await pendingFrame();
      });
      // An external same-owner membership change must be reflected on the
      // next original picker update, even though no write targets row two.
      f.membership.add(f.rows[2].url);
      await observe({1, 2}, () async {
        f.replies[1].complete(true);
        await t.pumpAndSettle();
      });
      expect(_inside(f.rows[1], find.text('مضاف')), findsOneWidget);
      expect(_inside(f.rows[2], find.text('مضاف')), findsOneWidget);
      expect(f.writes, [f.rows[0], f.rows[1]]);

      await _tabTo(t, _action(f.rows[3], _add));
      await t.pumpAndSettle();
      frames.add(await _pixels(t));
      await observe({3}, () async {
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await pendingFrame();
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pump();
      });
      expect(f.writes, [f.rows[0], f.rows[1], f.rows[3]]);
      await observe({3}, () async {
        f.replies[2].completeError(StateError('held add failed'));
        await t.pumpAndSettle();
      });
      expect(_inside(f.rows[3], find.text('تعذّرت إضافة هذا العنوان.')), findsOneWidget);
      expect(_focused(_action(f.rows[3], _retry)), isTrue);
      await observe({3}, () async {
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await pendingFrame();
      });
      await observe({3}, () async {
        f.replies[3].complete(false);
        await t.pumpAndSettle();
      });
      expect(f.writes, [f.rows[0], f.rows[1], f.rows[3], f.rows[3]]);
      expect(find.text('مضاف'), findsNWidgets(4));
      expect(find.text(_retry), findsNothing);
      expect(frames.toSet().length, greaterThan(4));
      debugPrint('CUSTOM_PICKER_ROW_WORK reduced=$reduced stock=$_stock '
          'samples(cohort,row,poster,title)=${trace.samples} '
          'posters=${trace.samples.fold(0, (sum, s) => sum + s.$3)} '
          'titles=${trace.samples.fold(0, (sum, s) => sum + s.$4)}');
      debugPrint('CUSTOM_PICKER_ROW_FRAMES reduced=$reduced hashes=${frames.join(",")}');

      // Inherited text scaling invalidates the presentation; returning to
      // the normal scale restores the original title geometry. No query or
      // membership publication is necessary for the accessibility update.
      final title = _inside(f.rows.first, find.text(f.rows.first.title));
      final small = t.getSize(title);
      f.scale.value = 1.8;
      await t.pumpAndSettle();
      expect(MediaQuery.textScalerOf(t.element(title)).scale(10), 18);
      expect(t.getSize(title).height, greaterThan(small.height));
      final large = await _pixels(t);
      f.scale.value = 1;
      await t.pumpAndSettle();
      expect(t.getSize(title), small);
      final restored = await _pixels(t);

      // Retire the search generation and then the owner during another
      // actual add. Late completion must not resurrect either title.
      await f.search(t, 'بديل');
      expect(find.text(f.rows.first.title), findsNothing);
      await t.tap(_action(f.replacement, _add));
      await pendingFrame();
      expect(f.writes.last, same(f.replacement));
      f.owner.value = false;
      await t.pumpAndSettle();
      expect(find.text('لم تعد هذه القائمة متاحة'), findsOneWidget);
      expect(find.text(f.replacement.title), findsNothing);
      f.replies.last.complete(true);
      await t.pumpAndSettle();
      expect(find.text(f.replacement.title), findsNothing);
      expect(t.takeException(), isNull);
      debugPrint('CUSTOM_PICKER_ROW_EDGE_FRAMES reduced=$reduced '
          'large=$large restored=$restored retired=${await _pixels(t)}');
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
    });
  }
}
