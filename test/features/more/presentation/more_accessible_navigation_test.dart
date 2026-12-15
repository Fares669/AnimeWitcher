import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/debug_shots.dart';
import '../../../support/test_fonts.dart';

const _shotBoundary = ValueKey<String>('more-accessibility-frame');

class _Account extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

Future<void> _pump(
  WidgetTester tester,
  Widget home, {
  Size size = const Size(320, 620),
  double scale = 2,
  double topInset = 0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = FakeViewPadding(top: topInset);
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        animeWitcherAccountControllerProvider.overrideWith(_Account.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createLightTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: RepaintBoundary(key: _shotBoundary, child: child!),
        ),
        home: AppSideMenuScope(open: () {}, child: home),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
    await TestFonts.loadFamily('MaterialIcons', [
      TestFonts.materialFont('MaterialIcons-Regular.otf'),
    ]);
  });
  testWidgets(
    '1053 More preserves the complete sign-in action text in big Arabic type',
    (t) async {
      const title = 'تسجيل الدخول أو إنشاء حساب';
      await _pump(t, const MoreScreen());
      final shots = debugShotDirectory();
      if (shots != null) {
        await t.runAsync(() async {
          final boundary = t.renderObject<RenderRepaintBoundary>(
            find.byKey(_shotBoundary),
          );
          final image = await boundary.toImage();
          try {
            final png = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            File('${shots.path}/more-light-ar-320x620-2x.png')
                .writeAsBytesSync(png.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
      final paragraph = t.renderObject<RenderParagraph>(find.text(title));
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(find.text(title).hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1054 More preserves the entire sync description at accessibility sizes',
    (t) async {
      const subtitle = 'مزامنة القوائم والحلقات المشاهدة وتقدم التشغيل';
      await _pump(t, const MoreScreen());
      expect(
        t.renderObject<RenderParagraph>(find.text(subtitle)).didExceedMaxLines,
        isFalse,
      );
    },
  );

  testWidgets('1055 More tiles are exposed as navigation buttons', (t) async {
    await _pump(t, const MoreScreen(), scale: 1);
    final node = t.getSemantics(find.text('القادم قريبًا'));
    expect(node.flagsCollection.isButton, isTrue);
    expect(node.getSemanticsData().hasAction(ui.SemanticsAction.tap), isTrue);
  });

  testWidgets('1056 desktop More group names become navigable headings', (
    t,
  ) async {
    await _pump(t, const MoreScreen(), size: const Size(1024, 768), scale: 1);
    expect(find.byType(MoreSidebarShell), findsOneWidget);
    expect(
      t.getSemantics(find.text('التصفح')).flagsCollection.isHeader,
      isTrue,
    );
  });

  testWidgets(
    '1057 a failed sidebar profile image falls back instead of throwing',
    (t) async {
      await _pump(
        t,
        const Scaffold(
          body: Center(
            child: SizedBox(
              width: 272,
              child: MoreSidebarHeader(
                name: 'قارئ',
                subtitle: 'مسجّل الدخول',
                photoUrl: 'https://avatars.invalid/missing.png',
              ),
            ),
          ),
        ),
        scale: 1,
      );
      await t.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byIcon(Icons.person_rounded), findsOneWidget);
    },
  );

  testWidgets(
    '1058 sidebar account title wraps instead of truncating large text',
    (t) async {
      const title = 'اسم حساب عربي طويل لا يختفي';
      await _pump(
        t,
        const Scaffold(
          body: Center(
            child: SizedBox(
              width: 272,
              child: MoreSidebarHeader(name: title, subtitle: 'مسجّل الدخول'),
            ),
          ),
        ),
      );
      expect(
        t.renderObject<RenderParagraph>(find.text(title)).didExceedMaxLines,
        isFalse,
      );
    },
  );
  testWidgets(
    '1063 conventional More toolbar does not crop 300 percent title glyphs',
    (t) async {
      await _pump(
        t,
        const MoreScreen(),
        size: const Size(600, 270),
        scale: 3,
        topInset: 24,
      );
      final title = find.text('المزيد');
      final text = t.renderObject<RenderParagraph>(title);
      final lines = text.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 6),
      );
      expect(lines, isNotEmpty);
      final titleY = t.getTopLeft(title).dy;
      final bar = t.getRect(find.byType(AppPageAppBar));
      expect(
        lines.map((box) => box.bottom + titleY),
        everyElement(lessThanOrEqualTo(bar.bottom)),
      );
      expect(
        lines.map((box) => box.top + titleY),
        everyElement(greaterThanOrEqualTo(24)),
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1064 large title growth keeps the first More action below toolbar and cutout',
    (t) async {
      await _pump(
        t,
        const MoreScreen(),
        size: const Size(600, 270),
        scale: 3,
        topInset: 24,
      );
      final title = find.text('تسجيل الدخول أو إنشاء حساب');
      final row = find.ancestor(of: title, matching: find.byType(InkWell));
      expect(row, findsOneWidget);
      expect(
        t.getRect(row).top,
        greaterThan(t.getRect(find.byType(AppPageAppBar)).bottom),
      );
      expect(title.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    '1065 default-sized toolbar keeps normal position and height after opting in',
    (t) async {
      await _pump(
        t,
        const MoreScreen(),
        size: const Size(390, 844),
        scale: 1,
        topInset: 24,
      );
      expect(
        t.getRect(find.byType(AppPageAppBar)).height,
        closeTo(kToolbarHeight + 24, 1),
      );
      expect(t.getRect(find.text('المزيد')).center.dx, closeTo(195, 1));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    '1066 one compact menu action leaves room for the full Arabic toolbar title',
    (t) async {
      await _pump(t, const MoreScreen());
      final title = find.text('المزيد');
      final menu = find.byKey(const ValueKey<String>('app-side-menu-button'));
      expect(menu.hitTestable(), findsOneWidget);
      expect(t.renderObject<RenderParagraph>(title).didExceedMaxLines, isFalse);
      expect(t.getRect(title).right, lessThan(t.getRect(menu).left));
      expect(t.getRect(title).center.dx, closeTo(160, 1));
    },
  );
}
