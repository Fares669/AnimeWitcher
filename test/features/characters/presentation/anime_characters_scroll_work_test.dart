import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/characters/presentation/anime_characters_screen.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _frame = ValueKey('c68-cast-frame');
const _more = ValueKey('cast-load-more');

class _Guest extends AnimeWitcherAccountService {
  _Guest(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  @override
  bool get isSignedIn => false;
}

// The real screen treats native continuations as opaque and passes them back
// to their owner. The native paging tests independently exercise Firestore.
class _Cursor extends Fake implements AnimeWitcherCastCursor {
  _Cursor(this.label);
  final String label;
}

class _Request {
  _Request(this.owner, this.anime, this.role, this.cursor, this.refresh,
    this.motion);

  final String owner;
  final String anime;
  final String? role;
  final AnimeWitcherCastCursor? cursor;
  final bool refresh;
  final (bool, double)? motion;
  final answer = Completer<AnimeWitcherCastPage>();

  List<Object?> get signature => [
    owner, anime, role, (cursor as _Cursor?)?.label, refresh,
  ];
}

class _Cast extends AnimeWitcherNativeProvider {
  _Cast(StorageService storage, this.label, this.requests)
    : super(Dio(), SettingsRepository(storage));
  final String label;
  final List<_Request> requests;
  (bool, double)? Function()? observeMotion;

  @override
  List<Actor> cachedAnimeCharacterPreview(String animeId, {String? role}) =>
      label == 'A' && animeId == 'new-work' && role == 'Supporting'
      ? _actors('cached-new', 4)
      : const [];

