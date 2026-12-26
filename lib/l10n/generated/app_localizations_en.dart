// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'AnimeWitcher';

  @override
  String get languageName => 'English';

  @override
  String airingInDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'In $count days',
      one: 'In 1 day',
    );
    return '$_temp0';
  }

  @override
  String airingInHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'In $count hours',
      one: 'In 1 hour',
    );
    return '$_temp0';
  }

  @override
  String airingInMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'In $count minutes',
      one: 'In 1 minute',
    );
    return '$_temp0';
  }

  @override
  String get airingInUnderMinute => 'In under a minute';

  @override
  String get followSystemLanguage => 'Use device language';

  @override
  String get languageSaveFailed => 'Couldn\'t save the language. Try again.';

  @override
  String get home => 'Home';

  @override
  String get search => 'Search';

  @override
  String get explore => 'Explore';

  @override
  String get library => 'Library';

  @override
  String get settings => 'Settings';

  @override
  String get taskbarMore => 'More';

  @override
  String get taskbarManga => 'Manga';

  @override
  String get updateAvailable => 'Update available';

  @override
  String get retry => 'Retry';

  @override
  String get factoryReset => 'Factory reset';

  @override
  String get startupError => 'Startup error';

  @override
  String get general => 'General';

  @override
  String get appTheme => 'App theme';

  @override
  String get recordWatchHistory => 'Watch history';

  @override
  String get defaultHomeScreen => 'Start screen';

  @override
  String get player => 'Player';

  @override
  String get defaultPlayer => 'Default player';

  @override
  String get leftGesture => 'Left gesture';

  @override
  String get rightGesture => 'Right gesture';

  @override
  String get doubleTapToSeek => 'Double-tap to seek';

  @override
  String get swipeToSeek => 'Swipe to seek';

  @override
  String get seekDuration => 'Seek duration';

  @override
  String get bufferDepth => 'Buffer depth';

  @override
  String get defaultResizeMode => 'Default picture size';

  @override
  String get hardwareDecoding => 'Hardware decoding';

  @override
  String get network => 'Network';

  @override
  String get dnsOverHttps => 'DNS over HTTPS';

  @override
  String get dohProvider => 'DoH provider';

  @override
  String get appData => 'App data';

  @override
  String get developer => 'Developer';

  @override
  String get developerOptions => 'Developer options';

  @override
  String get about => 'About';

  @override
  String get version => 'Version';

  @override
  String get enabled => 'Enabled';

  @override
  String get disabled => 'Disabled';

  @override
  String get system => 'System';

  @override
  String get dark => 'Dark';

  @override
  String get light => 'Light';

  @override
  String get later => 'Later';

  @override
  String get updateNow => 'Update now';

  @override
  String get save => 'Save';

  @override
  String get cancel => 'Cancel';

  @override
  String get close => 'Close';

  @override
  String get delete => 'Delete';

  @override
  String get viewDetails => 'View details';

  @override
  String get clearAll => 'Clear all';

  @override
  String get clearAllHistory => 'Clear all history';

  @override
  String get all => 'All';

  @override
  String get none => 'None';

  @override
  String get confirmDownload => 'Confirm download';

  @override
  String get downloadNow => 'Download now';

  @override
  String get selectSource => 'Select a source';

  @override
  String get downloadUnavailable => 'Download unavailable';

  @override
  String get selectAnotherSource => 'Choose another source';

  @override
  String get watchHistoryCleared => 'Watch history cleared';

  @override
  String get downloadingUpdate => 'Downloading update…';

  @override
  String errorPrefix(String message) {
    return 'Error: $message';
  }

  @override
  String updateAvailableTag(String tag) {
    return 'Update available: $tag';
  }

  @override
  String get selectProviderToStart => 'Choose a provider to start watching';

  @override
  String get tapExtensionIcon => 'Tap the extension icon in the corner';

  @override
  String get continueWatching => 'Continue watching';

  @override
  String get noInternetConnection => 'No internet connection';

  @override
  String get siteNotReachable => 'This site can\'t be reached';

  @override
  String get checkConnectionOrDownloads =>
      'Check your connection or watch something you\'ve downloaded.';

  @override
  String get tryVpnOrConnection =>
      'Check your internet connection, or try accessing the site with a VPN.';

  @override
  String errorDetails(String error) {
    return 'Error details: $error';
  }

  @override
  String get goToDownloads => 'Go to downloads';

  @override
  String get selectProvider => 'Choose a provider';

  @override
  String get searchHint => 'Search for anime';

  @override
  String get searchFavoriteContent => 'Find something to watch';

  @override
  String get pressSearchOrEnter => 'Press Search or Enter';

  @override
  String get noResultsFound => 'No results found.';

  @override
  String get couldNotLoadTrending => 'Couldn\'t load trending titles';

  @override
  String get popularMovies => 'Popular movies';

  @override
  String get popularTVShows => 'Popular TV shows';

  @override
  String get newMovies => 'New movies';

  @override
  String get newTVShows => 'New TV shows';

  @override
  String get featuredMovies => 'Featured movies';

  @override
  String get featuredTVShows => 'Featured TV shows';

  @override
  String get lastVideosTVShows => 'Latest TV shows';

  @override
  String get downloads => 'Downloads';

  @override
  String get downloadsTabCompleted => 'Completed';

  @override
  String get noDownloadsYet => 'No downloads yet';

  @override
  String get noCompletedDownloadsYet => 'No completed downloads';

  @override
  String get bookmarks => 'Bookmarks';

  @override
  String episodesCount(int count, int done) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count episodes',
      one: '1 episode',
    );
    return '$_temp0 • $done complete';
  }

  @override
  String get deleteAllEpisodes => 'Delete all episodes';

  @override
  String confirmDeleteAllEpisodes(int count, String title) {
    return 'Delete all $count episodes of “$title” and their files?';
  }

  @override
  String get deleteAll => 'Delete all';

  @override
  String get completed => 'Completed';

  @override
  String get statusQueued => 'Queued…';

  @override
  String get statusDownloading => 'Downloading…';

  @override
  String get statusFinished => 'Finished';

  @override
  String get statusFailed => 'Failed';

  @override
  String get statusCanceled => 'Canceled';

  @override
  String get statusPaused => 'Paused';

  @override
  String get statusWaiting => 'Waiting…';

  @override
  String get fileNotFoundRemoving =>
      'The file is missing. Removing the download record.';

  @override
  String get fileNotFound => 'File not found';

  @override
  String get deleteDownload => 'Delete download';

  @override
  String get confirmDeleteDownload => 'Delete this download and its file?';

  @override
  String get libraryEmpty => 'Your library is empty';

  @override
  String get language => 'Language';

  @override
  String get english => 'English';

  @override
  String get hindi => 'Hindi';

  @override
  String get kannada => 'Kannada';

  @override
  String get unknown => 'Unknown';

  @override
  String get recommended => 'Recommended';

  @override
  String get on => 'On';

  @override
  String get off => 'Off';

  @override
  String get resetDataSubtitle =>
      'Clear settings and app data, but keep installed extensions';

  @override
  String get factoryResetSubtitle =>
      'Clear app data on this device and sign out';

  @override
  String get developerOptionsSubtitle => 'Debug tools and local playback';

  @override
  String get loading => 'Loading…';

  @override
  String get sec => 'sec';

  @override
  String get min => 'min';

  @override
  String get internalPlayer => 'Internal player (media_kit)';

  @override
  String get builtInPlayer => 'Built-in player';

  @override
  String get customNotSet => 'Custom (not set)';

  @override
  String selectGesture(String side) {
    return 'Choose the $side gesture';
  }

  @override
  String get left => 'left';

  @override
  String get right => 'right';

  @override
  String get selectSeekDuration => 'Choose a seek duration';

  @override
  String get selectBufferDepth => 'Choose a buffer depth';

  @override
  String get subtitleSettings => 'Subtitle settings';

  @override
  String size(int size) {
    return 'Size: $size';
  }

  @override
  String get background => 'Background';

  @override
  String get customDohUrlLabel => 'Custom DoH URL';

  @override
  String get enterCustomDohUrl => 'Enter your DoH URL';

  @override
  String get chooseTheme => 'Choose a theme';

  @override
  String get resetDataDialogTitle => 'Reset app data?';

  @override
  String get resetDataDialogContent =>
      'This clears your settings, favorites, and history. Installed extensions are kept.';

  @override
  String get factoryResetDialogTitle => 'Factory reset?';

  @override
  String get factoryResetDialogContent =>
      'This clears app data on this device and signs you out. You can\'t undo it.';

  @override
  String get selectLanguage => 'Choose a language';

  @override
  String get synopsis => 'Synopsis';

  @override
  String get noDescription => 'No description available.';

  @override
  String get videoAlreadyDownloadedPrompt =>
      'You’ve already downloaded this video.';

  @override
  String get playNow => 'Play now';

  @override
  String get deleteDownloadPrompt => 'Delete download?';

  @override
  String get deleteDownloadConfirmation =>
      'Delete this file? You can\'t undo it.';

  @override
  String get no => 'No';

  @override
  String get yesDelete => 'Yes, delete';

  @override
  String get downloadPaused => 'Download paused';

  @override
  String get downloading => 'Downloading';

  @override
  String get speed => 'Speed';

  @override
  String get remaining => 'Remaining';

  @override
  String get resume => 'Resume';

  @override
  String get pause => 'Pause';

  @override
  String get torrentContent => 'Torrent contents';

  @override
  String get audioTracks => 'Audio tracks';

  @override
  String get noAudioTracks => 'No audio tracks found';

  @override
  String get subtitles => 'Subtitles';

  @override
  String get options => 'Options';

  @override
  String get noSubtitlesFound => 'No subtitle tracks found';

  @override
  String get playbackSpeed => 'Playback speed';

  @override
  String get subtitleOptions => 'Subtitle options';

  @override
  String get hlsSubtitleWarning =>
      'The active HLS player doesn\'t support external subtitles on this platform.';

  @override
  String get loadFromDevice => 'Load from device';

  @override
  String get syncDelay => 'Sync / delay';

  @override
  String get styleSettings => 'Style settings';

  @override
  String get searchOnline => 'Search for subtitles online';

  @override
  String get subtitleSync => 'Subtitle sync';

  @override
  String get subtitleDelayWarning =>
      'The active player doesn\'t support subtitle delay.';

  @override
  String get resetDelay => 'Reset delay';

  @override
  String get subtitleStyles => 'Subtitle styles';

  @override
  String get mediaKitStylingWarning =>
      'Subtitle styling is currently available only in the media_kit player.';

  @override
  String get resetToDefault => 'Restore defaults';

  @override
  String get fontSize => 'Font size';

  @override
  String get verticalPosition => 'Vertical position';

  @override
  String get textColor => 'Text color';

  @override
  String get backgroundColor => 'Background color';

  @override
  String get backgroundOpacity => 'Background opacity';

  @override
  String get subtitleSearch => 'Subtitle search';

  @override
  String get searchSubtitleNameHint => 'Search for subtitles…';

  @override
  String get enterSearchSubtitlePrompt => 'Enter a title to find subtitles.';

  @override
  String get noSubtitleResults => 'No subtitles found. Try a different search.';

  @override
  String get downloadingApplyingSubtitle =>
      'Downloading and applying subtitles…';

  @override
  String get failedToDownloadSubtitle => 'Couldn\'t download subtitles.';

  @override
  String get failedToLoadSubtitles => 'Couldn\'t load subtitles. Try again.';

  @override
  String get error => 'Error';

  @override
  String get ok => 'OK';

  @override
  String get movies => 'Movies';

  @override
  String get series => 'Series';

  @override
  String get anime => 'Anime';

  @override
  String get liveStreams => 'Live streams';

  @override
  String get debug => 'Debug';

  @override
  String get invalidNavigation =>
      'This page couldn\'t be opened. Go back and try again.';

  @override
  String get startOver => 'Start over';

  @override
  String get goBack => 'Go back';

  @override
  String get resolving => 'Finding the stream…';

  @override
  String get downloaded => 'Downloaded';

  @override
  String get download => 'Download';

  @override
  String get debugOnlyFeature =>
      'This feature is only available in debug builds';

  @override
  String get streamUrl => 'Stream URL';

  @override
  String get play => 'Play';

  @override
  String get verifyingSourceSize => 'Checking the source and file size…';

  @override
  String get fileSaveLocationNotification =>
      'The file will be saved in Downloads.';

  @override
  String get resumingPlayback => 'Resuming playback';

  @override
  String pausedAt(String time) {
    return 'Paused at $time';
  }

  @override
  String resumesAutomatically(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Resumes automatically in $count seconds',
      one: 'Resumes automatically in one second',
    );
    return '$_temp0';
  }

  @override
  String get resumeNow => 'Resume now';

  @override
  String get playbackError => 'Playback error';

  @override
  String get confirmClearHistory => 'Remove all items from your watch history?';

  @override
  String seasonWithNumber(Object number) {
    return 'Season $number';
  }

  @override
  String get starting => 'Starting…';

  @override
  String percentWatched(int percent) {
    return '$percent% watched';
  }

  @override
  String get sub => 'Sub';

  @override
  String get dub => 'Dub';

  @override
  String playEpisode(String label, Object season, Object episode) {
    return '$label S$season E$episode';
  }

  @override
  String get debugTools => 'Debug tools';

  @override
  String get playLocalVideo => 'Play a local video';

  @override
  String get playLocalVideoSubtitle => 'Play a video from your device';

  @override
  String get streamUrlSubtitle => 'Play from a network link';

  @override
  String get streamTorrent => 'Stream a torrent';

  @override
  String get streamTorrentSubtitle => 'Choose a local torrent file to play';

  @override
  String get enterVideoUrlHint =>
      'Enter a video link (HTTP, magnet, or another supported type)';

  @override
  String get networkStream => 'Network stream';

  @override
  String removedFromHistory(String title) {
    return 'Removed $title from history';
  }

  @override
  String get custom => 'Custom';

  @override
  String get refreshingLiveStream => 'Refreshing the live stream…';

  @override
  String get removeFromHistory => 'Remove from history';

  @override
  String get live => 'Live';

  @override
  String get volume => 'Volume';

  @override
  String get brightness => 'Brightness';

  @override
  String get fit => 'Fit';

  @override
  String get zoom => 'Zoom';

  @override
  String get stretch => 'Stretch';

  @override
  String titleWithParam(String title) {
    return 'Title: $title';
  }

  @override
  String sourceWithParam(String source) {
    return 'Source: $source';
  }

  @override
  String sizeWithParam(String size) {
    return 'Size: $size';
  }

  @override
  String usingInternalPlayerError(String error) {
    return 'Error: $error. Using the internal player.';
  }

  @override
  String playerNotDetected(String playerName) {
    return 'Couldn\'t find $playerName. Opening the built-in player.';
  }

  @override
  String seasonWithEpisodes(Object number, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count episodes',
      one: '1 episode',
    );
    return 'Season $number ($_temp0)';
  }

  @override
  String get cloudflare => 'Cloudflare';

  @override
  String get google => 'Google';

  @override
  String get adguard => 'AdGuard';

  @override
  String get dnsWatch => 'DNS.Watch';

  @override
  String get quad9 => 'Quad9';

  @override
  String get dnsSb => 'DNS.SB';

  @override
  String get canadianShield => 'Canadian Shield';

  @override
  String get tmdb => 'TMDB';

  @override
  String selectSourceForPlayer(String playerName) {
    return 'Choose a source for $playerName';
  }

  @override
  String get noPluginsInstalled => 'No extensions installed';

  @override
  String get availableSources => 'Available sources';

  @override
  String get seasons => 'Seasons';

  @override
  String get episodes => 'Episodes';

  @override
  String get selectSourceToPlay =>
      'Choose one of the available sources above to start playback.';

  @override
  String episodeCountOnly(num count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count episodes',
      one: '1 episode',
    );
    return '$_temp0';
  }

  @override
  String get noEpisodesFound => 'No episodes found';

  @override
  String get local => 'Local';

  @override
  String get remote => 'Remote';

  @override
  String get torrent => 'Torrent';

  @override
  String get unlock => 'Unlock';

  @override
  String get lock => 'Lock';

  @override
  String get sources => 'Sources';

  @override
  String get tracks => 'Tracks';

  @override
  String get content => 'Content';

  @override
  String get stats => 'Stats';

  @override
  String get resize => 'Picture size';

  @override
  String get next => 'Next';

  @override
  String get pip => 'Picture-in-picture';

  @override
  String get pipUnavailable =>
      'Picture-in-picture couldn\'t be started on this device';

  @override
  String get rotate => 'Rotate';

  @override
  String get windowed => 'Windowed';

  @override
  String get fullscreen => 'Fullscreen';

  @override
  String get movieDetails => 'Movie details';

  @override
  String get showDetails => 'Show details';

  @override
  String get tagline => 'Tagline';

  @override
  String get status => 'Status';

  @override
  String get releaseDate => 'Release date';

  @override
  String get firstAirDate => 'First aired';

  @override
  String get originalLanguage => 'Original language';

  @override
  String get originCountry => 'Country of origin';

  @override
  String get budgetLabel => 'Budget';

  @override
  String get revenueLabel => 'Revenue';

  @override
  String get paused => 'Paused';

  @override
  String get watched => 'Watched';

  @override
  String get watching => 'Watching';

  @override
  String get lastWatched => 'Last watched';

  @override
  String get movie => 'Movie';

  @override
  String get tvShow => 'TV show';

  @override
  String get failedToLoadContent => 'Couldn\'t load the content';

  @override
  String get director => 'Director';

  @override
  String get creator => 'Creator';

  @override
  String get showMore => 'Show more';

  @override
  String get showLess => 'Show less';

  @override
  String get viewAll => 'View all';

  @override
  String seasonsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count seasons',
      one: '1 season',
    );
    return '$_temp0';
  }

  @override
  String get noInternetError => 'No internet connection';

  @override
  String get timeoutError => 'The request timed out. Try again.';

  @override
  String get serverError => 'The server returned an error. Try again later.';

  @override
  String get contentNotFoundError => 'The content wasn\'t found.';

  @override
  String get accessDeniedError => 'Access denied. Check your sign-in details.';

  @override
  String get serviceUnavailableError =>
      'The service is unavailable. Try again later.';

  @override
  String get generalError => 'Something went wrong. Try again.';

  @override
  String get skip => 'Skip';

  @override
  String get goLive => 'Go live';

  @override
  String get dismiss => 'Dismiss';

  @override
  String get nextUp => 'Next up';

  @override
  String sourceAttempt(int index, int total) {
    return 'Source $index of $total';
  }

  @override
  String get trying => 'Trying';

  @override
  String get failed => 'Failed';

  @override
  String get selected => 'Selected';

  @override
  String get playing => 'Playing';

  @override
  String get pending => 'Pending';

  @override
  String get discord => 'Discord';

  @override
  String get discordSubtitle => 'Join our server';

  @override
  String get telegram => 'Telegram';

  @override
  String get telegramSubtitle => 'Join our channel';

  @override
  String developedBy(String name) {
    return 'Developed by $name';
  }

  @override
  String playEpisodeOnly(String label, int episode) {
    return '$label episode $episode';
  }

  @override
  String get wifiQualityPreference => 'Preferred quality on Wi-Fi';

  @override
  String get mobileQualityPreference => 'Preferred quality on mobile data';

  @override
  String get anyNoPreference => 'Any quality';

  @override
  String get subtitleAccounts => 'Subtitle accounts';

  @override
  String get notLoggedIn => 'Not signed in';

  @override
  String loggedInAs(String username) {
    return 'Signed in as $username';
  }

  @override
  String get apiKeyConfigured => 'API key configured';

  @override
  String get keyNotSet => 'No key set';

  @override
  String get testConnection => 'Test connection';

  @override
  String get connectedSuccessfully => 'Connected successfully';

  @override
  String get connectionFailed => 'Connection failed';

  @override
  String get username => 'Username';

  @override
  String get password => 'Password';

  @override
  String get noAccountRegister => 'Don\'t have an account? Sign up';

  @override
  String get apiKey => 'API key';

  @override
  String get email => 'Email';

  @override
  String get fetchMyApiKey => 'Get my API key';

  @override
  String get keyVerified => 'Key verified';

  @override
  String get invalidApiKey => 'Invalid API key';

  @override
  String get openSubtitlesAuthSubtitle =>
      'Sign in for higher limits and ad-free subtitles.';

  @override
  String get subDlAuthSubtitle =>
      'Enter your SubDL API key, or sign in below to get it.';

  @override
  String get orFetchViaAccount => 'Or get it from your account';

  @override
  String get subSourceAuthSubtitle =>
      'SubSource works without setup. You can add your own official API key for better reliability.';

  @override
  String get apiKeyOptionalOverride => 'API key (optional)';

  @override
  String get enterKeyToOverrideDefault => 'Enter a key to replace the default';

  @override
  String get getApiKeyFromProfile =>
      'Get your API key from your SubSource profile';

  @override
  String get qualityNotGuaranteed =>
      'Sources are sorted by preference, but playback quality depends on what\'s available from your provider.';

  @override
  String get keepSourcesOriginalOrder => 'Keep sources in their original order';

  @override
  String get openLink => 'Open link';

  @override
  String get openSubtitles => 'OpenSubtitles';

  @override
  String get subDl => 'SubDL';

  @override
  String get subSource => 'SubSource';

  @override
  String get diagnostics => 'Diagnostics';

  @override
  String get viewLogs => 'View logs';

  @override
  String get viewLogsSubtitle => 'See app activity and errors';

  @override
  String get clearCache => 'Clear temporary files';

  @override
  String get clearCacheSubtitle => 'Cached images and videos';

  @override
  String get clearCacheDialogTitle => 'Clear temporary files?';

  @override
  String get clearCacheDialogContent =>
      'Cached images and videos will be deleted.';

  @override
  String get clearCacheNow => 'Clear temporary files';

  @override
  String get cacheCleared => 'Cache cleared';

  @override
  String get calculating => 'Calculating…';

  @override
  String get playerControls => 'Player controls';

  @override
  String get showPip => 'Picture-in-picture button';

  @override
  String get showResize => 'Picture size button';

  @override
  String get showRotate => 'Rotate button';

  @override
  String get showPlaybackSpeed => 'Playback speed button';

  @override
  String get showEpisodes => 'Episodes button';

  @override
  String get playerControlsSubtitle => 'Show or hide buttons';

  @override
  String get relatedAnime => 'Related anime';

  @override
  String get accounts => 'Accounts';

  @override
  String get exploreAnime => 'Explore anime';

  @override
  String get exploreMovies => 'Explore movies';

  @override
  String get skipIntro => 'Skip intro';

  @override
  String get skipOutro => 'Skip credits';

  @override
  String get skipRecap => 'Skip recap';

  @override
  String get titlePosition => 'Title position';

  @override
  String get titlePositionBelowPoster => 'Below the poster';

  @override
  String get titlePositionInsidePoster => 'On the poster';

  @override
  String get upNext => 'Up next';

  @override
  String get manga => 'Manga';

  @override
  String get manhwa => 'Manhwa';

  @override
  String get chapters => 'Chapters';

  @override
  String get latestChapters => 'New chapters';

  @override
  String get mangaDetails => 'Details';

  @override
  String get mangaNoChapters => 'No chapters';

  @override
  String get mangaNoPages => 'No pages';

  @override
  String get mangaDownloadChapter => 'Download chapter';

  @override
  String get mangaDeleteChapter => 'Delete chapter';

  @override
  String get mangaCompleted => 'Completed';

  @override
  String get mangaLibraryType => 'Library category';

  @override
  String get mangaReadingNow => 'Reading now';

  @override
  String get mangaContinueLater => 'Continue later';

  @override
  String get mangaPlanToRead => 'Plan to read';

  @override
  String get mangaCompletedReading => 'Finished reading';

  @override
  String get mangaNotInterested => 'Not interested';

  @override
  String get searchDomainAnime => 'Anime';

  @override
  String get searchDomainAnimation => 'Animation';

  @override
  String get searchDomainManga => 'Manga';

  @override
  String get searchDomainCharacters => 'Characters';

  @override
  String get searchDomainTooltip => 'Search category';

  @override
  String mangaChapterCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count chapters',
      one: '1 chapter',
    );
    return '$_temp0';
  }

  @override
  String get upscalingTitle => 'Video enhancement';

  @override
  String get upscalingEnable => 'Enable video enhancement';

  @override
  String get upscalingChooseEngine => 'Engine';

  @override
  String get upscalingOffHint =>
      'Video plays without enhancement. Choose an engine to turn it on.';

  @override
  String get upscalingShaderPreview => 'Shader preview';

  @override
  String get upscalingShaderPreviewHint =>
      'Try your current settings on an anime frame.';

  @override
  String get videoUpscaling => 'Video upscaling';

  @override
  String get previewMissingAnime4k =>
      'No shader folder selected. The preview shows the original image.';

  @override
  String get upscalingOriginal => 'No enhancement';

  @override
  String get upscalingSaveFailed => 'Couldn\'t save this setting. Try again.';

  @override
  String get upscalingPreviewUnavailable =>
      'Couldn\'t load the comparison image.';

  @override
  String get componentLicenses => 'Component licenses';

  @override
  String get componentLicenseUnavailable => 'Couldn\'t open the license text.';

  @override
  String get iosContinuedProcessingTitle => 'Continued Processing (iOS 26+)';

  @override
  String get iosContinuedProcessingSubtitle =>
      'Keep downloads running in the background with iOS Continued Processing';

  @override
  String get iosBackgroundLocationTitle => 'Background Downloads';

  @override
  String get iosBackgroundLocationSubtitle =>
      'Use location access to keep downloads active in the background';

  @override
  String get iosBackgroundLocationPermissionDenied =>
      'Allow \"Always\" location access in iOS Settings to keep downloads running in the background.';
}
