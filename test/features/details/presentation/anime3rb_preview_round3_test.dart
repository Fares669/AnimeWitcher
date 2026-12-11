import 'dart:async';

import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/anime3rb_comment_models.dart';
import 'package:animewitcher/core/account/anime3rb_comments_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/comments/presentation/anime3rb_comments_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _AccountBackend implements Anime3rbAccountBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected account transport');
}

class _CommentsBackend implements Anime3rbCommentsBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected comments transport');
}

class _Comments extends Anime3rbCommentsService {
  _Comments(Anime3rbAccountService account)
    : super(accountService: account, backend: _CommentsBackend());

  final requests = <({String url, Completer<Anime3rbCommentPage> response})>[];

  @override
  Future<Anime3rbCommentPage> loadComments(
    Anime3rbCommentTarget target, {
    Anime3rbCommentSort sort = Anime3rbCommentSort.popular,
    String? cursor,
    int limit = 20,
  }) {
    expect(limit, 3);
    final response = Completer<Anime3rbCommentPage>();
    requests.add((url: target.pageUrl, response: response));
    return response.future;
  }
}

MultimediaItem _item(String id, {String? provider = Anime3rbProvider.id}) =>
    MultimediaItem(
      title: 'العنوان $id',
      url: 'https://anime3rb.com/titles/$id',
      posterUrl: '',
      provider: provider,
    );

Anime3rbComment _comment(String id, {String? author, DateTime? date}) =>
    Anime3rbComment(
      uuid: id,
      author: Anime3rbCommentAuthor(
        uuid: 'user-$id',
        name: author ?? 'مشاهد $id',
      ),
      bodyHtml: '',
      bodyText: 'تعليق $id',
      createdAt: date,
    );

class _Mount {
  final item = ValueNotifier(_item('one'));
  late final Anime3rbAccountService account;
  late final _Comments comments;

  Future<void> start(
    WidgetTester t, {
    double width = 390,
    double scale = 1,
  }) async {
    t.view.physicalSize = Size(width, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(item.dispose);
    account = Anime3rbAccountService(
      tokenStorage: SecureTokenStorage(StorageService()),
      backend: _AccountBackend(),
    );
    addTearDown(account.dispose);
    comments = _Comments(account);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          anime3rbCommentsServiceProvider.overrideWithValue(comments),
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
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ValueListenableBuilder(
                valueListenable: item,
                builder: (_, item, _) =>
                    Anime3rbDetailsCommentsPreview(item: item),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pump();
  }

  Future<void> change(WidgetTester t, MultimediaItem selected) async {
    item.value = selected;
    await t.pump();
    await t.pump();
  }

  Future<void> respond(
    WidgetTester t,
    int index,
    List<Anime3rbComment> rows, {
    int? total,
  }) async {
    comments.requests[index].response.complete(
      Anime3rbCommentPage(topic: 'fixture', items: rows, totalCount: total),
    );
    await t.pump();
    await t.pump();
  }

  Future<void> fail(WidgetTester t, int index) async {
    comments.requests[index].response.completeError(
      StateError('simulated Anime3rb timeout'),
    );
    await t.pump();
    await t.pump();
  }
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

  testWidgets(
    'C419 Anime3rb timeout does not pretend the comment topic is empty',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.fail(t, 0);
      expect(find.text('تعذر تحميل التعليقات'), findsOneWidget);
      expect(find.text('لا توجد تعليقات بعد · أضف أول تعليق'), findsNothing);
      expect(find.textContaining('simulated Anime3rb timeout'), findsNothing);
      await t.tap(find.text('إعادة المحاولة'));
      await t.pump();
      expect(mount.comments.requests, hasLength(2));
      await mount.respond(t, 1, [_comment('new')]);
      expect(find.text('تعليق new'), findsOneWidget);
    },
  );

  testWidgets(
    'C420 late Anime3rb preview response cannot overwrite a different title',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.change(t, _item('two'));
      expect(mount.comments.requests.map((request) => request.url), [
        'https://anime3rb.com/titles/one',
        'https://anime3rb.com/titles/two',
      ]);
      await mount.respond(t, 1, [_comment('new')]);
      await mount.respond(t, 0, [_comment('old')]);
      expect(find.text('تعليق new'), findsOneWidget);
      expect(find.text('تعليق old'), findsNothing);
    },
  );

  testWidgets(
    'C421 title replacement clears the previous topic count and failure state',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.respond(t, 0, [_comment('one')], total: 72);
      expect(find.text('التعليقات (72)'), findsOneWidget);
      await mount.change(t, _item('two'));
      expect(find.text('التعليقات (72)'), findsNothing);
      await mount.fail(t, 1);
      expect(find.text('تعليق one'), findsNothing);
      expect(find.text('تعذر تحميل التعليقات'), findsOneWidget);
    },
  );

  testWidgets(
    'C422 source becoming valid again with the same URL reloads its preview',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.respond(t, 0, [_comment('prior')]);
      await mount.change(t, _item('one', provider: 'different'));
      expect(find.text('تعليق prior'), findsNothing);
      await mount.change(t, _item('one'));
      expect(mount.comments.requests, hasLength(2));
      expect(find.text('تعليق prior'), findsNothing);
      await mount.respond(t, 1, []);
      expect(find.text('لا توجد تعليقات بعد · أضف أول تعليق'), findsOneWidget);
    },
  );

  testWidgets(
    'C423 iOS large text keeps author and age in the same readable card',
    (t) async {
      final mount = _Mount();
      await mount.start(t, width: 285, scale: 2);
      const author = 'اسم الكاتب الطويل عندما يكبر الخط';
      await mount.respond(t, 0, [
        _comment('test', author: author, date: DateTime(2010)),
      ]);
      expect(t.takeException(), isNull);
      expect(t.getSize(find.text(author)).width, greaterThan(115));
      expect(find.text('تعليق test'), findsOneWidget);
    },
  );

  testWidgets(
    'C424 an empty successful third-party topic still invites the first comment',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.respond(t, 0, [], total: 0);
      expect(find.text('التعليقات (0)'), findsOneWidget);
      expect(find.text('لا توجد تعليقات بعد · أضف أول تعليق'), findsOneWidget);
      expect(find.text('تعذر تحميل التعليقات'), findsNothing);
    },
  );
}