  @override
  Future<AnimeWitcherCastPage> getAnimeCharacterPage(
    String animeId, {
    String? role,
    AnimeWitcherCastCursor? cursor,
    bool forceRefresh = false,
  }) {
    final request = _Request(label, animeId, role, cursor, forceRefresh,
      observeMotion?.call());
    requests.add(request);
    return request.answer.future;
  }
}

class _Selection extends ActiveProvider {
  _Selection(this.initial);
  final _Cast initial;
  @override
  _Cast build() => initial;
  void publish(_Cast value) => state = value;
}

List<Actor> _actors(String prefix, int count) => [
  for (var i = 0; i < count; i++)
    Actor(id: '$prefix-$i', name: '$prefix $i',
      role: i < 24 ? 'Main' : 'Supporting', likes: i + 1),
];

Finder _card(String id) => find.byWidgetPredicate((widget) =>
    widget is CharacterPosterCard && widget.character.id == id);

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes,
        bytes.lengthInBytes)).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await font.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  for (final wide in [false, true]) {
    testWidgets('C68 actual cast paging scroll ${wide ? 'TV' : 'phone'}', (t) async {
      final mode = wide ? 'tv' : 'phone';
      final previousPlatform = debugDefaultTargetPlatformOverride;
      final previousCaps = PlatformCapabilities.debugOverride;
      debugDefaultTargetPlatformOverride = wide
          ? TargetPlatform.linux : TargetPlatform.iOS;
      PlatformCapabilities.debugOverride = PlatformCapabilities.forEnvironment(
        isWeb: false, operatingSystem: wide ? 'tizen' : 'ios', isTv: wide);
      t.view.physicalSize = wide ? const Size(1280, 720) : const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
        PlatformCapabilities.debugOverride = previousCaps;
        t.view.reset();
      });
      final storage = MemoryStorageService();
      final requests = <_Request>[];
      final a = _Cast(storage, 'A', requests);
      final b = _Cast(storage, 'B', requests);
      final selected = _Selection(a);
      final work = ValueNotifier<({String id, String? role})>((id: 'first-work', role: null));
      addTearDown(work.dispose);
      final frames = <Object?>[];
      final screen = find.byType(AnimeCharactersScreen);
      CatalogBody body() => t.widget<CatalogBody>(find.descendant(
        of: screen, matching: find.byType(CatalogBody)));
      ScrollPosition position() => body().scrollController!.position;
      (bool, double)? motion() {
        final controller = body().scrollController!;
        if (!controller.hasClients) return null;
        final p = controller.position;
        return (p.isScrollingNotifier.value, p.extentAfter);
      }
      Future<void> capture(String phase) async {
        final current = body();
        final p = position();
        final visible = <Object?>[];
        for (final element in find.byType(CharacterPosterCard).hitTestable().evaluate()) {
          final card = element.widget as CharacterPosterCard;
          final rect = t.getRect(find.byWidget(card));
          visible.add([card.character.id, card.character.name, card.heroEnabled,
            rect.left, rect.top, rect.width, rect.height]);
        }
        expect(visible, isNotEmpty, reason: phase);
        frames.add([phase, current.itemCount, current.footer.name,
          current.isLoading, current.errorMessage,
          p.pixels, p.maxScrollExtent, p.extentAfter, p.viewportDimension,
          visible, await _pixels(t)]);
      }
      Future<void> answer(int index, List<Actor> rows, [_Cursor? cursor]) async {
        requests[index].answer.complete(AnimeWitcherCastPage(items: rows, cursor: cursor));
        await t.pump();
        await t.pump(const Duration(milliseconds: 32));
      }
      Future<void> top() async {
        position().jumpTo(0);
        await t.pump(const Duration(milliseconds: 16));
      }
      Future<void> tail(Finder footer) async {
        for (var i = 0; i < 8 && footer.hitTestable().evaluate().isEmpty; i++) {
          position().jumpTo(position().maxScrollExtent);
          await t.pump(const Duration(milliseconds: 32));
        }
        expect(footer.hitTestable(), findsOneWidget);
      }
      Future<void> sweep(String phase) async {
        await top();
        final p = position();
        expect(p.maxScrollExtent, greaterThan(64), reason: '$mode/$phase');
        final requested = requests.length;
        var dispatches = 0;
        void dispatched() => dispatches++;
        p.addListener(dispatched);
        try {
          for (var i = 1; i <= 64; i++) {
            p.jumpTo(i.toDouble());
            await t.pump(const Duration(milliseconds: 16));
            expect(identical(position(), p), isTrue);
            expect(p.pixels, i.toDouble());
          }
        } finally {
          p.removeListener(dispatched);
        }
        expect(dispatches, 64);
        expect(requests, hasLength(requested));
        // ignore: avoid_print
        print('C68_CAST_OFFSETS $mode $phase $dispatches');
        await capture(phase);
      }

      // C68_REG_BEGIN
      await t.pumpWidget(ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          activeProviderProvider.overrideWith(() => selected),
          extensionManagerProvider.overrideWithValue([a, b]),
          animeWitcherAccountServiceProvider.overrideWithValue(_Guest(storage)),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: Locale(wide ? 'en' : 'ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null).copyWith(platform:
            wide ? TargetPlatform.linux : TargetPlatform.iOS),
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context)
            .copyWith(navigationMode: wide ? NavigationMode.directional : NavigationMode.traditional),
            child: RepaintBoundary(key: _frame, child: child!)),
          home: ValueListenableBuilder(valueListenable: work,
            builder: (_, current, _) => AnimeCharactersScreen(
              animeId: current.id, animeTitle: current.id, characterType: current.role)),
        ),
      ));
      await t.pump();
      expect(requests, hasLength(1));
      expect(body().isLoading, isTrue);
      final c1 = _Cursor('a1');
      final initial = _actors('initial', 48); // Two native role pages, 24 each.
      await answer(0, initial, c1);
      expect(body().itemCount, 48);
      expect(body().footer, CatalogFooter.continuation);
      a.observeMotion = b.observeMotion = motion;
      await capture('ready');

      // Moving the active source does not transfer the old opaque cursor.
      selected.publish(b);
      await t.pump();
      // Idle programmatic offset changes must not be treated as a live scroll.
      // C68_IDLE_BEGIN
      await tail(find.byKey(_more));
      expect(requests, hasLength(1));
      expect(position().isScrollingNotifier.value, isFalse);
      // ignore: avoid_print
      print('C68_CAST_IDLE $mode');
      await capture('idle-tail');
      await top();

      // A real driven ScrollPosition is active while its offset changes.
      // The existing automatic guard accepts its near-end event exactly once.
      // C68_ACTIVE_BEGIN
      final p = position();
      unawaited(p.animateTo(p.maxScrollExtent,
          duration: const Duration(milliseconds: 320), curve: Curves.linear));
      await t.pump();
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      await t.pump();
      expect(requests, hasLength(2));
      expect(identical(requests[1].cursor, c1), isTrue);
      expect(requests[1].owner, 'A');
      expect(requests[1].motion?.$1, isTrue);
      expect(requests[1].motion!.$2, lessThan(450));
      // ignore: avoid_print
      print('C68_CAST_ACTIVE $mode');
      expect(body().footer, CatalogFooter.loading);
      await sweep('held');
      requests[1].answer.completeError(StateError('offline append fixture'));
      await t.pump();
      expect(body().itemCount, 48);
      expect(body().footer, CatalogFooter.retry);
      await sweep('failed');
      final retry = find.byTooltip(wide
        ? 'Retry refreshing characters' : 'إعادة محاولة تحديث الشخصيات');
      await tail(retry);
      await capture('retry-footer');
      await t.tap(retry.hitTestable());
      await t.pump();
      expect(requests, hasLength(3));
      expect(identical(requests[2].cursor, c1), isTrue);
      await answer(2, [
        Actor(id: initial.first.id, name: 'discard this duplicate', role: 'Main'),
        Actor(id: initial.first.id, name: 'separate role credit', role: 'Supporting'),
        ..._actors('append', 22),
      ]);
      expect(body().itemCount, 71);
      expect(body().footer, CatalogFooter.none);
      await sweep('exhausted');
      expect(t.widget<CharacterPosterCard>(_card('initial-0').first).heroEnabled, isFalse);
      expect(find.text('discard this duplicate'), findsNothing);

      // Invoke the mounted public refresh handler; hold completion so the
      // retained grid and old cursor rejection are observed, not guessed.
      final refresh = t.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
      expect(requests, hasLength(4));
      expect(requests[3].owner, 'B');
      expect(requests[3].refresh, isTrue);
      await t.pump();
      expect(body().itemCount, 71);
      expect(body().footer, CatalogFooter.loading);
      await capture('refreshing');
      final b1 = _Cursor('b1');
      await answer(3, _actors('refreshed', 48), b1);
      await refresh;
      await top();
      expect(body().itemCount, 48);
      expect(_card('refreshed-0'), findsOneWidget);
      expect(_card('initial-0'), findsNothing);
      await capture('refreshed');

      // Explicit continuation works despite zero actual user scroll activity.
      // Three empty responses leave an explicit cursor after the bounded skip.
      await tail(find.byKey(_more));
      expect(requests, hasLength(4));
      await t.tap(find.byKey(_more).hitTestable());
      await t.pump();
      expect(requests, hasLength(5));
      expect(identical(requests[4].cursor, b1), isTrue);
      final b2 = _Cursor('b2');
      final b3 = _Cursor('b3');
      final b4 = _Cursor('b4');
      await answer(4, [], b2);
      expect(requests, hasLength(6));
      expect(identical(requests[5].cursor, b2), isTrue);
      await answer(5, [], b3);
      expect(requests, hasLength(7));
      expect(identical(requests[6].cursor, b3), isTrue);
      await answer(6, [], b4);
      expect(requests, hasLength(7));
      expect(body().itemCount, 48);
      expect(body().footer, CatalogFooter.continuation);
      await tail(find.byKey(_more));
      await capture('sparse-continuation');
      await t.tap(find.byKey(_more).hitTestable());
      await t.pump();
      expect(requests, hasLength(8));
      expect(identical(requests[7].cursor, b4), isTrue);

      // The same mounted page receives a replacement anime and role. Its
      // former in-flight append cannot reattach demand or install the cursor.
      selected.publish(a);
      work.value = (id: 'new-work', role: ' supporting ');
      await t.pump();
      await t.pump();
      expect(requests, hasLength(9));
      expect(body().itemCount, 4);
      expect(body().isLoading, isTrue);
      expect(_card('refreshed-0'), findsNothing);
      await top();
      await capture('replacement-held');
      await answer(7, _actors('stale', 12), _Cursor('stale-b'));
      expect(body().itemCount, 4);
      expect(body().isLoading, isTrue);
      expect(_card('stale-0'), findsNothing);
      await answer(8, _actors('new', 24), _Cursor('a2'));
      expect(body().itemCount, 24);
      expect(body().footer, CatalogFooter.continuation);
      await top();
      expect(_card('new-0'), findsOneWidget);
      await capture('replacement-ready');
      expect(requests.map((r) => r.signature).toList(), [
        ['A', 'first-work', null, null, false],
        ['A', 'first-work', null, 'a1', false],
        ['A', 'first-work', null, 'a1', false],
        ['B', 'first-work', null, null, true],
        ['B', 'first-work', null, 'b1', false],
        ['B', 'first-work', null, 'b2', false],
        ['B', 'first-work', null, 'b3', false],
        ['B', 'first-work', null, 'b4', false],
        ['A', 'new-work', 'Supporting', null, false],
      ]);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      // C68_REG_END
      expect(t.takeException(), isNull);
      expect(frames, hasLength(11));
      final wire = sha256.convert(utf8.encode(jsonEncode([
        frames, requests.map((r) => [r.signature, r.motion?.$1, r.motion?.$2]).toList(),
      ]))).toString();
      // ignore: avoid_print
      print('C68_CAST_WIRE $mode ${requests.length} ${frames.length} $wire');
    });
  }
}
