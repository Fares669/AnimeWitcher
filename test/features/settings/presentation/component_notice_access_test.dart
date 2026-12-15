import 'dart:async';

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _asset = 'assets/anime4k-preview/Anime4K-LICENSE.txt';
const _entry = ValueKey<String>('component-licenses-settings');
const _noticeCopy = 'نسخ الترخيص';
const _noticeClose = 'إغلاق';
const _copySuccess = 'تم نسخ نص الترخيص';
final _dialog = find.byKey(const ValueKey<String>('component-licenses-dialog'));

class _LocalBundle extends CachingAssetBundle {
  _LocalBundle(this.pending);

  final Completer<String>? pending;
  final document = [
    'Fixture component notice',
    '',
    for (var i = 0; i < 50; i++)
      'Fixture line $i, with enough text to scroll without loading any file.',
  ].join('\n');

  @override
  Future<ByteData> load(String key) => rootBundle.load(key);

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    if (key == _asset) return await pending?.future ?? document;
    return rootBundle.loadString(key, cache: cache);
  }
}

Future<(_LocalBundle, List<String>)> _open(
  WidgetTester tester, {
  Size size = const Size(393, 740),
  double scale = 1,
  Completer<String>? pending,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  final bundle = _LocalBundle(pending);
  final copied = <String>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      copied.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appVersionProvider.overrideWith((_) async => 'fixture')],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createLightTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: DefaultAssetBundle(
          bundle: bundle,
          child: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: ListView(
                children: [
                  SettingsScreen.buildSection(
                    context,
                    ref,
                    SettingsSection.about,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(_entry));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(_entry));
  if (pending == null) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }
  expect(_dialog, findsOneWidget);
  return (bundle, copied);
}

Finder _action(String name) => find.descendant(
  of: _dialog,
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is IconButton && widget.tooltip == name ||
        widget is TextButton &&
            widget.child is Text &&
            (widget.child as Text).data == name,
  ),
);

Finder get _scroll => find
    .descendant(of: _dialog, matching: find.byType(SingleChildScrollView))
    .first;

ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: _scroll, matching: find.byType(Scrollable)).first,
    )
    .position;

bool _focusWithin(WidgetTester tester, Finder target) {
  final entry = tester.element(target);
  final focus = FocusManager.instance.primaryFocus?.context;
  if (focus == null) return false;
  var found = identical(entry, focus);
  focus.visitAncestorElements((element) {
    if (identical(element, entry)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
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
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets(
    'F10K-010 a short large-text notice leaves room to read and scroll',
    (tester) async {
      await _open(tester, size: const Size(360, 220), scale: 3.2);
      expect(
        tester.getSize(_scroll).height,
        greaterThanOrEqualTo(80),
        reason: 'Reserve a usable reading viewport instead of stacking enlarged footer controls.',
      );
      final position = _position(tester);
      final old = position.pixels;
      await tester.drag(_scroll, const Offset(0, -90));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(old));
      expect(_action(_noticeCopy).hitTestable(), findsOneWidget);
      expect(_action(_noticeClose).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('F10K-011 pending notice progress has its Arabic announcement', (
    tester,
  ) async {
    final pending = Completer<String>();
    final (bundle, _) = await _open(tester, pending: pending);
    final loading = AppLocalizations.of(tester.element(_dialog))!.loading;
    final progress = find.descendant(
      of: _dialog,
      matching: find.byType(CircularProgressIndicator),
    );
    expect(tester.getSemantics(progress).label, contains(loading));
    expect(_action(_noticeCopy), findsNothing);
    pending.complete(bundle.document);
    await tester.pumpAndSettle();
    expect(_action(_noticeCopy), findsOneWidget);
  });

  testWidgets(
    'F10K-012 copy acknowledgement is visible without jumping to the end',
    (tester) async {
      final (bundle, copied) = await _open(tester);
      final position = _position(tester);
      await tester.drag(_scroll, const Offset(0, -108));
      await tester.pumpAndSettle();
      final remembered = position.pixels;
      expect(remembered, greaterThan(0));
      expect(remembered, lessThan(position.maxScrollExtent));
      await tester.tap(_action(_noticeCopy));
      await tester.pumpAndSettle();
      expect(copied, [bundle.document]);
      expect(find.text(_copySuccess).hitTestable(), findsOneWidget);
      expect(position.pixels, closeTo(remembered, .001));
    },
  );

  testWidgets(
    'F10K-013 Tab and Enter still activate the normal notice controls',
    (tester) async {
      final (bundle, copied) = await _open(tester);
      final copy = _action(_noticeCopy);
      for (var i = 0; i < 6 && !_focusWithin(tester, copy); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(_focusWithin(tester, copy), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(copied, [bundle.document]);
      expect(_dialog, findsOneWidget);
    },
  );
}
