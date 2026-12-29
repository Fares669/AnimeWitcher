import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_section.dart';
import 'package:dio/dio.dart';

import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/test_fonts.dart';
import '../../../../support/debug_shots.dart';

HistoryItem _historyItem({
  String title = 'Buchigire Reijou wa Houfuku wo Chikaimashita',
}) {
  return HistoryItem(
    item: MultimediaItem(
      title: title,
      url: 'https://animewitcher.test/watch/abc',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      provider: 'fake.provider',
    ),
    position: 40,
    duration: 100,
    lastEpisodeUrl: 'abc|ep9',
    episode: 9,
    episodeServerName: 'الحلقة 9',
    timestamp: 0,
  );
}

class _RecordingPlaybackLauncher extends PlaybackLauncher {
  _RecordingPlaybackLauncher(super.ref);

  HistoryItem? played;
  CardFlight? tappedCard;
  int playCalls = 0;

  @override
  Future<void> playFromContinueWatching(
    BuildContext context,
    HistoryItem history, {
    BuildContext? ownerContext,
    bool Function()? canContinue,
  }) async {
    playCalls += 1;
    played = history;
    await Future<void>.value();
    tappedCard = CardFlight.take();
  }
}

class _FakeContinueWatching extends ContinueWatchingNotifier {
  _FakeContinueWatching({this.removeAction, this.clearAction});
  final Future<void> Function()? removeAction;
  final Future<void> Function()? clearAction;
  int clearCalls = 0;
  final List<String> removed = <String>[];

  @override
  List<HistoryItem> build() => const <HistoryItem>[];

  @override
  Future<void> removeForItem(MultimediaItem item) async {
    removed.add(item.url);
    await removeAction?.call();
  }

  String? clearedProvider;
  @override
  Future<void> clearAllFor(String? providerId) async {
    clearedProvider = providerId;
    clearCalls++;
    await clearAction?.call();
  }
}

class _RecordingNotifications extends NotificationService {
  final messages = <String>[];
  final errors = <String>[];

  @override
  void showSuccess(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) => messages.add(message);

  @override
  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) => errors.add(message);
}

class _SwitchSelection extends ActiveProvider {
  @override
  AnimeWitcherProvider? build() =>
      AnimeWitcherNativeProvider(Dio(), SettingsRepository(StorageService()));
  @override
  Future<void> set(AnimeWitcherProvider? provider) async => state = provider;
}

Widget _shell({
  required Widget child,
  VoidCallback? onTaskbarTap,
  Locale locale = const Locale('ar'),
}) {
  return RepaintBoundary(
    key: const ValueKey('cw-card-shot'),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        brightness: Brightness.dark,
        fontFamily: 'NotoSansArabic',
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFEEC60A),
          surface: Color(0xFF1A1A1A),
        ),
      ),
      home: Scaffold(
        extendBody: true,
        body: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) =>
                Center(child: SizedBox(width: 280, height: 150, child: child)),
          ),
        ),
        bottomNavigationBar: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: SizedBox(
            height: 64,
            child: GestureDetector(
              onTap: onTaskbarTap,
              behavior: HitTestBehavior.opaque,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xCC1A1A1A),
                  borderRadius: BorderRadius.circular(32),
                  border: Border.all(color: Colors.white24),
                ),
                child: const Center(child: Text('taskbar')),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _writeShot(WidgetTester tester, String filename) async {
  final artifacts = debugShotDirectory();
  if (artifacts == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('cw-card-shot')),
  );
  final image = await boundary.toImage(pixelRatio: 2);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  File('${artifacts.path}/$filename')
      .writeAsBytesSync(bytes!.buffer.asUint8List());
}

