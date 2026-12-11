import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  Completer<void>? markerGate;
  int completionAttempts = 0;

  @override
  Future<void> setString(String key, String? value) async {
    if (key == FirstRunSetup.storageKey && value == 'done') {
      completionAttempts++;
      final gate = markerGate;
      if (gate != null) await gate.future;
    }
    await super.setString(key, value);
  }
}

class _Account extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

Future<_Storage> _open(
  WidgetTester tester, {
  bool reduced = false,
  Size viewport = const Size(390, 844),
  double scale = 1,
  bool settle = true,
}) async {
  final storage = _Storage();
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    tester.view.reset();
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountControllerProvider.overrideWith(_Account.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduced,
          ),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showFirstRunSetup(context),
                child: const Text('تشغيل الإعداد'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('تشغيل الإعداد'));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
  return storage;
}

Future<void> _reachFinish(WidgetTester t) async {
  for (var i = 0; i < 2; i++) {
    await t.tap(find.text('التالي'));
    await t.pumpAndSettle();
  }
  expect(find.text('ابدأ المشاهدة').hitTestable(), findsOneWidget);
}

void main() {
  testWidgets('1046 reduced motion skips the first-run route fade', (t) async {
    await _open(t, reduced: true, settle: false);
    await t.pump();
    final route = ModalRoute.of(t.element(find.byType(FirstRunSetupScreen)))!;
    expect(route.animation!.status, AnimationStatus.completed);
    expect(route.animation!.value, 1);
  });

  testWidgets(
    '1047 step indicator does not tween geometry under Reduce Motion',
    (t) async {
      await _open(t, reduced: true);
      await t.tap(find.text('التالي'));
      await t.pump();
      final dots = find.byWidgetPredicate(
        (widget) =>
            widget is AnimatedContainer && widget.constraints?.maxHeight == 8,
      );
      expect(dots, findsNWidgets(3));
      expect(
        t.widgetList<AnimatedContainer>(dots).map((w) => w.duration).toSet(),
        {Duration.zero},
      );
    },
  );

  testWidgets(
    '1048 first run remains open until its persisted completion marker is written',
    (t) async {
      final storage = await _open(t);
      await _reachFinish(t);
      final held = storage.markerGate = Completer<void>();
      await t.tap(find.text('ابدأ المشاهدة'));
      await t.pumpAndSettle();
      expect(storage.completionAttempts, 1);
      expect(find.text('جارٍ حفظ خياراتك…').hitTestable(), findsOneWidget);
      expect(find.byType(FirstRunSetupScreen), findsOneWidget);
      expect(FirstRunSetup.isDone(storage), isFalse);
      held.complete();
      await t.pumpAndSettle();
      expect(FirstRunSetup.isDone(storage), isTrue);
      expect(find.text('تشغيل الإعداد').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('1049 final write failure stays on step with a working retry', (
    t,
  ) async {
    final storage = await _open(t);
    await _reachFinish(t);
    final held = storage.markerGate = Completer<void>();
    await t.tap(find.text('ابدأ المشاهدة'));
    await t.pump();
    held.completeError(StateError('simulated unavailable settings'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(
      find.text('تعذّر حفظ الخيارات. جرّب مرة ثانية.').hitTestable(),
      findsOneWidget,
    );
    expect(FirstRunSetup.isDone(storage), isFalse);
    storage.markerGate = null;
    await t.tap(find.text('ابدأ المشاهدة'));
    await t.pumpAndSettle();
    expect(storage.completionAttempts, 2);
    expect(FirstRunSetup.isDone(storage), isTrue);
    expect(find.text('تشغيل الإعداد').hitTestable(), findsOneWidget);
  });

  testWidgets('1050 the visible Back control cannot interrupt saving setup', (
    t,
  ) async {
    final storage = await _open(t);
    await _reachFinish(t);
    final held = storage.markerGate = Completer<void>();
    await t.tap(find.text('ابدأ المشاهدة'));
    await t.pumpAndSettle();
    final button = find.widgetWithText(OutlinedButton, 'رجوع');
    expect(t.widget<OutlinedButton>(button).onPressed, isNull);
    expect(find.text('الحساب').hitTestable(), findsOneWidget);
    held.complete();
    await t.pumpAndSettle();
  });

  testWidgets('1051 account navigation cannot cover pending setup completion', (
    t,
  ) async {
    final storage = await _open(t);
    await _reachFinish(t);
    final held = storage.markerGate = Completer<void>();
    await t.tap(find.text('ابدأ المشاهدة'));
    await t.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, 'تسجيل الدخول');
    // Build uses the CI test Firebase key; provider itself is overridden.
    expect(button, findsOneWidget);
    expect(t.widget<FilledButton>(button).onPressed, isNull);
    held.complete();
    await t.pumpAndSettle();
  });

  testWidgets(
    '1052 compact phone text leaves the first-run Next action reachable',
    (t) async {
      await _open(t, scale: 2, viewport: const Size(320, 568));
      expect(find.text('التالي').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.tap(find.text('التالي'));
      await t.pumpAndSettle();
      expect(find.text('المشغل').hitTestable(), findsOneWidget);
      expect(find.text('رجوع').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
