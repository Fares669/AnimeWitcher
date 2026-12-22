import 'package:flutter/material.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/episode_label.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/utils/media_display_labels.dart';
import '../../../core/widgets/m3_feedback_pill.dart';
import '../../../shared/widgets/source_picker_skeleton.dart';
import '../../../shared/widgets/taskbar_visibility.dart';

Future<StreamResult?> showStreamSourcePicker(
  BuildContext context,
  List<StreamResult> sources, {
  Future<List<StreamResult>>? sourcesFuture,
  required bool forDownload,
  String? episodeLabel,
}) {
  // A cached request can fail before the sheet's first frame subscribes.
  sourcesFuture?.ignore();
  return showModalOverTaskbar<StreamResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => _SourcePickerSheet(
      sources: sources,
      sourcesFuture: sourcesFuture,
      forDownload: forDownload,
      episodeLabel: episodeLabel,
    ),
  );
}

/// Uses the server-provided episode label as the picker title when available.
/// The generic title remains the safe fallback for non-episode content.
String sourcePickerHeader(
  String? episodeLabel, {
  String fallback = 'اختر المصدر',
}) {
  final label = episodeLabel ?? '';
  if (label.trim().isNotEmpty) return label;
  return fallback;
}

/// Primary server label for the source picker, or null when there is no episode.
String? episodePickerTitle(Episode? episode, {BuildContext? context}) {
  if (episode == null) return null;
  final label = context == null
      ? formatEpisodePrimaryLabel(
          episode: episode.episode,
          isFinal: episode.isFinal,
          serverName: episode.serverName,
        )
      : localizedEpisodeLabel(
          context,
          episode: episode.episode,
          isFinal: episode.isFinal,
          serverName: episode.serverName,
        ).primary;
  return label.isEmpty ? null : label;
}

class _SourcePickerSheet extends StatefulWidget {
  final List<StreamResult> sources;
  final Future<List<StreamResult>>? sourcesFuture;
  final bool forDownload;
  final String? episodeLabel;

  const _SourcePickerSheet({
    required this.sources,
    required this.sourcesFuture,
    required this.forDownload,
    required this.episodeLabel,
  });

  @override
  State<_SourcePickerSheet> createState() => _SourcePickerSheetState();
}

class _SourcePickerSheetState extends State<_SourcePickerSheet> {
  StreamSourceLanguage? _language;
  StreamSourceAudioType? _audioType;
  List<StreamResult>? _parsedSources;
  var _parsedLength = 0;
  var _sourceAudio = Map<StreamResult, StreamSourceAudioMetadata>.identity();

  bool _reuseSourceRows = false;
  ({List<StreamResult> sources, List<_SourcePickerRow> rows})? _newestRows;
  ({List<StreamResult> sources, List<_SourcePickerRow> rows})? _olderRows;

  static bool _sameRawSequence(
    List<StreamResult> previous,
    List<StreamResult> current,
  ) {
    if (previous.length != current.length) return false;
    for (var i = 0; i < current.length; i++) {
      if (!identical(previous[i], current[i])) return false;
    }
    return true;
  }

  List<_SourcePickerRow> _rowsFor(List<StreamResult> sources) {
    final newest = _newestRows;
    if (newest != null && _sameRawSequence(newest.sources, sources)) {
      return newest.rows;
    }
    final older = _olderRows;
    if (older != null && _sameRawSequence(older.sources, sources)) {
      _newestRows = older;
      _olderRows = newest;
      return older.rows;
    }
    final rows = _buildSourcePickerRows(sources);
    // The filter already owns this short, ordered input list. Do not retain
    // extra copies or any more than two small result groups.
    if (sources.length > 1 && rows.length <= 48) {
      _olderRows = newest;
      _newestRows = (sources: sources, rows: rows);
    }
    return rows;
  }

