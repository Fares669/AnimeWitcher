import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _NoCatalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

const _title = 'شريط المواسم';

Future<void> _open(WidgetTester t, double width, double scale) async {
  t.view.physicalSize = Size(width, 960);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        extensionManagerProvider.overrideWith(_NoCatalogs.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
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
                  SettingsSection.general,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await Scrollable.ensureVisible(t.element(find.text(_title)), alignment: .5);
  await t.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets('F10K-018 season style does not break an Arabic title mid-word', (
    t,
  ) async {
    await _open(t, 248, 1.4);
    final title = t.renderObject<RenderParagraph>(find.text(_title));
    final value = t.renderObject<RenderParagraph>(
      find.text(SeasonsBarStyle.cards.label()),
    );
    final lines = title
        .getBoxesForSelection(
          const TextSelection(baseOffset: 5, extentOffset: _title.length),
        )
        .map((box) => box.top.round())
        .toSet();
    expect(
      lines,
      hasLength(1),
      reason:
          'One Arabic word splits into ${lines.length} lines within '
          '${title.size.width}dp at 248dp / 140% text.',
    );
    expect(value.didExceedMaxLines, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('F10K-019 wide Settings retains a connected current-value pill', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    try {
      await _open(t, 640, 1);
      final tile = find.widgetWithText(ListTile, _title);
      final path = find.descendant(
        of: tile,
        matching: find.text(SeasonsBarStyle.cards.label()),
      );
      final value = t.renderObject<RenderParagraph>(path);
      expect(value.didExceedMaxLines, isFalse);
      expect(t.widget<ListTile>(tile).subtitle, isNull);
      expect(
        t.getCenter(path).dx,
        lessThan(t.getCenter(find.text(_title)).dx),
        reason: 'The current value stays on the trailing side in RTL.',
      );
      final node = t.getSemantics(tile).getSemanticsData();
      expect(node.label, contains(_title));
      expect(node.label, contains(SeasonsBarStyle.cards.label()));
      expect(node.hasAction(SemanticsAction.tap), isTrue);
      expect(t.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
