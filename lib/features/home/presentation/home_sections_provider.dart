import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/animewitcher_character_models.dart';
import '../../../core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/providers/anime3rb_provider.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/extensions/providers/witanime_provider.dart';
import 'home_section_preferences.dart';

export 'home_section_preferences.dart' show upcomingEpisodesHomeSectionId;

AnimeWitcherNativeProvider? originalHomeSource(AnimeWitcherProvider? source) =>
    source is AnimeWitcherNativeProvider &&
        source.packageName == animeWitcherNativeProviderId
    ? source
    : null;

const _upcomingEpisodesSection = HomeSectionDescriptor(
  id: upcomingEpisodesHomeSectionId,
  title: 'حلقاتك القادمة',
  englishTitle: 'Your upcoming episodes',
);

const _nativeDefaults = [
  HomeSectionDescriptor(
    id: 'featured',
    title: 'مميز هذا الموسم',
    englishTitle: 'Featured this season',
  ),
  HomeSectionDescriptor(
    id: 'continue_watching',
    title: 'أكمل المشاهدة',
    englishTitle: 'Continue watching',
  ),
  _upcomingEpisodesSection,
  HomeSectionDescriptor(
    id: 'recent',
    title: 'حلقات جديدة',
    englishTitle: 'New episodes',
  ),
  HomeSectionDescriptor(
    id: 'manga_recent',
    title: 'فصول جديدة',
    englishTitle: 'New chapters',
  ),
  HomeSectionDescriptor(
    id: 'recently_added',
    title: 'آخر الأعمال المضافة',
    englishTitle: 'Recently added',
  ),
  HomeSectionDescriptor(
    id: 'most_viewed_anime',
    title: 'الأنميات الأكثر مشاهدة',
    englishTitle: 'Most watched anime',
  ),
  HomeSectionDescriptor(
    id: 'most_viewed_manga',
    title: 'المانجا الأكثر مشاهدة',
    englishTitle: 'Most viewed manga',
  ),
  HomeSectionDescriptor(
    id: 'most_watched_animation',
    title: 'الأنيميشن الأكثر مشاهدة',
    englishTitle: 'Most watched animation',
  ),
  HomeSectionDescriptor(
    id: 'popular_characters',
    title: 'الشخصيات الأكثر شعبية',
    englishTitle: 'Most popular characters',
  ),
  HomeSectionDescriptor(
    id: 'news',
    title: 'آخر الأخبار',
    englishTitle: 'Latest news',
  ),
];
final _defaultsById = {
  for (final section in _nativeDefaults) section.id: section,
};

const _episodeSources = [
  (
    Anime3rbProvider.id,
    HomeSectionDescriptor(
      id: 'latest_episodes:anime3rb',
      title: 'أحدث الحلقات (أنمي عرب)',
      englishTitle: 'Latest episodes (Anime3rb)',
    ),
  ),
  (
    WitanimeProvider.id,
    HomeSectionDescriptor(
      id: 'latest_episodes:witanime',
      title: 'أحدث الحلقات (ويت أنمي)',
      englishTitle: 'Latest episodes (WitAnime)',
    ),
  ),
];

class HomeSectionSlot {
  const HomeSectionSlot(this.descriptor, {this.remote, this.episodeSource});
  final HomeSectionDescriptor descriptor;
  final AnimeWitcherHomeSection? remote;
  final AnimeWitcherProvider? episodeSource;
  String get id => descriptor.id;
}

final originalHomeConfigurationProvider =
    FutureProvider.autoDispose<List<AnimeWitcherHomeSection>>((ref) {
      final source = originalHomeSource(ref.watch(activeProviderProvider));
      return source?.getHomeLayoutSections() ??
          Future.value(const <AnimeWitcherHomeSection>[]);
    }, retry: (_, _) => null);

final originalHomeSlotsProvider = Provider.autoDispose<List<HomeSectionSlot>>((
  ref,
) {
  if (originalHomeSource(ref.watch(activeProviderProvider)) == null) {
    return const [];
  }
  final remote = ref.watch(originalHomeConfigurationProvider).value;
  final installed = ref.watch(extensionManagerProvider);
  final extras = [
    for (final (sourceId, descriptor) in _episodeSources)
      for (final provider
          in installed
              .where((provider) => provider.packageName == sourceId)
              .take(1))
        if (provider.supportedTypes.contains(ProviderType.anime))
          HomeSectionSlot(descriptor, episodeSource: provider),
  ];
  // Keep Settings usable before loading or when painting a cached Home.
  final native = remote == null
      ? _nativeDefaults.map(HomeSectionSlot.new)
      : remote.map(
          (section) => HomeSectionSlot(
            _defaultsById[section.id] ??
                HomeSectionDescriptor(id: section.id, title: section.title),
            remote: section,
          ),
        );
  final ids = <String>{};
  final result = <HomeSectionSlot>[];
  for (final slot in native) {
    if (!ids.add(slot.id)) continue;
    result.add(slot);
    if (slot.id == 'recent') result.addAll(extras);
  }
  if (!ids.contains(upcomingEpisodesHomeSectionId)) {
    final at = result.lastIndexWhere(
      (slot) => slot.id == 'featured' || slot.id == 'continue_watching',
    );
    result.insert(at + 1, const HomeSectionSlot(_upcomingEpisodesSection));
  }
  if (!ids.contains('recent')) {
    final at = result.lastIndexWhere(
      (slot) =>
          slot.id == 'featured' ||
          slot.id == 'continue_watching' ||
          slot.id == upcomingEpisodesHomeSectionId,
    );
    result.insertAll(at + 1, extras);
  }
  return List.unmodifiable(result);
});

final homeSectionDescriptorsProvider =
    Provider.autoDispose<List<HomeSectionDescriptor>>(
      (ref) => List.unmodifiable(
        ref.watch(originalHomeSlotsProvider).map((slot) => slot.descriptor),
      ),
    );

final originalHomeCharactersProvider =
    FutureProvider.autoDispose<List<AnimeWitcherCharacterHit>>((ref) {
      final source = originalHomeSource(ref.watch(activeProviderProvider));
      return source?.getPopularHomeCharacters() ??
          Future.value(const <AnimeWitcherCharacterHit>[]);
    }, retry: (_, _) => null);
