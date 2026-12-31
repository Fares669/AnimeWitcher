import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/domain/custom_library_list.dart';
import 'package:animewitcher/features/library/presentation/custom_lists_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_screen.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/library/presentation/widgets/custom_list_add_picker.dart';
import 'package:animewitcher/features/library/presentation/widgets/custom_lists_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
// Match the compatibility Material import used by the app.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/test_fonts.dart';
import '../../../support/custom_cover_cache_fixture.dart';

part 'custom_list_cover_native_copy_cases.dart';

const _capture = ValueKey<String>('custom-library-fixture');
const _listName = 'عطلة الأسبوع';
const _description = 'رحلات وأصدقاء ونهاية أسبوع هادئة';
const _animeName = 'رحلة إلى مدينة الجبال';
const _secondAnimeName = 'أغنية البحر الهادئ';
const _builtinName = 'عنوان في المفضلة الأصلية';
const _iphone = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});

Finder _action(String key) => find.byKey(ValueKey<String>(key));
Finder _posterCard(String title) => find.byWidgetPredicate(
  (widget) => widget is MultimediaCard && widget.title == title,
);
final _ownerProvider = NotifierProvider<_Owners, CustomLibraryScope>(
  _Owners.new,
);

final class _Owners extends Notifier<CustomLibraryScope> {
  @override
  CustomLibraryScope build() =>
      CustomLibraryScope.native(uid: 'fictional-owner-a');

  void switchForTest() =>
      state = CustomLibraryScope.native(uid: 'fictional-owner-b');

  void useScope(CustomLibraryScope owner) => state = owner;
}

final class _CatalogTag implements AnimeWitcherProvider {
  const _CatalogTag(this.packageName);

  @override
  final String packageName;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Only the fake catalog identity is used.');
}

final class _Prefs extends Fake implements StorageService {
  @override
  String? getString(String key) => key == 'library_shelves_hidden'
      ? 'recent,watching,onHold,pinned,completed,noWatching'
      : null;

  @override
  Future<void> setString(String key, String? value) =>
      throw StateError('There are no real settings or built-in shelf writes.');
}

final class _Revision extends AccountDataRevision {
  @override
  int build() => 0;
}

final class _UnusedHistory extends WatchHistory {
  @override
  List<HistoryItem> build() => throw StateError('This fixture hides history.');
}

final class _BuiltInShelves extends Library {
  final _items = [
    MultimediaItem(title: _builtinName, url: 'fixture:built-in', posterUrl: ''),
  ];

  static const _kind = LibraryMediaKind.anime;
  static const _shelf = LibraryCategory.favorite;

  @override
  LibraryState build() => LibrarySuccess(_items, _shelf, _kind);

  @override
  List<MultimediaItem> itemsForCategory(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => kind == _kind && category == _shelf ? _items : const [];

  @override
  Map<LibraryCategory, int?> categoryCountsFor(
    LibraryMediaKind kind,
    Iterable<LibraryCategory> categories,
  ) => {
    for (final category in categories)
      category: itemsForCategory(kind, category).length,
  };

  @override
  Map<LibraryMediaKind, Map<LibraryCategory, int?>> categoryCounts({
    required bool witanimeAnime,
  }) => {
    for (final kind in LibraryMediaKind.values)
      kind: categoryCountsFor(kind, LibraryCategory.values),
  };

  @override
  LibraryShelfPageInfo pageInfo(
    LibraryMediaKind kind,
    LibraryCategory category, {
    int? loadedLocalCount,
  }) => LibraryShelfPageInfo(
    loaded: itemsForCategory(kind, category).length,
    hasMore: false,
    loading: false,
  );

  @override
  Future<void> refreshVisibleFromServer({
    LibraryCategory? category,
    LibraryMediaKind? mediaKind,
  }) async {}
}

final class _Memory {
  final text = <String, String>{};
  final pickerInvocations = <String>[];
  int writes = 0;

  CustomLibraryListStore get store => CustomLibraryListStore(
    readText: (key) => text[key],
    writeText: (key, value) async {
      writes++;
      text[key] = value;
    },
  );
}

final class _CoverRemote extends Fake implements CustomListsRemote {
  _CoverRemote(this.list);
  CustomLibraryList list;
  bool rejectCover = false;
  final edits = <({String id, String? name, String? description})>[];
  final coverWrites = <(String, CustomListCover)>[];

  @override
  Future<List<CustomLibraryList>> loadLists() async => [list];

  @override
  Future<void> updateList(
    String id, {
    String? name,
    String? description,
  }) async {
    edits.add((id: id, name: name, description: description));
    list = list.copyWith(name: name, description: description);
  }

  @override
  Future<void> updateCover(String id, CustomListCover cover) async {
    coverWrites.add((id, cover));
    if (rejectCover) throw StateError('Mock server rejected the cover');
    list = list.copyWith(cover: cover);
  }
}

MultimediaItem _fakeTitle(String title, String path, {bool manga = false}) =>
    MultimediaItem(
      title: title,
      url: 'https://animewitcher.com/$path',
      posterUrl: '',
      provider: animeWitcherNativeProviderId,
      contentType: manga
          ? MultimediaContentType.manga
          : MultimediaContentType.anime,
    );

Future<({ProviderContainer container, _Memory memory})> _open(
  WidgetTester tester, {
  bool native = true,
  Size size = const Size(390, 844),
  Locale locale = const Locale('ar'),
  TextDirection? textDirection,
  double textScale = 1,
  Brightness brightness = Brightness.dark,
  ThemeData? themeOverride,
  Future<void>? searchGate,
  VoidCallback? onMenu,
  double dpr = 1,
}) async {
  final memory = _Memory();
  tester.view.physicalSize = size * dpr;
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        activeProviderProvider.overrideWithValue(
          _CatalogTag(native ? animeWitcherNativeProviderId : 'witanime'),
        ),
        animeWitcherAccountServiceProvider.overrideWith(
          (_) => throw StateError('Do not open an actual account.'),
        ),
        accountDataRevisionProvider.overrideWith(_Revision.new),
        storageServiceProvider.overrideWithValue(_Prefs()),
        artworkFallbackServiceProvider.overrideWith(
          (_) => throw StateError('No real artwork lookup.'),
        ),
        watchHistoryProvider.overrideWith(_UnusedHistory.new),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        libraryProvider.overrideWith(_BuiltInShelves.new),
        customListScopeProvider.overrideWith((ref) {
          if (!ref.watch(nativeCustomListsAvailableProvider)) return null;
          return ref.watch(_ownerProvider);
        }),
        customLibraryListStoreProvider.overrideWithValue(memory.store),
        customListAddPickerProvider.overrideWithValue((
          context, {
          required listTitle,
          required containsTitle,
          required onAdd,
          ownerActive,
        }) async {
          memory.pickerInvocations.add(listTitle);
          expect(ownerActive?.value, isTrue);
          await showCustomListAddPicker(
            context,
            listTitle: listTitle,
            ownerActive: ownerActive,
            containsTitle: containsTitle,
            onAdd: onAdd,
            search:
                (
                  query, {
                  required kind,
                  required offset,
                  required limit,
                  required cancelToken,
                }) async {
                  expect(offset, 0);
                  expect(cancelToken.isCancelled, isFalse);
                  if (searchGate != null) await searchGate;
                  return ProviderMediaPage(
                    items: [
                      if (query.contains('بحر'))
                        _fakeTitle(_secondAnimeName, 'watch/fictional-sea')
                      else
                        _fakeTitle(_animeName, 'watch/fictional-mountain'),
                    ],
                    nextOffset: 1,
                    hasMore: false,
                  );
                },
          );
        }),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme:
            themeOverride ??
            (brightness == Brightness.dark
                ? AppTheme.createDarkTheme(null)
                : AppTheme.createLightTheme(null)),
        builder: (context, child) {
          Widget surface = child!;
          if (textDirection != null) {
            surface = Directionality(
              textDirection: textDirection,
              child: surface,
            );
          }
          if (textScale != 1) {
            surface = MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: surface,
            );
          }
          return RepaintBoundary(
            key: _capture,
            child: M3ToastOverlay(child: surface),
          );
        },
        home: onMenu == null
            ? const LibraryScreen()
            : AppSideMenuScope(open: onMenu, child: const LibraryScreen()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(LibraryScreen)),
  );
  expect(_action('fixture:built-in').hitTestable(), findsOneWidget);
  return (container: container, memory: memory);
}

