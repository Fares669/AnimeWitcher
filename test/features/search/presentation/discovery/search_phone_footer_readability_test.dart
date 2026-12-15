import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/widgets/phone_suggestion_box.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

const _action = 'عرض كل النتائج';
const _draft = 'مغامرة ليلية: الطريق الطويل إلى جزيرة السحاب';
final _footer = find.byKey(const ValueKey('phone-suggestion-see-all'));
final _title = MultimediaItem(
  title: 'قصة الغروب',
  url: '/local/title',
  posterUrl: '',
  contentType: MultimediaContentType.series,
);
final _otherTitle = MultimediaItem(
  title: 'قصة الفجر',
  url: '/local/other-title',
  posterUrl: '',
  contentType: MultimediaContentType.series,
);

Future<List<String>> _showPreview(
  WidgetTester tester, {
  required double scale,
  String query = _draft,
  double keyboardHeight = 0,
  List<MultimediaItem> items = const [],
}) async {
  final oldArtwork = artworkFallbackEnabled.value;
  artworkFallbackEnabled.value = false;
  tester.view.physicalSize = const Size(320, 570);
  tester.view.devicePixelRatio = 1;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
  addTearDown(() {
    artworkFallbackEnabled.value = oldArtwork;
    tester.view.reset();
  });
  await useDiscoveryFonts(tester);

  final submitted = <String>[];
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: ProviderScope(
        child: MaterialApp(
          theme: AppTheme.createLightTheme(null),
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          debugShowCheckedModeBanner: false,
          builder: (context, navigator) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: navigator!,
          ),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              child: Align(
                alignment: Alignment.topCenter,
                child: PhoneSuggestionBox(
                  query: query,
                  items: items,
                  loading: false,
                  onOpen: (_) {},
                  onSeeAll: () => submitted.add(query),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return submitted;
}

RenderParagraph _actionParagraph(WidgetTester tester) {
  final paragraph = find.descendant(
    of: _footer,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is RichText && widget.text.toPlainText().startsWith(_action),
    ),
  );
  return tester.renderObject<RenderParagraph>(paragraph);
}

void main() {
  testWidgets(
    'Phone search footer: The complete action fits at maximum Arabic text',
    (tester) async {
      final submitted = await _showPreview(
        tester,
        scale: 53 / 17,
        items: [_title],
      );
      await captureDiscovery(tester, 'phone-search-large-footer');
      final paragraph = _actionParagraph(tester);
      final lastLetter = paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: _action.length - 1,
          extentOffset: _action.length,
        ),
      );
      debugPrint(
        'Phone footer: width=${paragraph.size.width} height=${paragraph.size.height} '
        'action last glyph visible=${lastLetter.isNotEmpty}',
      );
      expect(lastLetter, isNotEmpty);
      expect(_footer.hitTestable(), findsOneWidget);
      await tester.tap(_footer);
      expect(submitted, [_draft]);
    },
  );

  testWidgets(
    'Phone search footer: Ordinary type keeps the compact action copy',
    (tester) async {
      const query = 'ون بيس';
      final submitted = await _showPreview(tester, scale: 1, query: query);
      expect(find.text('عرض كل النتائج لـ "$query"'), findsOneWidget);
      expect(_actionParagraph(tester).didExceedMaxLines, isFalse);
      expect(tester.getSize(_footer).height, lessThan(62));
      await tester.tap(_footer);
      expect(submitted, [query]);
    },
  );

  testWidgets(
    'Phone search footer: With the keyboard open a user can scroll and submit',
    (tester) async {
      final submitted = await _showPreview(
        tester,
        scale: 53 / 17,
        items: [_title, _otherTitle],
        keyboardHeight: 420,
      );
      expect(_footer.hitTestable(), findsNothing);
      await tester.ensureVisible(_footer);
      await tester.pumpAndSettle();
      expect(_footer.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(_footer).dy, lessThanOrEqualTo(150));
      await tester.tap(_footer);
      expect(submitted, [_draft]);
      expect(tester.takeException(), isNull);
    },
  );
}
