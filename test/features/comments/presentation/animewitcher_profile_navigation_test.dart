import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/comments/presentation/widgets/animewitcher_comment_author_header.dart';
import 'package:animewitcher/features/settings/presentation/animewitcher_profile_screen.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _me = AnimeWitcherProfile(
  documentId: 'own-profile',
  uid: 'own-login',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'Own display name',
);
const _link = ValueKey('animewitcher-profile-link');

class _Account extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _me);
}

class _Profiles extends AnimeWitcherAccountService {
  _Profiles()
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );

  final lookups = <String>[];

  @override
  AnimeWitcherAccountSnapshot get snapshot =>
      const AnimeWitcherAccountSnapshot(profile: _me);

  @override
  bool ownsProfileDocument(String documentId) => documentId == _me.documentId;

  @override
  Future<AnimeWitcherPublicProfile?> loadPublicProfile(String documentId) async {
    lookups.add(documentId);
    return AnimeWitcherPublicProfile(
      documentId: documentId,
      userName: 'Public display name',
    );
  }
}

Future<_Profiles> _mount(
  WidgetTester tester, {
  required String userId,
  required VoidCallback onCardTap,
}) async {
  final service = _Profiles();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(_Account.new),
        animeWitcherAccountServiceProvider.overrideWithValue(service),
        accountNotificationCountProvider.overrideWith((_) async => 0),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => InkWell(
              onTap: onCardTap,
              child: buildAnimeWitcherCommentAuthorHeader(
                context,
                AnimeWitcherComment(
                  id: 'comment',
                  path: 'anime_list/show/comments/comment',
                  userId: userId,
                  userName: 'Author in thread',
                  text: 'Comment body',
                  likes: 0,
                  replies: 0,
                  spoiler: false,
                ),
                theme: Theme.of(context),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return service;
}

void main() {
  testWidgets('native author avatar opens profile instead of its parent card', (
    tester,
  ) async {
    var cardTaps = 0;
    final service = await _mount(
      tester,
      userId: 'public-user',
      onCardTap: () => cardTaps++,
    );
    final link = find.byKey(_link);
    expect(tester.getSize(link).shortestSide, kMinInteractiveDimension);
    await tester.tap(link);
    await tester.pumpAndSettle();
    final screen = find.byType(AnimeWitcherProfileScreen);
    expect(
      tester.widget<AnimeWitcherProfileScreen>(screen).profileId,
      'public-user',
    );
    expect(service.lookups, contains('public-user'));
    expect(cardTaps, 0);
    expect(find.byType(AccountNotificationsButton), findsNothing);
  });

  testWidgets('tapping your own thread avatar exposes your account actions', (
    tester,
  ) async {
    await _mount(tester, userId: 'own-profile', onCardTap: () {});
    await tester.tap(find.byKey(_link));
    await tester.pumpAndSettle();
    expect(find.byType(AnimeWitcherProfileScreen), findsOneWidget);
    expect(find.byType(AccountNotificationsButton), findsOneWidget);
  });

  testWidgets('malformed author ID does not intercept the existing card tap', (
    tester,
  ) async {
    var cardTaps = 0;
    final service = await _mount(
      tester,
      userId: 'users/private',
      onCardTap: () => cardTaps++,
    );
    expect(find.byKey(_link), findsNothing);
    await tester.tap(find.byType(CircleAvatar));
    await tester.pumpAndSettle();
    expect(cardTaps, 1);
    expect(find.byType(AnimeWitcherProfileScreen), findsNothing);
    expect(service.lookups, isEmpty);
  });
}
