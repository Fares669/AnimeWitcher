import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/test_fonts.dart';

const _frameKey = ValueKey<String>('watch-label-frame');
const _profile = bool.fromEnvironment('NAV_RESUME_06_PROFILE');

Future<String> _frameDigest(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frameKey),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final rgba = (await image.toByteData())!;
      return sha256.convert(rgba.buffer.asUint8List()).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  testWidgets('watch cards keep exact labels while progress and hover change', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(
      () => TestFonts.loadFamily('Readex Pro', [
        'assets/fonts/readex_pro/ReadexPro-Regular.ttf',
        'assets/fonts/readex_pro/ReadexPro-Bold.ttf',
      ]),
    );

    late StateSetter update;
    var position = 12;
    int? episode = 11;
    String? title = 'درب  النُّور ١٢';
    String? serverName;
    String? serverNumber = '١١٫٥';
    final item = MultimediaItem(
      title: 'عنوان الأنمي',
      url: 'https://catalogue.test/watch/series',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(fontFamily: 'Readex Pro'),
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: _frameKey,
                child: SizedBox(
                  width: 280,
                  height: 150,
                  child: StatefulBuilder(
                    builder: (_, setState) {
                      update = setState;
                      return ContinueWatchingCard(
                        historyItem: HistoryItem(
                          item: item,
                          position: position,
                          duration: 100,
                          episode: episode,
                          timestamp: position,
                          episodeTitle: title,
                          episodeServerName: serverName,
                          episodeServerNumber: serverNumber,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    void checkLabels(String primary, String? secondary) {
      expect(find.text(primary), findsOneWidget);
      final card = find.byType(ContinueWatchingCard);
      final labelTexts = tester
          .widgetList<Text>(
            find.descendant(of: card, matching: find.byType(Text)),
          )
          .map((text) => text.data)
          .toList();
      expect(labelTexts, [
        'عنوان الأنمي',
        primary,
        if (secondary != null) secondary,
      ]);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        position / 100,
      );
    }

    final frames = <String>[];
    Future<void> saveFrame() async {
      if (_profile) frames.add(await _frameDigest(tester));
    }

    checkLabels('١١٫٥', title);
    await saveFrame();

    if (_profile) debugPrint('NAV06_STABLE_BEGIN');
    for (var next = 13; next <= 36; next++) {
      update(() => position = next);
      await tester.pump();
      checkLabels('١١٫٥', title);
    }
    await saveFrame();

    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: Offset.zero);
    await pointer.moveTo(tester.getCenter(find.byType(ContinueWatchingCard)));
    await tester.pumpAndSettle();
    checkLabels('١١٫٥', title);
    await saveFrame();
    await pointer.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    checkLabels('١١٫٥', title);
    await pointer.removePointer();
    await tester.pump();
    if (_profile) debugPrint('NAV06_STABLE_END');

    if (_profile) debugPrint('NAV06_CHANGE_BEGIN');
    update(() => serverNumber = '١١٫٢٥');
    await tester.pump();
    checkLabels('١١٫٢٥', title);
    update(() => serverName = '  حلقة خاصة  ');
    await tester.pump();
    checkLabels('  حلقة خاصة  ', title);
    update(() => title = 'الحلقة ١٢');
    await tester.pump();
    checkLabels('  حلقة خاصة  ', null);
    await saveFrame();
    update(() {
      title = null;
      serverName = null;
      serverNumber = null;
    });
    await tester.pump();
    checkLabels('حلقة 11', null);
    update(() => episode = 12);
    await tester.pump();
    checkLabels('حلقة 12', null);
    if (_profile) {
      debugPrint('NAV06_CHANGE_END');
      debugPrint('NAV06_FRAMES ${frames.join(' ')}');
    }
    expect(tester.takeException(), isNull);
  });
}
