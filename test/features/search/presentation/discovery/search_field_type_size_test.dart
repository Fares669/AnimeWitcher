import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_header_bar.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_search_field.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

/// The header only needs to know whether results are busy. Nothing is fetched,
/// saved or submitted outside the test; callbacks stay inside its widget tree.
final class _IdleSearch extends PagedSearchNotifier {
  @override
  SearchAggregateState build() => const SearchAggregateState();
}

final _field = find.byType(TextField);
final _header = find.byType(SearchHeaderBar);
const _results = ValueKey('synthetic-results-start');
const _hint = 'ابحث عن انمي';

class _FieldFixture {
  _FieldFixture(String text, double scale)
    : controller = TextEditingController.fromValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        ),
      ),
      scale = ValueNotifier(scale);

  final TextEditingController controller;
  final ValueNotifier<double> scale;
  final focus = FocusNode();
  final clearFocus = FocusNode();
  final entries = <String>[];

  void dispose() {
    controller.dispose();
    scale.dispose();
    focus.dispose();
    clearFocus.dispose();
  }
}

Future<_FieldFixture> _showField(
  WidgetTester t, {
  String text = 'أنمي',
  double scale = 1,
  Size viewport = const Size(640, 380),
  bool directSharedField = false,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = viewport;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);

  final fixture = _FieldFixture(text, scale);
  addTearDown(fixture.dispose);
  await t.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: ProviderScope(
        overrides: [searchPagedResultsProvider.overrideWith(_IdleSearch.new)],
        child: MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: AppTheme.createLightTheme(null),
          debugShowCheckedModeBanner: false,
          builder: (context, child) => ValueListenableBuilder<double>(
            valueListenable: fixture.scale,
            child: child,
            builder: (context, scale, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
          ),
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (directSharedField)
                  AppSearchField(
                    controller: fixture.controller,
                    hintText: _hint,
                  )
                else
                  SearchHeaderBar(
                    textController: fixture.controller,
                    searchFocusNode: fixture.focus,
                    clearButtonFocusNode: fixture.clearFocus,
                    onSubmitted: fixture.entries.add,
                    onChanged: (_) {},
                    actions: (context) => SearchActionButtons(
                      onFilterPressed: () {},
                      onSortSelected: (_) {},
                      sortValue: 'favorites',
                      sortItems: const [
                        AppleNativeMenuItem(
                          value: 'favorites',
                          label: 'الأكثر',
                        ),
                      ],
                      sortIcon: Icons.star_rounded,
                      sortSystemImage: 'star.fill',
                      sortTooltip: 'الترتيب حسب',
                      filterTooltip: 'الفلاتر',
                      tintColor: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                const SizedBox(height: 8, key: _results),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return fixture;
}

RenderEditable _editable(WidgetTester t) =>
    t.state<EditableTextState>(find.byType(EditableText)).renderEditable;

Rect _inkAt(RenderBox render, Rect rect) => Rect.fromPoints(
  render.localToGlobal(rect.topLeft),
  render.localToGlobal(rect.bottomRight),
);

void main() {
  testWidgets(
    'Search field size: An Arabic draft keeps full vertical line room at 200 percent',
    (t) async {
      await _showField(t, text: 'مغامرة', scale: 2);
      final field = t.getRect(_field);
      final editable = _editable(t);
      debugPrint(
        'Search Size RTL line=${editable.preferredLineHeight} field=${field.height}',
      );
      await captureDiscovery(t, 'search-field-type-arabic');
      expect(editable.textScaler.scale(16), 32);
      expect(
        field.height - editable.preferredLineHeight,
        greaterThanOrEqualTo(4),
      );
    },
  );

  testWidgets(
    'Search field size: A selected Latin descender stays inside the pill at 300 percent',
    (t) async {
      const text = 'spy';
      await _showField(t, text: text, scale: 3);
      final editable = _editable(t);
      final field = t.getRect(_field);
      final boxes = editable.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: text.length),
      );
      expect(boxes, isNotEmpty);
      for (final box in boxes) {
        final painted = _inkAt(editable, box.toRect());
        debugPrint('Search Size Latin ink=$painted field=$field');
        expect(painted.top, greaterThanOrEqualTo(field.top));
        expect(painted.bottom, lessThanOrEqualTo(field.bottom));
      }
    },
  );

  testWidgets(
    'Search field size: An empty Arabic hint is not clipped vertically at 300 percent',
    (t) async {
      await _showField(t, text: '', scale: 3);
      final field = t.getRect(_field);
      final hint = t.renderObject<RenderParagraph>(find.text(_hint));
      final boxes = hint.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: _hint.length),
      );
      expect(boxes, isNotEmpty);
      for (final box in boxes) {
        final painted = _inkAt(hint, box.toRect());
        debugPrint('Search Size hint ink=$painted field=$field');
        expect(painted.top, greaterThanOrEqualTo(field.top));
        expect(painted.bottom, lessThanOrEqualTo(field.bottom));
      }
    },
  );

  testWidgets(
    'Search field size: The short window header leaves space for the enlarged edit line and margins',
    (t) async {
      await _showField(
        t,
        text: 'خيال',
        scale: 3,
        viewport: const Size(340, 250),
      );
      final field = t.getRect(_field);
      final header = t.getRect(_header);
      final gap = t.getRect(find.byKey(_results)).top - field.bottom;
      final line = _editable(t).preferredLineHeight;
      debugPrint(
        'Search Size short shell=${header.height} line=$line resultGap=$gap',
      );
      expect(header.height, greaterThanOrEqualTo(line + 14));
      expect(field.top - header.top, greaterThanOrEqualTo(6));
      expect(gap, greaterThanOrEqualTo(6));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Search field size: Resizing while editing grows the field without losing focus or input',
    (t) async {
      final fixture = await _showField(t, text: 'أنمي');
      fixture.focus.requestFocus();
      fixture.controller.selection = const TextSelection.collapsed(offset: 2);
      await t.pump();
      expect(fixture.focus.hasFocus, isTrue);
      final before = t.getSize(_field).height;
      fixture.scale.value = 2.5;
      await t.pump();
      expect(fixture.focus.hasFocus, isTrue);
      expect(fixture.controller.text, 'أنمي');
      expect(fixture.controller.selection.baseOffset, 2);
      expect(t.getSize(_field).height, greaterThan(before));
      fixture.scale.value = 1;
      await t.pump();
      expect(t.getSize(_field).height, before);
      expect(fixture.focus.hasFocus, isTrue);
    },
  );

  testWidgets(
    'Search field size: The default scale still uses the established compact geometry',
    (t) async {
      await _showField(t);
      expect(t.getSize(_field).height, 42);
      expect(t.getSize(_header).height, 56);
    },
  );

  testWidgets(
    'Search field size: The shared library pill is not resized without opting in',
    (t) async {
      await _showField(t, scale: 2.5, directSharedField: true);
      expect(t.getSize(_field).height, 42);
    },
  );

  testWidgets(
    'Search field size: Enter on the enlarged Arabic input still submits the original draft once',
    (t) async {
      final fixture = await _showField(t, text: 'رحلة', scale: 2.5);
      await t.tap(_field);
      await t.testTextInput.receiveAction(TextInputAction.search);
      expect(fixture.entries, ['رحلة']);
    },
  );
}