  void _prepareAudio(List<StreamResult> sources) {
    if (identical(_parsedSources, sources) &&
        _parsedLength == sources.length &&
        sources.every(_sourceAudio.containsKey)) {
      return;
    }
    final audio = Map<StreamResult, StreamSourceAudioMetadata>.identity();
    for (final source in sources) {
      audio.putIfAbsent(
        source,
        () => _sourceAudio[source] ?? streamSourceAudioMetadata(source),
      );
    }
    _sourceAudio = audio;
    _parsedSources = sources;
    _parsedLength = sources.length;
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        child: widget.sourcesFuture == null
            ? _buildSourcesBody(context, widget.sources)
            : FutureBuilder<List<StreamResult>>(
                future: widget.sourcesFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    if (widget.sources.isNotEmpty) {
                      return _buildSourcesBody(context, widget.sources);
                    }
                    return _sheetList(
                      context,
                      // A swipe through anonymous placeholders should not
                      // leave the real list scrolled past its first quality.
                      viewportKey: const ValueKey('source-picker-loading'),
                      headers: const [],
                      rowCount: SourcePickerSkeletonGroup.groupCount,
                      rowBuilder: (context, index) => SourcePickerSkeletonGroup(
                        key: ValueKey(index),
                        index: index,
                        loadingLabel: index == 0
                            ? AppLocalizations.of(context)?.loading ??
                                  'جارٍ التحميل...'
                            : null,
                      ),
                    );
                  }
                  if (snapshot.hasError) {
                    return _sheetList(
                      context,
                      headers: [
                        _SourcePickerMessage(
                          widget.forDownload
                              ? appText(
                                  context,
                                  english: 'Could not load download sources',
                                  arabic: 'تعذر تحميل مصادر التنزيل',
                                )
                              : appText(
                                  context,
                                  english: 'Could not load playback sources',
                                  arabic: 'تعذر تحميل مصادر التشغيل',
                                ),
                          type: ToastType.error,
                        ),
                      ],
                    );
                  }
                  return _buildSourcesBody(
                    context,
                    snapshot.data ?? const <StreamResult>[],
                  );
                },
              ),
      ),
    );
  }

  /// A single viewport keeps the title, wrapped tabs and source rows
  /// reachable in landscape and at large accessibility text sizes.
  Widget _sheetList(
    BuildContext context, {
    Key? viewportKey,
    required List<Widget> headers,
    int rowCount = 0,
    IndexedWidgetBuilder? rowBuilder,
  }) {
    return CustomScrollView(
      key: viewportKey,
      primary: false,
      shrinkWrap: true,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
            child: Text(
              sourcePickerHeader(
                widget.episodeLabel,
                fallback: appText(
                  context,
                  english: 'Choose a source',
                  arabic: 'اختر المصدر',
                ),
              ),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
        ),
        for (final header in headers) SliverToBoxAdapter(child: header),
        if (rowBuilder != null)
          SliverPadding(
            padding: const EdgeInsets.only(bottom: 12),
            sliver: SliverList.builder(
              itemBuilder: rowBuilder,
              itemCount: rowCount,
            ),
          ),
      ],
    );
  }

  Widget _buildSourcesBody(BuildContext context, List<StreamResult> sources) {
    if (sources.isEmpty) {
      return _sheetList(
        context,
        headers: [
          _SourcePickerMessage(
            widget.forDownload
                ? appText(
                    context,
                    english: 'No download sources found.',
                    arabic: 'لم يتم العثور على مصادر تنزيل.',
                  )
                : appText(
                    context,
                    english: 'No playback sources found.',
                    arabic: 'لم يتم العثور على مصادر تشغيل.',
                  ),
          ),
        ],
      );
    }
    _prepareAudio(sources);
    // Keep an old sliver builder bound to its own parsed snapshot.
    final sourceAudio = _sourceAudio;
    final presentLanguages = {
      for (final source in sources) sourceAudio[source]!.language,
    };
    final languages = [
      for (final candidate in StreamSourceLanguage.values)
        if (presentLanguages.contains(candidate)) candidate,
    ];
    final language = languages.contains(_language)
        ? _language!
        : languages.first;
    final languageSources = [
      for (final source in sources)
        if (sourceAudio[source]!.language == language) source,
    ];
    final presentTypes = {
      for (final source in languageSources) sourceAudio[source]!.audioType,
    };
    final audioTypes = [
      for (final candidate in StreamSourceAudioType.values)
        if (presentTypes.contains(candidate)) candidate,
    ];
    final audioType = audioTypes.contains(_audioType)
        ? _audioType
        : audioTypes.isEmpty
        ? null
        : audioTypes.first;
    final selectedSources = [
      for (final source in languageSources)
        if (audioType == null || sourceAudio[source]!.audioType == audioType)
          source,
    ];
    final rows = _reuseSourceRows
        ? _rowsFor(selectedSources)
        : _buildSourcePickerRows(selectedSources);
    return _sheetList(
      context,
      headers: [
        if (languages.length > 1 ||
            languages.first != StreamSourceLanguage.unknown)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(20, 4, 20, 4),
            child: Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final option in languages)
                    ChoiceChip(
                      key: ValueKey('source-picker-language-${option.name}'),
                      label: Text(option.labelFor(context)),
                      selected: option == language,
                      onSelected: (_) => setState(() {
                        _reuseSourceRows = true;
                        _language = option;
                        _audioType = null;
                      }),
                    ),
                ],
              ),
            ),
          ),
        if (audioTypes.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 20, 6),
            child: Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final option in audioTypes)
                    ChoiceChip(
                      key: ValueKey('source-picker-mode-${option.name}'),
                      label: Text(option.labelFor(context)),
                      visualDensity: VisualDensity.compact,
                      labelPadding: const EdgeInsets.symmetric(horizontal: 2),
                      selected: audioType == option,
                      onSelected: (_) => setState(() {
                        _reuseSourceRows = true;
                        _audioType = option;
                      }),
                    ),
                ],
              ),
            ),
          ),
      ],
      rowCount: rows.length,
      rowBuilder: (context, index) {
        final row = rows[index];
        if (row.heading != null) {
          return _SourceQualityHeader(
            label: sourceQualityDisplayLabel(context, row.heading!),
          );
        }
        final source = row.source!;
        return ListTile(
          contentPadding: const EdgeInsetsDirectional.only(start: 36, end: 20),
          leading: Icon(
            widget.forDownload
                ? Icons.file_download_outlined
                : Icons.play_circle_outline,
          ),
          title: Text(
            sourceAudio[source]!.serverName,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          onTap: () => Navigator.of(context).pop(source),
        );
      },
    );
  }
}

