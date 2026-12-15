import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _LocalStore extends MemoryStorageService {
  final stages = <String>[];
  Completer<void>? hold;
  Object? failure;

  @override
  Future<void> deleteAllData() async {
    stages.add('local');
    final gate = hold;
    if (gate != null) await gate.future;
    final error = failure;
    if (error != null) throw error;
  }
}

class _LocalSecure extends SecureTokenStorage {
  _LocalSecure(this.store) : super(store);
  final _LocalStore store;
  bool refused = false;

  @override
  Future<void> clearAll() async {
    store.stages.add('secure');
    if (refused) throw StateError('fixture-only secure platform disabled');
  }
}

class _LocalAccount extends AnimeWitcherAccountController {
  _LocalAccount(this.store);
  final _LocalStore store;

  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();

  @override
  Future<void> signOut() async => store.stages.add('account');
}

const _factory = 'إعادة ضبط المصنع';
const _cancel = 'إلغاء';
const _pending = 'جارٍ إعادة ضبط التطبيق…';
final _dialog = find.byType(AlertDialog);
final _action = find.descendant(of: _dialog, matching: find.text(_factory));

Future<(_LocalStore, _LocalSecure)> _open(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool repeatOpen = false,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final store = _LocalStore();
  final secure = _LocalSecure(store);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(store),
        secureTokenStorageProvider.overrideWithValue(secure),
        animeWitcherAccountControllerProvider.overrideWith(
          () => _LocalAccount(store),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                SettingsScreen.buildSection(
                  context,
                  ref,
                  SettingsSection.appData,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await Scrollable.ensureVisible(
    t.element(find.text(_factory)),
    alignment: 0.5,
  );
  await t.pump();
  final tile = find.text(_factory);
  if (repeatOpen) {
    final center = t.getCenter(tile);
    await t.tapAt(center);
    await t.tapAt(center);
  } else {
    await t.tap(tile);
  }
  await t.pumpAndSettle();
  return (store, secure);
}

void main() {
  testWidgets(
    '1174 factory reset cancel never clears account, secure storage, or local data',
    (t) async {
      final (store, _) = await _open(t);
      await t.tap(find.text(_cancel));
      await t.pumpAndSettle();
      expect(store.stages, isEmpty);
      expect(_dialog, findsNothing);
    },
  );
  testWidgets(
    '1175 repeat same-frame reset confirmation never repeats irreversible steps',
    (t) async {
      final (store, _) = await _open(t, repeatOpen: true);
      final gate = store.hold = Completer<void>();
      final at = t.getCenter(_action);
      await t.tapAt(at);
      await t.tapAt(at);
      await t.pumpAndSettle();
      expect(store.stages, ['account', 'secure', 'local']);
      gate.complete();
      await t.pumpAndSettle();
      expect(store.stages, ['account', 'secure', 'local']);
      expect(_dialog, findsNothing);
    },
  );
  testWidgets(
    '1176 factory reset stays visibly pending and system Back cannot dismiss it',
    (t) async {
      final (store, _) = await _open(t);
      final gate = store.hold = Completer<void>();
      await t.tap(_action);
      await t.pumpAndSettle();
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      final pendingShown = find.text(_pending).evaluate().isNotEmpty;
      final confirm = find.widgetWithText(TextButton, _factory);
      final blocked =
          confirm.evaluate().isNotEmpty &&
          t.widget<TextButton>(confirm).onPressed == null;
      gate.complete();
      await t.pumpAndSettle();
      expect(pendingShown, isTrue);
      expect(blocked, isTrue);
      expect(_dialog, findsNothing);
    },
  );
  testWidgets(
    '1177 surfaced reset failure remains retryable without exposing a local path',
    (t) async {
      final (store, _) = await _open(t);
      store.failure = StateError('fixture-only path /fixture/private');
      await t.tap(_action);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(
        find.text('تعذّرت إعادة ضبط التطبيق. جرّب مرة ثانية.'),
        findsOneWidget,
      );
      expect(find.textContaining('/fixture/private'), findsNothing);
      store.failure = null;
      await t.tap(_action);
      await t.pumpAndSettle();
      expect(store.stages, [
        'account',
        'secure',
        'local',
        'account',
        'secure',
        'local',
      ]);
      expect(_dialog, findsNothing);
    },
  );
  testWidgets(
    '1178 a refused secure cleanup does not skip existing local reset behavior',
    (t) async {
      final (store, secure) = await _open(t);
      secure.refused = true;
      await t.tap(_action);
      await t.pumpAndSettle();
      expect(store.stages, ['account', 'secure', 'local']);
      expect(_dialog, findsNothing);
    },
  );
  testWidgets(
    '1179 large Arabic factory reset keeps both confirmation actions reachable',
    (t) async {
      final (store, _) = await _open(t, size: const Size(580, 300), scale: 2);
      expect(_action.hitTestable(), findsOneWidget);
      expect(find.text(_cancel).hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      expect(store.stages, isEmpty);
    },
  );
}
