import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/widgets/custom_list_add_picker.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _queryKey = ValueKey('custom-list-title-query');
const _canvasKey = ValueKey('custom-list-picker-fixture');
const _launchKey = ValueKey('open-add-picker');
const _add = 'إضافة';
const _added = 'مضاف';
const _retry = 'إعادة المحاولة';

MultimediaItem _item(
  String id,
  String title, {
  bool manga = false,
  int? year,
}) => MultimediaItem(
  url: 'https://catalog.invalid/${manga ? 'manga' : 'anime'}/$id',
  posterUrl: '',
  provider: animeWitcherNativeProviderId,
  contentType: manga
      ? MultimediaContentType.manga
      : MultimediaContentType.anime,
  title: title,
  year: year,
);

ProviderMediaPage _page(List<MultimediaItem> items, {int? next}) =>
    ProviderMediaPage(
      items: items,
      nextOffset: next ?? 0,
      hasMore: next != null,
    );

typedef _Call = ({
  String query,
  CustomListSearchKind kind,
  int offset,
  int limit,
  CancelToken token,
});

class _FixtureSearch {
  _FixtureSearch(this.respond);

  final FutureOr<ProviderMediaPage> Function(_Call) respond;
  final calls = <_Call>[];

  Future<ProviderMediaPage> call(
    String query, {
    required CustomListSearchKind kind,
    required int offset,
    required int limit,
    required CancelToken cancelToken,
  }) async {
    final call = (
      query: query,
      kind: kind,
      offset: offset,
      limit: limit,
      token: cancelToken,
    );
    calls.add(call);
    return respond(call);
  }
}

class _CatalogFixture extends Fake implements AnimeWitcherProvider {
  _CatalogFixture(this.packageName, this.recording);

  @override
  final String packageName;
  final _FixtureSearch recording;

  @override
  String get name => packageName;

  @override
  bool get hasSearch => true;

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) => recording.call(
    query,
    kind: CustomListSearchKind.anime,
    offset: offset,
    limit: limit,
    cancelToken: cancelToken!,
  );

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) => recording.call(
    query,
    kind: CustomListSearchKind.manga,
    offset: offset,
    limit: limit,
    cancelToken: cancelToken!,
  );
}

class _RegistryFixture extends ExtensionManager {
  _RegistryFixture(this.catalogs);

  final List<AnimeWitcherProvider> catalogs;

  @override
  List<AnimeWitcherProvider> build() => catalogs;
}

