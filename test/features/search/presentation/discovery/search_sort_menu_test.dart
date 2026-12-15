import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/comments/presentation/widgets/animewitcher_comment_sort_control.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_search_field.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

// Only the buttons, with inert local callbacks. No catalogue or accounts.
const _sort = 'الترتيب حسب', _filters = 'الفلاتر', _comment = 'ترتيب التعليقات';
const _favorite = 'الأكثر تفضيلًا', _older = 'تاريخ الإنتاج (تصاعدي)';
const _newer = 'تاريخ الإنتاج (تنازلي)', _name = 'الاسم من أ إلى ي';
const _reverse = 'الاسم من ي إلى أ';
const _items = [
  AppleNativeMenuItem(
    value: 'favorites',
    label: _favorite,
    icon: Icons.star_rounded,
  ),
  AppleNativeMenuItem(
    value: 'year_asc',
    label: _older,
    icon: Icons.arrow_upward_rounded,
  ),
  AppleNativeMenuItem(
    value: 'year_desc',
    label: _newer,
    icon: Icons.arrow_downward_rounded,
  ),
  AppleNativeMenuItem(
    value: 'name_asc',
    label: _name,
    systemImage: 'animewitcher.abc',
  ),
  AppleNativeMenuItem(
    value: 'name_desc',
    label: _reverse,
    systemImage: 'animewitcher.zyx',
  ),
];
Finder get _popup => find.byType(BlurredMenuPanel);
ValueChanged<String> _pending(WidgetTester t) =>
    t.widget<BlurredMenuPanel>(_popup).onPick;
RenderParagraph _text(WidgetTester t, String label) =>
    t.renderObject<RenderParagraph>(find.text(label));
Color _ink(WidgetTester t, String label) => _text(t, label).text.style!.color!;
double _contrast(Color ink, Color background) {
  final fg = Color.alphaBlend(ink, background).computeLuminance() + .05;
  final bg = background.computeLuminance() + .05;
  final ratio = math.max(fg, bg) / math.min(fg, bg);
  debugPrint('Sort contrast: ${ratio.toStringAsFixed(3)}:1');
  return ratio;
}

Color _panelSurface(WidgetTester t, Color background, {bool selected = false}) {
  final panel = t
      .widgetList<DecoratedBox>(
        find.descendant(of: _popup, matching: find.byType(DecoratedBox)),
      )
      .map((box) => box.decoration)
      .whereType<BoxDecoration>()
      .where((d) => d.color != null);
  final surface = Color.alphaBlend(panel.first.color!, background);
  return selected ? Color.alphaBlend(panel.last.color!, surface) : surface;
}

final class _Visit {
  final stack = GlobalKey<NavigatorState>();
  final picks = <String>[];
  late StateSetter refresh;
  late ColorScheme colors;
  bool visible = true, busy = false, searching = false;
  List<AppleNativeMenuItem> items = _items;
  String current = 'favorites';
}

