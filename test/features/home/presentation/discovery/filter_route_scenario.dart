import 'dart:async';

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Keep the app's Material compatibility types in these route tests.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const filterCategories = [
  ProviderSearchFilterCategory(
    value: 'anime',
    label: 'أنمي',
    icon: Icons.live_tv,
  ),
  ProviderSearchFilterCategory(
    value: 'manga',
    label: 'مانجا',
    icon: Icons.book,
  ),
];

/// Real production modal route; only its provider's network answer is controlled.
Future<void> openFilterRoute(
  WidgetTester t, {
  ProviderSearchFilterOptions options = const ProviderSearchFilterOptions(
    types: ['مسلسل'],
  ),
  ProviderSearchFilters initial = const ProviderSearchFilters(types: {'مسلسل'}),
  required Future<ProviderSearchFilterOptions> Function(String) load,
  required void Function(String?, ProviderSearchFilters?) onReturn,
}) async {
  String? applied;
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final result = await showProviderSearchFilterSheet(
                context: context,
                builder: (_) => ProviderSearchFilterDialog(
                  options: options,
                  initialValue: initial,
                  asSheet: true,
                  categories: filterCategories,
                  category: 'anime',
                  optionsFor: load,
                  onCategoryApplied: (v) => applied = v,
                ),
              );
              onReturn(applied, result);
            },
            child: const Text('فتح الفلاتر'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('فتح الفلاتر'));
  await t.pumpAndSettle();
}

Future<void> verifyFilterRoute(WidgetTester t) async {
  final response = Completer<ProviderSearchFilterOptions>();
  String? category;
  ProviderSearchFilters? result;
  var returns = 0, requests = 0;
  await openFilterRoute(
    t,
    load: (_) {
      requests++;
      return response.future;
    },
    onReturn: (c, v) {
      returns++;
      category = c;
      result = v;
    },
  );
  await t.tap(find.byKey(const ValueKey('filterCategory-manga')));
  await t.pump();
  final apply = find.byKey(const ValueKey('filterApply'));
  final blocked = t.widget<FilledButton>(apply).onPressed == null;
  debugPrint('DISC101 waitingApplyBlocked=$blocked');
  expect(blocked, isTrue, reason: 'Cannot return old anime choices as manga.');
  await t.tap(apply);
  await t.pump();
  expect(returns, 0);
  response.complete(const ProviderSearchFilterOptions(genres: ['غموض']));
  await t.pumpAndSettle();
  await t.tap(find.byKey(const ValueKey('filterChip-غموض')));
  await t.pump();
  await t.tap(apply);
  await t.pumpAndSettle();
  expect((category, requests, returns), ('manga', 1, 1));
  expect(result?.types, isEmpty);
  expect(result?.genres, {'غموض'});
  expect(find.byType(ProviderSearchFilterDialog), findsNothing);
}