Future<void> _open(
  WidgetTester t, {
  _FixtureSearch? search,
  bool Function(MultimediaItem)? contains,
  Future<bool> Function(MultimediaItem)? add,
  ValueNotifier<bool>? ownerActive,
  List<AnimeWitcherProvider> catalogs = const [],
  Size viewport = const Size(390, 720),
  double scale = 1,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = viewport;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        extensionManagerProvider.overrideWith(() => _RegistryFixture(catalogs)),
        activeProviderProvider.overrideWith(
          () =>
              throw StateError('Picker must not use the active Search catalog'),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: AppTheme.createDarkTheme(null),
        builder: (context, navigator) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: RepaintBoundary(key: _canvasKey, child: navigator!),
        ),
        home: Scaffold(
          appBar: AppBar(title: const Text('قوائمي')),
          body: Builder(
            builder: (context) => Padding(
              padding: const EdgeInsets.all(18),
              child: FilledButton.icon(
                key: _launchKey,
                onPressed: () => unawaited(
                  showCustomListAddPicker(
                    context,
                    listTitle: 'أنمي نهاية الأسبوع',
                    containsTitle: contains ?? (_) => false,
                    onAdd: add ?? (_) async => true,
                    ownerActive: ownerActive,
                    search: search?.call,
                  ),
                ),
                icon: const Icon(Icons.add_rounded),
                label: const Text('إضافة عمل'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.byKey(_launchKey));
  await t.pumpAndSettle();
  expect(find.text('إضافة إلى القائمة'), findsOneWidget);
}

Future<void> _type(WidgetTester t, String text, {bool submit = false}) async {
  await t.enterText(find.byKey(_queryKey), text);
  if (submit) await t.testTextInput.receiveAction(TextInputAction.search);
  await t.pump(submit ? Duration.zero : const Duration(milliseconds: 310));
  await t.pump();
}

Finder _rowAction(MultimediaItem item, String label) => find.descendant(
  of: find.byKey(ValueKey((false, item.url))),
  matching: find.widgetWithText(FilledButton, label),
);

bool _hasKeyboardFocus(Finder control) {
  final element = control.evaluate().single;
  final context = FocusManager.instance.primaryFocus?.context;
  if (identical(context, element)) return true;
  var containsFocus = false;
  context?.visitAncestorElements((ancestor) {
    containsFocus = identical(ancestor, element);
    return !containsFocus;
  });
  return containsFocus;
}

Future<void> _tabTo(WidgetTester t, Finder control) async {
  for (var i = 0; i < 12 && !_hasKeyboardFocus(control); i++) {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
  }
  expect(_hasKeyboardFocus(control), isTrue, reason: 'reachable by Tab');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await fonts.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  testWidgets(
    'native catalog search adds directly and duplicate taps write once',
    (t) async {
      final first = _item('one', 'ون بيس', year: 1999);
      final second = _item('two', 'ون بيس: الفيلم', year: 2000);
      final reply = Completer<bool>();
      final writes = <MultimediaItem>[];
      final native = _FixtureSearch((_) => _page([first, first, second]));
      final wrongCatalog = _FixtureSearch(
        (_) => throw StateError('Wrong catalog'),
      );
      await _open(
        t,
        catalogs: [
          _CatalogFixture('another-catalog', wrongCatalog),
          _CatalogFixture(animeWitcherNativeProviderId, native),
        ],
        contains: (item) => item.url == second.url,
        add: (item) {
          writes.add(item);
          return reply.future;
        },
      );
      expect(t.testTextInput.isVisible, isTrue);
      await _type(t, '  ون بيس  ', submit: true);
      expect(native.calls.single.query, 'ون بيس');
      expect(native.calls.single.limit, 30);
      expect(wrongCatalog.calls, isEmpty);
      expect(find.text('ون بيس'), findsOneWidget);
      expect(find.text(_added), findsOneWidget);
      expect(find.bySemanticsLabel('إضافة ون بيس'), findsOneWidget);
      final add = find.text(_add);
      await t.tap(add);
      await t.tap(add);
      await t.pump();
      expect(writes, [first]);
      expect(find.text('جارٍ الإضافة…'), findsOneWidget);
      expect(find.text(_add), findsNothing);
      reply.complete(true);
      await t.pumpAndSettle();
      expect(find.text(_added), findsNWidgets(2));
      expect(find.semantics.byLabel('ون بيس موجود في القائمة'), findsOne);
      expect(find.byType(Dialog), findsOneWidget);
      await t.tap(find.byTooltip('إغلاق'));
      await t.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.byKey(_launchKey), findsOneWidget);
    },
  );

  testWidgets(
    'search rejection is separate from zero results and retries the same name',
    (t) async {
      final replies = [
        Completer<ProviderMediaPage>(),
        Completer<ProviderMediaPage>(),
      ];
      var next = 0;
      final search = _FixtureSearch((_) => replies[next++].future);
      await _open(t, search: search);
      await _type(t, 'One Piece');
      expect(find.text('جارٍ البحث…'), findsOneWidget);
      replies.first.completeError(StateError('inert search failed'));
      await t.pumpAndSettle();
      expect(find.text('تعذّر تحميل نتائج البحث.'), findsOneWidget);
      expect(find.text('لم يتم العثور على نتائج.'), findsNothing);
      await t.tap(find.text(_retry));
      await t.pump();
      expect(search.calls.map((call) => call.query), [
        'One Piece',
        'One Piece',
      ]);
      expect(search.calls.map((call) => call.offset), [0, 0]);
      replies.last.complete(_page([]));
      await t.pumpAndSettle();
      expect(find.text('لم يتم العثور على نتائج.'), findsOneWidget);
      expect(find.text(_retry), findsNothing);
    },
  );

  testWidgets(
    'superseded catalog results and errors cannot overwrite latest search',
    (t) async {
      final oldAnime = Completer<ProviderMediaPage>();
      final oldManga = Completer<ProviderMediaPage>();
      final pending = Completer<ProviderMediaPage>();
      final manga = _item('m', 'مانجا جديدة', manga: true);
      final search = _FixtureSearch(
        (call) => switch ((call.kind, call.query)) {
          (CustomListSearchKind.anime, 'قديم') => oldAnime.future,
          (CustomListSearchKind.manga, 'قديم') => oldManga.future,
          (CustomListSearchKind.manga, 'جديد') => _page([manga]),
          _ => pending.future,
        },
      );
      await _open(t, search: search);
      await _type(t, 'قديم');
      await t.tap(find.widgetWithText(ChoiceChip, 'مانجا'));
      await t.pump(const Duration(milliseconds: 310));
      expect(search.calls.first.token.isCancelled, isTrue);
      await _type(t, 'جديد');
      expect(search.calls[1].token.isCancelled, isTrue);
      oldAnime.complete(_page([_item('old', 'قديم غير معروض')]));
      oldManga.completeError(StateError('retired request'));
      await t.pumpAndSettle();
      expect(find.text('مانجا جديدة'), findsOneWidget);
      expect(find.text('قديم غير معروض'), findsNothing);
      expect(find.text(_retry), findsNothing);
      await _type(t, 'انتظر');
      await t.tap(find.byTooltip('إغلاق'));
      await t.pumpAndSettle();
      expect(search.calls.last.token.isCancelled, isTrue);
      pending.completeError(StateError('closed picker'));
      await t.pump();
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('load more retries its offset and keeps earlier results', (
    t,
  ) async {
    final first = _item('a', 'الحارس');
    final second = _item('b', 'الحارس الأخير');
    var attemptedMore = 0;
    final search = _FixtureSearch((call) {
      if (call.offset == 0) return _page([first], next: 30);
      if (attemptedMore++ == 0) throw StateError('append failed');
      return _page([first, second]);
    });
    await _open(t, search: search);
    await _type(t, 'الحارس');
    await t.tap(find.text('نتائج إضافية'));
    await t.pumpAndSettle();
    final firstRow = find.descendant(
      of: find.byKey(ValueKey((false, first.url))),
      matching: find.text(first.title),
    );
    expect(firstRow, findsOneWidget);
    expect(find.text('تعذّر تحميل نتائج البحث.'), findsOneWidget);
    await t.tap(find.text(_retry));
    await t.pumpAndSettle();
    expect(search.calls.map((call) => call.offset), [0, 30, 30]);
    expect(firstRow, findsOneWidget);
    expect(find.text(second.title), findsOneWidget);
    expect(find.text('نتائج إضافية'), findsNothing);
  });

  testWidgets(
    'rejected add is retryable; concurrent membership is not a second write',
    (t) async {
      final first = _item('a', 'سماء زرقاء');
      final writes = <MultimediaItem>[];
      var attempted = 0;
      await _open(
        t,
        search: _FixtureSearch((_) => _page([first])),
        add: (item) async {
          writes.add(item);
          if (attempted++ == 0) throw StateError('inert save rejection');
          return false;
        },
      );
      await _type(t, 'سماء');
      await t.tap(find.text(_add));
      await t.pumpAndSettle();
      expect(find.text('تعذّرت إضافة هذا العنوان.'), findsOneWidget);
      expect(find.text(_added), findsNothing);
      expect(
        t.widget<TextField>(find.byKey(_queryKey)).controller?.text,
        'سماء',
      );
      await t.tap(find.text(_retry));
      await t.pumpAndSettle();
      expect(writes, [first, first]);
      expect(find.text(_added), findsOneWidget);
      expect(find.text(_retry), findsNothing);
    },
  );

  testWidgets(
    'L512 keyboard Enter retries the focused title after a rejected add',
    (t) async {
      final first = _item('a', 'سماء زرقاء');
      final second = _item('b', 'سماء واسعة');
      final pending = Completer<bool>();
      final writes = <MultimediaItem>[];
      await _open(
        t,
        search: _FixtureSearch((_) => _page([first, second])),
        add: (item) {
          writes.add(item);
          return writes.length == 1 ? pending.future : Future.value(true);
        },
      );
      await _type(t, 'سماء');
      await _tabTo(t, _rowAction(first, _add));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(find.text('جارٍ الإضافة…'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(writes, [first], reason: 'a pending add cannot activate again');

      pending.completeError(StateError('inert add rejection'));
      await t.pumpAndSettle();
      expect(find.text('تعذّرت إضافة هذا العنوان.'), findsOneWidget);
      final retry = _rowAction(first, _retry);
      final retained = _hasKeyboardFocus(retry);
      final materialFocused = t
          .widget<InkWell>(
            find.descendant(of: retry, matching: find.byType(InkWell)),
          )
          .statesController!
          .value
          .contains(WidgetState.focused);
      if (_retryScreenshot.isNotEmpty) {
        await _capture(t, _retryScreenshot);
      }
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      debugPrint(
        'CUSTOM_LIST_KEYBOARD_RETRY focused=$retained writes=${writes.length} '
        'materialFocused=$materialFocused',
      );
      expect(writes, [first, first], reason: 'Enter must retry the same title');
      expect(retained, isTrue);
      expect(materialFocused, isTrue, reason: 'show the button’s focus state');
      expect(find.text(_added), findsOneWidget);
      expect(find.text(_retry), findsNothing);
    },
  );

  testWidgets('L513 a rejected add does not steal focus from another title', (
    t,
  ) async {
    final first = _item('a', 'سماء زرقاء');
    final second = _item('b', 'سماء واسعة');
    final pending = Completer<bool>();
    final writes = <MultimediaItem>[];
    await _open(
      t,
      search: _FixtureSearch((_) => _page([first, second])),
      add: (item) {
        writes.add(item);
        return identical(item, first) ? pending.future : Future.value(true);
      },
    );
    await _type(t, 'سماء');
    final secondAdd = _rowAction(second, _add);
    await _tabTo(t, _rowAction(first, _add));
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    await _tabTo(t, secondAdd);
    expect(writes, [first]);

    pending.completeError(StateError('inert rejected while on another row'));
    await t.pumpAndSettle();
    final retained = _hasKeyboardFocus(secondAdd);
    debugPrint('CUSTOM_LIST_OTHER_ROW focused=$retained');
    expect(retained, isTrue);
    final retry = _rowAction(first, _retry);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pump();
    expect(
      _hasKeyboardFocus(retry),
      isTrue,
      reason: 'Retry is still a tab stop',
    );
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(_hasKeyboardFocus(secondAdd), isTrue);
    debugPrint('CUSTOM_LIST_RETRY_REVISIT keyboard=true');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(writes, [first, second]);
  });

  testWidgets(
    'compact Arabic large text remains scrollable above the keyboard',
    (t) async {
      final first = _item('a', 'مغامرات السماء ومدينة الغيوم الهادئة');
      await _open(
        t,
        search: _FixtureSearch((_) => _page([first])),
        viewport: const Size(320, 520),
        scale: 3.2,
      );
      t.view.viewInsets = const FakeViewPadding(bottom: 230);
      await t.pumpAndSettle();
      await _type(t, 'السماء');
      final action = find.widgetWithText(FilledButton, _add);
      await t.scrollUntilVisible(
        action,
        110,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.pumpAndSettle();
      final target = t.getRect(action);
      final viewport = t.getRect(find.byType(CustomScrollView));
      expect(target.height, greaterThanOrEqualTo(48));
      expect(viewport.contains(target.center), isTrue);
      await t.tap(action);
      await t.pumpAndSettle();
      expect(find.text(_added), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('retired owner immediately hides contents and cancels work', (
    t,
  ) async {
    final first = _item('a', 'نتيجة سابقة');
    final reading = Completer<ProviderMediaPage>();
    final saving = Completer<bool>();
    final owner = ValueNotifier(true);
    addTearDown(owner.dispose);
    final search = _FixtureSearch((call) {
      if (call.offset == 30) return reading.future;
      return _page([first], next: 30);
    });
    await _open(
      t,
      search: search,
      ownerActive: owner,
      add: (_) => saving.future,
    );
    await _type(t, 'نتيجة');
    await t.tap(find.text(_add));
    await t.pump();
    expect(find.text('جارٍ الإضافة…'), findsOneWidget);
    await t.tap(find.text('نتائج إضافية'));
    await t.pump();
    owner.value = false;
    await t.pumpAndSettle();
    expect(find.text('لم تعد هذه القائمة متاحة'), findsOneWidget);
    expect(find.text('أنمي نهاية الأسبوع'), findsNothing);
    expect(find.byKey(_queryKey), findsNothing);
    expect(find.text(first.title), findsNothing);
    expect(search.calls.last.token.isCancelled, isTrue);
    saving.completeError(StateError('owner retired'));
    reading.completeError(StateError('abandoned page'));
    await t.pump();
    expect(t.takeException(), isNull);
    await t.tap(find.text('إغلاق'));
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('reviewable Arabic phone fixture depicts a completed add', (
    t,
  ) async {
    final one = _item('one', 'ون بيس', year: 1999);
    final two = _item('two', 'ون بيس: فيلم الحكاية', year: 2022);
    final three = _item('three', 'ون بيس: مغامرة جديدة', year: 2024);
    await _open(t, search: _FixtureSearch((_) => _page([one, two, three])));
    await _type(t, 'ون بيس', submit: true);
    await t.tap(find.widgetWithText(FilledButton, _add).first);
    await t.pumpAndSettle();
    expect(find.text(_added), findsOneWidget);
    expect(find.text(three.title), findsOneWidget);
    for (final chip in t.widgetList<ChoiceChip>(find.byType(ChoiceChip))) {
      expect(chip.labelStyle?.fontFamily, AppTheme.appFontFamily);
    }
    const output = String.fromEnvironment('ANIMEWITCHER_PICKER_SCREENSHOT');
    if (output.isEmpty) return;
    await _capture(t, output);
  });
}

const _retryScreenshot = String.fromEnvironment(
  'ANIMEWITCHER_PICKER_KEYBOARD_RETRY_SCREENSHOT',
);

Future<void> _capture(WidgetTester t, String output) async {
  final canvas = t.renderObject<RenderRepaintBoundary>(find.byKey(_canvasKey));
  await t.runAsync(() async {
    final image = await canvas.toImage(pixelRatio: 2);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File(output).writeAsBytes(bytes.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}
