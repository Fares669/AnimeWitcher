import 'dart:ui' show BoxHeightStyle, Tristate;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/more/presentation/broadcast_schedule_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../home/presentation/discovery/phone_render.dart';

/// No implementation of real catalogue or notification services is started.
/// This implements only the one page call made by the real schedule route.
class _CalendarFixture implements AnimeWitcherProvider {
  final days = <String>[];

  @override
  bool get supportsBroadcastSchedule => true;

  @override
  Future<ProviderMediaPage> getBroadcastSchedulePage(
    String day, {
    int offset = 0,
    int limit = 30,
    bool refresh = false,
    CancelToken? cancelToken,
  }) async {
    days.add(day);
    return ProviderMediaPage(
      items: [
        MultimediaItem(
          title: 'موعد محلي: $day',
          url: '/local/broadcast/$day',
          posterUrl: '',
          contentType: MultimediaContentType.series,
        ),
      ],
      nextOffset: 1,
      hasMore: false,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError(
    'Unexpected fixture operation: ${invocation.memberName}',
  );
}

class _StaticRevision extends AccountDataRevision {
  @override
  int build() => 0;
}

Finder _tab(String day) => find.widgetWithText(Tab, day);

Future<_CalendarFixture> _show(WidgetTester tester, {double scale = 1}) async {
  final oldPlatform = debugDefaultTargetPlatformOverride;
  final oldArtwork = artworkFallbackEnabled.value;
  final oldUnreachable = malArtworkUnreachable.value;
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  artworkFallbackEnabled.value = false;
  malArtworkUnreachable.value = false;
  tester.view.physicalSize = const Size(320, 680);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = oldPlatform;
    artworkFallbackEnabled.value = oldArtwork;
    malArtworkUnreachable.value = oldUnreachable;
    tester.view.reset();
  });
  await useDiscoveryFonts(tester);
  final fixture = _CalendarFixture();
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: ProviderScope(
        overrides: [
          activeProviderProvider.overrideWithValue(fixture),
          accountDataRevisionProvider.overrideWith(_StaticRevision.new),
        ],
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
          home: const BroadcastScheduleScreen(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return fixture;
}

String? _focusedWeekday() {
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext == null) return null;
  for (final day in animeWitcherBroadcastDays) {
    var belongsToTab = false;
    _tab(day).evaluate().single.visitAncestorElements((ancestor) {
      if (!identical(ancestor, focusContext)) return true;
      belongsToTab = true;
      return false;
    });
    if (belongsToTab) return day;
  }
  return null;
}

Tristate _selectionState(WidgetTester tester, String day) => tester
    .getSemantics(find.text(day))
    .getSemanticsData()
    .flagsCollection
    .isSelected;

void main() {
  testWidgets(
    'Broadcast day strip: A maximum-size Arabic weekday fits inside its tab',
    (tester) async {
      final fixture = await _show(tester, scale: 53 / 17);
      final day = fixture.days.single;
      final tab = _tab(day);
      expect(tab.hitTestable(), findsOneWidget);
      await captureDiscovery(tester, 'broadcast-day-large-text');

      final label = find.descendant(of: tab, matching: find.byType(RichText));
      final paragraph = tester.renderObject<RenderParagraph>(label);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: day.length),
        boxHeightStyle: BoxHeightStyle.max,
      );
      expect(boxes, isNotEmpty);
      final tabRect = tester.getRect(tab);
      final glyphs = boxes
          .map(
            (box) => Rect.fromPoints(
              paragraph.localToGlobal(box.toRect().topLeft),
              paragraph.localToGlobal(box.toRect().bottomRight),
            ),
          )
          .reduce((a, b) => a.expandToInclude(b));
      debugPrint(
        'Broadcast day: tab=${tabRect.height} text=${glyphs.height} '
        'top=${glyphs.top - tabRect.top} bottom=${tabRect.bottom - glyphs.bottom}',
      );
      expect(glyphs.top, greaterThanOrEqualTo(tabRect.top));
      expect(glyphs.bottom, lessThanOrEqualTo(tabRect.bottom));
      expect(paragraph.didExceedMaxLines, isFalse);
    },
  );

  testWidgets(
    'Broadcast day strip: A keyboard can focus and select one other Arabic day',
    (tester) async {
      final fixture = await _show(tester, scale: 53 / 17);
      final initial = fixture.days.single;
      String? next;
      for (var presses = 0; presses < 8; presses++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        final focused = _focusedWeekday();
        if (focused != null && focused != initial) {
          next = focused;
          break;
        }
      }
      expect(next, isNotNull);
      expect(_tab(next!).hitTestable(), findsOneWidget);
      expect(fixture.days, [initial]);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(fixture.days, [initial, next]);
      expect(find.text('موعد محلي: $next').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    'Broadcast day strip: Semantics follows the selected day after a tap',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final fixture = await _show(tester);
        final initial = fixture.days.single;
        final alternative = animeWitcherBroadcastDays.firstWhere(
          (day) => day != initial,
        );
        expect(_selectionState(tester, initial), Tristate.isTrue);
        await tester.ensureVisible(_tab(alternative));
        await tester.pumpAndSettle();
        await tester.tap(_tab(alternative).hitTestable());
        await tester.pumpAndSettle();
        expect(_selectionState(tester, alternative), Tristate.isTrue);
        await tester.ensureVisible(_tab(initial));
        await tester.pumpAndSettle();
        expect(_selectionState(tester, initial), Tristate.isFalse);
        expect(fixture.days, [initial, alternative]);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Broadcast day strip: Normal type keeps the original compact tab height',
    (tester) async {
      final fixture = await _show(tester);
      expect(tester.getSize(_tab(fixture.days.single)).height, 46);
      expect(tester.takeException(), isNull);
    },
  );
}
