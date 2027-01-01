import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../../domain/entity/multimedia_item.dart';
import '../../utils/digit_normalization.dart';
import '../../utils/html_synopsis.dart';
import '../base_provider.dart';
import 'show_json_ld.dart';
import 'witanime_filter_values.dart';
import 'witanime_playback.dart';
import 'witanime_transport.dart';

/// The caller supplies the catalog transport once access is configured.
class WitanimeProvider extends AnimeWitcherProvider {
  WitanimeProvider(this._fetchHtml, {WitanimeTransport? transport})
    : _transport = transport,
      _playback = transport == null
          ? null
          : WitanimePlaybackResolver(transport, origin: _origin);

  factory WitanimeProvider.withTransport(WitanimeTransport transport) =>
      WitanimeProvider(
        (uri, {cancelToken}) =>
            transport.fetchHtml(uri, cancelToken: cancelToken),
        transport: transport,
      );

  final Future<String> Function(Uri, {CancelToken? cancelToken}) _fetchHtml;
  final WitanimeTransport? _transport;
  final WitanimePlaybackResolver? _playback;

  int _debugCatalogMaterializations = 0;

  @visibleForTesting
  int get debugCatalogMaterializations => _debugCatalogMaterializations;

  int _debugSecondaryCatalogChildVisits = 0;

  @visibleForTesting
  int get debugSecondaryCatalogChildVisits => _debugSecondaryCatalogChildVisits;

  int _debugShelfHeadingQueries = 0;
  int _debugShelfHeadingReads = 0;

  @visibleForTesting
  int get debugShelfHeadingQueries => _debugShelfHeadingQueries;

  @visibleForTesting
  int get debugShelfHeadingReads => _debugShelfHeadingReads;

  int _debugShelfCardMaterializations = 0;

  @visibleForTesting
  int get debugShelfCardMaterializations => _debugShelfCardMaterializations;

  List<Element> _shelfHeadings(Element main) {
    assert(() {
      _debugShelfHeadingQueries++;
      return true;
    }());
    return main.querySelectorAll('h2, h3');
  }

  String? _shelfHeadingText(Element heading) {
    assert(() {
      _debugShelfHeadingReads++;
      return true;
    }());
    return _text(heading);
  }

  static const id = 'witanime';
  static const watchUrlKey = 'witanimeWatchUrl';
  static final _origin = Uri.https('witanime.site');
  static Uri websiteUri(String path) => _origin.replace(path: path);
  // Filter values documented by NoveLA's Witanime browse adapter.
  static const _seasonSlugs = {
    'شتاء': 'winter',
    'ربيع': 'spring',
    'صيف': 'summer',
    'خريف': 'fall',
  };
  static final _seasonLabel = RegExp(
    r'(شتاء|ربيع|صيف|خريف)\s+(?:عام\s+)?([0-9]{4})',
  );
  static const _homeShelves = [
    'أحدث الحلقات',
    'الأكثر مشاهدة',
    'أحدث الأفلام',
    'أكثر الأنميات مشاهدة',
    'أكثر الأفلام مشاهدة',
    'أشهر أنميات الموسم',
  ];