Future<_Visit> _mount(
  WidgetTester t, {
  double scale = 1,
  bool dark = false,
  bool comments = false,
  String current = 'favorites',
  Color? tint,
  Color? backdrop,
  int badges = 0,
  Size size = const Size(360, 480),
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  final controller = TextEditingController(text: 'رحلة');
  final clear = FocusNode();
  addTearDown(controller.dispose);
  addTearDown(clear.dispose);
  final v = _Visit()..current = current;
  await t.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: MaterialApp(
        navigatorKey: v.stack,
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme:
            (dark
                    ? AppTheme.createDarkTheme(null)
                    : AppTheme.createLightTheme(null))
                .copyWith(platform: TargetPlatform.iOS),
        debugShowCheckedModeBanner: false,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const Scaffold(body: Text('الجذر')),
      ),
    ),
  );
  await t.pumpAndSettle();
  unawaited(
    v.stack.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          body: Column(
            children: [
              StatefulBuilder(
                builder: (context, refresh) {
                  v.refresh = refresh;
                  v.colors = Theme.of(context).colorScheme;
                  if (!v.visible) return const SizedBox.shrink();
                  if (comments) {
                    return AnimeWitcherCommentSortControl(
                      tooltip: _comment,
                      selectedValue: 'newest',
                      items: AnimeWitcherCommentSortControl.menuItems(),
                      onSelected: v.picks.add,
                    );
                  }
                  final selected = _items.firstWhere(
                    (option) => option.value == v.current,
                  );
                  return Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Expanded(
                          child: AppSearchField(
                            controller: controller,
                            hintText: 'البحث',
                            suffixIcon: SearchFieldClearButton(
                              focusNode: clear,
                              searching: v.searching,
                              onPressed: controller.clear,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SearchActionButtons(
                          sortValue: v.current,
                          sortItems: v.items,
                          sortIcon: selected.icon ?? Icons.abc_rounded,
                          sortSystemImage: selected.systemImage ?? 'star.fill',
                          tintColor: tint ?? v.colors.primary,
                          sortTooltip: _sort,
                          filterTooltip: _filters,
                          filterCount: badges,
                          isFilterLoading: v.busy,
                          onSortSelected: v.picks.add,
                          onFilterPressed: () {},
                        ),
                      ],
                    ),
                  );
                },
              ),
              Expanded(
                child: ColoredBox(
                  color: backdrop ?? Theme.of(context).colorScheme.surface,
                  child: const SizedBox.expand(),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return v;
}

Future<void> _open(WidgetTester t, {String tooltip = _sort}) async {
  await t.tap(find.byTooltip(tooltip));
  await t.pumpAndSettle();
  expect(_popup, findsOneWidget);
}

final _sortGlyph = find.byKey(const ValueKey<String>('animated-sort-glyph'));

double _sortOpacity(WidgetTester t) => t
    .widget<FadeTransition>(
      find.descendant(of: _sortGlyph, matching: find.byType(FadeTransition)),
    )
    .opacity
    .value;

void main() {
  testWidgets(
    'Sort glyph: one active clock for hide, overshoot and interruption',
    (t) async {
      final v = await _mount(t, current: 'name_asc');
      // Trigger only the callbacks. Opening an actual popup also animates its
      // route and ink, obscuring the number of frames requested by the glyph.
      PopupMenuButton<String> button() => t.widget<PopupMenuButton<String>>(
        find.ancestor(
          of: _sortGlyph,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      int clocks() => t.binding.transientCallbackCount;
      double zoom() => t
          .widget<Transform>(
            find.descendant(of: _sortGlyph, matching: find.byType(Transform)),
          )
          .transform
          .entry(0, 0);
      expect(clocks(), 0);
      button().onOpened!();
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      expect(clocks(), 1);
      expect(
        _sortOpacity(t),
        closeTo(1 - Curves.easeInCubic.transform(.5), 1e-8),
      );
      expect(zoom(), lessThan(1));
      await t.pump(const Duration(milliseconds: 81));
      expect(_sortOpacity(t), 0);
      expect(zoom(), .88);
      expect(clocks(), 0);
      button().onCanceled!();
      await t.pump();
      await t.pump(const Duration(milliseconds: 125));
      expect(clocks(), 1);
      expect(zoom(), greaterThan(1));
      expect(_sortOpacity(t), inExclusiveRange(0, 1));
      button().onOpened!();
      await t.pump();
      await t.pump(const Duration(milliseconds: 22));
      expect(clocks(), 1);
      v.refresh(() => v.visible = false);
      await t.pump();
      expect(clocks(), 0);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Sort panel: Filter outline remains visible against the cream field row',
    (t) async {
      final v = await _mount(t, badges: 3);
      final filter = t.widget<Icon>(find.byIcon(Icons.tune_rounded));
      expect(
        _contrast(filter.color!, v.colors.surface),
        greaterThanOrEqualTo(3),
      );
    },
  );
  testWidgets('Sort panel: Current alphabetic order has normal text contrast', (
    t,
  ) async {
    final v = await _mount(t, current: 'name_asc');
    expect(
      _contrast(_ink(t, 'ABC'), v.colors.surface),
      greaterThanOrEqualTo(4.5),
    );
  });
  testWidgets(
    'Sort panel: Filter progress is visible without the count badge',
    (t) async {
      final v = await _mount(t, badges: 2);
      v.refresh(() => v.busy = true);
      await t.pump();
      expect(find.byType(SearchFilterBadge), findsNothing);
      final ring = t.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      expect(_contrast(ring.color!, v.colors.surface), greaterThanOrEqualTo(3));
    },
  );
  testWidgets(
    'Sort panel: In-field progress around Clear contrasts with the tinted fill',
    (t) async {
      final v = await _mount(t);
      v.refresh(() => v.searching = true);
      await t.pump();
      final decoration = t
          .widget<TextField>(find.byType(TextField))
          .decoration!;
      final fill = Color.alphaBlend(decoration.fillColor!, v.colors.surface);
      final ring = t.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      expect(_contrast(ring.color!, fill), greaterThanOrEqualTo(3));
    },
  );
  testWidgets(
    'Sort panel: Selected Arabic order stays readable over its highlight',
    (t) async {
      final v = await _mount(t);
      await _open(t);
      await captureDiscovery(t, 'search-sort-panel');
      expect(
        _contrast(
          _ink(t, _favorite),
          _panelSurface(t, v.colors.surface, selected: true),
        ),
        greaterThanOrEqualTo(4.5),
      );
    },
  );
  testWidgets('Sort panel: Other choices are not dimmed by the popup carrier', (
    t,
  ) async {
    final v = await _mount(t);
    await _open(t);
    expect(
      _contrast(_ink(t, _older), _panelSurface(t, v.colors.surface)),
      greaterThanOrEqualTo(4.5),
    );
  });
  testWidgets(
    'Sort panel: Light menu lettering survives dark artwork behind it',
    (t) async {
      await _mount(t, backdrop: Colors.black);
      await _open(t);
      expect(
        _contrast(_ink(t, 'ZYX'), _panelSurface(t, Colors.black)),
        greaterThanOrEqualTo(4.5),
      );
    },
  );
  testWidgets(
    'Sort panel: Bright content behind a dark menu cannot wash out the tick',
    (t) async {
      await _mount(t, dark: true, backdrop: Colors.white);
      await _open(t);
      final tick = t.widget<Icon>(find.byIcon(Icons.check_rounded));
      final highlight = _panelSurface(t, Colors.white, selected: true);
      expect(_contrast(tick.color!, highlight), greaterThanOrEqualTo(3));
      expect(
        _contrast(_ink(t, _favorite), highlight),
        greaterThanOrEqualTo(4.5),
      );
    },
  );
  testWidgets(
    'Sort panel: Dark header keeps the brand gold and its compact badge',
    (t) async {
      final v = await _mount(t, dark: true, badges: 6);
      final glyph = t.widget<Icon>(find.byIcon(Icons.star_rounded));
      expect(glyph.color, v.colors.primary);
      expect(_ink(t, '6'), v.colors.onPrimary);
      expect(
        _contrast(_ink(t, '6'), v.colors.primary),
        greaterThanOrEqualTo(4.5),
      );
    },
  );
  testWidgets(
    'Sort panel: An explicit readable tint still wins on a custom header',
    (t) async {
      const purple = Color(0xFF4A216B);
      await _mount(t, tint: purple);
      expect(t.widget<Icon>(find.byIcon(Icons.tune_rounded)).color, purple);
      expect(t.widget<Icon>(find.byIcon(Icons.star_rounded)).color, purple);
    },
  );
  testWidgets(
    'Sort panel: Header does not truncate the current ABC mark at large text',
    (t) async {
      await _mount(t, scale: 2.5, current: 'name_asc');
      expect(_text(t, 'ABC').didExceedMaxLines, isFalse);
      expect(
        t
            .getRect(find.byTooltip(_sort))
            .contains(t.getCenter(find.text('ABC'))),
        isTrue,
      );
    },
  );
  testWidgets(
    'Sort panel: Reverse alphabet mark fits its narrow leading slot',
    (t) async {
      await _mount(t, scale: 2.5);
      await _open(t);
      expect(_text(t, 'ZYX').didExceedMaxLines, isFalse);
      expect(_text(t, 'ABC').didExceedMaxLines, isFalse);
    },
  );
  testWidgets(
    'Sort panel: Both date directions are distinguishable in large Arabic text',
    (t) async {
      await _mount(t, scale: 2, size: const Size(320, 680));
      await _open(t);
      await captureDiscovery(t, 'search-sort-large-text');
      expect(
        [
          _text(t, _older).didExceedMaxLines,
          _text(t, _newer).didExceedMaxLines,
        ],
        [false, false],
      );
      expect(_text(t, _older).textScaler.scale(16), 32);
    },
  );
  testWidgets(
    'Sort panel: Last option stays readable and reachable in a short landscape',
    (t) async {
      final v = await _mount(t, scale: 2.5, size: const Size(568, 320));
      await _open(t);
      await t.ensureVisible(find.text(_reverse));
      await t.pumpAndSettle();
      expect(_text(t, _reverse).didExceedMaxLines, isFalse);
      await t.tap(find.text(_reverse).hitTestable());
      await t.pumpAndSettle();
      expect(v.picks, ['name_desc']);
    },
  );
  testWidgets('Sort panel: Short rows still offer a phone-size touch target', (
    t,
  ) async {
    await _mount(t);
    await _open(t);
    final tap = find
        .ancestor(of: find.text(_name), matching: find.byType(InkWell))
        .first;
    expect(t.getSize(tap).height, greaterThanOrEqualTo(48));
  });
  testWidgets(
    'Sort panel: Selected order is not announced as an unavailable choice',
    (t) async {
      await _mount(t);
      await _open(t);
      final node = t.getSemantics(find.text(_favorite));
      expect(node.flagsCollection.isEnabled, ui.Tristate.isTrue);
      expect(node.flagsCollection.isSelected, ui.Tristate.isTrue);
    },
  );
  testWidgets(
    'Sort panel: A screen reader can choose descending order on its own',
    (t) async {
      final v = await _mount(t);
      await _open(t);
      final node = t.getSemantics(find.text(_newer));
      expect(node.label, _newer);
      expect(node.flagsCollection.isButton, isTrue);
      node.owner!.performAction(node.id, ui.SemanticsAction.tap);
      await t.pumpAndSettle();
      expect(v.picks, ['year_desc']);
    },
  );
  testWidgets(
    'Sort panel: Decorative letters do not pollute the spoken Arabic row',
    (t) async {
      await _mount(t);
      await _open(t);
      expect(t.getSemantics(find.text(_name)).label, _name);
      expect(t.getSemantics(find.text(_reverse)).label, _reverse);
    },
  );
  testWidgets(
    'Sort panel: Escape restores the trigger without changing the order',
    (t) async {
      final v = await _mount(t);
      await _open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(_popup, findsNothing);
      expect(v.picks, isEmpty);
      expect(_sortOpacity(t), 1);
    },
  );
  testWidgets(
    'Sort panel: Keyboard focus advances to another order and Enter selects it',
    (t) async {
      final v = await _mount(t);
      await _open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(v.picks, ['year_asc']);
    },
  );
  testWidgets('Sort panel: A second queued pick cannot pop the search page', (
    t,
  ) async {
    final v = await _mount(t);
    await _open(t);
    final pick = _pending(t);
    pick('name_desc');
    pick('year_asc');
    await t.pumpAndSettle();
    expect(v.picks, ['name_desc']);
    expect(find.byType(SearchActionButtons), findsOneWidget);
  });
  testWidgets(
    'Sort panel: Dismissed choices cannot close a newly opened menu',
    (t) async {
      final v = await _mount(t);
      await _open(t);
      final oldPick = _pending(t);
      await t.tapAt(const Offset(355, 475));
      await t.pumpAndSettle();
      await _open(t);
      oldPick('year_desc');
      await t.pumpAndSettle();
      expect(_popup, findsOneWidget);
      expect(v.picks, isEmpty);
    },
  );
  testWidgets('Sort panel: A covered choice cannot dismiss a different route', (
    t,
  ) async {
    final v = await _mount(t);
    await _open(t);
    final pick = _pending(t);
    unawaited(
      v.stack.currentState!.push<String>(
        MaterialPageRoute<String>(
          builder: (_) => const Scaffold(body: Text('تفاصيل')),
        ),
      ),
    );
    await t.pumpAndSettle();
    pick('year_desc');
    await t.pumpAndSettle();
    expect(find.text('تفاصيل'), findsOneWidget);
    expect(v.picks, isEmpty);
  });
  testWidgets(
    'Sort panel: Switching away from sortable results invalidates the open choices',
    (t) async {
      final v = await _mount(t);
      await _open(t);
      v.refresh(() => v.visible = false);
      await t.pumpAndSettle();
      await t.tap(find.text(_older));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(_popup, findsNothing);
      expect(v.picks, isEmpty);
    },
  );
  testWidgets(
    'Sort panel: A removed choice cannot be delivered to a replacement list',
    (t) async {
      final v = await _mount(t);
      await _open(t);
      v.refresh(() => v.items = [_items.first, _items.last]);
      await t.pumpAndSettle();
      await t.tap(find.text(_older));
      await t.pumpAndSettle();
      expect(_popup, findsNothing);
      expect(v.picks, isEmpty);
    },
  );
  testWidgets('Sort panel: Empty choices do not open a blank floating panel', (
    t,
  ) async {
    final v = await _mount(t);
    v.refresh(() => v.items = []);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(_sort));
    await t.pumpAndSettle();
    expect(_popup, findsNothing);
    expect(v.picks, isEmpty);
  });
  testWidgets(
    'Sort panel: Comment ordering still sends one valid local choice',
    (t) async {
      final v = await _mount(t, comments: true);
      await _open(t, tooltip: _comment);
      await t.tap(find.text('الأقدم'));
      await t.pumpAndSettle();
      expect(v.picks, ['oldest']);
      expect(_popup, findsNothing);
    },
  );
  testWidgets(
    'Sort panel: A non-sort glass menu retains compact labels and tap behavior',
    (t) async {
      final picks = <String>[];
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 138,
              child: BlurredMenuPanel(
                items: const [
                  AppleNativeMenuItem(value: 'sample', label: _newer),
                ],
                selectedValue: 'sample',
                tint: Colors.purple,
                onPick: picks.add,
              ),
            ),
          ),
        ),
      );
      expect(t.widget<Text>(find.text(_newer)).maxLines, 1);
      await t.tap(find.text(_newer));
      await t.pumpAndSettle();
      expect(picks, ['sample']);
    },
  );

  testWidgets(
    'Sort panel: A full-height handset opens below the search field',
    (t) async {
      await _mount(t, size: const Size(390, 844));
      await _open(t);
      final field = t.getRect(find.byType(AppSearchField));
      expect(t.getRect(_popup).top, greaterThanOrEqualTo(field.bottom));
    },
  );

  testWidgets('Sort panel: Latin badge and RTL label leave a readable gap', (
    t,
  ) async {
    await _mount(t);
    await _open(t);
    final gap =
        t.getRect(find.text('ABC')).left - t.getRect(find.text(_name)).right;
    expect(gap, greaterThanOrEqualTo(6));
  });
}
