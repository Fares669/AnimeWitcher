import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  @override
  List<Map<String, dynamic>> getWatchHistory() => const [];

  @override
  int getPosition(String url) => 0;

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;

  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
}

class _Files extends DownloadedFiles {
  @override
  Map<String, File?> build() => const {};

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
}

class _Details extends DetailsController {
  @override
  DetailsState build(String itemUrl) => const DetailsState();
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
  });

  for (final (width, filler) in [(428.0, false), (320.0, true)]) {
    testWidgets('long Arabic episode title fits a ${width.toInt()} dp card'
        '${filler ? ' with the filler badge' : ''}', (t) async {
      t.view
        ..devicePixelRatio = 1
        ..physicalSize = Size(width, 700);
      addTearDown(t.view.reset);
      final item = MultimediaItem(
        title: 'الموسم الرابع',
        url: 'https://witanime.site/anime/sample',
        posterUrl: '',
        provider: WitanimeProvider.id,
      );
      const title = 'الحلقة 158 - آرك مملكة سبيد';
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            downloadsProvider.overrideWith(_Downloads.new),
            watchHistoryProvider.overrideWith(_History.new),
            downloadedFilesProvider.overrideWith(_Files.new),
            detailsControllerProvider.overrideWith2((_) => _Details()),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createDarkTheme(null),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(1.4)),
              child: child!,
            ),
            home: Scaffold(
              body: EpisodeCard(
                episode: Episode(
                  name: 'المواجهة الأخيرة',
                  serverName: title,
                  url: 'https://witanime.site/watch/sample/158',
                  episode: 158,
                  isFiller: filler,
                ),
                parentItem: item,
                plain: true,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final label = find.text(title);
      final paragraph = t.renderObject<RenderParagraph>(label);
      final textBounds = t.getRect(label);
      final stillBounds = t.getRect(find.byType(ThumbnailErrorPlaceholder));
      final actionBounds = t.getRect(find.byTooltip('الإبلاغ عن مشكلة'));
      final download = find.byTooltip('تنزيل الحلقة');
      debugPrint(
        'EPISODE_TITLE_WIDTH=$width filler=$filler label=$textBounds '
        'thumbnail=$stillBounds action=$actionBounds '
        'maxWidth=${paragraph.constraints.maxWidth}',
      );
      expect(t.takeException(), isNull);
      expect(paragraph.constraints.hasBoundedWidth, isTrue);
      expect(textBounds.right, lessThanOrEqualTo(stillBounds.left));
      expect(textBounds.left, greaterThanOrEqualTo(actionBounds.right));
      expect(download.hitTestable(), findsOneWidget);
      if (filler) {
        expect(paragraph.didExceedMaxLines, isTrue);
        expect(find.text('فلر').hitTestable(), findsOneWidget);
      }
    }, variant: TargetPlatformVariant({TargetPlatform.iOS}));
  }
}