  @override
  String get packageName => id;
  @override
  String get name => 'Witanime';
  @override
  String get mainUrl => _origin.origin;
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['ar'];
  @override
  Set<ProviderType> get supportedTypes => const {
    ProviderType.anime,
    ProviderType.movie,
  };

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) => searchWithFilters(
    query,
    const ProviderSearchFilters(),
    cancelToken: cancelToken,
  );

  @override
  Future<List<MultimediaItem>> searchWithFilters(
    String query,
    ProviderSearchFilters filters, {
    CancelToken? cancelToken,
  }) async =>
      (await searchPage(query, filters, cancelToken: cancelToken)).items;

  @override
  Future<ProviderSearchFilterOptions> getSearchFilterOptions() async =>
      ProviderSearchFilterOptions(
        statuses: witanimeStatusValues.keys.toList(),
        types: witanimeTypeValues.keys.toList(),
        years: witanimeYearValues.keys.toList(),
        countries: witanimeCountryValues.keys.toList(),
        seasons: _seasonSlugs.keys.toList(),
        studios: witanimeStudioValues.keys.toList(),
        sources: witanimeSourceValues.keys.toList(),
        versions: witanimeVersionValues.keys.toList(),
        genres: witanimeGenreValues.keys.toList(),
        singleSelection: true,
      );

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) {
    final text = query.trim();
    final sort = switch (filters.sort) {
      'name_asc' || 'A-Z' => 'A-Z',
      'name_desc' || 'Z-A' => 'Z-A',
      'Top Rated' || 'Most Viewed' => filters.sort,
      _ => null,
    };
    String? value(Set<String> selected, Map<String, String> known) {
      final label = selected.firstOrNull;
      return known[label] ?? (known.containsValue(label) ? label : null);
    }

    final plainSearch = text.isNotEmpty && filters.isEmpty && sort == null;
    final path = plainSearch ? '/search' : '/browse';
    final uri = _origin.replace(
      path: path,
      queryParameters: <String, dynamic>{
        if (plainSearch) 'q': text else if (text.isNotEmpty) 'search': text,
        'status': ?value(filters.statuses, witanimeStatusValues),
        'type': ?value(filters.types, witanimeTypeValues),
        'year': ?filters.years.firstOrNull,
        'season': ?value(filters.seasons, _seasonSlugs),
        'country': ?value(filters.countries, witanimeCountryValues),
        'studio': ?value(filters.studios, witanimeStudioValues),
        'source': ?value(filters.sources, witanimeSourceValues),
        'version': ?value(filters.versions, witanimeVersionValues),
        if (filters.genres.isNotEmpty)
          'genres[]': [
            for (final genre in filters.genres)
              ?value({genre}, witanimeGenreValues),
          ],
        'sort': ?sort,
      },
    );
    return _catalogPage(uri, offset, limit, cancelToken: cancelToken);
  }

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async =>
      _homeFromMain(await _main(_origin));

  Map<String, List<MultimediaItem>> _homeFromMain(Element main) {
    final hero = main.querySelector('[aria-roledescription="carousel"]');
    final items = <String, List<MultimediaItem>>{
      if (hero != null) 'Trending': _cards(hero, _origin),
    };
    // Every named shelf uses the same Home document. Group exact heading
    // matches in DOM order while keeping the configured shelf order.
    final headingsByTitle = <String, List<Element>>{
      for (final title in _homeShelves) title: <Element>[],
    };
    for (final heading in _shelfHeadings(main)) {
      headingsByTitle[_shelfHeadingText(heading)]?.add(heading);
    }
    for (final title in _homeShelves) {
      final cards = _cardsForHeadings(main, headingsByTitle[title]!, _origin);
      if (cards.isNotEmpty) items[title] = cards;
    }
    if (items.values.every((shelf) => shelf.isEmpty)) {
      throw const FormatException('Witanime home sections missing');
    }
    return items;
  }

  @override
  Future<MapEntry<String, List<MultimediaItem>>?> getLatestHomeEpisodes() async {
    // Preserve virtual getHome implementations supplied by subclasses.
    if (runtimeType != WitanimeProvider) return super.getLatestHomeEpisodes();
    const section = 'أحدث الحلقات';
    final main = await _main(_origin);
    final latest = _namedCards(main, section, _origin);
    if (latest.isNotEmpty) {
      // The secondary shelf never displays hero, movies or the other
      // catalogue rails. Do not materialize those cards just to discard them.
      return MapEntry(section, latest);
    }
    // A missing shelf is legitimate only when the rest of Home is valid.
    // Reuse the exact same HTML and original full parser for that distinction.
    final home = _homeFromMain(main);
    final items = home[section];
    return items == null ? null : MapEntry(section, items);
  }

  Future<ProviderMediaPage> getMoviesPage({int offset = 0, int limit = 30}) =>
      _catalogPage(_origin.replace(path: '/movies'), offset, limit);

  @override
  Future<ProviderMediaPage> getHomeSectionPage(
    String sectionName, {
    int offset = 0,
    int limit = 30,
  }) async {
    switch (sectionName.trim()) {
      case 'أحدث الأفلام':
        return getMoviesPage(offset: offset, limit: limit);
      case 'أكثر الأنميات مشاهدة':
        return searchPage(
          '',
          const ProviderSearchFilters(sort: 'Most Viewed'),
          offset: offset,
          limit: limit,
        );
      case 'أكثر الأفلام مشاهدة':
        return _catalogPage(
          _origin.replace(
            path: '/movies',
            queryParameters: const {'sort': 'Most Viewed'},
          ),
          offset,
          limit,
        );
      case 'أشهر أنميات الموسم':
        return _catalogPage(_origin.replace(path: '/seasonal'), offset, limit);
      case 'أحدث الحلقات':
        try {
          final page = await _catalogPage(
            _origin.replace(path: '/new-episodes'),
            offset,
            limit,
          );
          if (page.items.isNotEmpty) return page;
        } catch (_) {
          // Fall back to the home shelf when the standalone route is absent.
        }
        return super.getHomeSectionPage(
          sectionName,
          offset: offset,
          limit: limit,
        );
      default:
        return super.getHomeSectionPage(
          sectionName,
          offset: offset,
          limit: limit,
        );
    }
  }

  @override
  bool get supportsUpcoming => true;

  @override
  Future<ProviderMediaPage> getUpcomingPage({
    int offset = 0,
    CancelToken? cancelToken,
  }) async {
    // A subclass may supply its own projection by overriding searchPage.
    if (offset >= 30 && runtimeType == WitanimeProvider) {
      return _catalogPage(
        _origin.replace(
          path: '/browse',
          queryParameters: const {'status': 'upcoming'},
        ),
        offset,
        30,
        upcoming: true,
      );
    }
    final page = await searchPage(
      '',
      const ProviderSearchFilters(statuses: {'upcoming'}),
      offset: offset,
    );
    return ProviderMediaPage(
      items: [
        for (final item in page.items)
          item.copyWith(status: ShowStatus.upcoming),
      ],
      nextOffset: page.nextOffset,
      hasMore: page.hasMore,
    );
  }

  @override
  bool get supportsSeasons => true;

  @override
  Future<ProviderSeasonConfig> getSeasonConfig() async {
    final main = await _main(_origin.replace(path: '/seasonal'));
    final heading = normalizeLocalizedDigits(
      _text(main.querySelector('h1')) ?? '',
    );
    final match = _seasonLabel.firstMatch(heading);
    if (match == null)
      throw const FormatException('Witanime season label missing');
    final year = int.parse(match.group(2)!);
    final names = _seasonSlugs.keys.toList(growable: false);
    final index = year * names.length + names.indexOf(match.group(1)!);
    String title(int number) =>
        '${names[number % names.length]} عام ${number ~/ names.length}';
    return ProviderSeasonConfig(
      past: title(index - 1),
      current: title(index),
      next: title(index + 1),
    );
  }

  @override
  Future<List<String>> getAllSeasons({bool refresh = false}) async {
    final main = await _main(_origin.replace(path: '/browse'));
    final years = <int>{
      for (final option in main.querySelectorAll(
        'select[name="year"] option[value]',
      ))
        if (int.tryParse(option.attributes['value'] ?? '') case final int year)
          if (year >= 1900 && year <= 2100) year,
    };
    // The browse filter can render custom controls instead of a select.
    if (years.isEmpty) {
      years.addAll(witanimeYearValues.values.map(int.parse));
    }
    return [
      for (final year in years)
        for (final name in _seasonSlugs.keys) '$name عام $year',
    ];
  }

  @override
  Future<ProviderMediaPage> getSeasonPage(
    String season, {
    int offset = 0,
    int limit = 30,
  }) {
    final match = _seasonLabel.firstMatch(
      normalizeLocalizedDigits(season.trim()),
    );
    if (match == null) throw const FormatException('Invalid Witanime season');
    return searchPage(
      '',
      ProviderSearchFilters(
        seasons: {_seasonSlugs[match.group(1)]!},
        years: {match.group(2)!},
      ),
      offset: offset,
      limit: limit,
    );
  }

  @override
  bool get supportsBroadcastSchedule => true;

  @override
  Future<ProviderMediaPage> getBroadcastSchedulePage(
    String day, {
    int offset = 0,
    int limit = 30,
    bool refresh = false,
    CancelToken? cancelToken,
  }) async {
    final uri = _origin.replace(path: '/schedule');
    final main = await _main(uri, cancelToken: cancelToken);
    return _slice(_namedCards(main, day, uri), offset, limit);
  }

  Future<ProviderMediaPage> _catalogPage(
    Uri first,
    int offset,
    int limit, {
    CancelToken? cancelToken,
    bool upcoming = false,
  }) async {
    final start = offset < 0 ? 0 : offset;
    final size = limit.clamp(1, 100);
    final seenPages = <Uri>{};
    final seenItems = <String>{};
    final items = <MultimediaItem>[];
    final window = (start: start, end: start + size, seen: seenItems);
    Uri? page = first;
    while (page != null &&
        seenItems.length < start + size &&
        seenPages.add(page)) {
      final main = await _main(page, cancelToken: cancelToken);
      final grid = main.querySelector('[data-catalog-results]') ?? main;
      items.addAll(_catalogWindowCards(grid, page, window, upcoming: upcoming));
      final next = _siteUri(
        main.querySelector('a[rel="next"]')?.attributes['href'],
        page,
      );
      final suffix = RegExp('^${first.path}/page/([1-9][0-9]*)/?\$');
      int pageNumber(Uri uri) =>
          int.tryParse(
            uri.path == first.path
                ? uri.queryParameters['page'] ?? '1'
                : suffix.firstMatch(uri.path)?.group(1) ?? '',
          ) ??
          0;
      page = next != null && pageNumber(next) == pageNumber(page) + 1
          ? next.replace(
              queryParameters: {
                ...first.queryParametersAll,
                if (next.path == first.path) 'page': '${pageNumber(next)}',
              },
            )
          : null;
    }
    final hasNext = page != null && !seenPages.contains(page);
    final count = seenItems.length;
    final end = (start + size).clamp(0, count);
    return ProviderMediaPage(
      items: items,
      nextOffset: start > count ? start : end,
      hasMore: end < count || hasNext,
    );
  }

  static ProviderMediaPage _slice(
    List<MultimediaItem> items,
    int offset,
    int limit, {
    bool hasNext = false,
  }) {
    final start = offset.clamp(0, items.length);
    final end = (start + limit.clamp(1, 100)).clamp(start, items.length);
    return ProviderMediaPage(
      items: items.sublist(start, end),
      nextOffset: offset < 0 || start == offset ? end : offset,
      hasMore: end < items.length || hasNext,
    );
  }

  @override
  Future<MultimediaItem> getDetails(String url) async {
    final link = _reference(url, _origin);
    if (link == null) throw const FormatException('Invalid Witanime work URL');
    final uri = link.work;
    final document = await _document(uri);
    final main = _requireMain(document);
    final json = readShowJsonLdMetadata(document);
    final title = _text(main.querySelector('h1')) ?? _string(json['name']);
    if (title == null) {
      throw const FormatException('Witanime work title missing');
    }

    final poster =
        _image(main.querySelector('img[src*="/posters/"]'), uri) ??
        _artwork(
          document
              .querySelector('meta[property="og:image"]')
              ?.attributes['content'],
          uri,
        );
    final description = _extractDescription(main, json);
    final kind = link.movie
        ? MultimediaContentType.movie
        : MultimediaContentType.anime;
    final rawGenres = json['genre'];
    final genres = switch (rawGenres) {
      final List<Object?> values => values.whereType<String>(),
      final String value => value.split(','),
      _ => main.querySelectorAll('a[href*="genre"]').map((e) => e.text),
    };
    final explicitStatus = switch (main
        .querySelector('span[data-status]')
        ?.attributes['data-status']) {
      'completed' => ShowStatus.completed,
      'upcoming' => ShowStatus.upcoming,
      'ongoing' => ShowStatus.ongoing,
      _ => null,
    };
    const detailKeys = <String>{
      'المدة',
      'السنة',
      'التصنيف العمري',
      'المصدر',
      'الاستديو',
      'الاستوديو',
      'البلد',
    };
    var hasUpcomingLabel = false;
    var hasCompletedLabel = false;
    double? score;
    final fields = <String, String>{};
    for (final label in main.querySelectorAll('p, dt, span')) {
      final key = _text(label);
      // The metadata union already visits every span in document order.
      // Reuse its text and skip linked badges before probing for an SVG.
      // An eligible parent span may still contain an SVG inside a child link.
      if (score == null &&
          label.localName == 'span' &&
          !_hasAncestorTag(label, main, 'a') &&
          label.querySelector('svg') != null) {
        score = _scoreFromText(key);
      }
      // The fallback status previously scanned every span again (possibly
      // twice). Include nested labels before the leaf-only metadata check.
      if (explicitStatus == null && label.localName == 'span') {
        if (key == 'قادم' || key == 'لم يعرض بعد') {
          hasUpcomingLabel = true;
        }
        if (key == 'مكتمل' || key == 'منتهي') {
          hasCompletedLabel = true;
        }
      }
      // Only these metadata keys are consumed below. Unrelated episode
      // labels must not read and retain every adjacent sibling's text.
      if (key == null ||
          !detailKeys.contains(key) ||
          label.children.isNotEmpty ||
          fields.containsKey(key)) {
        continue;
      }
      final value = _text(label.nextElementSibling);
      if (value != null) fields[key] = value;
    }
    final status = explicitStatus ??
        (hasUpcomingLabel
            ? ShowStatus.upcoming
            : hasCompletedLabel
                ? ShowStatus.completed
                : ShowStatus.ongoing);
    final duration = RegExp(r'[0-9]+')
        .stringMatch(normalizeLocalizedDigits(fields['المدة'] ?? ''));
    return MultimediaItem(
      title: title,
      url: uri.toString(),
      posterUrl: poster ?? '',
      bannerUrl: _image(main.querySelector('img[src*="/banners/"]'), uri),
      description: description,
      provider: id,
      contentType: kind,
      catalogType: link.movie ? 'فيلم' : _string(json['@type']),
      status: status,
      year: int.tryParse(
        (_string(json['datePublished']) ??
                normalizeLocalizedDigits(fields['السنة'] ?? ''))
            .split('-')
            .first,
      ),
      duration: int.tryParse(duration ?? ''),
      contentRating: fields['التصنيف العمري'],
      source: fields['المصدر'],
      syncData: {
        'awStudio': ?fields['الاستديو'] ?? fields['الاستوديو'],
        'awCountry': ?fields['البلد'],
        'awEnglishTitle': ?_string(json['alternateName']),
      },
      trailers: _trailers(main, uri),
      score: score ?? _rating(json['aggregateRating']),
      tags: genres
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList(),
      episodes: _episodes(main, uri, title, isMovie: link.movie),
      related: _namedCards(main, 'ذات صلة', uri),
      recommendations: _namedCards(main, 'قد يعجبك أيضًا', uri),
    );
  }

  @override
  bool isExplicitStreamSelection(String url) =>
      url.trim().startsWith(witanimeSourceUrlPrefix);

  @override
  Future<List<StreamResult>> loadStreamSources(String url) {
    final resolver = _playback;
    if (resolver == null) {
      return Future<List<StreamResult>>.error(
        UnsupportedError('Witanime playback transport is not configured'),
      );
    }
    return resolver.loadSources(url, forDownload: false);
  }

  @override
  Future<List<StreamResult>> loadDownloadStreamSources(String url) {
    final resolver = _playback;
    if (resolver == null) {
      return Future<List<StreamResult>>.error(
        UnsupportedError('Witanime playback transport is not configured'),
      );
    }
    return resolver.loadSources(url, forDownload: true);
  }

  @override
  Future<List<StreamResult>> loadDownloadStreams(String url) {
    final resolver = _playback;
    if (resolver == null) {
      return Future<List<StreamResult>>.error(
        UnsupportedError('Witanime playback transport is not configured'),
      );
    }
    return resolver.resolveStreams(url, forDownload: true);
  }

  @override
  Future<List<StreamResult>> loadStreams(String url) async {
    final resolver = _playback;
    if (resolver == null) {
      throw UnsupportedError('Witanime playback transport is not configured');
    }
    return resolver.resolveStreams(url, forDownload: false);
  }

  @override
  void prepareForNetworkRetry() {
    _transport;
    _playback?.clearSourcesCache();
  }

  Future<Document> _document(Uri uri, {CancelToken? cancelToken}) async =>
      html.parse(await _fetchHtml(uri, cancelToken: cancelToken));

  Future<Element> _main(Uri uri, {CancelToken? cancelToken}) async =>
      _requireMain(await _document(uri, cancelToken: cancelToken));

  static Element _requireMain(Document document) {
    final main = document.querySelector('main');
    if (main == null) {
      throw const FormatException('Witanime main content missing');
    }
    return main;
  }

  List<MultimediaItem> _namedCards(Element main, String title, Uri uri) =>
      _cardsForHeadings(
        main,
        _shelfHeadings(main).where((heading) => _shelfHeadingText(heading) == title),
        uri,
      );

  List<MultimediaItem> _cardsForHeadings(
    Element main,
    Iterable<Element> candidates,
    Uri uri,
  ) {
    for (final heading in candidates) {
      for (
        var block = heading.parent;
        block != null && block != main;
        block = block.parent
      ) {
        final headings = block.querySelectorAll('h2');
        if (headings.length > 1) break;
        final cards = _cards(block, uri);
        if (cards.isNotEmpty) return cards;
      }
    }
    return const [];
  }

  List<MultimediaItem> _cards(Element scope, Uri uri) {
    final items = <String, MultimediaItem>{};
    for (final anchor in scope.querySelectorAll('a[href]')) {
      final link = _reference(anchor.attributes['href'], uri);
      if (link == null) continue;
      final image = anchor.querySelector('img');
      final title =
          _text(anchor.querySelector('h3, h2')) ??
          _string(image?.attributes['alt']) ??
          _string(anchor.attributes['title']);
      if (title == null) continue;
      final work = link.work.toString();
      final poster = _image(image, uri) ?? '';
      final key = (link.watch ?? link.work).toString();
      if (items[key]?.posterUrl.isNotEmpty == true) continue;
      assert(() { _debugShelfCardMaterializations++; return true; }());
      items[key] = MultimediaItem(
        title: title,
        url: work,
        posterUrl: poster,
        provider: id,
        contentType: link.movie
            ? MultimediaContentType.movie
            : MultimediaContentType.anime,
        score: link.watch == null ? _extractScore(anchor) : null,
        syncData: link.watch == null
            ? null
            : {watchUrlKey: link.watch.toString()},
        episodeBadge: link.watch != null && !link.movie
            ? 'الحلقة ${link.watch!.pathSegments.last}'
            : null,
      );
    }
    return items.values.toList();
  }

  // Catalogue pagination needs the ordering of the fresh prefix, but only
  // the selected window needs score extraction, artwork or card models.
  List<MultimediaItem> _catalogWindowCards(
    Element scope,
    Uri uri,
    ({int start, int end, Set<String> seen}) window, {
    required bool upcoming,
  }) {
    final items = <String, MultimediaItem>{};
    final secondaryContainers = Map<Element, bool>.identity();
    for (final anchor in scope.querySelectorAll('a[href]')) {
      if (_insideSecondarySection(anchor, scope, secondaryContainers)) continue;
      final link = _reference(anchor.attributes['href'], uri);
      if (link == null || link.watch != null) continue;
      final image = anchor.querySelector('img');
      final title =
          _text(anchor.querySelector('h3, h2')) ??
          _string(image?.attributes['alt']) ??
          _string(anchor.attributes['title']);
      if (title == null) continue;
      final work = link.work.toString();
      final previous = items[work];
      if (previous == null) {
        if (!window.seen.add(work)) continue;
        final index = window.seen.length - 1;
        if (index < window.start || index >= window.end) continue;
      } else if (previous.posterUrl.isNotEmpty) {
        continue;
      }
      final item = MultimediaItem(
        title: title,
        url: work,
        posterUrl: _image(image, uri) ?? '',
        provider: id,
        contentType: link.movie
            ? MultimediaContentType.movie
            : MultimediaContentType.anime,
        status: upcoming ? ShowStatus.upcoming : ShowStatus.ongoing,
        score: _extractScore(anchor),
      );
      assert(() {
        _debugCatalogMaterializations++;
        return true;
      }());
      items[work] = item;
    }
    return items.values.toList();
  }

  bool _insideSecondarySection(
    Element anchor,
    Element scope,
    Map<Element, bool> secondaryContainers,
  ) {
    for (
      var parent = anchor.parent;
      parent != null && parent != scope;
      parent = parent.parent
    ) {
      final secondary = secondaryContainers[parent] ??=
          _isSecondaryCatalogContainer(parent);
      if (secondary) return true;
    }
    return false;
  }

  bool _isSecondaryCatalogContainer(Element parent) {
    if (parent.localName == 'aside' || parent.localName == 'nav') return true;
    return parent.children.any((child) {
      assert(() {
        _debugSecondaryCatalogChildVisits++;
        return true;
      }());
      return child.localName == 'h2' &&
          const {'الأعلى تقييمًا', 'قد يعجبك أيضًا'}.contains(_text(child));
    });
  }

  static List<Trailer> _trailers(Element main, Uri base) {
    final trailers = <Trailer>[];
    final seen = <String>{};
    for (final el in main.querySelectorAll(
      'a[href*="youtube.com"], a[href*="youtu.be"], '
      'iframe[src*="youtube.com"], iframe[src*="youtube-nocookie.com"]',
    )) {
      final raw = el.attributes['href'] ?? el.attributes['src'];
      final url = _httpsUri(raw, base)?.toString();
      if (url == null || !seen.add(url)) continue;
      trailers.add(Trailer(url: url));
    }
    return trailers;
  }

  static List<Episode> _episodes(
    Element main,
    Uri work,
    String title, {
    bool isMovie = false,
  }) {
    final list = main.querySelector('[data-episode-list]');
    final scopedAnchors = (list ?? main).querySelectorAll('a[href]');
    final episodes = <String, Episode>{};
    void collect(List<Element> anchors) {
      for (final anchor in anchors) {
        final ref = _reference(anchor.attributes['href'], work);
        final watch = ref?.watch;
        if (watch == null || ref!.work != work) continue;
        final key = watch.toString();
        if (episodes.containsKey(key)) continue;
        final number = normalizeLocalizedDigits(watch.pathSegments.last);
        final value = ref.movie ? null : double.tryParse(number);
        final raw = _text(anchor);
        final name = ref.movie
            ? title
            : (raw != null && raw != 'شاهد الآن' && raw != number
                  ? raw
                  : 'الحلقة $number');
        final dub =
            raw?.contains('مدبلج') == true ||
            anchor.attributes['data-version'] == 'dub';
        episodes[key] = Episode(
          name: name,
          url: key,
          episode: ref.movie
              ? 1
              : (value?.isFinite == true ? value!.truncate() : 0),
          serverNumber: value?.isFinite == true ? number : null,
          serverName: name,
          posterUrl: _image(anchor.querySelector('img'), work),
          isFinal: name.contains('الأخيرة'),
          dubStatus: dub ? DubStatus.dubbed : DubStatus.none,
        );
      }
    }

    collect(scopedAnchors);
    if (episodes.isEmpty && list != null) {
      collect(main.querySelectorAll('a[href]'));
    }
    if (episodes.isEmpty && isMovie) {
      final movieWatch = work.replace(
        pathSegments: ['watch', 'movie', work.pathSegments.last],
      );
      episodes[movieWatch.toString()] = Episode(
        name: title,
        url: movieWatch.toString(),
        episode: 1,
        serverName: title,
      );
    }
    return episodes.values.toList();
  }

  static ({Uri work, Uri? watch, bool movie})? parseCatalogLink(String url) =>
      _reference(url, _origin);

  static ({Uri work, Uri? watch, bool movie})? _reference(
    String? raw,
    Uri base,
  ) {
    final uri = _siteUri(raw, base);
    if (uri == null) return null;
    // Uri already owns the decoded list. Ignore exactly one final empty
    // segment without copying or changing validation of the remaining path.
    final parts = uri.pathSegments;
    final length = parts.isNotEmpty && parts.last.isEmpty
        ? parts.length - 1
        : parts.length;
    for (var index = 0; index < length; index++) {
      final segment = parts[index];
      if (segment.isEmpty ||
          segment.contains('/') ||
          segment.contains(r'\') ||
          segment == '.' ||
          segment == '..') {
        return null;
      }
    }
    final (movie, slug, watch) = switch (length) {
      2 when parts[0] == 'anime' => (false, parts[1], false),
      2 when parts[0] == 'movie' => (true, parts[1], false),
      3 when parts[0] == 'watch' && parts[1] == 'movie' =>
        (true, parts[2], true),
      3 when parts[0] == 'watch' => (false, parts[1], true),
      _ => (false, '', false),
    };
    if (slug.isEmpty) return null;
    return (
      work: Uri(
        scheme: 'https',
        host: _origin.host,
        pathSegments: [movie ? 'movie' : 'anime', slug],
      ),
      watch: watch
          ? Uri(
              scheme: 'https',
              host: _origin.host,
              pathSegments: length == parts.length ? parts : parts.take(length),
            )
          : null,
      movie: movie,
    );
  }

  static Uri? _siteUri(String? raw, Uri base) {
    final uri = _httpsUri(raw, base);
    return uri?.host == _origin.host ? uri!.removeFragment() : null;
  }

  static Uri? _httpsUri(String? raw, Uri base) {
    final parsed = Uri.tryParse(raw?.trim() ?? '');
    if (parsed == null || raw == null || raw.trim().isEmpty) return null;
    final uri = base.resolveUri(parsed);
    return uri.scheme == 'https' &&
            uri.hasAuthority &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty &&
            uri.port == 443
        ? uri
        : null;
  }

  static String? _artwork(String? raw, Uri base) =>
      _httpsUri(raw, base)?.toString();
  static String? _image(Element? image, Uri base) =>
      _artwork(image?.attributes['data-src'], base) ??
      _artwork(image?.attributes['src'], base);

  static String? _text(Element? el) => _string(el?.text);
  static String? _string(Object? raw) {
    final text = raw is String
        ? raw.replaceAll(RegExp(r'\s+'), ' ').trim()
        : '';
    return text.isEmpty ? null : text;
  }

  static String? _extractDescription(Element main, Map<String, dynamic> json) {
    final first = main.querySelector('p.leading-relaxed');
    if (first != null) {
      final scope = first.parent;
      final htmlDescription = joinHtmlParagraphs(
        (scope ?? first).querySelectorAll('p.leading-relaxed'),
      );
      if (htmlDescription != null) return htmlDescription;
    }
    return _string(json['description']);
  }

  static double? _rating(Object? value) {
    if (value is! Map) return null;
    final score = double.tryParse('${value['ratingValue']}');
    return score != null && score >= 0 && score <= 10 ? score : null;
  }

  static double? _scoreFromText(String? text) {
    final normalized = normalizeLocalizedDigits(text ?? '');
    final match = RegExp(r'^([0-9]+(?:\.[0-9]+)?)$').firstMatch(normalized);
    final score = double.tryParse(match?.group(1) ?? '');
    return score != null && score > 0 && score <= 10 ? score : null;
  }

  static double? _extractScore(Element scope) {
    for (final span in scope.querySelectorAll('span')) {
      if (span.querySelector('svg') == null) continue;
      final score = _scoreFromText(_text(span));
      if (score != null) return score;
    }
    return null;
  }

  static bool _hasAncestorTag(Element node, Element boundary, String tag) {
    for (
      var parent = node.parent;
      parent != null && parent != boundary;
      parent = parent.parent
    ) {
      if (parent.localName == tag) return true;
    }
    return false;
  }
}