/// Interpret explicit language and audio labels on source names.
/// Never infer audio language from URL, host, or available subtitle tracks.
enum StreamSourceLanguage {
  arabic('العربية', 'Arabic'),
  english('الإنجليزية', 'English'),
  unknown('غير محدد', 'Unspecified');

  const StreamSourceLanguage(this.label, this._englishLabel);
  final String label;
  final String _englishLabel;

  String labelFor(BuildContext context) =>
      appText(context, english: _englishLabel, arabic: label);
}

enum StreamSourceAudioType {
  subtitles('ترجمة', 'Subtitled'),
  dubbed('دبلجة', 'Dubbed');

  const StreamSourceAudioType(this.label, this._englishLabel);
  final String label;
  final String _englishLabel;

  String labelFor(BuildContext context) =>
      appText(context, english: _englishLabel, arabic: label);
}

class StreamSourceAudioMetadata {
  const StreamSourceAudioMetadata({
    required this.serverName,
    required this.language,
    required this.audioType,
  });

  final String serverName;
  final StreamSourceLanguage language;
  final StreamSourceAudioType? audioType;
}

final _audioVariantSuffix = RegExp(
  r'\s*\((عربي مترجم|عربي مدبلج|إنجليزي مترجم|إنجليزي مدبلج|Arabic sub|Arabic dub|English sub|English dub)\)\s*$',
  caseSensitive: false,
);