Future<void> _tap(WidgetTester t, Finder target) async {
  expect(target.hitTestable(), findsOneWidget);
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<void> _back(WidgetTester t) async {
  await t.binding.handlePopRoute();
  await t.pumpAndSettle();
}

Future<void> _newList(
  WidgetTester t,
  String name, {
  String description = '',
}) async {
  await _tap(t, _action('custom-list-create'));
  await t.enterText(_action('custom-list-name'), name);
  if (description.isNotEmpty) {
    await t.enterText(_action('custom-list-description'), description);
  }
  await _tap(t, _action('custom-list-save'));
}

void _expectForwardChevron(
  WidgetTester t,
  String name,
  TextDirection inherited,
) {
  final icon = find.descendant(
    of: find.widgetWithText(ListTile, name),
    matching: find.byIcon(Icons.chevron_right_rounded),
  );
  expect(icon, findsOneWidget);
  expect(t.widget<Icon>(icon).icon?.matchTextDirection, isTrue);
  expect(t.widget<Icon>(icon).textDirection, isNull);
  expect(Directionality.of(t.element(icon)), inherited);
}

Finder _inspectListHeader(WidgetTester t, String title, List<String> defects) {
  final appBack = find.byType(AppBackButton);
  final shared = appBack.evaluate().length == 1;
  final back = shared ? appBack : find.byType(BackButton);
  final icon = find.descendant(of: back, matching: find.byType(Icon));
  expect(icon, findsOneWidget);
  final backIcon = t.widget<Icon>(icon);
  final iconDirection =
      backIcon.textDirection ?? Directionality.of(t.element(icon));
  final left = t.getRect(back).left;
  final middle = t.getCenter(find.text(title)).dx;
  final paragraph = t.renderObject<RenderParagraph>(find.text(title));
  final titleStyle = paragraph.text.style!;
  final scaled = paragraph.textScaler.scale(titleStyle.fontSize!);
  final width = t.view.physicalSize.width / t.view.devicePixelRatio;
  debugPrint(
    '$title: back left=$left, direction=$iconDirection, '
    'icon=${backIcon.icon}, title center=$middle, font=${titleStyle.fontFamily}, '
    'weight=${titleStyle.fontWeight}, scaled=$scaled, clipped=${paragraph.didExceedMaxLines}',
  );
  if (!shared ||
      left > 12 ||
      iconDirection != TextDirection.ltr ||
      backIcon.icon != Icons.arrow_back_ios_new_rounded) {
    defects.add('$title does not use the fixed physical-left app Back');
  }
  if ((middle - width / 2).abs() > 2 ||
      titleStyle.fontFamily != AppTheme.appFontFamily ||
      titleStyle.fontWeight != FontWeight.bold) {
    defects.add('$title does not use the centered app page-title typography');
  }
  if (scaled < 39 || paragraph.didExceedMaxLines) {
    defects.add('$title does not retain fully visible 2× text');
  }
  final target = t.getSize(
    find.descendant(of: back, matching: find.byType(IconButton)),
  );
  expect(target.shortestSide, greaterThanOrEqualTo(44));
  return back;
}

Future<void> _revealPickerAction(WidgetTester t, Finder action) async {
  final scroll = find
      .descendant(
        of: find.byType(Dialog),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      )
      .first;
  if (action.hitTestable().evaluate().isEmpty) {
    await t.scrollUntilVisible(action, 90, scrollable: scroll);
    await t.pumpAndSettle();
  }
}

double _contrast(Color foreground, Color background) {
  final fg = foreground.computeLuminance();
  final bg = background.computeLuminance();
  return bg > fg ? (bg + 0.05) / (fg + 0.05) : (fg + 0.05) / (bg + 0.05);
}

Future<void> _focusSelectionPoster(WidgetTester t, Finder target) async {
  final element = t.element(target);
  bool hasPrimaryFocus() {
    var found = false;
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
      if (identical(element, e)) found = true;
      return !found;
    });
    return found;
  }

  for (var i = 0; i < 32 && !hasPrimaryFocus(); i++) {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
  }
  expect(
    hasPrimaryFocus(),
    isTrue,
    reason: 'Tab must reach the visible poster',
  );
}

