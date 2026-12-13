import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/domain/custom_library_list.dart';
import 'package:animewitcher/features/library/presentation/custom_lists_provider.dart';
import 'package:animewitcher/features/library/presentation/widgets/custom_list_add_picker.dart';
import 'package:animewitcher/features/library/presentation/widgets/custom_lists_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Match the app's compatibility Material imports.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';

const _surface = ValueKey('custom-list-membership-fixture');
const _listId = 'synthetic-list';
const _savedCount = 512;
const _ordinaryRows = 40;
const _hiddenCount = _savedCount - _ordinaryRows;
const _knownAlias = 'http://www.animewitcher.com/watch/saved-0/?fixture=1';
final _add = find.byKey(const ValueKey('custom-list-add-title'));
final _query = find.byKey(const ValueKey('custom-list-title-query'));

class _UrlReads {
  int value = 0;
}

class _HiddenTitle extends MultimediaItem {
  _HiddenTitle(int number, this.reads)
    : super(
        title: 'Inert saved title $number',
        url: 'https://animewitcher.com/watch/saved-$number',
        posterUrl: '',
        provider: animeWitcherNativeProviderId,
        contentType: MultimediaContentType.anime,
      );

  final _UrlReads reads;

  @override
  String get url {
    reads.value++;
    return super.url;
  }
}

MultimediaItem _title(String name, String url, {bool manga = false}) =>
    MultimediaItem(
      title: name,
      url: url,
      posterUrl: '',
      provider: animeWitcherNativeProviderId,
      contentType: manga
          ? MultimediaContentType.manga
          : MultimediaContentType.anime,
    );

class _FakeLists extends CustomLists {
  _FakeLists(this.initial);

  final CustomLibraryList initial;
  final requests = <String>[];

  @override
  List<CustomLibraryList> build() => [initial];

  void publish(CustomLibraryList next) => state = AsyncData([next]);

  @override
  Future<bool> addTitle(
    CustomLibraryScope scope,
    String id,
    MultimediaItem item,
  ) async {
    requests.add(item.url);
    throw StateError('This witness is read-only.');
  }
}

CustomLibraryList _list(Iterable<MultimediaItem> items) => CustomLibraryList(
  id: _listId,
  name: 'Pinned for later',
  description: '',
  items: items,
);

Future<void> _openPicker(
  WidgetTester tester, {
  required _FakeLists lists,
  required List<MultimediaItem> Function(String, CustomListSearchKind) results,
  required Locale locale,
}) async {
  final owner = CustomLibraryScope.native();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(430, 932);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        customListScopeProvider.overrideWithValue(owner),
        customListsProvider.overrideWith(() => lists),
        customLibraryListStoreProvider.overrideWith(
          (_) => throw StateError('No storage is opened by the fixture.'),
        ),
        customListAddPickerProvider.overrideWithValue(
          (
            context, {
            required listTitle,
            required containsTitle,
            required onAdd,
            ownerActive,
          }) => showCustomListAddPicker(
            context,
            listTitle: listTitle,
            containsTitle: containsTitle,
            onAdd: onAdd,
            ownerActive: ownerActive,
            search:
                (
                  text, {
                  required kind,
                  required offset,
                  required limit,
                  required cancelToken,
                }) async {
                  expect(offset, 0);
                  expect(cancelToken.isCancelled, isFalse);
                  final items = results(text, kind);
                  return ProviderMediaPage(
                    items: items,
                    nextOffset: items.length,
                    hasMore: false,
                  );
                },
          ),
        ),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: locale.languageCode == 'ar'
            ? AppTheme.createDarkTheme(null)
            : AppTheme.createLightTheme(null),
        builder: (_, child) => RepaintBoundary(key: _surface, child: child),
        home: CustomListContentsScreen(owner: owner, listId: _listId),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(_add);
  await tester.pumpAndSettle();
  expect(_query.hitTestable(), findsOneWidget);
}

Future<void> _search(WidgetTester tester, String value) async {
  await tester.enterText(_query, value);
  await tester.pump(const Duration(milliseconds: 310));
  await tester.pumpAndSettle();
}

