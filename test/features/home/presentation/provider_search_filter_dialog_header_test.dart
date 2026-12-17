import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/glass_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'discovery/phone_render.dart';

const _title = 'فلاتر البحث';
const _reset = 'إعادة الضبط';
final _resetControl = find.byKey(const ValueKey<String>('filterReset'));
final _apply = find.byKey(const ValueKey<String>('filterApply'));

Future<void> _openFilters(
  WidgetTester tester, {
  required Size size,
  required double scale,
  required bool dark,
  required ValueChanged<ProviderSearchFilters?> onApplied,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await useDiscoveryFonts(tester);
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        debugShowCheckedModeBanner: false,
        theme:
            (dark
                    ? AppTheme.createDarkTheme(null)
                    : AppTheme.createLightTheme(null))
                .copyWith(platform: TargetPlatform.iOS),
        builder: (context, navigator) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: navigator!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                final selected = await showGlassDialog<ProviderSearchFilters>(
                  context: context,
                  builder: (context) => ProviderSearchFilterDialog(
                    options: const ProviderSearchFilterOptions(
                      types: ['TV', 'Movie'],
                    ),
                    initialValue: const ProviderSearchFilters(types: {'TV'}),
                    category: SearchDomain.anime.name,
                    categories: [
                      for (final domain in SearchDomain.values)
                        ProviderSearchFilterCategory(
                          value: domain.name,
                          label: searchDomainLabel(context, domain),
                          icon: searchDomainIcon(domain),
                        ),
                    ],
                  ),
                );
                onApplied(selected);
              },
              child: const Text('فتح الفلاتر'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('فتح الفلاتر'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('wide filter header respects large Arabic text without overlap', (
    tester,
  ) async {
    ProviderSearchFilters? applied;
    await _openFilters(
      tester,
      size: const Size(600, 900),
      scale: 3,
      dark: true,
      onApplied: (value) => applied = value,
    );
    await captureDiscovery(tester, 'filter-tablet-rtl-300');

    final heading = tester.renderObject<RenderParagraph>(find.text(_title));
    final resetBounds = tester.getRect(_resetControl);
    final boxes = heading.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: _title.length),
    );
    expect(boxes, isNotEmpty);
    final ink = boxes.map((box) {
      final rect = box.toRect();
      return Rect.fromPoints(
        heading.localToGlobal(rect.topLeft),
        heading.localToGlobal(rect.bottomRight),
      );
    }).toList();
    debugPrint('Filter title painted at $ink; reset target at $resetBounds');
    expect(
      ink.any(resetBounds.overlaps),
      isFalse,
      reason: 'large Arabic title and Reset tap target must not overlap',
    );
    expect(heading.didExceedMaxLines, isFalse);
    expect(find.byTooltip(_reset), findsOneWidget);
    expect(resetBounds.width, greaterThanOrEqualTo(44));
    expect(resetBounds.height, greaterThanOrEqualTo(44));

    await tester.tap(find.byTooltip(_reset));
    await tester.pumpAndSettle();
    expect(find.text('تطبيق (1)'), findsNothing);
    expect(tester.widget<IconButton>(_resetControl).onPressed, isNull);
    await tester.tap(_apply);
    await tester.pumpAndSettle();
    expect(applied?.types, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('standard wide filter header preserves visible Reset label', (
    tester,
  ) async {
    ProviderSearchFilters? applied;
    await _openFilters(
      tester,
      size: const Size(768, 900),
      scale: 1,
      dark: false,
      onApplied: (value) => applied = value,
    );
    final reset = find.text(_reset).hitTestable();
    expect(reset, findsOneWidget);
    expect(tester.widget(_resetControl), isA<TextButton>());
    expect(find.text('تطبيق (1)'), findsOneWidget);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    await tester.tap(_apply);
    await tester.pumpAndSettle();
    expect(applied?.types, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