void main() {
  customListCoverNativeCopyCases();
  testWidgets('Desktop custom list keyboard selection — Shift+F10', (t) async {
    final fx = await _open(
      t,
      size: const Size(1280, 770),
      locale: const Locale('en'),
    );
    await _tap(t, _action('open-custom-lists'));
    await _newList(t, _listName);
    await _tap(t, find.text(_listName));
    await _tap(t, _action('custom-list-add-title'));
    await t.enterText(_action('custom-list-title-query'), 'mountain');
    await t.pump(const Duration(milliseconds: 310));
    await t.pumpAndSettle();
    await _tap(t, find.widgetWithText(FilledButton, 'Add'));
    await _tap(t, find.byTooltip('Close'));
    final poster = _posterCard(_animeName).hitTestable();
    final initialWrites = fx.memory.writes;
    await _focusSelectionPoster(t, poster);
    final posterFocus = FocusManager.instance.primaryFocus;
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.f10);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pumpAndSettle();

    expect(find.byType(CustomListContentsScreen), findsOneWidget);
    expect(_action('library-selection-bar'), findsOneWidget);
    expect(t.widget<MultimediaCard>(poster).selection, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(_action('library-selection-bar'), findsNothing);
    expect(FocusManager.instance.primaryFocus, same(posterFocus));
    expect(fx.memory.writes, initialWrites);
    expect(t.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  setUpAll(loadArabicSurfaceFonts);

  for (final (locale, light, name, draft, error) in [
    (
      const Locale('ar'),
      Brightness.dark,
      'مغامرات عطلة الأسبوع',
      'وصف جاهز للاحتفاظ به عندما أكتب الاسم.',
      'اكتب اسمًا للقائمة',
    ),
    (
      const Locale('en'),
      Brightness.light,
      'Weekend Adventures',
      'Keep this optional draft when I enter the name.',
      'Enter a list name',
    ),
  ]) {
    testWidgets(
      'L518 custom list editor reveals invalid name from ${locale.languageCode}',
      (t) async {
        final fx = await _open(
          t,
          locale: locale,
          size: const Size(320, 600),
          textScale: 2,
          brightness: light,
        );
        await _tap(t, _action('open-custom-lists'));
        await _tap(t, _action('custom-list-create'));
        final nameField = _action('custom-list-name');
        final descriptionField = _action('custom-list-description');
        final save = _action('custom-list-save');
        final scroll = find.ancestor(
          of: find.byType(Form),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        );
        expect(scroll, findsOneWidget);
        final description = find.descendant(
          of: descriptionField,
          matching: find.byType(EditableText),
        );
        final nameEditor = find.descendant(
          of: nameField,
          matching: find.byType(EditableText),
        );
        await t.enterText(descriptionField, draft);
        t.view.viewInsets = const FakeViewPadding(bottom: 230);
        await t.pumpAndSettle();
        await t.ensureVisible(description);
        await t.pumpAndSettle();
        expect(
          t.widget<EditableText>(description).focusNode.hasPrimaryFocus,
          isTrue,
        );
        final startOffset = t.state<ScrollableState>(scroll).position.pixels;
        expect(startOffset, greaterThan(0));
        await _tap(t, save);

        final validation = find.text(error);
        expect(validation, findsOneWidget);
        final truncated = t
            .renderObject<RenderParagraph>(validation)
            .didExceedMaxLines;
        final viewport = t.getRect(scroll);
        final message = t.getRect(validation);
        final fullyVisible =
            message.top >= viewport.top - 0.5 &&
            message.bottom <= viewport.bottom + 0.5;
        final focused = t
            .widget<EditableText>(nameEditor)
            .focusNode
            .hasPrimaryFocus;
        debugPrint(
          'L518 ${locale.languageCode} offset=$startOffset viewport=$viewport '
          'validation=$message fullyVisible=$fullyVisible truncated=$truncated focus=$focused '
          'writes=${fx.memory.writes}',
        );
        await captureArabicSurface(t, _capture, 'L518-${locale.languageCode}');
        expect(fx.memory.writes, 0, reason: 'Invalid data is never saved');
        expect(
          (focused, fullyVisible, truncated),
          (true, true, false),
          reason:
              'Show the whole validation message and focus the required name',
        );
        expect(t.widget<EditableText>(description).controller.text, draft);
        // Use the focused editor, not a second focus request in the test.
        t.testTextInput.updateEditingValue(TextEditingValue(text: name));
        await t.pumpAndSettle();
        expect(t.widget<EditableText>(nameEditor).controller.text, name);
        await _tap(t, save);
        t.view.resetViewInsets();
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.widgetWithText(ListTile, name), findsOneWidget);
        expect(fx.memory.writes, 1);
        expect(t.takeException(), isNull);
      },
      variant: _iphone,
    );
  }

  testWidgets('library selection toggles rebuild only changed cards (custom list)', (
    t,
  ) async {
    final fx = await _open(t);
    await _tap(t, _action('open-custom-lists'));
    await _newList(t, _listName);
    final scope = fx.container.read(_ownerProvider);
    final list = fx.container.read(customListsProvider).requireValue.single;
    final notifier = fx.container.read(customListsProvider.notifier);
    // Seed through the same authoritative custom-list persistence path.
    expect(await notifier.addTitle(scope, list.id,
        _fakeTitle(_animeName, 'watch/fictional-mountain')), isTrue);
    expect(await notifier.addTitle(scope, list.id,
        _fakeTitle(_secondAnimeName, 'watch/fictional-sea')), isTrue);
    await t.pumpAndSettle();
    await _tap(t, find.text(_listName));
    final first = _posterCard(_animeName).hitTestable();
    final second = _posterCard(_secondAnimeName).hitTestable();
    await t.longPress(first);
    await t.pumpAndSettle();
    expect(find.text('1 محدد'), findsOneWidget);
    final firstElement = t.element(first);
    final secondElement = t.element(second);
    final firstRect = t.getRect(first);
    final secondRect = t.getRect(second);
    final writes = fx.memory.writes;
    var firstBuilds = 0;
    var secondBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (identical(element, firstElement)) firstBuilds++;
      if (identical(element, secondElement)) secondBuilds++;
    };
    const toggles = 6;
    const baseline = bool.fromEnvironment('LIBRARY_SELECTION_ROW_BASELINE');
    try {
      for (var i = 0; i < toggles; i++) {
        await _tap(t, second);
        expect(find.text('${i.isEven ? 2 : 1} محدد'), findsOneWidget);
        expect(t.widget<MultimediaCard>(first).selection, isTrue);
        expect(t.widget<MultimediaCard>(second).selection, i.isEven);
        expect(t.element(first), same(firstElement));
        expect(t.element(second), same(secondElement));
        expect(t.getRect(first), firstRect);
        expect(t.getRect(second), secondRect);
        expect(_action('custom-list-add-title'), findsNothing);
        expect(_action('custom-list-actions'), findsNothing);
      }
      debugPrint('LIBRARY_SELECTION_ROWS scope=custom toggles=$toggles '
          'card_builds=${firstBuilds + secondBuilds} changed=$secondBuilds');
      expect(firstBuilds, baseline ? toggles : 0);
      expect(secondBuilds, toggles);
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    await _tap(t, _action('library-select-all'));
    expect(find.text('2 محدد'), findsOneWidget);
    await _tap(t, _action('library-select-all'));
    expect(_action('library-selection-bar'), findsNothing);
    expect(_action('custom-list-add-title'), findsOneWidget);
    expect(_action('custom-list-actions'), findsOneWidget);
    await t.longPress(first);
    await t.pumpAndSettle();
    await _tap(t, second);
    fx.container.read(_ownerProvider.notifier).switchForTest();
    await t.pumpAndSettle();
    expect(_action('library-selection-bar'), findsNothing);
    expect(_posterCard(_animeName), findsNothing);
    expect(_posterCard(_secondAnimeName), findsNothing);
    expect(fx.memory.writes, writes);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Custom lists Library flow creates, opens, adds, edits and safely removes',
    (t) async {
      final fx = await _open(t);
      await _tap(t, _action('open-custom-lists'));
      expect(
        t
            .widget<Scaffold>(
              find.descendant(
                of: find.byType(CustomListsScreen),
                matching: find.byType(Scaffold),
              ),
            )
            .extendBodyBehindAppBar,
        isTrue,
      );
      expect(find.text('ما عندك قوائم مخصصة'), findsOneWidget);
      await _tap(t, _action('custom-list-create'));
      await t.enterText(_action('custom-list-name'), _listName);
      await t.enterText(_action('custom-list-description'), _description);
      await t.pumpAndSettle();
      await captureArabicSurface(t, _capture, 'custom-lists-editor');
      await _tap(t, _action('custom-list-save'));
      expect(
        find.text('قوائمك متزامنة مع حسابك في AnimeWitcher.'),
        findsNothing,
      );
      expect(find.text('قوائمك محفوظة على هذا الجهاز.'), findsNothing);
      await _newList(t, 'مانجا خفيفة', description: 'قراءة قبل النوم');
      await _tap(t, find.text(_listName));
      expect(
        t
            .widget<Scaffold>(
              find.descendant(
                of: find.byType(CustomListContentsScreen),
                matching: find.byType(Scaffold),
              ),
            )
            .extendBodyBehindAppBar,
        isTrue,
      );
      // The page header displays the list's own name without a top summary card.
      expect(find.text(_listName), findsOneWidget);
      expect(find.text('قائمة مخصصة'), findsNothing);
      expect(find.text(_description), findsNothing);
      expect(find.text('القائمة فارغة'), findsOneWidget);

      await _tap(t, _action('custom-list-add-title'));
      expect(fx.memory.pickerInvocations, [_listName]);
      final search = _action('custom-list-title-query');
      final close = find.byTooltip('إغلاق');
      await t.enterText(search, 'رحلة');
      await t.pump(const Duration(milliseconds: 310));
      await t.pumpAndSettle();
      expect(find.text(_animeName).hitTestable(), findsOneWidget);
      await captureArabicSurface(t, _capture, 'custom-lists-picker');
      await _tap(t, find.widgetWithText(FilledButton, 'إضافة'));
      expect(find.text('مضاف'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      await t.enterText(search, 'بحر');
      await t.pump(const Duration(milliseconds: 310));
      await t.pumpAndSettle();
      expect(find.text(_secondAnimeName).hitTestable(), findsOneWidget);
      await _tap(t, find.widgetWithText(FilledButton, 'إضافة'));
      expect(find.text('مضاف'), findsOneWidget);
      await _tap(t, close);
      expect(find.byType(MultimediaCard), findsNWidgets(2));
      expect(_posterCard(_animeName).hitTestable(), findsOneWidget);
      expect(_posterCard(_secondAnimeName).hitTestable(), findsOneWidget);
      await captureArabicSurface(t, _capture, 'custom-lists-contents');
      await _back(t);
      expect(
        find.textContaining('عدد الأنميات: 2').hitTestable(),
        findsOneWidget,
      );
      _expectForwardChevron(t, _listName, TextDirection.rtl);
      await captureArabicSurface(t, _capture, 'custom-lists-overview');
      await _tap(t, find.text(_listName));

      await _tap(t, _action('custom-list-add-title'));
      await t.enterText(search, 'رحلة');
      await t.pump(const Duration(milliseconds: 310));
      await t.pumpAndSettle();
      expect(find.text('مضاف'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'إضافة'), findsNothing);
      await _tap(t, close);

      await _tap(t, _action('custom-list-actions'));
      await _tap(t, find.text('تعديل القائمة'));
      await t.enterText(_action('custom-list-name'), 'سهرة الأنمي');
      await _tap(t, _action('custom-list-save'));
      expect(find.text('سهرة الأنمي'), findsOneWidget);

      // Long press selects; nothing is removed before explicit approval.
      await t.longPress(_posterCard(_animeName).hitTestable());
      await t.pumpAndSettle();
      expect(find.text('1 محدد'), findsOneWidget);
      await _tap(t, _action('library-select-all'));
      expect(find.text('2 محدد'), findsOneWidget);
      await captureArabicSurface(t, _capture, 'custom-lists-title-selection');
      await _tap(t, _posterCard(_secondAnimeName));
      expect(_posterCard(_animeName), findsOneWidget);
      await _tap(t, _action('library-delete-selection'));
      expect(find.text('حذف هذا العنوان؟'), findsOneWidget);
      expect(find.text('من «سهرة الأنمي» فقط.'), findsOneWidget);
      expect(find.textContaining('تنزيلاتك'), findsNothing);
      await captureArabicSurface(t, _capture, 'custom-lists-remove-title');
      expect(_posterCard(_animeName), findsOneWidget);
      await _tap(
        t,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'حذف'),
        ),
      );
      final toasts = fx.container.read(notificationServiceProvider).toasts;
      expect(toasts, isNotEmpty);
      expect(toasts.last.type, ToastType.success);
      expect(toasts.last.message, 'تم حذف $_animeName من سهرة الأنمي');
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(find.text('إزالة الأنمي؟'), findsNothing);
      expect(_posterCard(_animeName), findsNothing);
      expect(_posterCard(_secondAnimeName), findsOneWidget);
      expect(find.byType(MultimediaCard), findsOneWidget);

      await _tap(t, _action('custom-list-actions'));
      await _tap(t, find.text('حذف القائمة'));
      expect(find.text('سهرة الأنمي'), findsWidgets);
      expect(find.text('لا يمكن التراجع عن الحذف.'), findsOneWidget);
      expect(find.textContaining('تنزيلاتك'), findsNothing);
      await captureArabicSurface(t, _capture, 'custom-lists-delete-list');
      await _tap(t, find.text('إلغاء'));
      expect(find.byType(CustomListContentsScreen), findsOneWidget);
      await _tap(t, _action('custom-list-actions'));
      await _tap(t, find.text('حذف القائمة'));
      await _tap(t, _action('custom-list-confirm-action'));
      expect(find.byType(CustomListContentsScreen), findsNothing);
      expect(find.text('سهرة الأنمي'), findsNothing);
      expect(find.text('مانجا خفيفة').hitTestable(), findsOneWidget);
      await _back(t);
      expect(_action('fixture:built-in').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
    variant: _iphone,
  );

  testWidgets(
    'Custom lists Library does not reveal the former owner draft or contents after a switch',
    (t) async {
      final fx = await _open(t);
      await _tap(t, _action('open-custom-lists'));
      await _newList(t, _listName, description: _description);
      await _tap(t, find.text(_listName));
      await _tap(t, _action('custom-list-actions'));
      await _tap(t, find.text('تعديل القائمة'));
      await t.enterText(_action('custom-list-name'), 'مسودة حساب تجريبي');
      fx.container.read(_ownerProvider.notifier).switchForTest();
      await t.pumpAndSettle();
      expect(_action('custom-list-name'), findsNothing);
      expect(find.text('مسودة حساب تجريبي'), findsNothing);
      expect(find.text(_description), findsNothing);
      await _tap(t, find.text('إغلاق'));
      expect(_action('custom-list-add-title'), findsNothing);
      await _back(t);
      expect(find.text('ما عندك قوائم مخصصة'), findsOneWidget);
      expect(find.text(_listName), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _iphone,
  );

  testWidgets(
    'Custom lists Library retires an open picker when the owner changes',
    (t) async {
      final fx = await _open(t);
      await _tap(t, _action('open-custom-lists'));
      await _newList(t, _listName, description: _description);
      await _tap(t, find.text(_listName));
      await _tap(t, _action('custom-list-add-title'));
      await t.enterText(_action('custom-list-title-query'), 'رحلة');
      await t.pump(const Duration(milliseconds: 310));
      await t.pumpAndSettle();
      expect(find.text(_animeName).hitTestable(), findsOneWidget);
      fx.container.read(_ownerProvider.notifier).switchForTest();
      await t.pumpAndSettle();
      expect(find.text('لم تعد هذه القائمة متاحة'), findsOneWidget);
      expect(find.text(_listName), findsNothing);
      expect(find.text(_animeName), findsNothing);
      expect(_action('custom-list-title-query'), findsNothing);
      await _tap(t, find.text('إغلاق'));
      expect(_action('custom-list-add-title'), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _iphone,
  );

  testWidgets(
    'Custom lists Library leaves the external provider shelving unchanged',
    (t) async {
      final fx = await _open(t, native: false);
      expect(_action('open-custom-lists'), findsNothing);
      expect(fx.memory.text, isEmpty);
      expect(_action('fixture:built-in').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
    variant: _iphone,
  );

  for (final (language, size, textScale, tooltip) in const [
    ('ar', Size(428, 926), 1.0, 'قوائمي'),
    ('en', Size(320, 568), 2.0, 'My lists'),
  ]) {
    testWidgets(
      'Custom lists phone toolbar groups the button with filters ($language)',
      (t) async {
        var menuOpens = 0;
        final rtl = language == 'ar';
        final theme = rtl
            ? AppTheme.createPaletteTheme(AppTheme.oceanPalette)
            : AppTheme.createLightTheme(null);
        await _open(
          t,
          locale: Locale(language),
          size: size,
          textScale: textScale,
          themeOverride: theme,
          onMenu: () => menuOpens++,
        );
        final entry = _action('open-custom-lists');
        final field = _action('library-search');
        final filter = _action('library-filter');
        final menu = _action('app-side-menu-button');
        expect(
          Directionality.of(t.element(entry)),
          rtl ? TextDirection.rtl : TextDirection.ltr,
        );
        expect(find.byTooltip(tooltip), findsOneWidget);
        final glyph = find.descendant(
          of: entry,
          matching: find.byIcon(Icons.collections_bookmark_outlined),
        );
        expect(
          IconTheme.of(t.element(glyph)).color,
          rtl ? AppTheme.oceanPalette.muted : theme.colorScheme.onSurface,
        );
        expect(t.getSize(entry).shortestSide, greaterThanOrEqualTo(44));
        for (final target in [entry, field, filter, menu]) {
          expect(target.hitTestable(), findsOneWidget);
        }
        if (rtl) {
          await captureArabicSurface(
            t,
            _capture,
            'ar-ocean-custom-lists-toolbar',
          );
        }
        final ordered = rtl
            ? [menu, field, entry, filter]
            : [filter, entry, field, menu];
        for (var i = 1; i < ordered.length; i++) {
          expect(
            t.getRect(ordered[i - 1]).right,
            lessThanOrEqualTo(t.getRect(ordered[i]).left),
            reason:
                'Adjacent controls must appear left to right without overlap.',
          );
        }
        expect(t.getSize(field).width, greaterThanOrEqualTo(size.width * 0.44));
        await _tap(t, entry);
        expect(find.byType(CustomListsScreen), findsOneWidget);
        await _back(t);
        await _tap(t, menu);
        expect(menuOpens, 1);
        expect(field.hitTestable(), findsOneWidget);
        expect(filter.hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
      },
      variant: _iphone,
    );
  }

  testWidgets(
    'Custom lists Library opens from the wide sidebar and returns to the built-in shelf',
    (t) async {
      await _open(
        t,
        size: const Size(1080, 770),
        textDirection: TextDirection.ltr,
      );
      await _tap(t, _action('open-custom-lists'));
      expect(find.text('ما عندك قوائم مخصصة'), findsOneWidget);
      await _newList(t, _listName);
      _expectForwardChevron(t, _listName, TextDirection.ltr);
      await _back(t);
      expect(_action('fixture:built-in').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Custom lists English handset navigation keeps user names and follows LTR',
    (t) async {
      const name = 'عطلة — Weekend!';
      const description = 'Anime, مانجا.';
      final fx = await _open(t, locale: const Locale('en'));
      expect(find.byTooltip('My lists'), findsOneWidget);
      await _tap(t, _action('open-custom-lists'));
      final page = t.element(find.byType(CustomListsScreen));
      expect(Localizations.localeOf(page).languageCode, 'en');
      expect(Directionality.of(page), TextDirection.ltr);
      expect(find.text('My lists'), findsOneWidget);
      expect(find.text('No custom lists yet'), findsOneWidget);

      await _tap(t, find.widgetWithText(FilledButton, 'New list'));
      expect(find.text('List name'), findsOneWidget);
      expect(find.text('Description (optional)'), findsOneWidget);
      await _tap(t, find.widgetWithText(FilledButton, 'Save'));
      expect(find.text('Enter a list name'), findsOneWidget);
      await t.enterText(_action('custom-list-name'), name);
      await t.enterText(_action('custom-list-description'), description);
      await _tap(t, find.widgetWithText(FilledButton, 'Save'));

      _expectForwardChevron(t, name, TextDirection.ltr);
      expect(
        find.text('Your lists sync with your AnimeWitcher account.'),
        findsNothing,
      );
      expect(find.text('Your lists are saved on this device.'), findsNothing);
      final count = find.text('Anime count: 0');
      final notes = find.text(description);
      expect(count, findsOneWidget);
      expect(notes, findsOneWidget);
      expect(
        t.getRect(notes).top,
        greaterThanOrEqualTo(t.getRect(count).bottom),
      );
      await _tap(t, find.text(name));
      expect(find.text(name), findsOneWidget);
      expect(find.text('Custom list'), findsNothing);
      expect(find.text('This list is empty'), findsOneWidget);
      expect(find.text(description), findsNothing);
      expect(find.byTooltip('List options'), findsOneWidget);
      expect(
        fx.container.read(customListsProvider).requireValue.single.name,
        name,
      );

      await _tap(t, find.widgetWithText(FloatingActionButton, 'Add anime'));
      await t.enterText(_action('custom-list-title-query'), 'mountain');
      await t.pump(const Duration(milliseconds: 310));
      await t.pumpAndSettle();
      await _tap(t, find.widgetWithText(FilledButton, 'Add'));
      expect(find.text('Added'), findsOneWidget);
      await _tap(t, find.byTooltip('Close'));
      expect(find.byType(MultimediaCard), findsOneWidget);
      expect(_posterCard(_animeName), findsOneWidget);
      await t.longPress(_posterCard(_animeName).hitTestable());
      await t.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      await _tap(t, _action('library-delete-selection'));
      expect(find.text('Remove this title?'), findsOneWidget);
      expect(find.text('From “$name” only.'), findsOneWidget);
      expect(find.textContaining('downloads'), findsNothing);
      await _tap(
        t,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Delete'),
        ),
      );
      expect(_posterCard(_animeName), findsNothing);
      expect(find.text('This list is empty'), findsOneWidget);

      await _tap(t, _action('custom-list-actions'));
      await _tap(t, find.text('Delete list'));
      expect(find.text('Delete list?'), findsOneWidget);
      expect(find.text('You can’t undo this.'), findsOneWidget);
      final saved = fx.container.read(customListsProvider).requireValue.single;
      await fx.container
          .read(customListsProvider.notifier)
          .updateList(
            fx.container.read(_ownerProvider),
            saved.id,
            name: 'Updated: $name',
            description: description,
          );
      await t.pumpAndSettle();
      await _tap(t, _action('custom-list-confirm-action'));
      expect(
        find.text('The list name changed. Review it and try again.'),
        findsOneWidget,
      );
      expect(find.text('Updated: $name'), findsOneWidget);
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    },
    variant: _iphone,
  );

  testWidgets(
    'Custom lists English wide sidebar offers localized read recovery',
    (t) async {
      final fx = await _open(
        t,
        locale: const Locale('en'),
        size: const Size(1080, 770),
      );
      final key = fx.container.read(_ownerProvider).storageKey;
      const invalidFixture = '{fictional invalid list payload';
      fx.memory.text[key] = invalidFixture;
      final entry = _action('open-custom-lists');
      expect(
        find.descendant(of: entry, matching: find.text('My lists')),
        findsOneWidget,
      );
      await _tap(t, entry);
      expect(find.text('Could not load your lists'), findsOneWidget);
      expect(
        find.text('Your saved list data was not deleted.'),
        findsOneWidget,
      );
      expect(find.textContaining(invalidFixture), findsNothing);
      expect(fx.memory.text[key], invalidFixture);
      await captureArabicSurface(t, _capture, 'en-dark-wide-recovery');
      fx.memory.text.remove(key);
      await _tap(t, find.widgetWithText(OutlinedButton, 'Try again'));
      expect(find.text('No custom lists yet'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  for (final (ar, brightness) in const [
    (true, Brightness.dark),
    (false, Brightness.light),
  ]) {
    final mode = ar ? 'ar-dark' : 'en-light';
    final overview = ar ? 'قوائمي' : 'My lists';
    testWidgets('Custom lists visual QA $mode 320dp 2x journey', (t) async {
      final searchGate = Completer<void>();
      await _open(
        t,
        locale: Locale(ar ? 'ar' : 'en'),
        size: const Size(320, 568),
        textScale: 2,
        brightness: brightness,
        searchGate: searchGate.future,
      );
      final defects = <String>[];
      final direction = ar ? TextDirection.rtl : TextDirection.ltr;
      expect(
        t.getSize(_action('open-custom-lists')).shortestSide,
        greaterThanOrEqualTo(44),
      );
      await _tap(t, _action('open-custom-lists'));
      _inspectListHeader(t, overview, defects);
      await captureArabicSurface(t, _capture, '$mode-compact-overview');

      final name = ar ? 'Weekend adventures!' : 'رحلة إلى النهر!';
      final nameDirection = ar ? TextDirection.ltr : TextDirection.rtl;
      await _tap(t, _action('custom-list-create'));
      final editorHeading = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(ar ? 'قائمة جديدة' : 'New list'),
      );
      expect(
        t.renderObject<RenderParagraph>(editorHeading).text.style?.fontFamily,
        AppTheme.appFontFamily,
      );
      final optionalLabel = find.text(
        ar ? 'الوصف (اختياري)' : 'Description (optional)',
      );
      await t.ensureVisible(optionalLabel);
      await t.pumpAndSettle();
      final optionalParagraph = t.renderObject<RenderParagraph>(optionalLabel);
      expect(optionalParagraph.didExceedMaxLines, isFalse);
      expect(
        optionalParagraph.getBoxesForSelection(
          TextSelection(
            baseOffset: optionalParagraph.text.toPlainText().length - 1,
            extentOffset: optionalParagraph.text.toPlainText().length,
          ),
        ),
        isNotEmpty,
        reason: 'The optional-field marker must never be ellipsized.',
      );
      await t.enterText(_action('custom-list-name'), name);
      await t.pumpAndSettle();
      final edit = find.descendant(
        of: _action('custom-list-name'),
        matching: find.byType(EditableText),
      );
      final editorFill = Theme.of(t.element(edit))
          .inputDecorationTheme
          .fillColor!;
      final caretContrast = _contrast(
        t.widget<EditableText>(edit).cursorColor,
        editorFill,
      );
      expect(caretContrast, greaterThanOrEqualTo(3));
      expect(
        t.getSize(_action('custom-list-save')).shortestSide,
        greaterThanOrEqualTo(44),
      );
      await captureArabicSurface(t, _capture, '$mode-compact-editor');
      await _tap(t, _action('custom-list-save'));

      final title = find.text(name);
      final tile = find.widgetWithText(ListTile, name);
      final lead = find.descendant(
        of: tile,
        matching: find.byType(CustomListCoverView),
      );
      expect(t.getSize(lead).shortestSide, greaterThanOrEqualTo(20));
      if (ar) {
        expect(t.getCenter(lead).dx, greaterThan(t.getCenter(title).dx));
      } else {
        expect(t.getCenter(lead).dx, lessThan(t.getCenter(title).dx));
      }
      _expectForwardChevron(t, name, direction);
      final tileName = t.renderObject<RenderParagraph>(title);
      printOnFailure(
        '$mode list-name base direction: ${tileName.textDirection}',
      );
      if (tileName.textDirection != nameDirection) {
        defects.add('$mode reverses direction of an opposite-script list name');
      }
      await _tap(t, title);
      final back = _inspectListHeader(t, name, defects);
      final detailName = t.renderObject<RenderParagraph>(title);
      if (detailName.textDirection != nameDirection) {
        defects.add('$mode reverses direction of the details heading name');
      }
      final add = _action('custom-list-add-title');
      expect(t.getSize(add).shortestSide, greaterThanOrEqualTo(44));
      expect(
        t.getSize(_action('custom-list-actions')).shortestSide,
        greaterThanOrEqualTo(44),
      );
      expect(
        t
            .getRect(_action('custom-list-actions'))
            .overlaps(t.getRect(find.text(name))),
        isFalse,
      );
      await _tap(t, add);
      final query = _action('custom-list-title-query');
      await t.enterText(query, ar ? 'رحلة' : 'Mountain');
      await t.pump(const Duration(milliseconds: 310));
      await t.pump();
      expect(find.text(ar ? 'جارٍ البحث…' : 'Searching…'), findsOneWidget);
      final pickerDecoration = t.widget<TextField>(query).decoration!;
      final pickerLabel =
          pickerDecoration.floatingLabelStyle! as WidgetStateTextStyle;
      final labelContrast = _contrast(
        pickerLabel.resolve({WidgetState.focused}).color!,
        pickerDecoration.fillColor!,
      );
      expect(labelContrast, greaterThanOrEqualTo(4.5));
      final focusedBorder = pickerDecoration.focusedBorder!.borderSide.color;
      expect(
        _contrast(focusedBorder, pickerDecoration.fillColor!),
        greaterThanOrEqualTo(3),
      );
      await captureArabicSurface(t, _capture, '$mode-compact-picker-loading');
      searchGate.complete();
      await t.pumpAndSettle();
      final pickerAdd = find.widgetWithText(FilledButton, ar ? 'إضافة' : 'Add');
      await _revealPickerAction(t, pickerAdd);
      expect(t.getSize(pickerAdd).shortestSide, greaterThanOrEqualTo(44));
      await captureArabicSurface(t, _capture, '$mode-compact-picker');
      await _tap(t, pickerAdd);
      final close = find.byTooltip(ar ? 'إغلاق' : 'Close');
      await t.ensureVisible(close);
      await t.pumpAndSettle();
      await _tap(t, close);
      await captureArabicSurface(t, _capture, '$mode-compact-contents');

      expect(find.byType(MultimediaCard), findsOneWidget);
      expect(_posterCard(_animeName), findsOneWidget);
      await _tap(t, _action('custom-list-actions'));
      await _tap(t, find.text(ar ? 'حذف القائمة' : 'Delete list'));
      final confirm = _action('custom-list-confirm-action');
      final confirmStyle = t.widget<FilledButton>(confirm).style!;
      final contrast = _contrast(
        confirmStyle.foregroundColor!.resolve({})!,
        confirmStyle.backgroundColor!.resolve({})!,
      );
      debugPrint(
        '$mode: caret=${caretContrast.toStringAsFixed(2)}:1, '
        'search=${labelContrast.toStringAsFixed(2)}:1, '
        'destructive=${contrast.toStringAsFixed(2)}:1',
      );
      expect(contrast, greaterThanOrEqualTo(4.5));
      expect(t.getSize(confirm).shortestSide, greaterThanOrEqualTo(44));
      await captureArabicSurface(t, _capture, '$mode-compact-remove');
      await _tap(t, find.text(ar ? 'إلغاء' : 'Cancel'));
      expect(_posterCard(_animeName), findsOneWidget);
      await _tap(t, back);
      expect(find.text(overview), findsOneWidget);
      expect(
        find.text(ar ? 'عدد الأنميات: 1' : 'Anime count: 1'),
        findsOneWidget,
      );
      await _tap(
        t,
        find.byType(AppBackButton).evaluate().isEmpty
            ? find.byType(BackButton)
            : find.byType(AppBackButton),
      );
      expect(_action('fixture:built-in').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      expect(defects, isEmpty);
    }, variant: _iphone);
  }

  testWidgets(
    'Custom lists visual QA short enlarged Arabic notice can be reached',
    (t) async {
      await _open(t, size: const Size(320, 568), textScale: 2);
      await _tap(t, _action('open-custom-lists'));
      t.view.physicalSize = const Size(320, 360);
      await t.pumpAndSettle();
      final overflow = t.takeException();
      await captureArabicSurface(t, _capture, 'ar-dark-short-empty');
      expect(
        overflow,
        isNull,
        reason: 'The notice must reflow without RenderFlex overflow.',
      );
      final create = _action('custom-list-create');
      if (create.hitTestable().evaluate().isEmpty) {
        await t.ensureVisible(create);
        await t.pumpAndSettle();
      }
      await _tap(t, create);
      expect(_action('custom-list-name'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
    variant: _iphone,
  );

  testWidgets(
    'Custom lists cover picker and Ocean theme tint FAB and cards in distinct shades',
    (t) async {
      final oceanTheme = AppTheme.createPaletteTheme(AppTheme.oceanPalette);
      final fx = await _open(t, themeOverride: oceanTheme);
      await _tap(t, _action('open-custom-lists'));
      await _tap(t, _action('custom-list-create'));

      // Choose the Action preset cover (style 2) from the cover picker dialog.
      await _tap(t, _action('custom-list-cover-picker'));
      expect(find.text('اختيار غلاف'), findsWidgets);
      expect(find.text('الأكشن'), findsOneWidget);
      await _tap(t, _action('custom-list-cover-style-2'));
      await t.enterText(_action('custom-list-name'), 'مفضلة الأكشن');
      await _tap(t, _action('custom-list-save'));

      final saved = fx.container.read(customListsProvider).requireValue.single;
      expect(saved.cover, CustomListCover.preset(2));
      expect(find.text('عدد الأنميات: 0'), findsOneWidget);

      final fab = t.widget<FloatingActionButton>(_action('custom-list-create'));
      expect(fab.backgroundColor, AppTheme.oceanPalette.accent);
      expect(fab.backgroundColor, isNot(AppTheme.animeWitcherAccent));
      expect(fab.foregroundColor, AppTheme.oceanPalette.onAccent);

      final card = t.widget<Card>(
        find
            .ancestor(
              of: find.text('مفضلة الأكشن'),
              matching: find.byType(Card),
            )
            .first,
      );
      expect(card.color, isNotNull);
      expect(card.color, isNot(const Color(0xFF000000)));
      expect(card.color, isNot(oceanTheme.scaffoldBackgroundColor));
      expect(card.color, isNot(fab.backgroundColor));
      expect(t.takeException(), isNull);
    },
    variant: _iphone,
  );

  testWidgets(
    'Existing list cover is a separate action with scoped save and retry',
    (t) async {
      final oceanTheme = AppTheme.createPaletteTheme(AppTheme.oceanPalette);
      final fx = await _open(t, themeOverride: oceanTheme);
      final remote = _CoverRemote(
        CustomLibraryList(
          id: 'list-fixture',
          name: _listName,
          description: _description,
          items: [_fakeTitle(_animeName, 'watch/fictional-mountain')],
        ),
      );
      fx.container
          .read(_ownerProvider.notifier)
          .useScope(
            CustomLibraryScope.native(uid: 'isolated-owner', remote: remote),
          );
      await _tap(t, _action('open-custom-lists'));
      final count = find.text('عدد الأنميات: 1');
      final notes = find.text(_description);
      expect(notes, findsOneWidget);
      expect(t.getRect(notes).top, greaterThan(t.getRect(count).bottom));
      await captureArabicSurface(t, _capture, 'custom-cover-01-overview');

      await _tap(t, find.text(_listName));
      await _tap(t, _action('custom-list-actions'));
      final edit = find.text('تعديل القائمة');
      final choose = _action('custom-list-choose-cover');
      final delete = find.text('حذف القائمة');
      expect(t.getCenter(edit).dy, lessThan(t.getCenter(choose).dy));
      expect(t.getCenter(choose).dy, lessThan(t.getCenter(delete).dy));
      await captureArabicSurface(t, _capture, 'custom-cover-02-overflow');

      await _tap(t, edit);
      expect(_action('custom-list-name'), findsOneWidget);
      expect(_action('custom-list-description'), findsOneWidget);
      expect(_action('custom-list-cover-picker'), findsNothing);
      expect(find.text('اختيار غلاف'), findsNothing);
      await captureArabicSurface(t, _capture, 'custom-cover-03-edit');
      await t.enterText(_action('custom-list-name'), 'سهرة الأنمي');
      await _tap(t, _action('custom-list-save'));
      expect(remote.edits, [
        (id: 'list-fixture', name: 'سهرة الأنمي', description: null),
      ]);
      expect(remote.coverWrites, isEmpty);
      expect(remote.list.cover, CustomListCover.defaultCover);

      Future<void> openCover() async {
        await _tap(t, _action('custom-list-actions'));
        await _tap(t, choose);
        expect(_action('custom-list-name'), findsNothing);
        expect(_action('custom-list-description'), findsNothing);
      }

      await openCover();
      final save = _action('custom-list-save-cover');
      expect(t.widget<FilledButton>(save).onPressed, isNull);
      await _tap(t, _action('custom-list-cover-style-2'));
      await captureArabicSurface(t, _capture, 'custom-cover-04-picker');
      expect(remote.coverWrites, isEmpty);
      await _tap(t, find.text('إلغاء'));
      expect(remote.coverWrites, isEmpty);

      await openCover();
      await _tap(t, _action('custom-list-cover-style-2'));
      remote.rejectCover = true;
      await _tap(t, save);
      expect(find.text('تعذّرت مزامنة التغيير مع السيرفر.'), findsOneWidget);
      expect(t.widget<FilledButton>(save).onPressed, isNotNull);
      expect(
        fx.container.read(customListsProvider).requireValue.single.cover,
        CustomListCover.defaultCover,
      );

      remote.rejectCover = false;
      await _tap(t, save);
      expect(save, findsNothing);
      expect(remote.coverWrites, [
        ('list-fixture', CustomListCover.preset(2)),
        ('list-fixture', CustomListCover.preset(2)),
      ]);
      expect(remote.edits, hasLength(1));
      expect(remote.list.name, 'سهرة الأنمي');
      expect(remote.list.description, _description);
      await _back(t);
      final cover = t.widget<CustomListCoverView>(
        find.byType(CustomListCoverView),
      );
      expect(cover.cover, CustomListCover.preset(2));
      await captureArabicSurface(t, _capture, 'custom-cover-05-saved');
      expect(t.takeException(), isNull);
    },
    variant: _iphone,
  );

  for (final (height, rejectSave) in const [(360.0, false), (405.0, true)]) {
    testWidgets(
      'Cover dialog at large Arabic text: '
      '${rejectSave ? 'keeps choices and retry reachable after a save error' : 'fits after resizing'}',
      (t) async {
        final fx = await _open(t, textScale: 3.2);
        final remote = _CoverRemote(
          CustomLibraryList(
            id: 'short-window-fixture',
            name: _listName,
            description: '',
          ),
        )..rejectCover = true;
        fx.container
            .read(_ownerProvider.notifier)
            .useScope(
              CustomLibraryScope.native(uid: 'isolated-owner', remote: remote),
            );
        await _tap(t, _action('open-custom-lists'));
        await _tap(t, find.text(_listName));
        await _tap(t, _action('custom-list-actions'));
        await _tap(t, _action('custom-list-choose-cover'));
        final style = _action('custom-list-cover-style-2');
        await t.ensureVisible(style);
        await t.pumpAndSettle();
        await _tap(t, style);

        t.view.physicalSize = Size(320, height);
        await t.pumpAndSettle();
        final resizeError = t.takeException();
        if (!rejectSave) {
          await captureArabicSurface(t, _capture, 'cover-resize-short-ar');
        }
        expect(
          resizeError,
          isNull,
          reason: resizeError is FlutterError
              ? resizeError.toStringDeep()
              : 'Before saving the cover.',
        );
        final save = _action('custom-list-save-cover');
        expect(save.hitTestable(), findsOneWidget);
        final choices = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(Scrollable),
        );
        expect(
          t.getSize(choices).height,
          greaterThanOrEqualTo(kMinInteractiveDimension),
        );
        if (!rejectSave) {
          await t.scrollUntilVisible(style, 64, scrollable: choices);
          expect(t.widget<ListTile>(style).selected, isTrue);
          expect(t.takeException(), isNull);
          return;
        }
        await _tap(t, save);
        final issue = find.text('تعذّرت مزامنة التغيير مع السيرفر.');
        final saveOverflow = t.takeException();
        await captureArabicSurface(t, _capture, 'cover-sync-error-short-ar');
        expect(saveOverflow, isNull);
        expect(issue.hitTestable(at: const Alignment(0, -0.8)), findsOneWidget);
        expect(save.hitTestable(), findsOneWidget);
        expect(remote.list.cover, CustomListCover.defaultCover);
        expect(remote.coverWrites, [
          ('short-window-fixture', CustomListCover.preset(2)),
        ]);
        expect(
          t.getSize(choices).height,
          greaterThanOrEqualTo(kMinInteractiveDimension),
          reason:
              'A save error must leave room to scroll and reselect a cover.',
        );
        await t.scrollUntilVisible(style, 64, scrollable: choices);
        expect(t.widget<ListTile>(style).selected, isTrue);

        remote.rejectCover = false;
        await _tap(t, save);
        expect(save, findsNothing);
        expect(remote.list.cover, CustomListCover.preset(2));
        expect(remote.coverWrites, [
          ('short-window-fixture', CustomListCover.preset(2)),
          ('short-window-fixture', CustomListCover.preset(2)),
        ]);
        expect(t.takeException(), isNull);
      },
      variant: _iphone,
    );
  }

  for (final (label, locale, size, scale) in const [
    ('Arabic', Locale('ar'), Size(390, 844), 1.0),
    ('Arabic 2x', Locale('ar'), Size(320, 600), 2.0),
    ('English 2x', Locale('en'), Size(320, 600), 2.0),
  ]) {
    testWidgets('Custom list overview centers artwork and chevron ($label)', (
      t,
    ) async {
      final arabic = locale.languageCode == 'ar';
      final enlarged = scale > 1;
      final capture = arabic && !enlarged;
      ThemeData? previewTheme;
      if (capture) {
        final theme = AppTheme.createPaletteTheme(AppTheme.oceanPalette);
        const symbolFont = String.fromEnvironment('AW_COVER_SYMBOL_FONT');
        if (symbolFont.isNotEmpty) {
          // The headless test renderer doesn't see the device's symbol fonts.
          // Optional capture-only fallback; neither the app nor CI needs it.
          const family = 'CustomListDemoSymbols';
          await t.runAsync(() => TestFonts.loadFamily(family, [symbolFont]));
          previewTheme = theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamilyFallback: [family]),
          );
        } else {
          previewTheme = theme;
        }
      }
      final fx = await _open(
        t,
        locale: locale,
        size: size,
        textScale: scale,
        themeOverride: previewTheme,
      );
      final owner = fx.container.read(_ownerProvider);
      final controller = fx.container.read(customListsProvider.notifier);
      final sentence = arabic
          ? 'مغامرات ومراجعات وأفلام من اختياراتنا.'
          : 'Adventures, films, and favorites from our list.';
      final text = enlarged ? List.filled(7, sentence).join(' ') : sentence;
      final plain = await controller.createList(
        owner,
        name: arabic ? 'قائمة الأكشن' : 'Action',
        description: '   ',
        cover: CustomListCover.preset(2),
      );
      final described = await controller.createList(
        owner,
        name: arabic ? 'عطلة الأسبوع' : 'Weekend favorites',
        description: text,
      );
      await _tap(t, _action('open-custom-lists'));
      if (capture) {
        await captureArabicSurface(t, _capture, 'custom-list-center-ar');
      }

      final row = _action('custom-list-${described.id}');
      final noNotes = _action('custom-list-${plain.id}');
      for (final tile in [row, noNotes]) {
        final cover = t.getCenter(
          find.descendant(of: tile, matching: find.byType(CustomListCoverView)),
        );
        final chevron = t.getCenter(
          find.descendant(
            of: tile,
            matching: find.byIcon(Icons.chevron_right_rounded),
          ),
        );
        final midline = t.getCenter(tile).dy;
        expect(cover.dy, closeTo(midline, 0.01), reason: 'center the cover');
        expect(
          chevron.dy,
          closeTo(midline, 0.01),
          reason: 'center the chevron',
        );
        expect(cover.dx > chevron.dx, arabic);
      }
      final notes = find.descendant(of: row, matching: find.text(text));
      final count = find.descendant(
        of: row,
        matching: find.text(arabic ? 'عدد الأنميات: 0' : 'Anime count: 0'),
      );
      final title = find.descendant(
        of: row,
        matching: find.text(described.name),
      );
      expect(
        t.getRect(count).top,
        greaterThanOrEqualTo(t.getRect(title).bottom),
      );
      expect(t.getRect(notes).top, greaterThan(t.getRect(count).bottom));
      expect(t.getRect(notes).bottom, lessThan(t.getRect(row).bottom));
      expect(
        t.renderObject<RenderParagraph>(notes).didExceedMaxLines,
        enlarged,
      );
      expect(t.widget<ListTile>(noNotes).subtitle, isA<Text>());
      expect(t.widget<ListTile>(noNotes).isThreeLine, isFalse);
      expect(t.takeException(), isNull);
    }, variant: _iphone);
  }
}
