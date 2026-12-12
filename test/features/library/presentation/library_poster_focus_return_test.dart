import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/features/library/presentation/library_lists.dart';
import 'package:animewitcher/features/library/presentation/widgets/bookmarks_tab.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _detailId = ValueKey<String>('fixture-detail-id');

final _older = MultimediaItem(
  title: 'بيوت قديمة',
  url: 'fixture:old-homes',
  posterUrl: '',
  year: 1996,
);
final _newer = MultimediaItem(
  title: 'سماء جديدة',
  url: 'fixture:new-sky',
  posterUrl: '',
  year: 2025,
);
final _middle = MultimediaItem(
  title: 'على التل',
  url: 'fixture:on-hill',
  posterUrl: '',
  year: 2011,
);

Finder _poster(MultimediaItem item) => find.byKey(ValueKey(item.url));

class _Visits extends NavigatorObserver {
  int total = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) total++;
  }
}

Future<({ValueNotifier<List<MultimediaItem>> items, _Visits visits})> _mount(
  WidgetTester t,
) async {
  final order = ValueNotifier<List<MultimediaItem>>([_older, _newer, _middle]);
  final visits = _Visits();
  final router = GoRouter(
    observers: [visits],
    routes: [
      GoRoute(
        path: '/',
        builder: (_, state) => Scaffold(
          body: ValueListenableBuilder<List<MultimediaItem>>(
            valueListenable: order,
            builder: (_, items, _) => LibraryItemsGrid(items: items),
          ),
        ),
      ),
      // The real Library opens this typed destination, but no actual detail
      // screen, account, media lookup, history or provider is mounted.
      GoRoute(
        path: const DetailsRoute().location,
        builder: (_, state) {
          final item = (state.extra! as DetailsRouteExtra).item;
          return Scaffold(
            body: Center(child: Text(item.url, key: _detailId)),
          );
        },
      ),
    ],
  );
  t.view.physicalSize = const Size(540, 780);
  t.view.devicePixelRatio = 1;
  addTearDown(() {
    order.dispose();
    router.dispose();
    t.view.reset();
  });
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        artworkFallbackServiceProvider.overrideWith(
          (_) => throw StateError('No artwork lookup in this fixture.'),
        ),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(_poster(_older).hitTestable(), findsOneWidget);
  return (items: order, visits: visits);
}

bool _focusIsOn(WidgetTester t, MultimediaItem item) {
  final poster = t.element(_poster(item));
  var found = false;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
    if (identical(e, poster)) found = true;
    return !found;
  });
  return found;
}

Future<void> _tabTo(WidgetTester t, MultimediaItem item) async {
  for (var step = 0; step < 15 && !_focusIsOn(t, item); step++) {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
  }
  expect(_focusIsOn(t, item), isTrue);
}

Future<void> _openDetail(WidgetTester t, MultimediaItem item) async {
  await t.sendKeyEvent(LogicalKeyboardKey.enter);
  await t.pumpAndSettle();
  final detail = find.byKey(_detailId);
  expect(detail.hitTestable(), findsOneWidget);
  expect(t.widget<Text>(detail).data, item.url);
}

Future<void> _back(WidgetTester t) async {
  await t.binding.handlePopRoute();
  await t.pumpAndSettle();
  expect(find.byKey(_detailId), findsNothing);
}

void main() {
  testWidgets(
    'Library Back keeps focus on its poster after the covered shelf reorders',
    (t) async {
      final fixture = await _mount(t);
      await _tabTo(t, _older);
      expect(
        t.getCenter(_poster(_older)).dx,
        greaterThan(t.getCenter(_poster(_newer)).dx),
      );
      await _openDetail(t, _older);
      expect(fixture.visits.total, 1);

      // Change only the local presentation order while the details route owns
      // the keyboard, just as a published shelf update can do in the widget.
      fixture.items.value = sortLibraryItems(
        fixture.items.value,
        LibrarySort.year,
      );
      await t.pumpAndSettle();
      expect(find.byKey(_detailId).hitTestable(), findsOneWidget);
      expect(fixture.visits.total, 1);
      await _back(t);
      final oldX = t.getCenter(_poster(_older)).dx;
      final newX = t.getCenter(_poster(_newer)).dx;
      expect(oldX, lessThan(newX));
      final samePoster = _focusIsOn(t, _older);
      debugPrint(
        'LIBRARY_POSTER_RETURN formerPosterFocus=$samePoster '
        'olderX=$oldX newerX=$newX',
      );
      expect(samePoster, isTrue);
      await _openDetail(t, _older);
      expect(fixture.visits.total, 2);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Library Back restores poster focus on an unchanged shelf', (
    t,
  ) async {
    final fixture = await _mount(t);
    await _tabTo(t, _newer);
    await _openDetail(t, _newer);
    await _back(t);
    expect(_focusIsOn(t, _newer), isTrue);
    await _openDetail(t, _newer);
    expect(fixture.visits.total, 2);
    expect(t.takeException(), isNull);
  });
}
