import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/home_section_preferences.dart';
import 'package:animewitcher/features/home/presentation/home_sections_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'settings_navigation.dart';

// Offline catalog configuration including sections with no rail content yet.
final _sections = [
  for (final (id, ar, en) in const [
    ('featured', 'مميز هذا الموسم', 'Featured this season'),
    ('continue_watching', 'أكمل المشاهدة', 'Continue watching'),
    (upcomingEpisodesHomeSectionId, 'حلقاتك القادمة', 'Your upcoming episodes'),
    ('recent', 'حلقات جديدة', 'New episodes'),
    (
      'latest_episodes:anime3rb',
      'أحدث الحلقات (أنمي عرب)',
      'Latest episodes (Anime3rb)',
    ),
    (
      'latest_episodes:witanime',
      'أحدث الحلقات (ويت أنمي)',
      'Latest episodes (WitAnime)',
    ),
    ('manga_recent', 'فصول جديدة', 'New chapters'),
    ('recently_added', 'آخر الأعمال المضافة', 'Recently added'),
    ('most_viewed_anime', 'الأنميات الأكثر مشاهدة', 'Most watched anime'),
    ('most_viewed_manga', 'المانجا الأكثر مشاهدة', 'Most viewed manga'),
    (
      'most_watched_animation',
      'الأنيميشن الأكثر مشاهدة',
      'Most watched animation',
    ),
    ('popular_characters', 'الشخصيات الأكثر شعبية', 'Most popular characters'),
    ('news', 'آخر الأخبار', 'Latest news'),
  ])
    HomeSectionDescriptor(id: id, title: ar, englishTitle: en),
];

class _FixedCatalog extends ExtensionManager {
  _FixedCatalog(this.native);
  final AnimeWitcherNativeProvider native;

  @override
  List<AnimeWitcherProvider> build() => [native];
}

class _Storage extends MemoryStorageService {
  _Storage() {
    settings['active_provider_id'] = 'com.fares669.animewitcher.native';
  }

  bool failNextHomeWrite = false;
  int homeWrites = 0;

  @override
  Future<void> setString(String key, String? value) async {
    if (key == 'home_section_preferences') {
      homeWrites++;
      if (failNextHomeWrite) {
        failNextHomeWrite = false;
        throw StateError('test disk write failure');
      }
    }
    await super.setString(key, value);
  }
}

class _Fixture {
  final storage = _Storage();
  final capture = GlobalKey();
  int descriptorReads = 0;
  late final ProviderContainer container;
  HomeSectionPreferences get preferences =>
      container.read(homeSectionPreferencesProvider);

  Future<void> settings(
    WidgetTester t, {
    Size size = const Size(428, 926),
    Locale locale = const Locale('ar'),
    double textScale = 1,
    bool light = false,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      t.view.reset();
      debugDefaultTargetPlatformOverride = null;
    });
    storage.settings['app_theme_style'] = light ? 'light' : 'ocean';
    final dio = Dio();
    addTearDown(() => dio.close(force: true));
    container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        extensionManagerProvider.overrideWith(
          () => _FixedCatalog(
            AnimeWitcherNativeProvider(dio, SettingsRepository(storage)),
          ),
        ),
        homeSectionDescriptorsProvider.overrideWith((_) {
          descriptorReads++;
          return _sections;
        }),
      ],
    );
    addTearDown(container.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: capture,
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: light
                ? AppTheme.createLightTheme(null)
                : AppTheme.createPaletteTheme(AppTheme.oceanPalette),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: const SettingsScreen(),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await openSettingsSection(t, SettingsSection.home);
    await Scrollable.ensureVisible(t.element(_entry), alignment: .62);
    await t.pumpAndSettle();
  }

  Future<void> open(WidgetTester t) async {
    await t.tap(_entry.hitTestable());
    await t.pumpAndSettle();
  }

  Future<void> screenshot(WidgetTester t, String name) async {
    if (_captures.isEmpty) return;
    await t.runAsync(() async {
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final rendered = await boundary.toImage(pixelRatio: 2);
      final png = (await rendered.toByteData(format: ui.ImageByteFormat.png))!;
      rendered.dispose();
      await File('$_captures/$name.png').writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
        flush: true,
      );
    });
  }
}

const _localCaptures = String.fromEnvironment('AW_HOME_SETTINGS_CAPTURES');
final _captures = Platform.environment['AW_UPCOMING_SCREEN_DIR'] ?? _localCaptures;
final _entry = find.byKey(const ValueKey<String>('settings-customize-home'));
final _save = find.widgetWithText(FilledButton, 'حفظ');
final _cancel = find.widgetWithText(TextButton, 'إلغاء');
final _reorder = find.byType(ReorderableListView);
final _reorderScrollable = find.descendant(
  of: _reorder,
  matching: find.byType(Scrollable),
);

Finder _row(String id) => find.byKey(ValueKey('home-section-$id'));

Finder _switch(String id) =>
    find.descendant(of: _row(id), matching: find.byType(Switch));

bool _shown(WidgetTester t, String id) => t.widget<Switch>(_switch(id)).value;