Finder _action(String name) => find.widgetWithText(FilledButton, name);

void main() {
  setUpAll(loadArabicSurfaceFonts);
  const ios = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});

  testWidgets(
    'L517 visible custom-list results do not re-scan hidden saved titles',
    (t) async {
      final reads = _UrlReads();
      final model = _FakeLists(
        _list([
          for (var i = 0; i < _ordinaryRows; ++i)
            _title(
              'Inert saved title $i',
              'https://animewitcher.com/watch/saved-$i',
            ),
          for (var i = _ordinaryRows; i < _savedCount; ++i)
            _HiddenTitle(i, reads),
        ]),
      );
      final absent = [
        for (var i = 0; i < 4; ++i)
          _title(
            'New search result $i',
            'https://animewitcher.com/watch/new-$i',
          ),
      ];
      await _openPicker(
        t,
        lists: model,
        locale: const Locale('en'),
        results: (query, _) => query == 'Known'
            ? [_title('Alias to an existing title', _knownAlias)]
            : absent,
      );
      expect(
        find.text('Inert saved title 511', skipOffstage: false),
        findsNothing,
      );
      reads.value = 0;
      await _search(t, 'Known');
      expect(find.text('Added').hitTestable(), findsOneWidget);
      final known = reads.value;

      reads.value = 0;
      await _search(t, 'New');
      expect(_action('Add').hitTestable(), findsNWidgets(absent.length));
      final first = reads.value;
      await captureArabicSurface(t, _surface, 'large-list-search');

      reads.value = 0;
      await _search(t, 'Another');
      expect(_action('Add').hitTestable(), findsNWidgets(absent.length));
      final again = reads.value;
      expect(model.requests, isEmpty);
      expect(t.takeException(), isNull);
      debugPrint(
        'L517 HIDDEN_MEMBERSHIP_READS earlyMatch=$known first=$first repeated=$again hidden=$_hiddenCount',
      );
      expect(known, 0, reason: 'Keep early hits lazy before allocation.');
      expect(
        first,
        _hiddenCount,
        reason: 'Read each unmounted saved title once.',
      );
      expect(again, 0, reason: 'The same immutable list already has an index.');
    },
    variant: ios,
  );

  testWidgets(
    'Library membership follows replaced snapshots, URL aliases and anime or manga type',
    (t) async {
      final anime = _title(
        'Saved anime',
        'https://animewitcher.com/watch/shared',
      );
      final manga = _title(
        'Saved manga',
        'https://animewitcher.com/manga/shared',
        manga: true,
      );
      final model = _FakeLists(_list([anime]));
      final aliasAnime = _title(
        'نتيجة تجريبية',
        'http://www.animewitcher.com/watch/shared/?fixture=1',
      );
      final aliasManga = _title(
        'مانجا تجريبية',
        'http://www.animewitcher.com/manga/shared/?fixture=1',
        manga: true,
      );
      await _openPicker(
        t,
        lists: model,
        locale: const Locale('ar'),
        results: (_, kind) => [
          kind == CustomListSearchKind.anime ? aliasAnime : aliasManga,
        ],
      );
      await _search(t, 'تجربة');
      expect(find.text('مضاف').hitTestable(), findsOneWidget);
      final mangaChoice = find.widgetWithText(ChoiceChip, 'مانجا');
      await t.tap(mangaChoice);
      await t.pump(const Duration(milliseconds: 310));
      await t.pumpAndSettle();
      expect(_action('إضافة').hitTestable(), findsOneWidget);

      model.publish(_list([manga]));
      await t.pumpAndSettle();
      await _search(t, 'تجربة ثانية');
      expect(find.text('مضاف').hitTestable(), findsOneWidget);
      final animeChoice = find.widgetWithText(ChoiceChip, 'أنمي');
      await t.tap(animeChoice);
      await t.pump(const Duration(milliseconds: 310));
      await t.pumpAndSettle();
      expect(_action('إضافة').hitTestable(), findsOneWidget);
      expect(model.requests, isEmpty);
      expect(t.takeException(), isNull);
      await captureArabicSurface(t, _surface, 'replacement-ar-search');
    },
    variant: ios,
  );
}
