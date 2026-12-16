import 'dart:io';

import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final class _ReaderSettingsNotifier extends MangaReaderSettingsNotifier {
  @override
  MangaReaderSettings build() => const MangaReaderSettings(
    flashOnPageChange: true,
  );

  @override
  Future<void> setSettings(MangaReaderSettings value) async {
    state = value;
  }
}

void main() {
  test('reader settings source has no color-filter controls', () {
    final source = File(
      'lib/features/manga/reader/manga_reader_settings_screen.dart',
    ).readAsStringSync();

    for (final label in <String>[
      'Color filters',
      'Invert colors',
      'Grayscale',
      'Custom color filter',
      'Blend mode',
      'Brightness',
      'Contrast',
      'Saturation',
    ]) {
      expect(source, isNot(contains(label)), reason: label);
    }
  });

  test('reader settings source has no chapter swipe controls', () {
    final source = File(
      'lib/features/manga/reader/manga_reader_settings_screen.dart',
    ).readAsStringSync();

    for (final label in <String>[
      'Chapter swipes',
      'Swipe from start',
      'Swipe from end',
    ]) {
      expect(source, isNot(contains(label)), reason: label);
    }
  });


  testWidgets('resetting all reader preferences requires confirmation', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mangaReaderSettingsProvider.overrideWith(_ReaderSettingsNotifier.new),
        ],
        child: const MaterialApp(home: MangaReaderSettingsScreen()),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MangaReaderSettingsScreen)),
    );
    final initial = container.read(mangaReaderSettingsProvider);
    expect(initial.flashOnPageChange, isTrue);
    await tester.tap(find.byTooltip('إعادة ضبط'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'إلغاء'));
    await tester.pumpAndSettle();
    expect(
      container.read(mangaReaderSettingsProvider).flashOnPageChange,
      isTrue,
    );
    await tester.tap(find.byTooltip('إعادة ضبط'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'إعادة ضبط'));
    await tester.pumpAndSettle();
    expect(
      container.read(mangaReaderSettingsProvider).flashOnPageChange,
      isFalse,
    );
  });

  testWidgets(
    'English reader settings and the reset dialog use the active locale',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mangaReaderSettingsProvider.overrideWith(
              _ReaderSettingsNotifier.new,
            ),
          ],
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MangaReaderSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Manga Reader'), findsOneWidget);
      expect(find.text('Reading mode'), findsOneWidget);
      await tester.tap(find.byTooltip('Reset'));
      await tester.pumpAndSettle();
      expect(find.text('Reset reader settings?'), findsOneWidget);
      expect(find.textContaining('per-series settings'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets('reader settings uses centered progressive page header', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mangaReaderSettingsProvider.overrideWith(_ReaderSettingsNotifier.new),
        ],
        child: const MaterialApp(home: MangaReaderSettingsScreen()),
      ),
    );

    expect(find.byType(AppPageAppBar), findsOneWidget);
    expect(find.byType(AppProgressiveHeaderBackdrop), findsOneWidget);
    expect(tester.getCenter(find.text('قارئ المانجا')).dx, closeTo(195, 1));
    expect(find.byIcon(Icons.restart_alt_rounded), findsOneWidget);
  });

  testWidgets('reader settings exposes Mangayomi reading and display controls', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mangaReaderSettingsProvider.overrideWith(_ReaderSettingsNotifier.new),
        ],
        child: const MaterialApp(home: MangaReaderSettingsScreen()),
      ),
    );

    expect(find.text('قارئ المانجا'), findsOneWidget);
    expect(find.text('وضع القراءة'), findsOneWidget);
    expect(find.text('صفحتان تلقائيًا'), findsOneWidget);
    expect(find.text('قص الحواف'), findsOneWidget);

    Future<void> expectWhileScrolling(String label) async {
      final list = find.byType(ListView);
      for (var attempt = 0; attempt < 24; attempt++) {
        if (find.text(label).evaluate().isNotEmpty) {
          expect(find.text(label), findsOneWidget);
          return;
        }
        await tester.drag(list, const Offset(0, -280));
        await tester.pump();
      }
      fail('Reader setting "$label" was not reachable in the settings list.');
    }

    // Assert in the same top-to-bottom order as the lazy ListView so an item
    // is verified while it is actually mounted.
    for (final label in <String>[
      'إبقاء الشاشة مضاءة',
      'إظهار رقم الصفحة',
      'تعليم الفصول المكررة كمقروءة تلقائيًا',
      'عتبة إخفاء أدوات القارئ',
      'لون الوميض',
    ]) {
      await expectWhileScrolling(label);
    }
  });
}