void main() {
  Future<_RecordingNotifications> mount(
    WidgetTester t,
    _FakeContinueWatching n, {
    required bool section,
    Locale locale = const Locale('ar'),
  }) async {
    final notifications = _RecordingNotifications();
    addTearDown(notifications.dispose);
    final history = _historyItem();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          activeProviderProvider.overrideWith(_SwitchSelection.new),
          continueWatchingProvider.overrideWith(() => n),
          notificationServiceProvider.overrideWithValue(notifications),
        ],
        child: section
            ? MaterialApp(
                locale: locale,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                  body: SingleChildScrollView(
                    child: ContinueWatchingSection(
                      title: 'متابعة',
                      items: [history],
                    ),
                  ),
                ),
              )
            : _shell(
                locale: locale,
                child: ContinueWatchingCard(historyItem: history),
              ),
      ),
    );
    await t.pump();
    return notifications;
  }

  Finder clear() => find.text('مسح الكل').hitTestable();
  Finder currentRemove() => find.text('حذف من أكمل المشاهدة').hitTestable();

  Future<void> mountDisplayHistory(WidgetTester t, HistoryItem history) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(
      ProviderScope(
        child: _shell(child: ContinueWatchingCard(historyItem: history)),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets(
    'resume hover keeps its original fade without rebuilding the tail',
    (t) async {
      await t.pumpWidget(
        ProviderScope(
          child: _shell(
            child: Theme(
              data: ThemeData(
                colorScheme: const ColorScheme.light(
                  surfaceContainer: Colors.white,
                ),
              ),
              child: ContinueWatchingCard(historyItem: _historyItem()),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final card = find.byType(ContinueWatchingCard);
      final center = t.getCenter(card);
      // Sample above the caption, over a white surface with no artwork.
      final sample = t.getTopLeft(card) + const Offset(140, 12);
      Future<int> white() async {
        final boundary = t.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('cw-card-shot')),
        );
        return (await t.runAsync(() async {
          final layer = boundary.debugLayer! as OffsetLayer;
          final image = await layer.toImage(sample & const Size(1, 1));
          try {
            return (await image.toByteData())!.getUint8(0);
          } finally {
            image.dispose();
          }
        }))!;
      }

      final pointer = await t.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      expect(await white(), closeTo(204, 1)); // 20% black
      await pointer.moveTo(center);
      await t.pump();
      expect(await white(), closeTo(153, 1)); // first scale mounts at 40%
      await t.pumpAndSettle();

      await pointer.moveTo(Offset.zero);
      await t.pump();
      await t.pump(const Duration(milliseconds: 150));
      expect(await white(), closeTo(179, 2));
      await pointer.moveTo(center);
      await t.pump();
      expect(await white(), closeTo(179, 2)); // reverse from the current tint
      await t.pump(const Duration(milliseconds: 150));
      expect(await white(), closeTo(166, 2));
      await t.pumpAndSettle();

      // The scale is over at 200 ms. Only the tint should change until 300 ms.
      await pointer.moveTo(Offset.zero);
      await t.pump();
      await t.pump(const Duration(milliseconds: 213));
      final before = await white();
      var rebuilds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.findAncestorWidgetOfExactType<ContinueWatchingCard>() !=
            null) {
          rebuilds++;
        }
      };
      try {
        await t.pump(const Duration(milliseconds: 60));
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(await white(), greaterThan(before));
      expect(rebuilds, 0);
      await t.pumpAndSettle();
      expect(await white(), closeTo(204, 1));
      await pointer.removePointer();
    },
  );

  testWidgets('UI583 missing episode metadata shows the show title once', (
    t,
  ) async {
    final item = _historyItem().item;
    await mountDisplayHistory(
      t,
      HistoryItem(item: item, position: 40, duration: 100, timestamp: 0),
    );
    expect(find.text(item.title), findsOneWidget);
    expect(t.widget<Text>(find.text(item.title)).maxLines, 2);

    await mountDisplayHistory(t, _historyItem());
    expect(find.text(item.title), findsOneWidget);
    expect(find.text('الحلقة 9'), findsOneWidget);
  });

  testWidgets('UI584 unknown watch progress does not announce a false zero', (
    t,
  ) async {
    final item = _historyItem().item;
    await mountDisplayHistory(
      t,
      HistoryItem(item: item, position: 40, duration: 0, timestamp: 0),
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);

    await mountDisplayHistory(
      t,
      HistoryItem(item: item, position: 0, duration: 100, timestamp: 0),
    );
    expect(t.getSemantics(find.byType(LinearProgressIndicator)).value, '0');
  });

  testWidgets(
    'UI585 saved progress without duration has a named Arabic value',
    (t) async {
      final item = _historyItem().item;
      await mountDisplayHistory(
        t,
        HistoryItem(
          item: item,
          position: 0,
          duration: 0,
          timestamp: 0,
          progressPercentage: 42,
        ),
      );
      final progress = find.byType(LinearProgressIndicator);
      expect(t.widget<LinearProgressIndicator>(progress).value, 0.42);
      final semantics = t.getSemantics(progress);
      expect(
        semantics.label,
        allOf(contains('نسبة المشاهدة'), contains(item.title)),
      );
      expect(semantics.value, '42');
    },
  );

  testWidgets(
    'UI559 clear confirmation explicitly preserves last-watched records',
    (t) async {
      final n = _FakeContinueWatching();
      await mount(t, n, section: true);
      await t.tap(clear());
      await t.pumpAndSettle();
      expect(find.text('مسح القائمة؟'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('أكمل المشاهدة'),
        ),
        findsOneWidget,
      );
      expect(find.text('لن يُمسح سجل المشاهدة.'), findsOneWidget);
      await t.tap(find.text('إلغاء').hitTestable());
      await t.pumpAndSettle();
      expect(n.clearCalls, 0);
    },
  );

  testWidgets(
    'UI560 clear does not report success until persistence resolves',
    (t) async {
      final hold = Completer<void>();
      final n = _FakeContinueWatching(clearAction: () => hold.future);
      final notifications = await mount(t, n, section: true);
      await t.tap(clear());
      await t.pumpAndSettle();
      await t.tap(clear());
      await t.pumpAndSettle();
      expect(n.clearCalls, 1);
      expect(notifications.messages, isEmpty);
      hold.complete();
      await t.pumpAndSettle();
      expect(notifications.messages.single, 'تم مسح «أكمل المشاهدة»');
    },
  );

  testWidgets('UI561 failed clear keeps the entry visible and can be retried', (
    t,
  ) async {
    var attempts = 0;
    final n = _FakeContinueWatching(
      clearAction: () async {
        if (++attempts == 1) throw StateError('failed-to-save-private-key');
      },
    );
    final notifications = await mount(t, n, section: true);
    Future<void> confirm() async {
      await t.tap(clear());
      await t.pumpAndSettle();
      await t.tap(clear());
      await t.pumpAndSettle();
    }

    await confirm();
    expect(notifications.messages, isEmpty);
    expect(
      notifications.errors.single,
      'تعذّر مسح «أكمل المشاهدة». حاول مجددًا.',
    );
    expect(find.byType(ContinueWatchingCard), findsOneWidget);
    expect(t.takeException(), isNull);
    await confirm();
    expect(n.clearCalls, 2);
    expect(notifications.messages, hasLength(1));
  });

  testWidgets(
    'UI562 duplicate activation of the clear action does not stack confirmations',
    (t) async {
      final n = _FakeContinueWatching();
      await mount(t, n, section: true);
      final button = find.ancestor(
        of: clear(),
        matching: find.byWidgetPredicate((w) => w is TextButton),
      );
      final callback = t.widget<TextButton>(button).onPressed!;
      callback();
      callback();
      await t.pumpAndSettle();
      await t.tap(find.text('إلغاء').hitTestable());
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(n.clearCalls, 0);
    },
  );

  testWidgets(
    'UI563 card action makes it clear only the continue queue entry is removed',
    (t) async {
      final n = _FakeContinueWatching();
      await mount(t, n, section: false);
      await t.longPress(find.byType(ContinueWatchingCard));
      await t.pumpAndSettle();
      expect(currentRemove(), findsOneWidget);
      expect(n.removed, isEmpty);
      expect(find.text('إزالة من السجل'), findsNothing);
    },
  );

  testWidgets(
    'English removal names the title and only clears its queue entry',
    (t) async {
      final n = _FakeContinueWatching();
      final title = _historyItem().item.title;
      final notifications = await mount(
        t,
        n,
        section: false,
        locale: const Locale('en'),
      );
      await t.longPress(find.byType(ContinueWatchingCard));
      await t.pumpAndSettle();
      final remove = find.text('Remove from Continue watching').hitTestable();
      expect(remove, findsOneWidget);
      expect(
        t.getSemantics(remove).label,
        contains('Remove $title from Continue watching'),
      );
      await t.tap(remove);
      await t.pumpAndSettle();
      expect(n.removed, [_historyItem().item.url]);
      expect(n.clearCalls, 0);
      expect(
        notifications.messages.single,
        'Removed $title from Continue watching',
      );
    },
  );

  testWidgets(
    'UI564 card removal does not show success during a pending local save',
    (t) async {
      final hold = Completer<void>();
      final n = _FakeContinueWatching(removeAction: () => hold.future);
      final notifications = await mount(t, n, section: false);
      await t.longPress(find.byType(ContinueWatchingCard));
      await t.pumpAndSettle();
      await t.tap(currentRemove());
      await t.pumpAndSettle();
      expect(n.removed, [_historyItem().item.url]);
      expect(notifications.messages, isEmpty);
      hold.complete();
      await t.pumpAndSettle();
      expect(notifications.messages.single, contains('من أكمل المشاهدة'));
    },
  );

  testWidgets(
    'UI565 rejected card removal provides a friendly error instead of a false success',
    (t) async {
      final n = _FakeContinueWatching(
        removeAction: () async => throw StateError('private-history-id'),
      );
      final notifications = await mount(t, n, section: false);
      await t.longPress(find.byType(ContinueWatchingCard));
      await t.pumpAndSettle();
      await t.tap(currentRemove());
      await t.pumpAndSettle();
      expect(notifications.messages, isEmpty);
      expect(
        notifications.errors.single,
        'تعذّر الحذف من أكمل المشاهدة. حاول مجددًا.',
      );
      expect(find.byType(ContinueWatchingCard), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'UI566 duplicate long-press callbacks cannot stack Continue Watching previews',
    (t) async {
      final n = _FakeContinueWatching();
      await mount(t, n, section: false);
      final card = t.widget<CardsWrapper>(find.byType(CardsWrapper));
      card.onLongPress!();
      card.onLongPress!();
      await t.pumpAndSettle();
      await t.tapAt(const Offset(2, 2));
      await t.pumpAndSettle();
      expect(find.text('عرض التفاصيل'), findsNothing);
      expect(n.removed, isEmpty);
    },
  );

  testWidgets('clear confirmation retains provider when selection changes', (
    tester,
  ) async {
    late _FakeContinueWatching history;
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWith(_SwitchSelection.new),
        continueWatchingProvider.overrideWith(
          () => history = _FakeContinueWatching(),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: ContinueWatchingSection(
                title: 'متابعة',
                items: [_historyItem()],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(ContinueWatchingSection)),
    )!;
    final source = container.read(activeProviderProvider)!.packageName;
    final action = tester.getSemantics(find.text(l10n.clearAll).first);
    debugPrint('DISCOVERY continue clear hitbox=${action.rect.size}');
    expect(action.rect.height, greaterThanOrEqualTo(48));
    await tester.tap(find.text(l10n.clearAll).first);
    await tester.pumpAndSettle();
    await container.read(activeProviderProvider.notifier).set(null);
    await tester.pump();
    await tester.tap(find.text(l10n.clearAll).last);
    await tester.pump();
    expect(history.clearedProvider, source);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets(
    'renders original decimal and special labels plus raw numeric fallback',
    (tester) async {
      final item = _historyItem().item;
      for (final metadata in [
        (label: 'الحلقة ٢.٥', number: '٢.٥', expected: 'الحلقة ٢.٥'),
        (
          label: '  Episode 0002.50  ',
          number: '2',
          expected: '  Episode 0002.50  ',
        ),
        (
          label: 'الحلقة الخاصة: العودة / الجزء؟',
          number: null,
          expected: 'الحلقة الخاصة: العودة / الجزء؟',
        ),
        (label: '', number: '٢.٥', expected: '٢.٥'),
      ]) {
        final history = HistoryItem(
          item: item,
          position: 40,
          duration: 100,
          timestamp: 0,
          lastEpisodeUrl: 'abc|ep2',
          episode: 2,
          episodeServerName: metadata.label,
          episodeServerNumber: metadata.number,
        );
        // Each nested Navigator owns its initial route builder and child.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          ProviderScope(
            child: _shell(child: ContinueWatchingCard(historyItem: history)),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(metadata.expected), findsOneWidget);
        expect(find.text('حلقة 2'), findsNothing);
        expect(find.text('الحلقة 2'), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('tap opens continue-watching playback without leaving home', (
    tester,
  ) async {
    late _RecordingPlaybackLauncher recorder;
    final history = _historyItem();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playbackLauncherProvider.overrideWith((ref) {
            recorder = _RecordingPlaybackLauncher(ref);
            return recorder;
          }),
        ],
        child: _shell(child: ContinueWatchingCard(historyItem: history)),
      ),
    );

    await tester.tap(find.byType(ContinueWatchingCard));
    await tester.pump();

    expect(recorder.playCalls, 1);
    expect(recorder.played?.lastEpisodeUrl, 'abc|ep9');
    expect(recorder.tappedCard, isNotNull);
    expect(CardFlight.take(), isNull);
    expect(find.text('عرض التفاصيل'), findsNothing);
    expect(find.text('taskbar'), findsOneWidget);
  });

  testWidgets(
    'long-press menu has no close button and dismisses above the taskbar',
    (tester) async {
      var taskbarTaps = 0;
      final continueWatching = _FakeContinueWatching();
      final history = _historyItem(title: 'رحلة إلى مدينة الغيوم');
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(TestFonts.loadWalkthroughFonts);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            continueWatchingProvider.overrideWith(() => continueWatching),
          ],
          child: _shell(
            onTaskbarTap: () => taskbarTaps++,
            child: ContinueWatchingCard(historyItem: history),
          ),
        ),
      );

      await tester.longPress(find.byType(ContinueWatchingCard));
      await tester.pumpAndSettle();

      expect(find.text('عرض التفاصيل'), findsOneWidget);
      expect(find.text('حذف من أكمل المشاهدة'), findsOneWidget);
      expect(find.text('فتح الحلقة'), findsOneWidget);
      final preview = find.byKey(const ValueKey('continue-watching-preview'));
      final artwork = find.byKey(const ValueKey('continue-preview-episode-art'));
      expect(
        find.descendant(of: preview, matching: find.byType(IconButton)),
        findsNothing,
      );
      expect(find.byTooltip('إلغاء'), findsNothing);

      // The former top-left close target is ordinary artwork in RTL.
      await tester.tapAt(tester.getTopLeft(artwork) + const Offset(26, 26));
      await tester.pumpAndSettle();
      expect(preview, findsOneWidget);
      await tester.runAsync(
        () => _writeShot(tester, 'cw_longpress_menu_above_nav.png'),
      );

      final outside = tester.getCenter(find.text('taskbar'));
      expect(tester.getRect(preview).contains(outside), isFalse);
      await tester.tapAt(outside);
      await tester.pumpAndSettle();

      expect(preview, findsNothing);
      expect(find.text('حذف من أكمل المشاهدة'), findsNothing);
      expect(taskbarTaps, 0);
    },
  );

  testWidgets('long-press remove still deletes the continue-watching item', (
    tester,
  ) async {
    late _FakeContinueWatching continueWatching;
    final history = _historyItem();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          continueWatchingProvider.overrideWith(() {
            continueWatching = _FakeContinueWatching();
            return continueWatching;
          }),
        ],
        child: _shell(child: ContinueWatchingCard(historyItem: history)),
      ),
    );

    await tester.longPress(find.byType(ContinueWatchingCard));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف من أكمل المشاهدة'));
    await tester.pump();
    // Deletion has a bounded shrink followed by a barrier fade. Advancing
    // one huge frame starts, rather than necessarily finishes, the latter.
    await tester.pumpAndSettle();

    expect(continueWatching.removed, <String>[history.item.url]);
    expect(find.text('حذف من أكمل المشاهدة'), findsNothing);
    expect(find.byKey(const ValueKey('card-flight-preview-morph')), findsNothing);
  });
}
