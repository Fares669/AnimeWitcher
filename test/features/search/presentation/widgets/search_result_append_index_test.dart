import 'dart:ui' as ui;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/search_page_index.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_result_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/catalog_direction.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _frame = ValueKey('search-append-index-frame');
class _CountedMedia extends MultimediaItem {
  _CountedMedia(int index) : super(title: 'عنوان $index', url: '/offline-$index', posterUrl: '', contentType: MultimediaContentType.anime);
  int urlReads = 0;
  @override String get url { urlReads++; return super.url; }
}
String _pageKey(MultimediaItem item) {
  final url = item.url.trim();
  return url.isNotEmpty ? url : '${item.provider ?? ''}|${item.title.trim().toLowerCase()}|${item.year ?? ''}';
}
MultimediaItem _raw(String title, String url) => MultimediaItem(title: title, url: url, posterUrl: '', contentType: MultimediaContentType.anime);
Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
    } finally { image.dispose(); }
  }))!;
}
void main() {
  testWidgets('search append reconciliation avoids rereading distant results', (t) async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    final oldFallback = artworkFallbackEnabled.value;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    artworkFallbackEnabled.value = false;
    t.view.physicalSize = const Size(390,740);
    t.view.devicePixelRatio = 1;
    addTearDown(() { debugDefaultTargetPlatformOverride = oldPlatform; artworkFallbackEnabled.value = oldFallback; t.view.reset(); });
    final initial = <MultimediaItem>[
      for (var i = 0; i < 2398; i++) _CountedMedia(i),
      _raw('Whitespace original','  '), _raw('Empty original',''),
    ];
    final sentinels = initial.skip(1000).take(1000).cast<_CountedMedia>().toList(growable: false);
    final index = SearchPageIndex<MultimediaItem>();
    var rows = index.append(const <MultimediaItem>[], initial, _pageKey, hasMore: true);
    final model = ValueNotifier<(List<MultimediaItem>, bool, int?)>((rows,false,null));
    final entry = FocusNode(debugLabel: 'search-entry-append-index');
    addTearDown(model.dispose);
    addTearDown(entry.dispose);
    await t.pumpWidget(ProviderScope(child: MaterialApp(
      locale: const Locale('ar'), localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData.dark(),
      builder: (context,child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
      home: Scaffold(body: RepaintBoundary(key: _frame, child: CatalogDirection(child: CustomScrollView(slivers: [
        ValueListenableBuilder<(List<MultimediaItem>,bool,int?)>(valueListenable: model, builder: (_,state,_) => SearchResultSection(
          providerName: 'Offline', providerId: 'offline-index', results: state.$1,
          isLoadingMore: state.$2, maxResults: state.$3, firstCardFocusNode: entry,
        ))
      ])))),
    )));
    await t.pumpAndSettle();
    entry.requestFocus();
    await t.pumpAndSettle();
    Finder card(MultimediaItem item) => find.byKey(ValueKey(item.url));
    SliverChildBuilderDelegate delegate() => t.widget<SliverGrid>(find.byType(SliverGrid)).delegate as SliverChildBuilderDelegate;
    expect(entry.hasPrimaryFocus, isTrue);
    expect(Directionality.of(t.element(find.byType(SliverGrid))), TextDirection.rtl);
    final firstRect = t.getRect(card(initial.first));
    expect(firstRect.left, greaterThan(t.getRect(card(initial[2])).left));
    final firstElement = t.element(card(initial.first));
    final originalDelegate = delegate();
    final originalLookup = originalDelegate.findChildIndexCallback!;
    expect(originalLookup(const ValueKey<String>('')), 2399);
    expect(originalLookup(const ValueKey<String>('  ')), 2398);
    expect(originalLookup(const ValueKey<String>('/offline-2400')), isNull);
    expect(find.byKey(const ValueKey('/offline-1000')), findsNothing);
    for (final row in sentinels) { row.urlReads = 0; }
    int reads() => sentinels.fold<int>(0,(sum,row)=>sum+row.urlReads);
    final pendingReads = <int>[];
    final settledReads = <int>[];
    final frames = <String>[await _pixels(t)];
    for (var page = 0; page < 6; page++) {
      var before = reads();
      model.value = (rows,true,null);
      await t.pumpAndSettle();
      pendingReads.add(reads()-before);
      final added = <MultimediaItem>[
        for(var j=0; j < (page==5 ? 18 : 20); j++) _CountedMedia(2400+page*20+j),
        if(page==5) ...[_raw('Empty replacement',''),_raw('Whitespace replacement','  ')],
      ];
      rows = index.append(rows, added, _pageKey, hasMore: true);
      before = reads();
      model.value = (rows,false,null);
      await t.pumpAndSettle();
      settledReads.add(reads()-before);
      expect(rows.length,2400+(page+1)*20);
      expect(entry.hasPrimaryFocus,isTrue);
      expect(t.element(card(initial.first)),same(firstElement));
      expect(t.getRect(card(initial.first)),firstRect);
      expect(find.byKey(const ValueKey('/offline-1000')),findsNothing);
      expect(delegate().findChildIndexCallback!(ValueKey('/offline-${2400+page*20}')),2400+page*20);
      frames.add(await _pixels(t));
    }
    debugPrint('SEARCH_APPEND_SLOT_INDEX pending=$pendingReads settled=$settledReads frames=${frames.join(",")}');
    const baseline=bool.fromEnvironment('SEARCH_APPEND_SLOT_INDEX_BASELINE');
    expect(pendingReads,List<int>.filled(6,baseline?1000:0));
    expect(settledReads,List<int>.filled(6,baseline?1000:0));
    expect(frames.toSet(),hasLength(1));
    final newestLookup = delegate().findChildIndexCallback!;
    expect(newestLookup(const ValueKey<String>('')),isNull);
    expect(newestLookup(const ValueKey<String>('  ')),isNull);
    expect(originalLookup(const ValueKey<String>('')),2399);
    expect(originalLookup(const ValueKey<String>('  ')),2398);
    expect(originalLookup(const ValueKey<String>('/offline-2400')),isNull);
    t.view.physicalSize = const Size(844,390);
    await t.pumpAndSettle();
    expect(delegate().findChildIndexCallback!(const ValueKey<String>('/offline-2400')),2400);
    expect(entry.hasPrimaryFocus,isTrue);
    model.value=(rows,false,2400);
    await t.pumpAndSettle();
    final limitedLookup=delegate().findChildIndexCallback!;
    expect(limitedLookup(const ValueKey<String>('')),2399);
    expect(limitedLookup(const ValueKey<String>('  ')),2398);
    expect(limitedLookup(const ValueKey<String>('/offline-2400')),isNull);
    expect(newestLookup(const ValueKey<String>('')),isNull);
    index.reset();
    final fresh=index.append(const <MultimediaItem>[], [_raw('Fresh','/fresh')], _pageKey,hasMore:true);
    model.value=(fresh,false,null);
    await t.pumpAndSettle();
    expect(delegate().findChildIndexCallback!(const ValueKey<String>('/fresh')),0);
    expect(delegate().findChildIndexCallback!(const ValueKey<String>('/offline-0')),isNull);
    expect(originalLookup(const ValueKey<String>('/offline-0')),0);
    final mutable=[_raw('Mutable A','/mutable-a'),_raw('Mutable B','/mutable-b')];
    model.value=(mutable,false,null);
    await t.pumpAndSettle();
    expect(delegate().findChildIndexCallback!(const ValueKey<String>('/mutable-a')),0);
    final removed=mutable.removeAt(0);
    mutable.add(removed);
    model.value=(mutable,true,null);
    await t.pumpAndSettle();
    expect(delegate().findChildIndexCallback!(const ValueKey<String>('/mutable-a')),1);
    expect(t.takeException(),isNull);
    await t.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(seconds: 60)));
}
