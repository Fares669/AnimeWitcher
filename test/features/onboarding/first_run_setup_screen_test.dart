import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/player/presentation/widgets/skip_segment_overlay.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:animewitcher/shared/widgets/live_previews.dart';

import '../../support/memory_storage_service.dart';

/// Remembers the taskbar lists, with manga hidden until the saved order
/// places it, as the real storage does.
class _TaskbarStorage extends MemoryStorageService {
  List<String> order = <String>[];
  Set<String> hidden = <String>{};

  @override
  List<String> getTaskbarOrder() => order;

  @override
  Set<String> getHiddenTaskbarItems() =>
      order.contains('manga') ? hidden : <String>{...hidden, 'manga'};

  @override
  Future<void> setTaskbarOrder(List<String> value) async =>
      order = List<String>.of(value);

  @override
  Future<void> setHiddenTaskbarItems(Set<String> value) async =>
      hidden = Set<String>.of(value);

  // Finishing the setup saves every choice, not only the tab.
  final Map<String, String> strings = <String, String>{};
  final Map<String, Object?> player = <String, Object?>{};

  @override
  String? getString(String key) => strings[key];

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      strings.remove(key);
    } else {
      strings[key] = value;
    }
  }

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (player[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async =>
      player[key] = value;
}

class _BlockedTaskbarStorage extends _TaskbarStorage {
  final heldWrites = <Completer<void>>[];

  @override
  Future<void> setTaskbarOrder(List<String> value) async {
    final write = Completer<void>();
    heldWrites.add(write);
    await write.future;
    await super.setTaskbarOrder(value);
  }
}

class _SetupAccount extends AnimeWitcherAccountController {
  int starts = 0;

  @override
  Future<AnimeWitcherAccountSnapshot> build() async {
    starts++;
    return const AnimeWitcherAccountSnapshot();
  }

  void publish(AnimeWitcherProfile? profile, [int sync = 0]) {
    state = AsyncData(
      AnimeWitcherAccountSnapshot(
        profile: profile,
        lastSyncAt: DateTime.fromMillisecondsSinceEpoch(sync),
      ),
    );
  }
}

void main() {
  testWidgets('onboarding subscribes only when the account preview is shown', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final account = _SetupAccount();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
          animeWitcherAccountControllerProvider.overrideWith(() => account),
        ],
        child: const MaterialApp(
          locale: Locale('ar'),
          supportedLocales: [Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: FirstRunSetupScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    const stock = bool.fromEnvironment('NAV_BATCH21_STOCK');
    final beforeDemand = account.starts;
    final setup = find.byType(FirstRunSetupScreen);
    final container = ProviderScope.containerOf(tester.element(setup));
    // Simulate account restoration elsewhere in the running shell. The setup
    // should take its current snapshot when the user reaches that step.
    container.read(animeWitcherAccountControllerProvider);
    await tester.pumpAndSettle();
    const viewer = AnimeWitcherProfile(
      documentId: 'viewer',
      uid: 'uid',
      signInMethod: AnimeWitcherSignInMethod.email,
      userName: 'متابع',
    );
    final preview = find.byType(LivePreviewFrame);
    var replacements = 0;
    for (var index = 1; index <= 6; index++) {
      final before = tester.widget<LivePreviewFrame>(preview);
      account.publish(index.isEven ? viewer : null, index);
      await tester.pumpAndSettle();
      if (!identical(tester.widget<LivePreviewFrame>(preview), before)) {
        replacements++;
      }
    }
    debugPrint(
      'NAV0769 account_starts_before_demand=$beforeDemand preview_replacements=$replacements',
    );
    expect(beforeDemand, stock ? 1 : 0);
    expect(replacements, stock ? 6 : 0);
    while (find.text('ابدأ المشاهدة').evaluate().isEmpty) {
      await tester.tap(find.text('التالي'));
      await tester.pumpAndSettle();
    }
    expect(find.byIcon(Icons.verified_user_rounded), findsWidgets);
    final beforeSync = tester.widget<LivePreviewFrame>(preview);
    account.publish(viewer, 7);
    await tester.pumpAndSettle();
    expect(
      identical(tester.widget<LivePreviewFrame>(preview), beforeSync),
      !stock,
    );
    account.publish(null, 8);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.verified_user_rounded), findsNothing);
    expect(account.starts, 1);
    expect(tester.takeException(), isNull);
  });

  Future<void> pumpAt(
    WidgetTester tester,
    Size size, {
    StorageService? storage,
  }) async {
    // The window itself, not only the drawing surface: the screen decides
    // between its wide and narrow layouts from the window's size.
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(
            storage ?? MemoryStorageService(),
          ),
        ],
        child: const MaterialApp(
          locale: Locale('ar'),
          supportedLocales: [Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: FirstRunSetupScreen(),
        ),
      ),
    );
    await tester.pump();
  }

  /// Walks every step with Next, checking each one draws cleanly, and
  /// returns the step titles seen.
  Future<List<String>> walkSteps(WidgetTester tester) async {
    const titles = ['المظهر', 'صفحة الأنمي', 'المشغل', 'الحساب'];
    final seen = <String>[];
    for (var guard = 0; guard < 5; guard++) {
      expect(tester.takeException(), isNull);
      for (final title in titles) {
        if (find.text(title).evaluate().isNotEmpty) seen.add(title);
      }
      if (find.text('ابدأ المشاهدة').evaluate().isNotEmpty) break;
      await tester.tap(find.text('التالي'));
      await tester.pumpAndSettle();
    }
    return seen;
  }

  testWidgets('every step draws side by side on a wide window', (tester) async {
    await pumpAt(tester, const Size(1280, 800));
    final seen = await walkSteps(tester);
    expect(seen, containsAllInOrder(['المظهر', 'صفحة الأنمي', 'المشغل']));
  });

  testWidgets('every step draws stacked on a phone-sized window', (
    tester,
  ) async {
    await pumpAt(tester, const Size(390, 844));
    // Home is drawn as an upright phone, not a wide window, under the
    // choices.
    await tester.scrollUntilVisible(
      find.byType(HomeLayoutPreview),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    final home = tester.getSize(find.byType(HomeLayoutPreview));
    expect(home.height, greaterThan(home.width));
    // A phone has no layout to pick: it has the bar and the side menu.
    expect(find.text('شكل التطبيق'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('المظهر'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );

    final seen = await walkSteps(tester);
    expect(seen, containsAllInOrder(['المظهر', 'المشغل', 'الحساب']));
    // The seasons bar is only on the wide anime page.
    expect(seen, isNot(contains('صفحة الأنمي')));
  });

  testWidgets(
    'resizing first-run setup preserves the visible step and progress',
    (tester) async {
      await pumpAt(tester, const Size(390, 844));
      await tester.tap(find.text('التالي'));
      await tester.pumpAndSettle();
      expect(find.text('المشغل'), findsOneWidget);
      expect(find.text('الخطوة 2 من 3'), findsOneWidget);

      tester.view.physicalSize = const Size(1024, 844);
      await tester.pumpAndSettle();
      expect(find.text('المشغل'), findsOneWidget);
      expect(find.text('الخطوة 3 من 4'), findsOneWidget);
      await tester.tap(find.text('التالي'));
      await tester.pumpAndSettle();
      expect(find.text('الحساب'), findsOneWidget);

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.text('الحساب'), findsOneWidget);
      expect(find.text('الخطوة 3 من 3'), findsOneWidget);
      await tester.tap(find.text('رجوع'));
      await tester.pumpAndSettle();
      expect(find.text('المشغل'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a hidden tablet-only setup step advances to the player on phone',
    (tester) async {
      await pumpAt(tester, const Size(1024, 844));
      await tester.tap(find.text('التالي'));
      await tester.pumpAndSettle();
      expect(find.text('صفحة الأنمي'), findsOneWidget);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.text('المشغل'), findsOneWidget);
      expect(find.text('الخطوة 2 من 3'), findsOneWidget);
      await tester.tap(find.text('رجوع'));
      await tester.pumpAndSettle();
      expect(find.text('المظهر'), findsOneWidget);
    },
  );

  testWidgets('a desktop starts with the layout step, all three drawn', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await pumpAt(tester, const Size(1280, 800));
      expect(find.text('المظهر'), findsOneWidget);
      expect(find.text('شكل التطبيق'), findsOneWidget);
      for (final label in ['شريط جانبي', 'شريط علوي', 'الشريط السفلي']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: label);
      }
      final seen = await walkSteps(tester);
      expect(seen, containsAllInOrder(['المظهر', 'صفحة الأنمي', 'المشغل']));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Anime4K turns on, offers its models, and fills the frame', (
    tester,
  ) async {
    await pumpAt(tester, const Size(1280, 800));
    while (find.text('المشغل').evaluate().isEmpty) {
      await tester.tap(find.text('التالي'));
      await tester.pumpAndSettle();
    }
    // The picture fills the preview frame, on and off.
    Size pictureSize() => tester.getSize(find.byType(Image).first);
    expect(pictureSize().width, greaterThan(400));

    await tester.tap(find.text('Anime4K · تحسين الصورة'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('A + A'), findsOneWidget);
    expect(find.textContaining('Anime4K · A'), findsOneWidget);
    expect(pictureSize().width, greaterThan(400));

    await tester.tap(find.text('C'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Anime4K · C'), findsOneWidget);
  });

  testWidgets('the preview follows the choices', (tester) async {
    await pumpAt(tester, const Size(1280, 800));
    while (find.text('المشغل').evaluate().isEmpty) {
      await tester.tap(find.text('التالي'));
      await tester.pumpAndSettle();
    }
    // Skipping is on by default: the button shows, the automatic options
    // are offered.
    expect(find.byType(SkipPill), findsOneWidget);
    expect(find.text('تخطي المقدمة تلقائيًا'), findsOneWidget);

    // Off: no button, and the automatic options go with it.
    await tester.tap(find.text('تخطي المقدمة والخاتمة'));
    await tester.pumpAndSettle();
    expect(find.byType(SkipPill), findsNothing);
    expect(find.text('تخطي المقدمة تلقائيًا'), findsNothing);

    await tester.tap(find.text('تخطي المقدمة والخاتمة'));
    await tester.pumpAndSettle();
    expect(find.byType(SkipPill), findsOneWidget);

    await tester.tap(find.text('تخطي المقدمة تلقائيًا'));
    await tester.pumpAndSettle();
    // Automatic: no button — the real player shows none — and a note
    // under the preview says why.
    expect(find.byType(SkipPill), findsNothing);
    expect(find.textContaining('مع التخطي التلقائي'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the account step is always there, last', (tester) async {
    await pumpAt(tester, const Size(1280, 800));
    final seen = await walkSteps(tester);
    expect(seen.last, 'الحساب');
  });

  testWidgets('rapid Finish taps only start one settings transaction', (
    tester,
  ) async {
    final storage = _BlockedTaskbarStorage();
    await pumpAt(tester, const Size(1280, 800), storage: storage);
    final screen = find.byType(FirstRunSetupScreen);
    final container = ProviderScope.containerOf(tester.element(screen));
    final initialTab = container.read(mangaHasOwnTabProvider);
    final manga = find.byKey(const ValueKey<String>('setup-manga-own-tab'));
    await tester.ensureVisible(manga);
    await tester.pumpAndSettle();
    await tester.tap(manga);
    await tester.pumpAndSettle();
    await walkSteps(tester);
    final finish = find.text('ابدأ المشاهدة');
    for (var index = 0; index < 4; index++) {
      await tester.tap(finish);
      await tester.pump();
    }
    final writes = storage.heldWrites.length;
    expect(container.read(mangaHasOwnTabProvider), initialTab);
    debugPrint('NAV0775 setup_finish_taps=4 pending_taskbar_writes=$writes');
    const stock = bool.fromEnvironment('NAV_BATCH22_STOCK');
    expect(writes, stock ? 4 : 1);
    // Let the first transaction finish. In stock, leave the redundant three
    // held to isolate the measured duplicate starts from subsequent pops.
    storage.heldWrites.first.complete();
    await tester.pumpAndSettle();
    expect(container.read(mangaHasOwnTabProvider), !initialTab);
    expect(storage.strings[FirstRunSetup.storageKey], 'done');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the manga switch in setup takes effect when setup finishes', (
    tester,
  ) async {
    await pumpAt(tester, const Size(1280, 800), storage: _TaskbarStorage());
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstRunSetupScreen)),
    );
    final before = container.read(mangaHasOwnTabProvider);

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('setup-manga-own-tab')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('setup-manga-own-tab')));
    await tester.pumpAndSettle();
    // Nothing changes until the setup is finished.
    expect(container.read(mangaHasOwnTabProvider), before);

    for (var guard = 0; guard < 5; guard++) {
      if (find.text('ابدأ المشاهدة').evaluate().isNotEmpty) break;
      await tester.tap(find.text('التالي'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('ابدأ المشاهدة'));
    await tester.pumpAndSettle();

    expect(container.read(mangaHasOwnTabProvider), !before);
  });

  testWidgets('turning the manga tab on shows it on the preview bar', (
    tester,
  ) async {
    await pumpAt(tester, const Size(1280, 800), storage: _TaskbarStorage());
    final preview = find.byType(HomeLayoutPreview);
    final manga = find.descendant(
      of: preview,
      matching: find.byIcon(Icons.menu_book_rounded),
    );
    final before = manga.evaluate().length;

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('setup-manga-own-tab')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('setup-manga-own-tab')));
    await tester.pumpAndSettle();

    // Switched the other way from how it started: the icon came or went.
    expect(manga.evaluate().length, isNot(before));
  });
}
