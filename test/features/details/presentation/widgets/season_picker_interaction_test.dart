import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/features/details/presentation/widgets/seasons_bar_style_picker.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';
import '../../../home/presentation/discovery/phone_render.dart';

const _cards = 'بطاقات بالصور';
const _pills = 'أزرار قصيرة';
const _apply = 'تطبيق';
const _open = 'شكل شريط المواسم';
const _storageKey = SeasonsBarStyleNotifier.storageKey;

class _FailedPref extends MemoryStorageService {
  @override
  Future<void> setString(String key, String? value) async =>
      throw StateError('unavailable preferences');
}

Future<MemoryStorageService> _pick(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool reduceMotion = false,
  bool firstRun = false,
  MemoryStorageService? store,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  final storage = store ?? MemoryStorageService();
  await t.pumpWidget(
    ProviderScope(
      overrides: [storageServiceProvider.overrideWithValue(storage)],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, navigator) => RepaintBoundary(
          key: phoneRegion,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: reduceMotion,
            ),
            child: navigator!,
          ),
        ),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () =>
                  showSeasonsBarStylePicker(context, ref, firstRun: firstRun),
              child: const Text(_open),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text(_open));
  await t.pumpAndSettle();
  return storage;
}

void main() {
  testWidgets(
    'a small landscape screen keeps the second style accessible above Apply',
    (t) async {
      final store = await _pick(t, size: const Size(667, 320));
      expect(t.takeException(), isNull);
      final option = find.text(_pills);
      await t.ensureVisible(option);
      await t.pumpAndSettle();
      expect(option.hitTestable(), findsOneWidget);
      await t.tap(option);
      await t.pumpAndSettle();
      await t.tap(find.text(_apply));
      await t.pumpAndSettle();
      expect(store.getString(_storageKey), 'pills');
    },
  );
  testWidgets(
    'miniatures remain inside narrow cards while the labels keep large text',
    (t) async {
      await _pick(t, size: const Size(320, 840), scale: 1.55);
      expect(t.takeException(), isNull);
      for (final name in [_cards, _pills]) {
        final option = find.text(name);
        await t.ensureVisible(option);
        await t.pumpAndSettle();
        expect(option.hitTestable(), findsOneWidget);
        expect(
          MediaQuery.textScalerOf(t.element(option)).scale(16),
          greaterThan(23),
        );
      }
    },
  );
  testWidgets('a medium screen does not leave a blank half of each choice row', (
    t,
  ) async {
    await _pick(t, size: const Size(520, 844));
    await captureDiscovery(t, 'season-picker-width');
    final cards = t.getRect(find.byType(SeasonsBarStylePreview).first);
    final pills = t.getRect(find.byType(SeasonsBarStylePreview).last);
    final choice = t.getRect(
      find
          .ancestor(
            of: find.text(_cards),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    final description = t.getRect(find.textContaining('يظهر فوق الحلقات'));
    debugPrint(
      'picker choice width=${choice.width}, description width=${description.width}',
    );
    expect(
      (cards.top - pills.top).abs() < 2 ||
          choice.width >= description.width - 1,
      isTrue,
    );
  });
  testWidgets(
    'style announcements identify the active choice, not sample season buttons',
    (t) async {
      await _pick(t);
      final cards = find.bySemanticsLabel(_cards);
      final pills = find.bySemanticsLabel(_pills);
      expect(cards, findsOneWidget);
      expect(pills, findsOneWidget);
      expect(
        t.getSemantics(cards),
        containsSemantics(isSelected: true, isButton: true, hasTapAction: true),
      );
      expect(find.bySemanticsLabel(RegExp('الموسم 1')), findsNothing);
      await t.tap(find.text(_pills));
      await t.pumpAndSettle();
      expect(
        t.getSemantics(pills),
        containsSemantics(isSelected: true, isButton: true, hasTapAction: true),
      );
      expect(t.getSemantics(cards), containsSemantics(isSelected: false));
    },
  );
  testWidgets('reduced motion changes the preview border immediately', (
    t,
  ) async {
    await _pick(t, reduceMotion: true);
    await t.tap(find.text(_pills));
    await t.pump();
    final frame = find
        .ancestor(
          of: find.text(_pills),
          matching: find.byType(AnimatedContainer),
        )
        .first;
    expect(t.widget<AnimatedContainer>(frame).duration, Duration.zero);
  });
  testWidgets(
    'cancelling never saves a previewed setting and reopening uses the saved choice',
    (t) async {
      final store = MemoryStorageService()..settings[_storageKey] = 'pills';
      await _pick(t, store: store);
      await t.tap(find.text(_cards));
      await t.pumpAndSettle();
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(store.getString(_storageKey), 'pills');
      await t.tap(find.text(_open));
      await t.pumpAndSettle();
      expect(
        t.getCenter(find.byIcon(Icons.check_circle_rounded)).dy,
        closeTo(t.getCenter(find.text(_pills)).dy, 1),
      );
    },
  );
  testWidgets('failed preference writes leave the active session usable', (
    t,
  ) async {
    await _pick(t, store: _FailedPref());
    await t.tap(find.text(_pills));
    await t.pumpAndSettle();
    await t.tap(find.text(_apply));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
    await t.tap(find.text(_open));
    await t.pumpAndSettle();
    expect(
      t.getCenter(find.byIcon(Icons.check_circle_rounded)).dy,
      closeTo(t.getCenter(find.text(_pills)).dy, 1),
    );
  });
  testWidgets('first-run backdrop dismissal cannot bypass the choice', (
    t,
  ) async {
    final store = await _pick(t, firstRun: true);
    await t.tapAt(const Offset(2, 2));
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('إلغاء'), findsNothing);
    await t.tap(find.text(_apply));
    await t.pumpAndSettle();
    expect(store.getString(_storageKey), 'cards');
  });
}