Future<void> _reach(WidgetTester t, String id) async {
  if (_row(id).evaluate().isEmpty) {
    await t.dragUntilVisible(
      _row(id),
      _reorderScrollable,
      const Offset(0, -180),
    );
  }
  if (_switch(id).hitTestable().evaluate().isEmpty) {
    await t.ensureVisible(_row(id));
  }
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
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    if (_captures.isNotEmpty)
      await Directory(_captures).create(recursive: true);
  });

  testWidgets('General Settings saves the Arabic Home visibility and order', (
    t,
  ) async {
    final f = _Fixture();
    await f.settings(t);
    expect(f.descriptorReads, 0, reason: 'Settings does not eagerly load Home');
    await f.screenshot(t, 'home-settings-01-entry-ar');
    await f.open(t);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(f.descriptorReads, 1);
    expect(t.widget<FilledButton>(_save).onPressed, isNull);
    expect(Directionality.of(t.element(_reorder)), TextDirection.rtl);

    final continueGrip = find.byTooltip('ترتيب أكمل المشاهدة');
    await t.tap(continueGrip);
    await t.pumpAndSettle();
    await t.tap(find.text('نقل لأعلى'));
    await t.pumpAndSettle();
    expect(
      t.getTopLeft(_row('continue_watching')).dy,
      lessThan(t.getTopLeft(_row('featured')).dy),
    );
    await _reach(t, 'latest_episodes:witanime');
    await t.tap(_switch('latest_episodes:witanime'));
    await t.pumpAndSettle();
    expect(_shown(t, 'latest_episodes:anime3rb'), isTrue);
    expect(_shown(t, 'latest_episodes:witanime'), isFalse);
    expect(f.storage.homeWrites, 0);
    expect(f.preferences.order, isEmpty);
    await f.screenshot(t, 'home-settings-02-editor-ar');

    await _reach(t, 'news');
    await f.screenshot(t, 'home-settings-03-remaining-ar');
    await t.tap(_save);
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(f.storage.homeWrites, 1);
    expect(f.preferences.order.first, 'continue_watching');
    expect(f.preferences.hidden, {'latest_episodes:witanime'});
    expect(
      f.preferences
          .arrange(_sections, (section) => section.id)
          .map((section) => section.id),
      isNot(contains('latest_episodes:witanime')),
    );
    await f.open(t);
    expect(_shown(t, 'latest_episodes:witanime'), isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('Upcoming Episodes defaults on and supports hide and show', (
    t,
  ) async {
    final f = _Fixture();
    await f.settings(t);
    await f.open(t);
    await _reach(t, upcomingEpisodesHomeSectionId);
    expect(_shown(t, upcomingEpisodesHomeSectionId), isTrue);
    await f.screenshot(t, 'upcoming-episodes-settings-ar');
    await t.tap(_switch(upcomingEpisodesHomeSectionId));
    await t.pumpAndSettle();
    await t.tap(_save);
    await t.pumpAndSettle();
    expect(f.preferences.isHidden(upcomingEpisodesHomeSectionId), isTrue);
    await f.open(t);
    await _reach(t, upcomingEpisodesHomeSectionId);
    expect(_shown(t, upcomingEpisodesHomeSectionId), isFalse);
    await t.tap(_switch(upcomingEpisodesHomeSectionId));
    await t.pumpAndSettle();
    await t.tap(_save);
    await t.pumpAndSettle();
    expect(f.preferences.isHidden(upcomingEpisodesHomeSectionId), isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('cancel and failed writes preserve Home until explicit save', (
    t,
  ) async {
    final f = _Fixture();
    await f.settings(t);
    await f.open(t);
    await t.tap(_switch('featured'));
    await t.pumpAndSettle();
    await t.tap(_cancel);
    await t.pumpAndSettle();
    expect(f.storage.homeWrites, 0);
    expect(f.preferences.hidden, isEmpty);

    await f.open(t);
    expect(_shown(t, 'featured'), isTrue);
    await t.tap(_switch('featured'));
    await t.pumpAndSettle();
    f.storage.failNextHomeWrite = true;
    await t.tap(_save);
    await t.pumpAndSettle();
    expect(find.text('تعذّر الحفظ. جرّب مرة ثانية.'), findsOneWidget);
    expect(_shown(t, 'featured'), isFalse);
    expect(f.preferences.hidden, isEmpty);
    await t.tap(_save);
    await t.pumpAndSettle();
    expect(f.preferences.hidden, {'featured'});

    await f.open(t);
    await t.tap(find.text('إعادة الضبط للافتراضي'));
    await t.pumpAndSettle();
    expect(_shown(t, 'featured'), isTrue);
    expect(f.preferences.hidden, {'featured'});
    await t.tap(_save);
    await t.pumpAndSettle();
    expect(f.preferences.hidden, isEmpty);
    expect(f.preferences.order, isEmpty);
    expect(f.storage.homeWrites, 3);
    expect(t.takeException(), isNull);
  });

  testWidgets('English compact large text can reach and toggle the last row', (
    t,
  ) async {
    final f = _Fixture();
    await f.settings(
      t,
      size: const Size(580, 350),
      locale: const Locale('en'),
      textScale: 2.05,
      light: true,
    );
    await f.open(t);
    expect(Directionality.of(t.element(_reorder)), TextDirection.ltr);
    await _reach(t, 'news');
    final last = _switch('news');
    expect(last.hitTestable(), findsOneWidget);
    await t.tap(last);
    await t.pumpAndSettle();
    expect(_shown(t, 'news'), isFalse);
    expect(find.text('Save').hitTestable(), findsOneWidget);
    await f.screenshot(t, 'home-settings-04-compact-en');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(f.preferences.hidden, {'news'});
    expect(t.takeException(), isNull);
  });
}
