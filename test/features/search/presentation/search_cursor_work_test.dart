import 'dart:async';

import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_header_bar.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_search_field.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _FixtureResults extends PagedSearchNotifier {
  @override
  SearchAggregateState build() => const SearchAggregateState();
}

void main() {
  for (final size in [const Size(390, 844), const Size(1260, 820)]) {
    testWidgets(
      'typing Search text does not rebuild unrelated toolbar at ${size.width}',
      (tester) async {
        final original = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.reset();
          debugDefaultTargetPlatformOverride = original;
        });
        final container = ProviderContainer(
          overrides: [
            activeProviderProvider.overrideWithValue(null),
            extensionManagerProvider.overrideWithValue(const []),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
            searchPagedResultsProvider.overrideWith(_FixtureResults.new),
          ],
        );
        addTearDown(container.dispose);
        container.read(searchQueryProvider.notifier).set('fixture');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              locale: Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SearchScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final toolbar = size.width < 600
            ? find.byType(AppBar)
            : find.byType(SearchHeaderBar);
        final actions = find.byType(SearchActionButtons);
        final editable = find.byType(EditableText);
        final controller = tester.widget<EditableText>(editable).controller;
        final focus = tester.widget<EditableText>(editable).focusNode;
        var previousToolbar = tester.widget(toolbar);
        var previousActions = tester.widget(actions);
        var toolbarReplacements = 0;
        var actionReplacements = 0;
        for (final label in ['ن', 'نا', 'نار', 'نارو', 'ناروت', 'ناروتو']) {
          await tester.enterText(editable, label);
          await tester.pump();
          final current = tester.widget(toolbar);
          final currentActions = tester.widget(actions);
          if (!identical(previousToolbar, current)) toolbarReplacements++;
          if (!identical(previousActions, currentActions)) actionReplacements++;
          previousToolbar = current;
          previousActions = currentActions;
          expect(
            tester.widget<EditableText>(editable).controller,
            same(controller),
          );
          expect(tester.widget<EditableText>(editable).focusNode, same(focus));
          expect(
            tester
                .widget<AppSearchField>(find.byType(AppSearchField))
                .textDirection,
            TextDirection.rtl,
          );
          expect(controller.text, label);
        }
        debugPrint(
          'NAV0758 width=${size.width} edits=6 toolbar=$toolbarReplacements actions=$actionReplacements',
        );
        expect((toolbarReplacements, actionReplacements), (0, 0));
        await tester.tap(find.byTooltip('مسح').hitTestable());
        await tester.pumpAndSettle();
        expect(controller.text, isEmpty);
        expect(container.read(searchQueryProvider), isEmpty);
        expect(find.text('لم يتم العثور على نتائج'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('desktop cursor updates do not rebuild the Search field shell', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1260, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(null),
        extensionManagerProvider.overrideWithValue(const []),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        searchPagedResultsProvider.overrideWith(_FixtureResults.new),
      ],
    );
    addTearDown(container.dispose);
    container.read(searchQueryProvider.notifier).set('fixture');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SearchScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SearchHeaderBar), findsOneWidget);
    final shell = find.byType(AppSearchField);
    final field = find.byType(EditableText);
    final controller = tester.widget<EditableText>(field).controller;
    var previous = tester.widget<AppSearchField>(shell);
    expect(previous.textDirection, TextDirection.ltr);
    var replacements = 0;
    for (var offset = 1; offset <= 6; offset++) {
      controller.selection = TextSelection.collapsed(offset: offset);
      await tester.pump();
      final current = tester.widget<AppSearchField>(shell);
      if (!identical(previous, current)) replacements++;
      previous = current;
      expect(
        tester.widget<EditableText>(field).controller.selection.baseOffset,
        offset,
      );
    }
    debugPrint(
      'NAV0715 desktop_cursor_moves=6 field_shell_replacements=$replacements',
    );
    expect(replacements, 0);
    controller.value = const TextEditingValue(
      text: 'ناروتو',
      selection: TextSelection.collapsed(offset: 6),
    );
    await tester.pump();
    expect(
      tester.widget<AppSearchField>(shell).textDirection,
      TextDirection.rtl,
    );
  });

  testWidgets('non-TV discovery does not replace the handset Search field', (
    tester,
  ) async {
    final original = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.reset();
      debugDefaultTargetPlatformOverride = original;
    });
    var device = Completer<DeviceProfile>();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(null),
        extensionManagerProvider.overrideWithValue(const []),
        deviceProfileProvider.overrideWith((_) => device.future),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        searchPagedResultsProvider.overrideWith(_FixtureResults.new),
      ],
    );
    addTearDown(container.dispose);
    container.read(searchQueryProvider.notifier).set('fixture');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SearchScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(AppSearchField);
    final before = tester.widget<AppSearchField>(field);
    device.complete(const DeviceProfile());
    await tester.pumpAndSettle();
    final replaced = !identical(before, tester.widget<AppSearchField>(field));
    debugPrint('NAV0711 non_tv_replaced_field=$replaced');
    expect(replaced, isFalse);
    expect(find.byType(SearchHeaderBar), findsNothing);

    device = Completer<DeviceProfile>();
    container.invalidate(deviceProfileProvider);
    await tester.pumpAndSettle();
    device.complete(const DeviceProfile(isTv: true));
    await tester.pumpAndSettle();
    expect(find.byType(SearchHeaderBar), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      'fixture',
    );
  });

  testWidgets('handset cursor updates do not rebuild the search field shell', (
    tester,
  ) async {
    final original = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.reset();
      debugDefaultTargetPlatformOverride = original;
    });
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(null),
        extensionManagerProvider.overrideWithValue(const []),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        searchPagedResultsProvider.overrideWith(_FixtureResults.new),
      ],
    );
    addTearDown(container.dispose);
    container.read(searchQueryProvider.notifier).set('fixture');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SearchScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final shell = find.byType(AppSearchField);
    final field = find.byType(EditableText);
    final controller = tester.widget<EditableText>(field).controller;
    var previous = tester.widget<AppSearchField>(shell);
    expect(previous.textDirection, TextDirection.ltr);
    var replacements = 0;
    for (var offset = 1; offset <= 6; offset++) {
      controller.selection = TextSelection.collapsed(offset: offset);
      await tester.pump();
      final current = tester.widget<AppSearchField>(shell);
      if (!identical(previous, current)) replacements++;
      previous = current;
      expect(
        tester.widget<EditableText>(field).controller.selection.baseOffset,
        offset,
      );
    }
    debugPrint(
      'NAV0691 selection_moves=6 field_shell_replacements=$replacements',
    );
    expect(replacements, 0);
    controller.value = const TextEditingValue(
      text: 'ناروتو',
      selection: TextSelection.collapsed(offset: 6),
    );
    await tester.pump();
    expect(
      tester.widget<AppSearchField>(shell).textDirection,
      TextDirection.rtl,
    );
  });
}
