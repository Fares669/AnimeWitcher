import 'dart:async';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/rendering.dart';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/shared/widgets/native_details_warmup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(
  int index, {
  String? provider = animeWitcherNativeProviderId,
  String? url,
  MultimediaContentType type = MultimediaContentType.anime,
}) => MultimediaItem(
  title: 'Anime $index',
  url: url ?? 'https://animewitcher.com/watch/anime-$index',
  posterUrl: '',
  provider: provider,
  contentType: type,
);

Future<void> _settle() => Future<void>.delayed(Duration.zero);

class _CountedWarmupItem extends MultimediaItem {
  _CountedWarmupItem(int index)
      : currentUrl = 'https://animewitcher.com/watch/counted-$index',
        super(title: 'Title $index', url: 'https://animewitcher.com/watch/counted-$index', posterUrl: '', provider: animeWitcherNativeProviderId, contentType: MultimediaContentType.anime);
  String currentUrl;
  int urlReads = 0;
  @override String get url { urlReads++; return currentUrl; }
}
class _ObservedWarmup extends NativeDetailsWarmupCoordinator {
  _ObservedWarmup(List<String> warmed) : super(prefetch: (items) async {
    warmed.addAll(items.map((item) => (item as _CountedWarmupItem).currentUrl));
  });
  int offers = 0;
  @override void offer(MultimediaItem item, {required bool Function() isCurrent, Object? group, Iterable<MultimediaItem> Function()? nearby}) {
    offers++;
    super.offer(item, isCurrent: isCurrent, group: group, nearby: nearby);
  }
}
const _validationFrame = ValueKey('native-warmup-validation-frame');
Future<String> _validationPixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_validationFrame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
    } finally { image.dispose(); }
  }))!;
}
const _validationBaseline = bool.fromEnvironment('NATIVE_WARMUP_VALIDATION_BASELINE');

