import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/shared/widgets/taskbar_visibility.dart';

import 'news_list_screen.dart';

/// Opens the full news list from anywhere in the app — the news button in
/// the side rail and the top bar, which take the news off the home page.
///
/// Starts from the articles home already fetched when there are any, so the
/// page opens full; the list fetches its own otherwise.
void openNewsScreen(BuildContext context, WidgetRef ref) {
  final provider = ref.read(activeProviderProvider);
  if (provider == null) return;
  final home = ref.read(homeDataProvider);
  final initial = home is HomeSuccess ? home.news : const <NewsItem>[];

  // Theme rebuilds of this route must not look like a new news source.
  Future<ProviderNewsPage> loadPage(int offset, int limit) =>
      provider.getNewsPage(offset: offset, limit: limit);

  pushOverTaskbar<void>(
    context,
    MaterialPageRoute<void>(
      builder: (routeContext) => NewsListScreen(
        initialItems: initial,
        loadPage: loadPage,
        onAnimeTap: (item) => openLinkedNewsAnime(routeContext, provider, item),
      ),
    ),
  );
}

void openLinkedNewsAnime(
  BuildContext context,
  AnimeWitcherProvider provider,
  NewsItem item,
) {
  final animeId = item.animeId?.trim();
  if (animeId == null || animeId.isEmpty) return;
  final baseUrl = provider.mainUrl.replaceFirst(RegExp(r'/$'), '');
  // Open with the known identity; DetailsScreen owns loading and error states.
  DetailsRoute(
    $extra: DetailsRouteExtra(
      item: MultimediaItem(
        title: item.title,
        url: '$baseUrl/watch/${Uri.encodeComponent(animeId)}',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        provider: provider.packageName,
      ),
    ),
  ).push<void>(context);
}
