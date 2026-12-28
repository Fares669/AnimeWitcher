import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/characters/presentation/anime_characters_screen.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/features/characters/presentation/character_details_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalAccount extends AnimeWitcherAccountService {
  _LocalAccount(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));
  @override
  bool get isSignedIn => false;
}

class _LocalCast extends AnimeWitcherNativeProvider {
  _LocalCast(StorageService storage)
    : super(Dio(), SettingsRepository(storage));

  final requests =
      <({String animeId, String? role, Completer<List<Actor>> gate})>[];
  final detailsReads = <String>[];

  Future<List<Actor>> _query(String animeId, String? role) {
    final gate = Completer<List<Actor>>();
    requests.add((animeId: animeId, role: role, gate: gate));
    return gate.future;
  }

  @override
  Future<List<Actor>> getAnimeCharacters(
    String animeId, {
    int limit = 50,
    String? role,
  }) => _query(animeId, role);

  @override
  Future<List<Actor>> getAnimeCharactersByRole(String animeId, String role) =>
      _query(animeId, role);

  @override
  Future<AnimeWitcherCastPage> getAnimeCharacterPage(
    String animeId, {
    String? role,
    AnimeWitcherCastCursor? cursor,
    bool forceRefresh = false,
  }) async => AnimeWitcherCastPage(
    items: role == null
        ? await getAnimeCharacters(animeId)
        : await getAnimeCharactersByRole(animeId, role),
  );

  @override
  Future<AnimeWitcherCharacterDocument?> getCharacterDocument(String id) async {
    detailsReads.add(id);
    return null;
  }
}

class _Harness {
  _Harness({String id = 'show-a', String? role})
    : owner = ValueNotifier((id: id, role: role));
  final ValueNotifier<({String id, String? role})> owner;
  final navKey = GlobalKey<NavigatorState>();
  final storage = StorageService();
  late final _LocalCast cast = _LocalCast(storage);

  List<({String animeId, String? role, Completer<List<Actor>> gate})>
  get calls => cast.requests;

