part of 'characters_search_bar_test.dart';

const _characterEditorStock = bool.fromEnvironment('CHARACTER_EDITOR_CHROME_STOCK');
const _characterEditorFont = 'CharacterEditorWorkReadex';
const _characterEditorFrame = ValueKey('character-editor-work-frame');

// Image placeholders also show the name. Match the actual unique card,
// not its two intentional text labels.
Finder _characterEditorVisibleCard(String name) => find
    .byWidgetPredicate((w) => w is CharacterPosterCard && w.character.name == name)
    .hitTestable();

AnimeWitcherCharacterPage _characterEditorPage(String prefix, int count) =>
    AnimeWitcherCharacterPage(
      items: [
        for (var i = 0; i < count; i++)
          AnimeWitcherCharacterHit(id: '$prefix-$i', name: '$prefix $i'),
      ],
      page: 0,
      hasMore: false,
    );

class _CharacterEditorFixture {
  _CharacterEditorFixture(this.arabic);
  final bool arabic;
  final storage = MemoryStorageService();
  late final source = _SlowCharacterSearch(storage);
  late final appearance = ValueNotifier<(Locale, Brightness)>((
    Locale(arabic ? 'ar' : 'en'),
    arabic ? Brightness.dark : Brightness.light,
  ));
  final hashes = <String>[];
  final geometry = <String>[];

  Finder get field => find.byType(TextField);
  Finder get editable => find.byType(EditableText);
  Finder get bar => find.ancestor(
    of: field,
    matching: find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_CharacterSearchBar',
    ),
  );
  Finder get chrome => find.ancestor(
    of: field,
    matching: find.byWidgetPredicate(
      (w) => w is ValueListenableBuilder<TextEditingValue> ||
          w.runtimeType.toString() == '_CharacterEditorChrome',
    ),
  );
  Finder get spinner => find.descendant(
    of: bar,
    matching: find.byType(CircularProgressIndicator),
  );
  bool get english => appearance.value.$1.languageCode == 'en';
  String get clearLabel => english ? 'Clear' : 'مسح';
  String get hint => english ? 'Search characters' : 'من الذي ترغب بالبحث عنه؟';
  String get retryLabel => english ? 'Retry' : 'إعادة المحاولة';
  TextDirection get fallback =>
      english ? TextDirection.ltr : TextDirection.rtl;
  TextField config(WidgetTester t) => t.widget<TextField>(field);

  Future<void> frames(WidgetTester t, [int count = 4]) async {
    for (var i = 0; i < count; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> mount(WidgetTester t) async {
    final platform = arabic ? TargetPlatform.iOS : TargetPlatform.linux;
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousHighlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = platform;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = arabic
        ? const Size(420, 850)
        : const Size(980, 720);
    addTearDown(() {
      appearance.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = previousPlatform;
      FocusManager.instance.highlightStrategy = previousHighlight;
    });
    source.pendingBrowse = Completer<AnimeWitcherCharacterPage>();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          animeWitcherAccountControllerProvider.overrideWith(_SignedOutAccount.new),
          animeWitcherAccountServiceProvider.overrideWithValue(
            _FavoriteFixture(storage)..ownerActive = false,
          ),
          extensionManagerProvider.overrideWithValue([source]),
          activeProviderProvider.overrideWithValue(source),
        ],
        child: ValueListenableBuilder<(Locale, Brightness)>(
          valueListenable: appearance,
          builder: (_, value, _) => MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: value.$1,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              brightness: value.$2,
              platform: platform,
              fontFamily: _characterEditorFont,
              colorScheme: ColorScheme.fromSeed(
                seedColor: Colors.teal,
                brightness: value.$2,
              ),
            ),
            builder: (context, child) => RepaintBoundary(
              key: _characterEditorFrame,
              child: child!,
            ),
            home: const CharactersScreen(),
          ),
        ),
      ),
    );
    await frames(t);
    expect(source.catalogPages, [0]);
    source.pendingBrowse!.complete(_characterEditorPage('Browse', 12));
    await t.pumpAndSettle();
    expect(_characterEditorVisibleCard('Browse 0'), findsOneWidget);
    expect(config(t).decoration!.hintText, hint);
    expect(config(t).textDirection, fallback);
    await t.tap(field);
    await t.showKeyboard(field);
    await t.pumpAndSettle();
    expect(config(t).focusNode!.hasPrimaryFocus, isTrue);
  }

  Future<void> capture(WidgetTester t) async {
    final rect = t.getRect(field);
    geometry.add([
      rect.left.toStringAsFixed(4), rect.top.toStringAsFixed(4),
      rect.width.toStringAsFixed(4), rect.height.toStringAsFixed(4),
      config(t).textDirection!.name,
      config(t).focusNode!.hasPrimaryFocus,
    ].join(':'));
    final boundary = t.renderObject<RenderRepaintBoundary>(
      find.byKey(_characterEditorFrame),
    );
    hashes.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        )).toString();
      } finally {
        image.dispose();
      }
    }))!);
  }
}