void main() {
  test('native warmup validation reuses each accepted anchor identity', () async {
    final warmed = <String>[];
    final coordinator = _ObservedWarmup(warmed);
    addTearDown(coordinator.dispose);
    final anchor = _CountedWarmupItem(100);
    final nearby = [for (var i=101;i<109;i++) _CountedWarmupItem(i)];
    coordinator.offer(anchor, isCurrent: () => true, group: 'lane', nearby: () => nearby);
    coordinator.offer(anchor, isCurrent: () => true, group: 'lane', nearby: () => fail('A current window must not re-enumerate'));
    final neighborReads = nearby.fold<int>(0,(sum,item)=>sum+item.urlReads);
    debugPrint('NATIVE_WARMUP_VALIDATION offers=2 anchor_reads=${anchor.urlReads} nearby_reads=$neighborReads');
    expect(anchor.urlReads,_validationBaseline?8:2);
    expect(neighborReads,_validationBaseline?16:8);
    await _settle();
    expect(warmed,[anchor.currentUrl,...nearby.map((item)=>item.currentUrl)]);
    final changed = _CountedWarmupItem(500)..currentUrl = 'https://else.test/watch/counted-500';
    coordinator.offer(changed,isCurrent:()=>true);
    await _settle();
    expect(warmed,hasLength(9));
    changed.currentUrl = 'https://animewitcher.com/watch/counted-501';
    coordinator.offer(changed,isCurrent:()=>true);
    await _settle();
    expect(warmed.last,changed.currentUrl);
    expect(warmed,hasLength(10));
  });

  testWidgets('native warmup validation keeps mounted card identity without repeated URI work', (t) async {
    t.view.physicalSize = const Size(390,844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final warmed = <String>[];
    final coordinator = _ObservedWarmup(warmed);
    final container = ProviderContainer(overrides: [nativeDetailsWarmupCoordinatorProvider.overrideWithValue(coordinator)]);
    container.read(nativeDetailsWarmupCoordinatorProvider);
    final refresh = ValueNotifier(0);
    final focus = FocusNode(debugLabel: 'native warmup retained card');
    final rows = [for(var i=0;i<8;i++) _CountedWarmupItem(i)];
    final taps = <String>[];
    addTearDown(() {refresh.dispose(); focus.dispose(); container.dispose(); coordinator.dispose();});
    await t.pumpWidget(UncontrolledProviderScope(container:container, child:MaterialApp(theme:ThemeData.dark(),home:Scaffold(body:RepaintBoundary(key:_validationFrame,child:Directionality(textDirection:TextDirection.rtl, child:ValueListenableBuilder<int>(valueListenable:refresh,builder:(_,_,_)=>Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      for(var i=0;i<rows.length;i++) NativeDetailsWarmup(key:ValueKey('native-slot-$i'),item:rows[i],child:SizedBox(height:56,child:TextButton(focusNode:i==0?focus:null,onPressed:()=>taps.add(rows[i].title),child:Text(rows[i].title)))),
    ]))))))));
    await t.pumpAndSettle();
    focus.requestFocus();
    await t.pumpAndSettle();
    expect(warmed.toSet(),rows.map((item)=>item.currentUrl).toSet());
    expect(focus.hasPrimaryFocus,isTrue);
    final first=find.byKey(const ValueKey('native-slot-0'));
    expect(Directionality.of(t.element(first)),TextDirection.rtl);
    final rect=t.getRect(first);
    final element=t.element(first);
    final beforeHash=await _validationPixels(t);
    for(final item in rows) {item.urlReads=0;}
    final offersBefore=coordinator.offers;
    for(var i=1;i<=20;i++) {
      refresh.value=i;
      await t.pump(const Duration(milliseconds:16));
      expect(t.element(first),same(element));
      expect(t.getRect(first),rect);
      expect(focus.hasPrimaryFocus,isTrue);
    }
    await t.pumpAndSettle();
    final reads=rows.fold<int>(0,(sum,item)=>sum+item.urlReads);
    final offers=coordinator.offers-offersBefore;
    final afterHash=await _validationPixels(t);
    debugPrint('NATIVE_WARMUP_VALIDATION mounted=8 rebuilds=20 uri_reads=$reads extra_offers=$offers frame=$beforeHash/$afterHash');
    expect(reads,8*20*(_validationBaseline?6:1)+offers*(_validationBaseline?4:1));
    expect(afterHash,beforeHash);
    expect(warmed.toSet(),rows.map((item)=>item.currentUrl).toSet());
    final previous=rows[0];
    rows[0]=_CountedWarmupItem(999);
    refresh.value++;
    await t.pumpAndSettle();
    expect(warmed,contains(rows[0].currentUrl));
    expect(focus.hasPrimaryFocus,isTrue);
    await t.tap(find.text(rows[0].title));
    await t.pumpAndSettle();
    expect(taps,[rows[0].title]);
    expect(previous.currentUrl,isNot(rows[0].currentUrl));
    expect(t.takeException(),isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a changed native warmup identity revalidates queued and retired callbacks', (t) async {
    final item = _CountedWarmupItem(700);
    final originalUrl = item.currentUrl;
    final warmed = <String>[];
    final coordinator = _ObservedWarmup(warmed);
    final container = ProviderContainer(overrides: [nativeDetailsWarmupCoordinatorProvider.overrideWithValue(coordinator)]);
    container.read(nativeDetailsWarmupCoordinatorProvider);
    final refresh = ValueNotifier(0);
    var mutateInChild = false;
    String? observedBeforeMutation;
    int? readsBeforeMutation;
    addTearDown(() {refresh.dispose();container.dispose();coordinator.dispose();});
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: ValueListenableBuilder<int>(
                valueListenable: refresh,
                builder: (_, _, _) => NativeDetailsWarmup(
                  item: item,
                  child: Builder(builder: (_) {
                    // The marker has already accepted the new configuration.
                    // Mutate the fixture before its queued visibility probe.
                    if (mutateInChild) {
                      observedBeforeMutation = item.currentUrl;
                      readsBeforeMutation = item.urlReads;
                      mutateInChild = false;
                      item.currentUrl = 'https://else.test/watch/counted-700';
                    }
                    return const SizedBox.square(dimension: 100);
                  }),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(warmed,[originalUrl]);
    final marker = t.renderObject(find.byType(NativeDetailsWarmup));
    final offersBefore = coordinator.offers;
    final readsBefore = item.urlReads;
    const acceptedUrl = 'https://animewitcher.com/watch/counted-accepted';
    item.currentUrl = acceptedUrl;
    mutateInChild = true;
    refresh.value++;
    await t.pumpAndSettle();
    expect(observedBeforeMutation,acceptedUrl);
    expect(readsBeforeMutation,greaterThan(readsBefore));
    expect(t.renderObject(find.byType(NativeDetailsWarmup)),same(marker));
    expect(coordinator.offers,greaterThan(offersBefore));
    expect(warmed,[originalUrl]);
    item.currentUrl='https://animewitcher.com/watch/counted-new';
    refresh.value++;
    await t.pumpAndSettle();
    expect(warmed,[originalUrl,item.currentUrl]);
    item.currentUrl='https://animewitcher.com/watch/a%2Fb';
    refresh.value++;
    await t.pumpAndSettle();
    expect(warmed,[originalUrl,'https://animewitcher.com/watch/counted-new']);
    item.currentUrl='https://animewitcher.com/watch/counted-last';
    refresh.value++;
    await t.pumpAndSettle();
    expect(warmed,[originalUrl,'https://animewitcher.com/watch/counted-new',item.currentUrl]);
    expect(t.takeException(),isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  test('native identity parsing preserves exact escaped and manga gates', () async {
    String? anime(String url) => nativeDetailsWarmupId(_item(1,url:url));
    expect(anime('https://animewitcher.com/WATCH/%20abc%20'),'abc');
    expect(anime('https://animewitcher.com/watch/a%252Fb'),'a%2Fb');
    expect(anime('https://animewitcher.com/watch/a%ZZ'),'a%ZZ');
    for(final url in ['https://animewitcher.com/watch/a%2Fb','https://animewitcher.com/watch/a%5Cb','https://user@animewitcher.com/watch/abc','ftp://animewitcher.com/watch/abc','https://animewitcher.com/watch/abc/episodes']) {expect(anime(url),isNull);}
    expect(anime('https://animewitcher.com/watch/${'a'*1501}'),isNull);
    expect(anime('https://animewitcher.com/watch/${Uri.encodeComponent('ش'*750)}'),'ش'*750);
    expect(anime('https://animewitcher.com/watch/${Uri.encodeComponent('ش'*751)}'),isNull);
    final visible=_item(10,type:MultimediaContentType.manga,url:'https://animewitcher.com/manga/manga-10');
    final hidden=_item(11,type:MultimediaContentType.manga,url:'https://animewitcher.com/manga/manga-11');
    expect(nativeDetailsWarmupId(visible),'manga:manga-10');
    expect(nativeDetailsWarmupId(_item(10,type:MultimediaContentType.manga,url:'https://animewitcher.com/manga/manga-10?invalid=1')),isNull);
    final warmed=<String?>[];
    final coordinator=NativeDetailsWarmupCoordinator(prefetch:(items) async=>warmed.addAll(items.map(nativeDetailsWarmupId)));
    addTearDown(coordinator.dispose);
    coordinator.offer(visible,isCurrent:()=>true,nearby:()=>[hidden,_item(12)]);
    await _settle();
    expect(warmed,['manga:manga-10','anime-12']);
  });

  test('only explicit native anime identities can be speculatively requested', () {
    expect(nativeDetailsWarmupId(_item(1)), 'anime-1');
    expect(
      nativeDetailsWarmupId(_item(1, provider: 'AnimeWitcher')),
      'anime-1',
    );
    expect(nativeDetailsWarmupId(_item(1, provider: 'Other')), isNull);
    expect(nativeDetailsWarmupId(_item(1, provider: null)), isNull);
    expect(
      nativeDetailsWarmupId(_item(1, type: MultimediaContentType.manga)),
      isNull,
    );
    expect(
      nativeDetailsWarmupId(_item(1, url: 'https://else.test/watch/anime-1')),
      isNull,
    );
    expect(
      nativeDetailsWarmupId(
        _item(1, url: 'https://animewitcher.com/watch/a%2Fb'),
      ),
      isNull,
    );
  });

  test('same-frame windows coalesce distinct IDs and prioritize painted anchors', () async {
    final calls = <List<String?>>[];
    final warmup = NativeDetailsWarmupCoordinator(
      prefetch: (items) async =>
          calls.add(items.map(nativeDetailsWarmupId).toList()),
      isReady: (item) => nativeDetailsWarmupId(item) == 'anime-8',
    );
    addTearDown(warmup.dispose);
    final items = List.generate(60, _item);
    bool visible() => true;
    warmup.offer(
      items[1],
      isCurrent: visible,
      group: 'first',
      nearby: () => items.take(30),
    );
    warmup.offer(items[1], isCurrent: visible); // shared card marker
    warmup.offer(
      items[8],
      isCurrent: visible,
      group: 'first',
      nearby: () => fail('The same window must not be enumerated twice'),
    );
    warmup.offer(
      items[31],
      isCurrent: visible,
      group: 'next',
      nearby: () => items.skip(30).take(30),
    );
    warmup.offer(_item(999, provider: 'Other'), isCurrent: visible);
    await _settle();

    final batch = calls.single;
    expect(batch.length, lessThanOrEqualTo(30));
    expect(batch.toSet(), hasLength(batch.length));
    expect(batch.take(2), ['anime-1', 'anime-31']);
    expect(batch, isNot(contains('anime-8')));
    expect(batch, isNot(contains('anime-999')));
  });

  test('fast scrolling drops obsolete candidates and never queues unlimited batches', () async {
    final calls = <List<String?>>[];
    final running = Completer<void>();
    final warmup = NativeDetailsWarmupCoordinator(
      prefetch: (items) async {
        calls.add(items.map(nativeDetailsWarmupId).toList());
        if (calls.length == 1) await running.future;
      },
    );
    addTearDown(warmup.dispose);
    warmup.offer(_item(1), isCurrent: () => true);
    await _settle();
    expect(calls, [
      ['anime-1'],
    ]);
    var oldWindowVisible = true;
    warmup.offer(
      _item(2),
      isCurrent: () => oldWindowVisible,
      nearby: () => List.generate(30, (i) => _item(i + 2)),
    );
    oldWindowVisible = false;
    warmup.offer(_item(99), isCurrent: () => true);
    await _settle();
    expect(calls, hasLength(1));
    // Account/query invalidation while another speculative batch is running.
    warmup.discardPending();
    warmup.offer(_item(100), isCurrent: () => true);
    warmup.offer(_item(101), isCurrent: () => false);
    running.complete();
    await _settle();
    expect(calls, [
      ['anime-1'],
      ['anime-100'],
    ]);
  });

  test('failed or missing speculative reads are rate-limited without surfacing', () async {
    var count = 0;
    var now = DateTime.utc(2026);
    final warmup = NativeDetailsWarmupCoordinator(
      now: () => now,
      prefetch: (_) async {
        count++;
        throw StateError('fixture unavailable');
      },
    );
    addTearDown(warmup.dispose);
    warmup.offer(_item(1), isCurrent: () => true);
    await _settle();
    warmup.offer(_item(1), isCurrent: () => true);
    await _settle();
    expect(count, 1);

    now = now.add(const Duration(seconds: 31));
    warmup.offer(_item(1), isCurrent: () => true);
    await _settle();
    expect(count, 2);
  });

  testWidgets('only painted rail tiles warm, newly exposed scroll tiles follow', (
    tester,
  ) async {
    final warmed = <String?>{};
    final coordinator = NativeDetailsWarmupCoordinator(
      prefetch: (items) async => warmed.addAll(items.map(nativeDetailsWarmupId)),
    );
    final container = ProviderContainer(
      overrides: [
        nativeDetailsWarmupCoordinatorProvider.overrideWithValue(coordinator),
      ],
    );
    addTearDown(() {
      container.dispose();
      coordinator.dispose();
    });
    container.read(nativeDetailsWarmupCoordinatorProvider);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var built = 0;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                height: 240,
                width: 300,
                child: ListView.builder(
                  controller: scroll,
                  cacheExtent: 1200,
                  itemCount: 30,
                  itemExtent: 100,
                  itemBuilder: (context, index) {
                    built++;
                    return NativeDetailsWarmup(
                      item: _item(index),
                      child: Text('card-$index'),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(built, greaterThan(3)); // cache extent creates offscreen tiles
    expect(warmed, containsAll(['anime-0', 'anime-1', 'anime-2']));
    expect(warmed, isNot(contains('anime-5')));
    scroll.jumpTo(500);
    await tester.pump();
    await tester.pump();
    expect(warmed, containsAll(['anime-5', 'anime-6', 'anime-7']));
    expect(warmed, isNot(contains('anime-12')));
  });

  testWidgets('offstage or ticker-disabled cards and a plain app are harmless', (
    tester,
  ) async {
    var count = 0;
    final coordinator = NativeDetailsWarmupCoordinator(
      prefetch: (_) async {
        count++;
      },
    );
    final container = ProviderContainer(
      overrides: [
        nativeDetailsWarmupCoordinatorProvider.overrideWithValue(coordinator),
      ],
    );
    addTearDown(() {
      container.dispose();
      coordinator.dispose();
    });
    container.read(nativeDetailsWarmupCoordinatorProvider);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Column(
            children: [
              Offstage(
                child: NativeDetailsWarmup(
                  item: _item(1),
                  child: const SizedBox.square(dimension: 100),
                ),
              ),
              TickerMode(
                enabled: false,
                child: NativeDetailsWarmup(
                  item: _item(2),
                  child: const SizedBox.square(dimension: 100),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(count, 0);
    await tester.pumpWidget(
      MaterialApp(
        home: NativeDetailsWarmup(
          item: _item(3),
          child: const Text('No provider scope'),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(count, 0);
  });
}