  Future<void> start(WidgetTester t, {double scale = 1}) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(owner.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          activeProviderProvider.overrideWithValue(cast),
          animeWitcherAccountServiceProvider.overrideWithValue(
            _LocalAccount(storage),
          ),
        ],
        child: MaterialApp(
          navigatorKey: navKey,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark().copyWith(platform: TargetPlatform.iOS),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: ValueListenableBuilder(
            valueListenable: owner,
            builder: (_, state, _) => AnimeCharactersScreen(
              animeId: state.id,
              characterType: state.role,
              animeTitle: 'عمل ${state.id}',
            ),
          ),
        ),
      ),
    );
    await t.pump();
  }

  Future<void> switchTo(WidgetTester t, String id, {String? role}) async {
    owner.value = (id: id, role: role);
    await t.pump();
    await t.pump();
  }

  Future<void> refresh(WidgetTester t) async {
    final indicator = t.widget<RefreshIndicator>(find.byType(RefreshIndicator));
    unawaited(indicator.onRefresh());
    await t.pump();
  }

  Future<void> answer(WidgetTester t, int index, List<Actor> rows) async {
    calls[index].gate.complete(rows);
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
  }

  Future<void> fail(WidgetTester t, int index) async {
    calls[index].gate.completeError(StateError('private fixture error'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
  }
}

Actor _actor(String name, {String? id = 'actor-a'}) =>
    Actor(name: name, id: id);

Finder _card(String name) => find.byWidgetPredicate(
  (widget) => widget is CharacterPosterCard && widget.character.name == name,
);

void main() {
  testWidgets(
    'C492 opening a repeated cast credit keeps the real character identity and no duplicate Hero',
    (t) async {
      final h = _Harness();
      await h.start(t);
      await h.answer(t, 0, [
        _actor('الاعتماد الأول', id: 'named'),
        _actor('الاعتماد الثاني', id: 'named'),
      ]);
      expect(_card('الاعتماد الأول'), findsOneWidget);
      expect(_card('الاعتماد الثاني'), findsOneWidget);
      await t.tap(_card('الاعتماد الثاني').hitTestable());
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(
        t
            .widget<CharacterDetailsScreen>(find.byType(CharacterDetailsScreen))
            .characterId,
        'named',
      );
      expect(h.cast.detailsReads, ['named']);
    },
  );

  testWidgets(
    'C493 a displayed identifierless credit is not a dead keyboard target',
    (t) async {
      final h = _Harness();
      await h.start(t);
      await h.answer(t, 0, [_actor('اسم معروف بلا معرّف', id: '  ')]);
      final card = _card('اسم معروف بلا معرّف');
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.byType(CardsWrapper)),
        findsNothing,
      );
      expect(
        find.descendant(of: card, matching: find.byType(Hero)),
        findsNothing,
      );
    },
  );

  testWidgets(
    'C494 normalized lowercase primary role keeps the Arabic role header and native filter',
    (t) async {
      final h = _Harness(role: ' main ');
      await h.start(t);
      expect(h.calls.single.role, 'Main');
      await h.answer(t, 0, [_actor('اسم رئيسي')]);
      expect(find.text(animeWitcherMainCharactersHeader), findsOneWidget);
      expect(_card('اسم رئيسي'), findsOneWidget);
    },
  );

  testWidgets(
    'C495 latest cast replaces a previous work even if its old refresh succeeds late',
    (t) async {
      final h = _Harness();
      await h.start(t);
      await h.answer(t, 0, [_actor('طاقم العمل السابق')]);
      await h.refresh(t);
      await h.switchTo(t, 'show-b');
      expect(_card('طاقم العمل السابق'), findsNothing);
      expect(h.calls.map((c) => c.animeId), ['show-a', 'show-a', 'show-b']);
      await h.answer(t, 2, [_actor('طاقم العمل الحالي')]);
      await h.answer(t, 1, [_actor('رد متأخر للعمل السابق')]);
      expect(_card('طاقم العمل الحالي'), findsOneWidget);
      expect(_card('رد متأخر للعمل السابق'), findsNothing);
    },
  );

  testWidgets(
    'C496 pending previous role failure cannot replace the new role results',
    (t) async {
      final h = _Harness(role: 'Main');
      await h.start(t);
      await h.switchTo(t, 'show-a', role: 'Supporting');
      expect(h.calls.map((c) => c.role), ['Main', 'Supporting']);
      await h.answer(t, 1, [_actor('شخصية مساعدة جديدة')]);
      await h.fail(t, 0);
      expect(find.text(animeWitcherSupportingCharactersHeader), findsOneWidget);
      expect(_card('شخصية مساعدة جديدة'), findsOneWidget);
      expect(find.textContaining('تعذر'), findsNothing);
    },
  );

  testWidgets('C497 two refresh requests share one active cast lookup', (
    t,
  ) async {
    final h = _Harness();
    await h.start(t);
    await h.answer(t, 0, [_actor('قبل التحديث')]);
    await h.refresh(t);
    await h.refresh(t);
    final requestCount = h.calls.length;
    for (var i = 1; i < requestCount; i++) {
      await h.answer(t, i, [_actor('بعد التحديث')]);
    }
    expect(requestCount, 2);
    expect(_card('بعد التحديث'), findsOneWidget);
  });

  testWidgets(
    'C498 failed cast refresh keeps the list and visibly offers a working retry at 200 percent',
    (t) async {
      final h = _Harness();
      await h.start(t, scale: 2);
      await h.answer(t, 0, [_actor('طاقم متاح')]);
      await h.refresh(t);
      await h.fail(t, 1);
      expect(_card('طاقم متاح'), findsOneWidget);
      expect(find.text('تعذر تحديث الشخصيات'), findsOneWidget);
      final retry = find.byTooltip('إعادة محاولة تحديث الشخصيات');
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry);
      await t.pump();
      expect(h.calls, hasLength(3));
      await h.answer(t, 2, [_actor('طاقم محدّث')]);
      expect(_card('طاقم محدّث'), findsOneWidget);
      expect(retry, findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'C499 switching a cast role to all dispatches the unfiltered query',
    (t) async {
      final h = _Harness(role: 'Supporting');
      await h.start(t);
      await h.answer(t, 0, [_actor('اسم مساعد')]);
      await h.switchTo(t, 'show-a', role: ' ');
      expect(h.calls.map((c) => c.role), ['Supporting', null]);
      await h.answer(t, 1, [_actor('شخصية من الكل')]);
      expect(find.text('عمل show-a'), findsOneWidget);
      expect(_card('شخصية من الكل'), findsOneWidget);
    },
  );

  testWidgets(
    'C500 retiring a cast route cannot paint a late result on the replacement',
    (t) async {
      final h = _Harness();
      await h.start(t);
      await t.pumpWidget(const MaterialApp(home: Text('صفحة بديلة')));
      await t.pump();
      await h.answer(t, 0, [_actor('رد غير مرئي')]);
      expect(find.text('صفحة بديلة'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'C501 initial cast failure still retries successfully into a truthful empty state',
    (t) async {
      final h = _Harness();
      await h.start(t);
      await h.fail(t, 0);
      expect(find.text('تعذر تحميل الشخصيات'), findsOneWidget);
      expect(find.textContaining('private fixture error'), findsNothing);
      await t.tap(find.text('إعادة المحاولة'));
      await t.pump();
      await h.answer(t, 1, []);
      expect(find.text(animeWitcherCharactersEmptyMessage), findsOneWidget);
    },
  );

  testWidgets(
    'C502 one known cast credit retains its original shared artwork transition tag',
    (t) async {
      final h = _Harness();
      await h.start(t);
      await h.answer(t, 0, [_actor('اسم معروف', id: ' identifiable ')]);
      final hero = t.widget<Hero>(
        find.descendant(of: _card('اسم معروف'), matching: find.byType(Hero)),
      );
      expect(hero.tag, 'character-identifiable');
    },
  );
}