StreamSourceAudioMetadata streamSourceAudioMetadata(StreamResult source) {
  final label = source.source.trim();
  final suffix = _audioVariantSuffix.firstMatch(label);
  if (suffix == null) {
    return StreamSourceAudioMetadata(
      serverName: label,
      language: StreamSourceLanguage.unknown,
      audioType: null,
    );
  }
  final name = label.substring(0, suffix.start).trim();
  if (name.isEmpty) {
    return StreamSourceAudioMetadata(
      serverName: label,
      language: StreamSourceLanguage.unknown,
      audioType: null,
    );
  }
  final variant = suffix.group(1)!.toLowerCase();
  return StreamSourceAudioMetadata(
    serverName: name,
    language: variant.startsWith('عربي') || variant.startsWith('arabic')
        ? StreamSourceLanguage.arabic
        : StreamSourceLanguage.english,
    audioType: variant.endsWith('مترجم') || variant.endsWith('sub')
        ? StreamSourceAudioType.subtitles
        : StreamSourceAudioType.dubbed,
  );
}

String streamSourceDisplayName(StreamResult source) =>
    streamSourceAudioMetadata(source).serverName;

List<StreamSourceLanguage> availableStreamSourceLanguages(
  List<StreamResult> sources,
) {
  final available = sources
      .map((source) => streamSourceAudioMetadata(source).language)
      .toSet();
  return [
    for (final language in StreamSourceLanguage.values)
      if (available.contains(language)) language,
  ];
}

List<StreamSourceAudioType> availableStreamSourceAudioTypes(
  List<StreamResult> sources,
) {
  final available = sources
      .map((source) => streamSourceAudioMetadata(source).audioType)
      .toSet();
  return [
    for (final audioType in StreamSourceAudioType.values)
      if (available.contains(audioType)) audioType,
  ];
}

List<StreamResult> filterStreamSourcesByAudio(
  List<StreamResult> sources, {
  required StreamSourceLanguage language,
  StreamSourceAudioType? audioType,
}) => [
  for (final source in sources)
    if (streamSourceAudioMetadata(source).language == language &&
        (audioType == null ||
            streamSourceAudioMetadata(source).audioType == audioType))
      source,
];

class _SourcePickerMessage extends StatelessWidget {
  final String message;
  final ToastType type;

  const _SourcePickerMessage(this.message, {this.type = ToastType.info});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          M3FeedbackPill(
            message: message,
            type: type,
            icon: type == ToastType.info ? Icons.cloud_off_rounded : null,
            blurBackdrop: false,
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(AppLocalizations.of(context)?.close ?? 'إغلاق'),
          ),
        ],
      ),
    );
  }
}

List<_SourcePickerRow> _buildSourcePickerRows(List<StreamResult> sources) {
  return <_SourcePickerRow>[
    for (final group in groupStreamSourcesByQuality(sources)) ...[
      _SourcePickerRow.heading(group.qualityLabel),
      for (final source in group.sources) _SourcePickerRow.source(source),
    ],
  ];
}

/// Groups sources exactly as both source pickers display them: highest quality
/// first, then preferred servers inside each quality.
List<StreamSourceQualityGroup> groupStreamSourcesByQuality(
  List<StreamResult> sources,
) {
  final entries = <_SourcePickerEntry>[
    for (var i = 0; i < sources.length; i++) _SourcePickerEntry(sources[i], i),
  ];

  entries.sort((a, b) {
    final qualityCompare = b.qualityScore.compareTo(a.qualityScore);
    if (qualityCompare != 0) return qualityCompare;

    final serverCompare = a.serverPriority.compareTo(b.serverPriority);
    if (serverCompare != 0) return serverCompare;

    final nameCompare = a.serverName.compareTo(b.serverName);
    if (nameCompare != 0) return nameCompare;

    return a.originalIndex.compareTo(b.originalIndex);
  });

  final grouped = <String, List<StreamResult>>{};
  for (final entry in entries) {
    grouped
        .putIfAbsent(entry.qualityLabel, () => <StreamResult>[])
        .add(entry.source);
  }
  return <StreamSourceQualityGroup>[
    for (final entry in grouped.entries)
      StreamSourceQualityGroup(qualityLabel: entry.key, sources: entry.value),
  ];
}

