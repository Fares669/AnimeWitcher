import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_header_bar.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
// Match the Flutter material facade used by SearchScreen.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';
import '../../../home/presentation/discovery/phone_render.dart';

final class _OfflineResults extends PagedSearchNotifier {
  @override
  SearchAggregateState build() => const SearchAggregateState();

  void _loading(bool value) => state = SearchAggregateState(isLoading: value);
}

void main() {
  for (final (label, locale, size, platform, text, typingDirection) in [
    (
      'ar-phone',
      'ar',
      const Size(390, 844),
      TargetPlatform.iOS,
      'Moon',
      TextDirection.ltr,
    ),
    (
      'en-wide',
      'en',
      const Size(1200, 900),
      TargetPlatform.linux,
      'رحلة',
      TextDirection.rtl,
    ),
  ]) {
    testWidgets(
      'Search $label keeps IME, submit and clear in the same editor',
      (t) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = size;
        addTearDown(t.view.reset);
        await useDiscoveryFonts(t);
        final results = _OfflineResults();
        await t.pumpWidget(
          RepaintBoundary(
            key: phoneRegion,
            child: ProviderScope(
              overrides: [
                storageServiceProvider.overrideWithValue(
                  MemoryStorageService(),
                ),
                searchPagedResultsProvider.overrideWith(() => results),
                activeProviderProvider.overrideWithValue(null),
                deviceProfileProvider.overrideWith(
                  (_) async => const DeviceProfile(),
                ),
              ],
              child: MaterialApp(
                locale: Locale(locale),
                theme: AppTheme.createLightTheme(null),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                debugShowCheckedModeBanner: false,
                home: const SearchScreen(),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final wide = platform == TargetPlatform.linux;
        expect(
          find.byType(SearchHeaderBar),
          wide ? findsOneWidget : findsNothing,
        );
        final provider = ProviderScope.containerOf(
          t.element(find.byType(SearchScreen)),
        );
        final field = find.byType(TextField);
        TextField editor() => t.widget<TextField>(field);
        final focus = editor().focusNode!;
        final originalEditor = editor().controller!;
        await captureDiscovery(t, 'r50-toolbar-$label-idle');

        await t.showKeyboard(field);
        final composing = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
          composing: TextRange(start: 0, end: text.length),
        );
        t.testTextInput.updateEditingValue(composing);
        await t.pump();
        expect(editor().textDirection, typingDirection);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pump();
        expect(originalEditor.value, composing);
        expect(focus.hasPrimaryFocus, isTrue);
        expect(provider.read(searchQueryProvider), isEmpty);
        await captureDiscovery(t, 'r50-toolbar-$label-composing');

        t.testTextInput.updateEditingValue(
          composing.copyWith(composing: TextRange.empty),
        );
        await t.testTextInput.receiveAction(TextInputAction.search);
        await t.pumpAndSettle();
        expect(provider.read(searchQueryProvider), text);
        expect(editor().focusNode, same(focus));
        expect(editor().controller, same(originalEditor));
        // The native editing-complete action releases focus on submit. Reopen
        // the same editor to verify its keyboard clear while a request is held.
        expect(focus.hasPrimaryFocus, isFalse);
        await t.showKeyboard(field);
        final actions = find.byType(SearchActionButtons);
        final menu = t.widget<SearchActionButtons>(actions).sortItems;
        results._loading(true);
        await t.pump();
        expect(t.widget<SearchActionButtons>(actions).sortItems, same(menu));
        final clear = find.byType(SearchFieldClearButton);
        expect(t.widget<SearchFieldClearButton>(clear).searching, isTrue);
        expect(editor().focusNode, same(focus));
        await captureDiscovery(t, 'r50-toolbar-$label-busy');
        if (wide) {
          await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await t.pump();
          expect(
            t.widget<SearchFieldClearButton>(clear).focusNode.hasPrimaryFocus,
            isTrue,
          );
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
        } else {
          await t.tap(clear);
        }
        await t.pump();
        results._loading(false);
        await t.pumpAndSettle();
        expect(originalEditor.text, isEmpty);
        expect(provider.read(searchQueryProvider), isEmpty);
        expect(focus.hasPrimaryFocus, isTrue);
        expect(clear, findsNothing);
        await captureDiscovery(t, 'r50-toolbar-$label-cleared');

        provider
            .read(searchDomainProvider.notifier)
            .set(SearchDomain.characters);
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('animated-sort-glyph')), findsNothing);
        expect(find.byTooltip(wide ? 'Filters' : 'الفلاتر'), findsOneWidget);
        expect(editor().focusNode, same(focus));
        expect(
          editor().decoration!.hintText,
          wide ? 'Search characters' : 'ابحث عن شخصيات',
        );
        await captureDiscovery(t, 'r50-toolbar-$label-characters');
        expect(t.takeException(), isNull);
      },
    );
  }
}
