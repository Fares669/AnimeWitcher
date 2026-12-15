import 'dart:ui' show Tristate;

import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pump(
    WidgetTester tester, {
    bool anime4k = true,
    bool resize = true,
    bool speed = true,
    ValueChanged<Anime4kMode>? onMode,
    ValueChanged<int>? onResize,
    ValueChanged<double>? onSpeed,
    List<PlayerPanelChoice> quality = const [],
    String currentQuality = '1080p · PD',
    double textScale = 1.0,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: PlayerSettingsPanel(
              showAnime4k: anime4k,
              anime4kMode: Anime4kMode.a,
              onAnime4kMode: onMode ?? (_) {},
              showResize: resize,
              resizeIndex: 0,
              resizeLabels: const ['Fit', 'Zoom', 'Stretch'],
              onResize: onResize ?? (_) {},
              showSpeed: speed,
              speed: 1.0,
              maxSpeed: 2.0,
              onSpeed: onSpeed ?? (_) {},
              qualityLabel: quality.isEmpty ? null : currentQuality,
              loadQualityChoices: () async => quality,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('picture tab offers the Anime4K models, off, and the sizes', (
    tester,
  ) async {
    Anime4kMode? mode;
    int? size;
    await pump(tester, onMode: (m) => mode = m, onResize: (i) => size = i);
    expect(find.text('الصورة'), findsOneWidget);
    expect(find.text('السرعة'), findsOneWidget);
    expect(find.text('A + A'), findsOneWidget);
    await tester.tap(find.text('إيقاف'));
    expect(mode, Anime4kMode.off);
    // Size is a row showing its value; the list opens from it.
    expect(find.text('Fit'), findsOneWidget);
    await tester.tap(find.text('الحجم'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Zoom'));
    await tester.pumpAndSettle();
    expect(size, 1);
    // Choosing returns to the rows.
    expect(find.text('Anime4K'), findsOneWidget);
  });

  testWidgets('speed tab lists speeds up to the source maximum', (
    tester,
  ) async {
    double? speed;
    await pump(tester, onSpeed: (s) => speed = s);
    await tester.tap(find.text('السرعة'));
    await tester.pumpAndSettle();
    final labels = ['0.5x', '0.75x', '1x', '1.25x', '1.5x', '1.75x', '2x'];
    for (final label in labels) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('1.25x'));
    expect(speed, 1.25);
  });

  testWidgets('large Arabic text keeps a long quality setting actionable', (
    tester,
  ) async {
    const current = '1080p · خادم البث العربي الاحتياطي ذو الاسم الطويل';
    await pump(
      tester,
      anime4k: false,
      resize: false,
      speed: false,
      currentQuality: current,
      textScale: 2,
      quality: [
        PlayerPanelChoice(label: '720p', selected: false, onTap: () {}),
      ],
    );
    final label = find.text('الجودة');
    final titleRect = tester.getRect(label);
    final valueRect = tester.getRect(find.text(current));
    final panelRect = tester.getRect(find.byType(PlayerSettingsPanel));
    expect(titleRect.width, greaterThan(0));
    expect(valueRect.width, greaterThan(0));
    expect(titleRect.overlaps(valueRect), isFalse);
    expect(panelRect.contains(valueRect.topLeft), isTrue);
    expect(panelRect.contains(valueRect.bottomRight), isTrue);
    expect(tester.takeException(), isNull);
    await tester.tap(label);
    await tester.pumpAndSettle();
    expect(find.text('720p'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tab with nothing to change is left out', (tester) async {
    await pump(tester, anime4k: false, resize: false);
    expect(find.text('الصورة'), findsNothing);
    expect(find.text('السرعة'), findsOneWidget);
    expect(
      PlayerSettingsPanel.hasContent(
        showAnime4k: false,
        showResize: false,
        showSpeed: false,
      ),
      isFalse,
    );
  });

  testWidgets('quality lists the loaded sources and switches between them', (
    tester,
  ) async {
    String? chosen;
    await pump(
      tester,
      quality: [
        PlayerPanelChoice(
          label: '1080p · PD',
          selected: true,
          onTap: () => chosen = '1080p · PD',
        ),
        PlayerPanelChoice(
          label: '720p · MF',
          selected: false,
          onTap: () => chosen = '720p · MF',
        ),
      ],
    );
    expect(find.text('الجودة'), findsOneWidget);
    expect(find.text('1080p · PD'), findsOneWidget);
    await tester.tap(find.text('الجودة'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p · MF'));
    await tester.pumpAndSettle();
    expect(chosen, '720p · MF');
  });
  testWidgets(
    'picture and speed tabs expose which one is active and offer a full tap target',
    (tester) async {
      await pump(tester);
      final tab = find.text('الصورة');
      expect(
        tester.getSemantics(tab).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      final speedTab = find.text('السرعة');
      final target = find
          .ancestor(of: speedTab, matching: find.byType(InkWell))
          .first;
      expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
      await tester.tap(speedTab);
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(tab).flagsCollection.isSelected,
        Tristate.isFalse,
      );
      expect(
        tester.getSemantics(speedTab).flagsCollection.isSelected,
        Tristate.isTrue,
      );
    },
  );

  testWidgets(
    'screen reader distinguishes the current and available playback speeds',
    (tester) async {
      await pump(tester);
      await tester.tap(find.text('السرعة'));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.text('1x')).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(
        tester.getSemantics(find.text('2x')).flagsCollection.isSelected,
        Tristate.isFalse,
      );
    },
  );

  testWidgets(
    'quality and size rows expose the current option and accessible return action',
    (tester) async {
      await pump(
        tester,
        anime4k: false,
        resize: true,
        speed: false,
        quality: [
          PlayerPanelChoice(
            label: 'PD',
            sectionLabel: '1080p',
            selected: true,
            onTap: () {},
          ),
          PlayerPanelChoice(
            label: 'MF',
            sectionLabel: '720p',
            selected: false,
            onTap: () {},
          ),
        ],
      );
      await tester.tap(find.text('الجودة'));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.text('PD')).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(
        tester.getSemantics(find.text('MF')).flagsCollection.isSelected,
        Tristate.isFalse,
      );
      final back = find.bySemanticsLabel('رجوع إلى إعدادات المشغّل');
      expect(back, findsOneWidget);
      expect(tester.getSize(back).height, greaterThanOrEqualTo(48));
      await tester.tap(back);
      await tester.pumpAndSettle();
      await tester.tap(find.text('الحجم'));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.text('Fit')).flagsCollection.isSelected,
        Tristate.isTrue,
      );
    },
  );

  testWidgets(
    'Arabic size disclosure points left rather than being mirrored twice',
    (tester) async {
      await pump(tester, anime4k: false, resize: true, speed: false);
      final glyph = find.byIcon(Icons.chevron_left_rounded);
      final ink = find
          .ancestor(of: find.text('الحجم'), matching: find.byType(InkWell))
          .first;
      expect(tester.getCenter(glyph).dx, lessThan(tester.getCenter(ink).dx));
      final icon = tester.widget<Icon>(glyph);
      final direction =
          icon.textDirection ?? Directionality.of(tester.element(glyph));
      expect(
        icon.icon!.matchTextDirection && direction == TextDirection.rtl,
        isFalse,
      );
    },
  );
}