/// Formats the built-in unknown quality marker without changing source
/// grouping, selection keys, supplied quality strings, or numeric resolution.
String sourceQualityDisplayLabel(BuildContext context, String label) =>
    label == _unknownSourceQuality
    ? appText(
        context,
        english: 'Unknown quality',
        arabic: _unknownSourceQuality,
      )
    : label;

String streamSourceQualityLabel(StreamResult source) =>
    _qualityLabel(source.quality);

class StreamSourceQualityGroup {
  const StreamSourceQualityGroup({
    required this.qualityLabel,
    required this.sources,
  });

  final String qualityLabel;
  final List<StreamResult> sources;
}

final _serverPriorityNoise = RegExp(r'[^A-Z0-9]');

int _serverPriority(String source) {
  final normalized = source.toUpperCase().replaceAll(_serverPriorityNoise, '');
  if (normalized.startsWith('PD') || normalized.contains('PIXELDRAIN')) {
    return 0;
  }
  if (normalized.startsWith('MF') || normalized.contains('MEDIAFIRE')) {
    return 1;
  }
  if (normalized.startsWith('ST') || normalized.contains('STREAMTAPE')) {
    return 2;
  }
  if (normalized.startsWith('SF')) {
    return 3;
  }
  return 10;
}

int _qualityScore(String? quality) {
  final raw = quality?.trim();
  if (raw == null || raw.isEmpty) return -1;

  final lower = raw.toLowerCase();
  final numericMatch = RegExp(r'(\d{3,4})').firstMatch(lower);
  if (numericMatch != null) {
    return int.tryParse(numericMatch.group(1)!) ?? -1;
  }

  if (lower.contains('4k') || lower.contains('uhd')) return 2160;
  if (lower.contains('fhd') || lower.contains('fullhd')) return 1080;
  if (lower == 'hd' || lower.contains('hd')) return 720;
  if (lower.contains('sd')) return 480;
  return -1;
}

const _unknownSourceQuality = 'غير معروف';

String _qualityLabel(String? quality, [int? qualityScore]) {
  final score = qualityScore ?? _qualityScore(quality);
  if (score > 0) return '${score}p';

  final raw = quality?.trim();
  if (raw != null && raw.isNotEmpty) return raw;
  return _unknownSourceQuality;
}

class _SourcePickerEntry {
  _SourcePickerEntry(this.source, this.originalIndex);

  final StreamResult source;
  final int originalIndex;

  // Sorting may never compare this entry within its quality. Defer the
  // server keys to the first relevant comparison, then reuse them.
  late final String? _rawQuality = source.quality;
  late final int qualityScore = _qualityScore(_rawQuality);
  late final String qualityLabel = _qualityLabel(_rawQuality, qualityScore);
  late final String _rawServer = source.source;
  late final int serverPriority = _serverPriority(_rawServer);
  late final String serverName = _rawServer.toLowerCase();
}

class _SourcePickerRow {
  final String? heading;
  final StreamResult? source;

  const _SourcePickerRow.heading(this.heading) : source = null;
  const _SourcePickerRow.source(this.source) : heading = null;
}

class _SourceQualityHeader extends StatelessWidget {
  final String label;

  const _SourceQualityHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 18, 20, 6),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          label,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
      ),
    );
  }
}
