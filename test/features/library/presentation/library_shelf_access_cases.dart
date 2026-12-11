part of 'library_filter_save_test.dart';

// Only local controller snapshots reach the account form. Unimplemented
// service operations fail the test; neither service has a network backend.
class _NoWitanime extends Fake
    with ChangeNotifier
    implements WitanimeAccountService {
  @override
  Never? get profile => null;
}

class _NoAnime3rb extends Fake
    with ChangeNotifier
    implements Anime3rbAccountService {
  @override
  Never? get profile => null;
}

class _GateAccount extends _Guest {
  void publish({required bool signedIn}) {
    state = AsyncData(
      AnimeWitcherAccountSnapshot(
        profile: signedIn
            ? const AnimeWitcherProfile(
                documentId: 'local-fixture',
                uid: 'local-fixture',
                signInMethod: AnimeWitcherSignInMethod.email,
                userName: 'قارئ محلي',
                email: 'fixture@example.invalid',
              )
            : null,
      ),
    );
  }
}

void _shelfAccessCases() {
  group('Library account handoff', () {
    final signIn = find.widgetWithText(FilledButton, 'تسجيل الدخول');
    final account = find.byType(AnimeWitcherAccountScreen);
    final gate = find.text('سجل الدخول لإضافة الأعمال إلى المفضلة والقوائم');
    final empty = find.text('لا توجد أعمال في هذه القائمة بعد');
    VoidCallback current(WidgetTester t) =>
        t.widget<FilledButton>(signIn).onPressed!;
    double contrast(WidgetTester t, IconData icon) {
      final glyph = find.byIcon(icon);
      final fg = t.widget<Icon>(glyph).color!;
      final bg = Theme.of(t.element(glyph)).scaffoldBackgroundColor;
      final a = Color.alphaBlend(fg, bg).computeLuminance();
      final b = bg.computeLuminance();
      return a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
    }

    testWidgets(
      'Sign in twice in the same frame requires only one Back to return to the shelf',
      (t) async {
        await _route(t, gate: _GateAccount(), open: false);
        final press = current(t);
        await t.tap(signIn);
        press();
        await t.pumpAndSettle();
        expect(account, findsOneWidget);
        Navigator.of(t.element(account)).pop();
        await t.pumpAndSettle();
        expect(account, findsNothing);
        expect(gate.hitTestable(), findsOneWidget);
        await _tap(t, signIn);
        expect(account, findsOneWidget);
      },
    );

    testWidgets(
      'An old sign-in command cannot cover the active Library filter',
      (t) async {
        await _route(t, gate: _GateAccount(), open: false);
        final press = current(t);
        await _open(t);
        press();
        await t.pumpAndSettle();
        expect(account, findsNothing);
        expect(_panel, findsOneWidget);
        await _close(t);
        await _tap(t, signIn);
        expect(account, findsOneWidget);
      },
    );

    testWidgets(
      'A queued sign-in cannot force Account above another shell destination',
      (t) async {
        final foreground = ValueNotifier(true);
        addTearDown(foreground.dispose);
        await _route(
          t,
          gate: _GateAccount(),
          open: false,
          foreground: foreground,
        );
        final press = current(t);
        foreground.value = false;
        await t.pumpAndSettle();
        press();
        await t.pumpAndSettle();
        expect(account, findsNothing);
        foreground.value = true;
        await t.pumpAndSettle();
        await _tap(t, signIn);
        expect(account, findsOneWidget);
      },
    );

    testWidgets(
      'A queued account entry is discarded after the Library has left the tree',
      (t) async {
        final branch = ValueNotifier(true);
        addTearDown(branch.dispose);
        await _route(t, gate: _GateAccount(), open: false, branch: branch);
        final press = current(t);
        branch.value = false;
        await t.pumpAndSettle();
        expect(press, returnsNormally);
        await t.pumpAndSettle();
        expect(account, findsNothing);
        expect(find.text('وجهة جديدة'), findsOneWidget);
      },
    );

    testWidgets(
      'A completed local sign-in invalidates the stale guest command before repaint',
      (t) async {
        final auth = _GateAccount();
        await _route(t, gate: auth, open: false);
        final press = current(t);
        auth.publish(signedIn: true);
        press();
        // Observe the route decision without building a signed-in account page.
        final nav = Navigator.of(t.element(signIn));
        final popped = nav.canPop();
        if (popped) nav.pop();
        await t.pumpAndSettle();
        expect(popped, isFalse);
        expect(empty.hitTestable(), findsOneWidget);
      },
    );

    testWidgets(
      'Repeated sign-in and sign-out cannot reactivate the first guest button on the same shelf',
      (t) async {
        final auth = _GateAccount();
        await _route(t, gate: auth, open: false);
        final press = current(t);
        auth.publish(signedIn: true);
        await t.pumpAndSettle();
        expect(empty, findsOneWidget);
        auth.publish(signedIn: false);
        await t.pumpAndSettle();
        press();
        await t.pumpAndSettle();
        expect(account, findsNothing);
        await _tap(t, signIn);
        expect(account, findsOneWidget);
      },
    );

    testWidgets(
      'Switching the wide Library to Manga retires anime-only login',
      (t) async {
        await _route(t, size: _wide, gate: _GateAccount(), open: false);
        final press = current(t);
        await _tap(t, find.byKey(const ValueKey('library-side-manga-pinned')));
        expect(signIn, findsNothing);
        press();
        await t.pumpAndSettle();
        expect(account, findsNothing);
        expect(find.text('لا توجد مانجا في هذه القائمة بعد'), findsOneWidget);
      },
    );

    testWidgets(
      'The guest lock is distinguishable against the actual dark background',
      (t) async {
        await _route(t, gate: _GateAccount(), open: false);
        await captureArabicSurface(t, _frame, 'shelf-guest');
        expect(
          contrast(t, Icons.lock_outline_rounded),
          greaterThanOrEqualTo(3),
        );
        expect(gate, findsOneWidget);
      },
    );

    testWidgets(
      'The signed-in empty bookmark is distinguishable on cream without a login prompt',
      (t) async {
        final auth = _GateAccount();
        await _route(t, gate: auth, light: true, open: false);
        auth.publish(signedIn: true);
        await t.pumpAndSettle();
        await captureArabicSurface(t, _frame, 'shelf-member-light');
        expect(
          contrast(t, Icons.bookmark_outline_rounded),
          greaterThanOrEqualTo(3),
        );
        expect(signIn, findsNothing);
      },
    );

    testWidgets(
      'The empty shelf announces its new state after a local account restore',
      (t) async {
        final auth = _GateAccount();
        await _route(t, gate: auth, open: false);
        auth.publish(signedIn: true);
        await t.pumpAndSettle();
        final node = t.getSemantics(empty);
        expect(node.label, contains('لا توجد أعمال في هذه القائمة بعد'));
        expect(node.flagsCollection.isLiveRegion, isTrue);
        expect(node.label, isNot(contains('fixture@')));
      },
    );

    testWidgets(
      'A short handset keeps the guest action within reach below the prompt at 250 percent',
      (t) async {
        await _route(
          t,
          gate: _GateAccount(),
          open: false,
          size: const Size(320, 500),
          scale: 2.5,
        );
        await t.ensureVisible(signIn);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(signIn.hitTestable(), findsOneWidget);
        expect(t.getSize(signIn).height, greaterThanOrEqualTo(48));
        expect(t.getRect(signIn).top, greaterThan(t.getRect(gate).bottom));
      },
    );
  });
}
