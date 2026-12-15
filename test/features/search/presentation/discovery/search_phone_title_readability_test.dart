import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/widgets/phone_suggestion_box.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

const _title1 = 'رحلة إلى القمر ١';
const _title2 = 'رحلة إلى القمر ٢';
final _first = MultimediaItem(
  title: _title1,
  url: '/fixture/one',
  posterUrl: '',
);
final _second = MultimediaItem(
  title: _title2,
  url: '/fixture/two',
  posterUrl: '',
);

Finder _row(MultimediaItem item) =>
    find.byKey(ValueKey('phone-suggestion-${item.url}'));

final _resultsScroll = find.descendant(
  of: find.byType(PhoneSuggestionBox),
  matching: find.byType(Scrollable),
);
final _seeAll = find.byKey(const ValueKey('phone-suggestion-see-all'));

Future<List<MultimediaItem>> _show(
  WidgetTester tester, {
  double scale = 1,
  double keyboard = 0,
  VoidCallback? onSeeAll,
}) async {
  final oldArtwork = artworkFallbackEnabled.value;
  final oldUnreachable = malArtworkUnreachable.value;
  artworkFallbackEnabled.value = false;
  malArtworkUnreachable.value = false;
  tester.view.physicalSize = const Size(320, 570);
  tester.view.devicePixelRatio = 1;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(() {
    artworkFallbackEnabled.value = oldArtwork;
    malArtworkUnreachable.value = oldUnreachable;
    tester.view.reset();
  });
  await useDiscoveryFonts(tester);
  final opened = <MultimediaItem>[];
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: ProviderScope(
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createLightTheme(null),
          debugShowCheckedModeBanner: false,
          builder: (context, navigator) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: navigator!,
          ),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Align(
                alignment: Alignment.topCenter,
                child: PhoneSuggestionBox(
                  query: 'رحلة',
                  items: [_first, _second],
                  loading: false,
                  onOpen: opened.add,
                  onSeeAll: onSeeAll ?? () {},
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return opened;
}

RenderParagraph _title(WidgetTester tester, MultimediaItem item) =>
    tester.renderObject<RenderParagraph>(find.text(item.title));

void main() {
  testWidgets(
    'Phone suggestion title: Large Arabic results keep their distinguishing last character',
    (tester) async {
      final opened = await _show(tester, scale: 53 / 17);
      await captureDiscovery(tester, 'phone-search-title-large-text');
      final viewport = tester.getRect(_resultsScroll);
      final visible = <bool>[];
      for (final item in [_first, _second]) {
        final title = _title(tester, item);
        final lastCharacter = title.getBoxesForSelection(
          TextSelection(
            baseOffset: item.title.length - 1,
            extentOffset: item.title.length,
          ),
        );
        final paintedInViewport = lastCharacter.any((glyph) {
          final local = glyph.toRect();
          final topLeft = title.localToGlobal(local.topLeft);
          final bottomRight = title.localToGlobal(local.bottomRight);
          return viewport.contains(topLeft) && viewport.contains(bottomRight);
        });
        visible.add(paintedInViewport && !title.didExceedMaxLines);
        debugPrint(
          'Phone title ${item.url}: last character visible=$paintedInViewport '
          'clipped=${title.didExceedMaxLines} bounds=${title.size} viewport=$viewport',
        );
        expect(title.textScaler.scale(14.5), 14.5 * (53 / 17));
      }
      expect(visible, [true, true]);
      await tester.tap(_row(_second).hitTestable());
      expect(opened, [_second]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phone suggestion title: Ordinary text keeps each result in a compact row',
    (tester) async {
      final opened = await _show(tester);
      final title = _title(tester, _first);
      debugPrint(
        'Standard phone result height=${tester.getSize(_row(_first)).height}',
      );
      expect(title.didExceedMaxLines, isFalse);
      expect(title.maxLines, 1);
      expect(tester.getSize(_row(_first)).height, 64);
      await tester.tap(_row(_first).hitTestable());
      expect(opened, [_first]);
    },
  );

  testWidgets(
    'Phone suggestion title: A short keyboard viewport still scrolls to the requested result',
    (tester) async {
      final opened = await _show(tester, scale: 53 / 17, keyboard: 420);
      final second = _row(_second);
      expect(second.hitTestable(), findsNothing);
      await tester.ensureVisible(second);
      await tester.pumpAndSettle();
      expect(second.hitTestable(), findsOneWidget);
      expect(tester.getCenter(second).dy, lessThan(150));
      await tester.tap(second.hitTestable());
      expect(opened, [_second]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phone suggestion viewport: A 175 dp keyboard gap can show and open the next result',
    (tester) async {
      final opened = await _show(tester, scale: 53 / 17, keyboard: 395);
      final second = _row(_second);
      expect(second.hitTestable(), findsNothing);
      await tester.ensureVisible(second);
      await tester.pumpAndSettle();
      final viewport = tester.getRect(_resultsScroll);
      final tappable = second.hitTestable().evaluate().isNotEmpty;
      debugPrint(
        'Phone suggestion gap 175dp: viewport=${viewport.height}dp, '
        'second tappable=$tappable, footer=${tester.getRect(_seeAll)}',
      );
      expect(tappable, isTrue);
      expect(viewport.height, greaterThanOrEqualTo(kMinInteractiveDimension));
      expect(viewport.bottom, lessThanOrEqualTo(175));
      await tester.tap(second.hitTestable());
      expect(opened, [_second]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phone suggestion viewport: Full results is still reachable within the 175 dp keyboard gap',
    (tester) async {
      var seeAllCalls = 0;
      final opened = await _show(
        tester,
        scale: 53 / 17,
        keyboard: 395,
        onSeeAll: () => seeAllCalls++,
      );
      await tester.ensureVisible(_seeAll);
      await tester.pumpAndSettle();
      expect(_seeAll.hitTestable(), findsOneWidget);
      expect(tester.getRect(_seeAll).bottom, lessThanOrEqualTo(175));
      await tester.tap(_seeAll.hitTestable());
      expect(seeAllCalls, 1);
      expect(opened, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phone suggestion viewport: With room, results scroll under the pinned footer',
    (tester) async {
      final opened = await _show(tester, scale: 53 / 17, keyboard: 270);
      final footerRect = tester.getRect(_seeAll);
      final second = _row(_second);
      expect(_seeAll.hitTestable(), findsOneWidget);
      final aperture = tester.getRect(_resultsScroll).height;
      await tester.ensureVisible(second);
      await tester.pumpAndSettle();
      debugPrint('Phone suggestion gap 300dp: viewport=${aperture}dp');
      expect(second.hitTestable(), findsOneWidget);
      expect(tester.getRect(_seeAll), footerRect);
      expect(tester.getRect(_seeAll).bottom, lessThanOrEqualTo(300));
      expect(
        tester.state<ScrollableState>(_resultsScroll).position.pixels,
        greaterThan(0),
      );
      await tester.tap(second.hitTestable());
      expect(opened, [_second]);
      expect(tester.takeException(), isNull);
    },
  );
}