void _registerCharacterEditorWork() {
  setUpAll(() async {
    final readex = FontLoader(_characterEditorFont);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  for (final arabic in [true, false]) {
    testWidgets('actual editor direction, IME, debounce and results arabic=$arabic', (t) async {
      final f = _CharacterEditorFixture(arabic);
      await f.mount(t);
      final controller = f.config(t).controller!;
      final focus = f.config(t).focusNode!;
      final fieldElement = t.element(f.field);
      final editingState = t.state(f.editable);
      final chromeElement = t.element(f.chrome);
      final firstCard = find.byKey(const ValueKey('catalog-Browse-0'));
      final cardElement = t.element(firstCard);
      final card = t.widget<CharacterPosterCard>(firstCard);
      final fieldBounds = t.getRect(f.field);
      expect(f.config(t).textInputAction, TextInputAction.search);
      expect(controller.text, isEmpty);
      expect(find.byTooltip(f.clearLabel), findsNothing);
      await f.capture(t);

      void retained() {
        expect(f.config(t).controller, same(controller));
        expect(f.config(t).focusNode, same(focus));
        expect(t.element(f.field), same(fieldElement));
        expect(t.state(f.editable), same(editingState));
        expect(t.element(f.chrome), same(chromeElement));
      }

      // Use genuine native editing updates. We count outer configuration
      // replacement, not EditableText's necessary text/caret/IME painting.
      Future<int> input(
        String text, {
        int? selection,
        bool composing = false,
        bool fixedBounds = true,
      }) async {
        final old = f.config(t);
        final value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: selection ?? text.length),
          composing: composing
              ? TextRange(start: 0, end: text.length)
              : TextRange.empty,
        );
        t.testTextInput.updateEditingValue(value);
        await t.pump(const Duration(milliseconds: 16));
        expect(controller.value, value);
        expect(focus.hasPrimaryFocus, isTrue);
        retained();
        if (fixedBounds) expect(t.getRect(f.field), fieldBounds);
        return identical(old, f.config(t)) ? 0 : 1;
      }

      final first = arabic ? 'ع' : 'A';
      final extra = arabic ? 'ر' : 'b';
      expect(await input(first), 1); // Empty -> nonempty clear action.
      expect(f.config(t).textDirection, f.fallback);
      expect(find.byTooltip(f.clearLabel).hitTestable(), findsOneWidget);
      await f.capture(t);

      var typing = 0;
      var typingBuilds = 0;
      var ime = 0;
      var imeBuilds = 0;
      var measuredBuilds = 0;
      final previousHook = debugOnRebuildDirtyWidget;
      try {
        debugOnRebuildDirtyWidget = (element, once) {
          previousHook?.call(element, once);
          if (identical(element, chromeElement)) measuredBuilds++;
        };
        for (var i = 1; i <= 20; i++) {
          typing += await input('$first${List.filled(i, extra).join()}');
          expect(f.config(t).textDirection, f.fallback);
          expect(find.byTooltip(f.clearLabel).hitTestable(), findsOneWidget);
          if (i % 5 == 0) await f.capture(t);
        }
        typingBuilds = measuredBuilds;
        measuredBuilds = 0;
        final draft = controller.text;
        for (var i = 1; i <= 8; i++) {
          ime += await input(draft, selection: i * 2, composing: true);
          if (i % 4 == 0) await f.capture(t);
        }
        imeBuilds = measuredBuilds;
      } finally {
        debugOnRebuildDirtyWidget = previousHook;
      }
      expect(typing, _characterEditorStock ? 20 : 0);
      expect(typingBuilds, _characterEditorStock ? 20 : 0);
      expect(ime, _characterEditorStock ? 8 : 0);
      expect(imeBuilds, _characterEditorStock ? 8 : 0);
      expect(f.source.catalogPages, [0]);
      expect(f.source.queries, isEmpty);
      expect(t.element(firstCard), same(cardElement));
      expect(t.widget<CharacterPosterCard>(firstCard), same(card));
      debugPrint('C49_CHARACTER_EDITOR_WORK arabic=$arabic typing=$typing typingBuilds=$typingBuilds ime=$ime imeBuilds=$imeBuilds');

      // Direction changes still produce a new native-field configuration.
      expect(await input(arabic ? 'Japanese title' : 'عنوان عربي'), 1);
      expect(f.config(t).textDirection, arabic ? TextDirection.ltr : TextDirection.rtl);
      await f.capture(t);
      expect(await input('٨١'), 1);
      expect(f.config(t).textDirection, f.fallback);
      await f.capture(t);
      expect(await input('12ع English'), _characterEditorStock || !arabic ? 1 : 0);
      expect(f.config(t).textDirection, TextDirection.rtl);
      await f.capture(t);
      expect(await input('12A عربي'), 1);
      expect(f.config(t).textDirection, TextDirection.ltr);
      await f.capture(t);
      expect(await input('٨١'), _characterEditorStock || arabic ? 1 : 0);
      expect(f.config(t).textDirection, f.fallback);
      await f.capture(t);

      // A neutral draft survives live app language and theme changes. The
      // original locale fallback, localized clear action and real editor
      // identities must all survive; no accidental debounced request yet.
      final beforeLocale = f.config(t);
      f.appearance.value = (
        Locale(arabic ? 'en' : 'ar'),
        arabic ? Brightness.light : Brightness.dark,
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 220));
      retained();
      expect(f.config(t), isNot(same(beforeLocale)));
      expect(f.config(t).textDirection, f.fallback);
      expect(f.config(t).decoration!.hintText, f.hint);
      expect(Theme.of(t.element(f.field)).brightness, f.appearance.value.$2);
      expect(controller.text, '٨١');
      expect(focus.hasPrimaryFocus, isTrue);
      expect(find.byTooltip(f.clearLabel).hitTestable(), findsOneWidget);
      expect(f.source.queries, isEmpty);
      await f.capture(t);

      // The ordinary 350ms debounce and trimmed query are authoritative.
      const firstQuery = 'Moon hero';
      await input('  $firstQuery  ', fixedBounds: false);
      await t.pump(const Duration(milliseconds: 330));
      expect(f.source.queries, isEmpty);
      await t.pump(const Duration(milliseconds: 20));
      await f.frames(t);
      expect(f.source.queries, [firstQuery]);
      expect(f.spinner, findsOneWidget);
      expect(find.byTooltip(f.clearLabel), findsNothing);
      expect(_characterEditorVisibleCard('Browse 0'), findsOneWidget);
      retained();
      await f.capture(t);

      await t.testTextInput.receiveAction(TextInputAction.search);
      await f.frames(t);
      expect(f.source.queries, [firstQuery]); // Join the pending query.
      await t.showKeyboard(f.field);
      await f.frames(t);
      const secondQuery = 'رحلة جديدة';
      await input(secondQuery, fixedBounds: false);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await f.frames(t);
      expect(f.source.queries, [firstQuery, secondQuery]);
      expect(f.spinner, findsOneWidget);
      f.source.pending[1].complete(_characterEditorPage('Empty', 0));
      await t.pumpAndSettle();
      expect(find.text(f.english ? 'No results' : 'لا توجد نتائج'), findsOneWidget);
      expect(f.spinner, findsNothing);
      retained();
      await f.capture(t);

      f.source.pending[0].complete(_characterEditorPage('Retired', 1));
      await t.pumpAndSettle();
      expect(find.text('Retired 0'), findsNothing);
      expect(find.text(f.english ? 'No results' : 'لا توجد نتائج'), findsOneWidget);
      await f.capture(t);

      // A settled empty/failed query still permits the exact explicit retry.
      await t.showKeyboard(f.field);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await f.frames(t);
      expect(f.source.queries, [firstQuery, secondQuery, secondQuery]);
      expect(f.spinner, findsOneWidget);
      f.source.pending[2].completeError(StateError('fixture offline'));
      await t.pumpAndSettle();
      expect(find.text(f.english ? 'Could not load characters' : 'تعذر تحميل الشخصيات'), findsOneWidget);
      expect(f.spinner, findsNothing);
      await f.capture(t);
      final retry = find.text(f.retryLabel);
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry.hitTestable());
      await f.frames(t);
      expect(f.source.queries, [firstQuery, secondQuery, secondQuery, secondQuery]);
      expect(f.spinner, findsOneWidget);
      f.source.pending[3].complete(_characterEditorPage('Accepted', 8));
      await t.pumpAndSettle();
      expect(_characterEditorVisibleCard('Accepted 0'), findsOneWidget);
      expect(find.text('Retired 0'), findsNothing);
      expect(f.spinner, findsNothing);
      retained();
      await f.capture(t);

      // Clear continues to reset browsing and return real input focus to
      // the very same controller. Avoid capturing unrelated random catalog
      // skeleton geometry: this normal refresh resolves immediately.
      f.source.pendingBrowse = Completer<AnimeWitcherCharacterPage>()
        ..complete(_characterEditorPage('Browse', 12));
      await t.tap(find.byTooltip(f.clearLabel).hitTestable());
      await t.pumpAndSettle();
      expect(controller.text, isEmpty);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(f.config(t).textDirection, f.fallback);
      expect(find.byTooltip(f.clearLabel), findsNothing);
      expect(_characterEditorVisibleCard('Browse 0'), findsOneWidget);
      expect(find.text('Accepted 0'), findsNothing);
      expect(f.source.catalogPages, [0, 0]);
      expect(f.source.queries, [firstQuery, secondQuery, secondQuery, secondQuery]);
      retained();
      await f.capture(t);
      expect(t.takeException(), isNull);
      expect(f.hashes.toSet().length, greaterThan(10));
      print('C49_CHARACTER_EDITOR_FRAMES arabic=$arabic geometry=${f.geometry.join('|')} frames=${f.hashes.join(',')}');
      await t.pumpWidget(const SizedBox.shrink());
      await f.frames(t);
      expect(t.takeException(), isNull);
    });
  }
}
