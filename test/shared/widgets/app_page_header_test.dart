import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/rendering.dart'
    show RenderParagraph, debugOnProfilePaint;
import 'package:flutter_test/flutter_test.dart';

void main() {
  const delegates = GlobalMaterialLocalizations.delegates;

  Widget app({
    required Locale locale,
    required String title,
    List<Widget> actions = const <Widget>[],
  }) {
    return MaterialApp(
      locale: locale,
      supportedLocales: const <Locale>[Locale('en'), Locale('ar')],
      localizationsDelegates: delegates,
      home: Scaffold(
        appBar: AppPageAppBar(title: title, actions: actions),
        body: const SizedBox.expand(),
      ),
    );
  }

  Future<void> expectTitlePhysicallyCentered(
    WidgetTester tester,
    Locale locale,
    String title, {
    List<Widget> actions = const <Widget>[],
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      app(locale: locale, title: title, actions: actions),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getCenter(find.text(title)).dx,
      closeTo(200, 1),
    );
  }

  testWidgets('artwork Back ink repaints the icon without its scaffold', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: delegates,
        home: Builder(
          builder: (context) => Scaffold(
            appBar: buildDesktopArtworkBackBar(context),
            body: const SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final back = find.byType(AppBackButton);
    final rect = tester.getRect(back);
    expect(rect.left, AppBackButton.artworkInset);
    expect(rect.size, const Size.square(AppBackButton.defaultSize));
    final scaffold = tester.renderObject(find.byType(Scaffold));
    final icon = tester.renderObject(
      find.byIcon(Icons.arrow_back_ios_new_rounded),
    );
    final gesture = await tester.startGesture(rect.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    final paints = <RenderObject>[];
    final previous = debugOnProfilePaint;
    try {
      debugOnProfilePaint = paints.add;
      await tester.pump(const Duration(milliseconds: 16));
    } finally {
      debugOnProfilePaint = previous;
      await gesture.cancel();
      await tester.pumpAndSettle();
    }
    expect(paints, contains(icon));
    expect(paints, isNot(contains(scaffold)));
  });

  testWidgets('centers the page title on the physical screen in English', (
    tester,
  ) async {
    await expectTitlePhysicallyCentered(
      tester,
      const Locale('en'),
      'Coming soon',
    );
  });

  testWidgets('centers the page title on the physical screen in Arabic', (
    tester,
  ) async {
    await expectTitlePhysicallyCentered(
      tester,
      const Locale('ar'),
      'القادم قريبًا',
    );
  });

  testWidgets('back stays on the physical left in Arabic', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      app(
        locale: const Locale('ar'),
        title: 'المواسم',
      ),
    );
    await tester.pumpAndSettle();

    final backCenter = tester.getCenter(find.byType(AppBackButton));
    expect(backCenter.dx, lessThan(80));
  });

  testWidgets('trailing actions do not move the title off center', (
    tester,
  ) async {
    await expectTitlePhysicallyCentered(
      tester,
      const Locale('ar'),
      'الردود',
      actions: const <Widget>[
        SizedBox(
          key: ValueKey<String>('header-action'),
          width: 56,
          child: Icon(Icons.sort_rounded),
        ),
      ],
    );
  });

  testWidgets('long title stays on one line clear of header controls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const title =
        'A very long page title that must not cover navigation controls';
    await tester.pumpWidget(
      app(
        locale: const Locale('en'),
        title: title,
        actions: const <Widget>[
          SizedBox(
            key: ValueKey<String>('header-action'),
            width: 56,
            child: Icon(Icons.sort_rounded),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final titleWidget = tester.widget<Text>(find.text(title));
    expect(titleWidget.maxLines, 1);
    expect(titleWidget.overflow, TextOverflow.ellipsis);

    final titleRect = tester.getRect(find.text(title));
    final backRect = tester.getRect(find.byType(AppBackButton));
    final actionRect = tester.getRect(
      find.byKey(const ValueKey<String>('header-action')),
    );
    expect(titleRect.left, greaterThanOrEqualTo(backRect.right));
    expect(titleRect.right, lessThanOrEqualTo(actionRect.left));
  });

  testWidgets('matches the title typography of the old standard AppBar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const title = 'Favorites';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            title: const Text(
              title,
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final standard = tester
        .renderObject<RenderParagraph>(find.text(title))
        .text
        .style!;

    await tester.pumpWidget(
      app(locale: const Locale('en'), title: title),
    );
    await tester.pumpAndSettle();
    final progressive = tester
        .renderObject<RenderParagraph>(find.text(title))
        .text
        .style!;

    expect(progressive.fontSize, standard.fontSize);
    expect(progressive.fontFamily, standard.fontFamily);
    expect(progressive.fontWeight, standard.fontWeight);
    expect(progressive.color, standard.color);
  });

  testWidgets('accepts progressive blur calibration with bounded fallback bands', (
    tester,
  ) async {
    Object? widget;
    try {
      widget = Function.apply(
        AppProgressiveHeaderBackdrop.new,
        const <Object?>[],
        const <Symbol, Object?>{
          #maxSigma: 12.0,
          #falloff: 1.2,
        },
      );
    } catch (_) {
      widget = null;
    }

    expect(widget, isA<AppProgressiveHeaderBackdrop>());

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 100,
            child: widget! as Widget,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(BackdropFilter).evaluate().length, lessThanOrEqualTo(4));
  });

  for (final (brightness, titleColor, tint) in [
    (Brightness.light, Colors.white, Colors.black),
    (Brightness.dark, Colors.black, Colors.white),
  ]) {
    testWidgets('tints opposite the title even in a $brightness theme', (
      tester,
    ) async {
      const title = 'القادم قريبًا';
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: brightness,
            appBarTheme: AppBarThemeData(foregroundColor: titleColor),
          ),
          home: const Scaffold(appBar: AppPageAppBar(title: title)),
        ),
      );
      await tester.pumpAndSettle();
      final titleStyle = tester
          .renderObject<RenderParagraph>(find.text(title))
          .text
          .style!;
      expect(titleStyle.color, titleColor);
      final gradient = headerGradient(tester);
      expect(
        gradient.colors.map((color) => color.withValues(alpha: 1)),
        everyElement(tint),
      );
      expect(gradient.colors.first.a, greaterThan(0.75));
      expect(gradient.colors[1].a, greaterThan(0.65));
      expect(gradient.colors.last.a, 0);
      final alpha = gradient.colors.map((color) => color.a).toList();
      final firstDrop = alpha[0] - alpha[1];
      final edgeDrop = alpha[alpha.length - 2] - alpha.last;
      expect(firstDrop, closeTo(0, 0.001));
      expect(edgeDrop, lessThan(0.015));
      for (var i = 1; i < alpha.length; i++) {
        expect(alpha[i], lessThanOrEqualTo(alpha[i - 1]));
        expect(alpha[i - 1] - alpha[i], lessThan(0.09));
      }
      expect(gradient.stops!.first, 0);
      expect(gradient.stops!.last, 1);
      expect(gradient.begin, Alignment.topCenter);
      expect(gradient.end, Alignment.bottomCenter);
    });
  }

  testWidgets('untitled headers use the theme foreground for the tint', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const Scaffold(
          body: SizedBox(height: 100, child: AppProgressiveHeaderBackdrop()),
        ),
      ),
    );
    expect(
      headerGradient(tester).colors.first.withValues(alpha: 1),
      Colors.black,
    );
  });

  testWidgets('fallback blur bands never overlap or reach the content edge', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      app(
        locale: const Locale('en'),
        title: 'Settings',
      ),
    );
    await tester.pumpAndSettle();

    final backdrop = find.byType(AppProgressiveHeaderBackdrop);
    expect(backdrop, findsOneWidget);

    final bands = find.descendant(
      of: backdrop,
      matching: find.byType(BackdropFilter),
    );
    expect(bands, findsNWidgets(4));
    final bounds = tester.getRect(backdrop);
    final rects = [
      for (var i = 0; i < 4; i++) tester.getRect(bands.at(i)),
    ];
    expect(rects.first.top, closeTo(bounds.top, 0.01));
    for (var i = 1; i < rects.length; i++) {
      expect(rects[i - 1].bottom, closeTo(rects[i].top, 0.01));
    }
    expect(rects.last.bottom, lessThan(bounds.bottom));
    expect(headerGradient(tester).colors.last.a, 0);
  });
}

LinearGradient headerGradient(WidgetTester tester) {
  final gradients = find.descendant(
    of: find.byType(AppProgressiveHeaderBackdrop),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).gradient is LinearGradient,
    ),
  );
  expect(gradients, findsOneWidget);

  final box = tester.widget<DecoratedBox>(gradients);
  return (box.decoration as BoxDecoration).gradient! as LinearGradient;
}
