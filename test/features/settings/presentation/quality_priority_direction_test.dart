import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart'
    show SeasonsBarStyle, SeasonsBarStyleNotifier, seasonsBarStyleProvider;
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _priority = ['720p', '2160p', '1080p', '480p', '360p', 'متعدد'];
final _rawSummary = _priority.join(' ← ');
final _row = find.byKey(const ValueKey<String>('settings-quality-priority'));
final _summary = find.descendant(
  of: _row,
  matching: find.textContaining('720p'),
);

class _Preferences extends GeneralSettingsNotifier {
  final submitted = <List<String>>[];

  @override
  GeneralSettings build() => const GeneralSettings(
    autoSelectStreamSource: true,
    streamQualityPriority: _priority,
  );

  @override
  Future<void> setStreamQualityPriority(List<String> value) async {
    submitted.add(List.of(value));
  }
}

class _NoCatalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

class _Theme extends AppThemeStyleNotifier {
  @override
  AppThemeStyle build() => AppThemeStyle.dark;
}

class _Seasons extends SeasonsBarStyleNotifier {
  @override
  SeasonsBarStyle build() => SeasonsBarStyle.cards;
}

class _Layout extends AppLayoutStyleNotifier {
  @override
  AppLayoutStyle build() => AppLayoutStyle.dock;
}

Future<_Preferences> _mount(WidgetTester t, TextDirection direction) async {
  t.view.physicalSize = const Size(1000, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final prefs = _Preferences();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWith(
          (_) => throw StateError('The fixture must not open real storage.'),
        ),
        extensionManagerProvider.overrideWith(_NoCatalogs.new),
        generalSettingsProvider.overrideWith(() => prefs),
        appThemeStyleProvider.overrideWith(_Theme.new),
        seasonsBarStyleProvider.overrideWith(_Seasons.new),
        appLayoutStyleProvider.overrideWith(_Layout.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: Directionality(
              textDirection: direction,
              child: ListView(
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
    ),
  );
  await t.pumpAndSettle();
  await t.ensureVisible(_row);
  await t.pumpAndSettle();
  expect(_summary.hitTestable(), findsOneWidget);
  expect(t.takeException(), isNull);
  return prefs;
}

RenderParagraph _paragraph(WidgetTester t) => t.renderObject<RenderParagraph>(
  find.descendant(of: _summary, matching: find.byType(RichText)),
);

Rect _tokenBox(WidgetTester t, String label) {
  final text = t.widget<Text>(_summary).data!;
  final index = text.indexOf(label);
  expect(index, greaterThanOrEqualTo(0));
  return _textBox(t, index, index + label.length);
}

Rect _textBox(WidgetTester t, int start, int end) {
  final boxes = _paragraph(
    t,
  ).getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: end));
  expect(boxes, hasLength(1), reason: 'Test summary fits on one line.');
  return boxes.single.toRect();
}

List<double> _centers(WidgetTester t) =>
    _priority.map((label) => _tokenBox(t, label).center.dx).toList();

void main() {
  testWidgets(
    'F10K-042 saved quality priority reads from highest on the right in RTL',
    (t) async {
      final prefs = await _mount(t, TextDirection.rtl);
      final order = _centers(t);
      debugPrint('F10K-042 logical-order centers: $order');
      expect(_paragraph(t).didExceedMaxLines, isFalse);
      for (var i = 1; i < order.length; i++) {
        expect(
          order[i - 1],
          greaterThan(order[i]),
          reason: 'Intended right-to-left items $_priority painted at $order.',
        );
      }
      final text = t.widget<Text>(_summary).data!;
      final start = text.indexOf(_priority.first);
      expect(
        _textBox(t, start, start + 1).center.dx,
        lessThan(_textBox(t, start + 3, start + 4).center.dx),
        reason: 'The token 720p itself stays left-to-right.',
      );
      expect(t.getSemantics(_summary).label, contains(_rawSummary));
      expect(prefs.submitted, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'F10K-043 priority editor keeps the stored order without saving on open',
    (t) async {
      final prefs = await _mount(t, TextDirection.ltr);
      final order = _centers(t);
      expect(order.first, lessThan(order[1]));
      expect(t.getSemantics(_summary).label, contains(_rawSummary));
      await t.tap(_row.hitTestable());
      await t.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      Finder label(String value) =>
          find.descendant(of: dialog, matching: find.text(value));
      expect(dialog, findsOneWidget);
      expect(
        t.getTopLeft(label(_priority.first)).dy,
        lessThan(t.getTopLeft(label(_priority[1])).dy),
      );
      expect(prefs.submitted, isEmpty);
      await t.tap(label('إلغاء').hitTestable());
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(prefs.submitted, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
}
