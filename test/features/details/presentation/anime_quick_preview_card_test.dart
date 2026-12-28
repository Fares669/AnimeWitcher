import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/anime_quick_preview.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../support/memory_storage_service.dart';

const _preview = ValueKey('anime-quick-preview');
const _close = ValueKey('quick-preview-close');
const _details = ValueKey('quick-preview-open-details');
const _synopsis = ValueKey('quick-preview-synopsis');

MultimediaItem _item({
  String? provider = animeWitcherNativeProviderId,
  String url = 'https://animewitcher.com/watch/fixture-show',
  MultimediaContentType type = MultimediaContentType.anime,
}) => MultimediaItem(
  title: 'رحلة النجوم',
  url: url,
  posterUrl: '',
  provider: provider,
  contentType: type,
  catalogType: 'مسلسل',
);

class _Guest extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

Future<void> _mount(
  WidgetTester tester, {
  required MultimediaItem item,
  required VoidCallback onTap,
  VoidCallback? onLongPress,
  bool? selection,
  FocusNode? focusNode,
  FutureOr<MultimediaItem?> Function(MultimediaItem)? seed,
  Size size = const Size(430, 932),
  double textScale = 1,
}) async {
  final storage = MemoryStorageService();
  final service = AnimeWitcherAccountService(
    storage: storage,
    secureStorage: SecureTokenStorage(storage),
  );
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountServiceProvider.overrideWithValue(service),
        animeWitcherAccountControllerProvider.overrideWith(_Guest.new),
        nativeQuickPreviewSeedProvider.overrideWith(
          (ref, requested) => seed?.call(requested),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 130,
              height: 250,
              child: MultimediaCard.fromItem(
                item: item,
                heroTag: 'quick-preview-fixture',
                onTap: onTap,
                onLongPress: onLongPress,
                selection: selection,
                focusNode: focusNode,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('only native anime and movies with canonical document links preview', () {
    expect(canOpenAnimeQuickPreview(_item()), isTrue);
    expect(canOpenAnimeQuickPreview(_item(type: MultimediaContentType.movie)), isTrue);
    expect(canOpenAnimeQuickPreview(_item(type: MultimediaContentType.manga)), isFalse);
    expect(canOpenAnimeQuickPreview(_item(type: MultimediaContentType.other)), isFalse);
    expect(canOpenAnimeQuickPreview(_item(provider: 'other-source')), isFalse);
    expect(canOpenAnimeQuickPreview(_item(url: 'https://other.test/watch/fixture-show')), isFalse);
    expect(canOpenAnimeQuickPreview(_item(url: 'https://animewitcher.com/watch/a%2Fb')), isFalse);
  });

  testWidgets('long press opens metadata lazily; dismiss never activates the card', (tester) async {
    var taps = 0;
    var seedReads = 0;
    final first = Completer<MultimediaItem?>();
    final item = _item();
    await _mount(
      tester,
      item: item,
      onTap: () => taps++,
      seed: (_) {
        seedReads++;
        return first.future;
      },
    );
    final card = find.byType(MultimediaCard);
    expect(seedReads, 0);
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(seedReads, 0);

    await tester.longPress(card);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(_preview), findsOneWidget);
    expect(seedReads, 1);
    expect(taps, 1);
    first.complete(item.copyWith(
      description: 'تبدأ المغامرة تحت سماء مليئة بالنجوم بحثًا عن مدينة منسية.',
      year: 2026,
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(_synopsis), findsOneWidget);
    expect(find.textContaining('مدينة منسية'), findsOneWidget);
    expect(find.byKey(const ValueKey('anime-preview-favorite')), findsOneWidget);
    expect(find.byKey(const ValueKey('anime-preview-choose-list')), findsOneWidget);
    await tester.tap(find.byKey(_close));
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsNothing);
    expect(taps, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('explicit View details calls the original catalogue action exactly once', (tester) async {
    var taps = 0;
    await _mount(
      tester,
      item: _item(),
      onTap: () => taps++,
    );
    await tester.longPress(find.byType(MultimediaCard));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(_details));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_details).hitTestable());
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsNothing);
    expect(taps, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom long press and selection preserve their existing actions', (tester) async {
    var toggles = 0;
    var seedReads = 0;
    await _mount(
      tester,
      item: _item(),
      selection: false,
      onTap: () => toggles++,
      onLongPress: () => toggles++,
      seed: (_) {
        seedReads++;
        return null;
      },
    );
    await tester.longPress(find.byType(MultimediaCard));
    await tester.pumpAndSettle();
    expect(toggles, 1);
    expect(seedReads, 0);
    expect(find.byKey(_preview), findsNothing);
    await tester.tap(find.byType(MultimediaCard));
    expect(toggles, 2);
  });

  testWidgets('remote short select navigates; held select previews only once', (tester) async {
    var taps = 0;
    var seedReads = 0;
    final node = FocusNode();
    addTearDown(node.dispose);
    await _mount(
      tester,
      item: _item(),
      focusNode: node,
      onTap: () => taps++,
      seed: (_) {
        seedReads++;
        return null;
      },
    );
    node.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    expect(taps, 1);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select, platform: 'android');
    expect(taps, 1);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    // Further OS key repeats arrive with the modal already focused.
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsOneWidget);
    expect(seedReads, 1);
    expect(taps, 1);
    await tester.tap(find.byKey(_close));
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsNothing);
    expect(taps, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow landscape and enlarged Arabic keep the actions reachable', (tester) async {
    await _mount(
      tester,
      item: _item(),
      size: const Size(667, 375),
      textScale: 2,
      onTap: () {},
      seed: (item) => item.copyWith(
        description: 'قصة قصيرة عن رحلة الفريق والبحث عن الصداقة والمستقبل.',
      ),
    );
    await tester.longPress(find.byType(MultimediaCard));
    await tester.pumpAndSettle();
    final action = find.byKey(const ValueKey('anime-preview-choose-list'));
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    expect(action.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
