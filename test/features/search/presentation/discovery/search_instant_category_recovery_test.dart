import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_instant_results.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String id, String title, MultimediaContentType type) =>
    MultimediaItem(
      title: title,
      url: '/local/$id',
      posterUrl: '',
      contentType: type,
    );

final _oldSeries = _item(
  'old-series',
  'قصة الغروب',
  MultimediaContentType.series,
);
final _oldMovie = _item(
  'old-movie',
  'رحلة إلى القمر',
  MultimediaContentType.movie,
);
final _newSeries = _item(
  'new-series',
  'مدينة السحب',
  MultimediaContentType.series,
);
final _newMovie = _item(
  'new-movie',
  'شراع النجوم',
  MultimediaContentType.movie,
);

Finder _tab(String kind) => find.byKey(ValueKey('search-instant-tab-$kind'));
final _open = find.byKey(const ValueKey('search-instant-open'));

class _OfflinePreview {
  final items = ValueNotifier<List<MultimediaItem>>([_oldSeries, _oldMovie]);
  final entry = FocusNode(debugLabel: 'synthetic preview entry');
  final opened = <MultimediaItem>[];

  void dispose() {
    items.dispose();
    entry.dispose();
  }
}

Future<_OfflinePreview> _showPreview(WidgetTester tester) async {
  final priorFallback = artworkFallbackEnabled.value;
  artworkFallbackEnabled.value = false;
  tester.view.physicalSize = const Size(900, 590);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    artworkFallbackEnabled.value = priorFallback;
    tester.view.reset();
  });
  final preview = _OfflinePreview();
  addTearDown(preview.dispose);
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Column(
            children: [
              TextButton(
                focusNode: preview.entry,
                onPressed: () {},
                child: const Text('مرجع التركيز'),
              ),
              Expanded(
                child: ValueListenableBuilder<List<MultimediaItem>>(
                  valueListenable: preview.items,
                  builder: (context, results, _) => SearchInstantResults(
                    items: results,
                    loading: false,
                    onOpen: preview.opened.add,
                    onSeeAll: () {},
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return preview;
}

bool _hasPrimaryFocus(Finder finder) {
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext == null) return false;
  final target = finder.evaluate().single;
  var contains = identical(focusContext, target);
  focusContext.visitAncestorElements((ancestor) {
    if (!identical(ancestor, target)) return true;
    contains = true;
    return false;
  });
  return contains;
}

Future<void> _selectMovies(WidgetTester tester) async {
  await tester.tap(_tab('movies'));
  await tester.pumpAndSettle();
  expect(tester.widget<ChoiceChip>(_tab('movies')).selected, isTrue);
  expect(find.text(_oldMovie.title), findsOneWidget);
}

void main() {
  testWidgets('Search preview category: Missing movies reveal available results', (
    tester,
  ) async {
    final preview = await _showPreview(tester);
    await _selectMovies(tester);

    preview.items.value = [_newSeries];
    await tester.pumpAndSettle();
    expect(_tab('movies'), findsNothing);
    debugPrint(
      'Updated preview: All selected=${tester.widget<ChoiceChip>(_tab('all')).selected} '
      'fresh title visible=${find.text(_newSeries.title).evaluate().isNotEmpty}',
    );
    expect(tester.widget<ChoiceChip>(_tab('all')).selected, isTrue);
    expect(find.text(_newSeries.title), findsOneWidget);
    await tester.tap(_open);
    expect(preview.opened, [_newSeries]);
  });

  testWidgets('Search preview category: A vanished focused tab returns to All', (
    tester,
  ) async {
    final preview = await _showPreview(tester);
    preview.entry.requestFocus();
    await tester.pumpAndSettle();
    for (
      var presses = 0;
      presses < 8 && !_hasPrimaryFocus(_tab('movies'));
      presses++
    ) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    expect(_hasPrimaryFocus(_tab('movies')), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(_tab('movies')).selected, isTrue);
    expect(_hasPrimaryFocus(_tab('movies')), isTrue);

    preview.items.value = [_newSeries];
    await tester.pumpAndSettle();
    expect(_tab('movies'), findsNothing);
    debugPrint(
      'Updated preview: keyboard focus on All=${_hasPrimaryFocus(_tab('all'))}',
    );
    expect(_hasPrimaryFocus(_tab('all')), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(_hasPrimaryFocus(_tab('series')), isTrue);
    expect(preview.opened, isEmpty);
  });

  testWidgets(
    'Search preview category: An available movie filter stays active',
    (tester) async {
      final preview = await _showPreview(tester);
      await _selectMovies(tester);

      preview.items.value = [_newSeries, _newMovie];
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(_tab('movies')).selected, isTrue);
      expect(find.text(_newMovie.title), findsOneWidget);
      expect(find.text(_newSeries.title), findsNothing);
      await tester.tap(_open);
      expect(preview.opened, [_newMovie]);
    },
  );

  testWidgets(
    'Search preview category: A replacement cannot steal outside focus',
    (tester) async {
      final preview = await _showPreview(tester);
      await _selectMovies(tester);
      preview.entry.requestFocus();
      await tester.pumpAndSettle();
      expect(preview.entry.hasPrimaryFocus, isTrue);

      preview.items.value = [_newSeries];
      await tester.pumpAndSettle();
      expect(preview.entry.hasPrimaryFocus, isTrue);
      expect(preview.opened, isEmpty);
    },
  );
}
