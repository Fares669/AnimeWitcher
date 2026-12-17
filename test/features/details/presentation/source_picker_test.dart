import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/domain/stream_source_preferences.dart';
import 'package:animewitcher/features/details/presentation/source_picker.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/source_picker_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/test_fonts.dart';
import '../../../support/debug_shots.dart';

const _shotKey = ValueKey('source-picker-shot');

Future<void> _writeShot(WidgetTester tester, String filename) async {
  final artifacts = debugShotDirectory();
  if (artifacts == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_shotKey),
  );
  final image = await boundary.toImage(pixelRatio: 2);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  File('${artifacts.path}/$filename')
      .writeAsBytesSync(bytes!.buffer.asUint8List());
}

final class _CountedSource extends StreamResult {
  _CountedSource(String url, String name, String quality, this.onRead)
    : super(url: url, source: name, quality: quality);

  final VoidCallback onRead;

  @override
  String get source {
    onRead();
    return super.source;
  }
}

void main() {
  test(
    'quality sorter reuses normalized server keys without changing ties',
    () {
      var serverReads = 0;
      StreamResult source(String id, String server, String quality) =>
          _CountedSource(id, server, quality, () => serverReads++);
      final sources = <StreamResult>[
        source('unknown-first', 'Custom server', '1080p'),
        source('mf', 'M–F English dub', 'FHD'),
        source('pd-a', 'PD (عربي مترجم)', '1080'),
        source('st', 'streamtape', '1080p'),
        source('pd-b', 'pd (عربي مترجم)', 'FHD'),
        source('uhd', 'An independent server', 'UHD'),
        source('sf', 'S F', '1080p'),
        source('pixel', 'Pixel-drain', 'FullHD'),
        source('low', 'PD', '720'),
        source('custom-quality', 'Another server', 'Original'),
        for (var n = 23; n >= 0; n--)
          source('unknown-$n', 'ZZ${n.toString().padLeft(2, '0')}', '1080'),
      ];
      final grouped = groupStreamSourcesByQuality(sources);
      expect(grouped.map((group) => group.qualityLabel), [
        '2160p',
        '1080p',
        '720p',
        'Original',
      ]);
      final expected1080 = [
        sources[2],
        sources[4],
        sources[7],
        sources[1],
        sources[3],
        sources[6],
        sources.first,
        ...sources.sublist(10).reversed,
      ];
      final actual1080 = grouped[1].sources;
      expect(actual1080, hasLength(expected1080.length));
      for (var i = 0; i < actual1080.length; i++) {
        expect(actual1080[i], same(expected1080[i]));
      }
      expect(grouped[0].sources.single, same(sources[5]));
      expect(grouped[2].sources.single, same(sources[8]));
      expect(grouped[3].sources.single, same(sources[9]));
      print('DETAILS0223 quality sort source label reads=$serverReads');
      const stock = bool.fromEnvironment('AW_CYCLE0223_STOCK');
      expect(serverReads, stock ? greaterThan(150) : actual1080.length);
    },
  );

  testWidgets(
    'source sheet reuses alternating rows but detects raw reordering',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(520, 950));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      StreamResult source(String id, String server) =>
          StreamResult(url: id, source: server, quality: '1080p');
      final first = source('first', 'PD Archive (عربي مترجم)');
      final second = source('second', 'PD Archive (عربي مترجم)');
      final sources = <StreamResult>[
        first,
        second,
        for (var i = 1; i <= 10; i++)
          source('sub-$i', 'ZZ${i + 10} (عربي مترجم)'),
        for (var i = 1; i <= 12; i++)
          source('dub-$i', 'MF${i + 10} (عربي مدبلج)'),
      ];
      StreamResult? chosen;
      final original = debugPrint;
      var groups = 0;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message == 'DETAILS0240_BUILD_SOURCE_ROWS') groups++;
      };
      addTearDown(() => debugPrint = original);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => chosen = await showStreamSourcePicker(
                  context,
                  sources,
                  forDownload: true,
                ),
                child: const Text('Open alternating source options'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open alternating source options'));
      await tester.pumpAndSettle();
      expect(find.text('PD Archive'), findsNWidgets(2));

      Future<void> tapMode(String name) async {
        await tester.tap(find.byKey(ValueKey('source-picker-mode-$name')));
        await tester.pumpAndSettle();
      }

      await tapMode('dubbed');
      expect(find.text('MF11'), findsOneWidget);
      await tapMode('subtitles');
      expect(find.text('PD Archive'), findsNWidgets(2));
      groups = 0;
      for (var n = 0; n < 8; n++) {
        final subtitle = n.isOdd;
        await tapMode(subtitle ? 'subtitles' : 'dubbed');
        expect(
          find.text('PD Archive'),
          subtitle ? findsNWidgets(2) : findsNothing,
        );
        expect(find.text('MF11'), subtitle ? findsNothing : findsOneWidget);
      }
      final before = groups;
      if (const bool.fromEnvironment('AW_CYCLE0240_INSTRUMENTED')) {
        const stock = bool.fromEnvironment('AW_CYCLE0240_STOCK');
        original('DETAILS0240 eight warmed audio option groupings=$before');
        expect(before, stock ? 8 : 0);
      }
      await tapMode('dubbed');
      sources[0] = second;
      sources[1] = first;
      await tapMode('subtitles');
      await tester.tap(find.text('PD Archive').first);
      await tester.pumpAndSettle();
      expect(chosen, same(second));
    },
  );

  testWidgets('source sheet parses audio labels once across option changes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(520, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final sources = [
      for (final (prefix, label) in [
        ('AS', 'عربي مترجم'),
        ('AD', 'عربي مدبلج'),
        ('ES', 'English sub'),
        ('ED', 'English dub'),
      ])
        for (var i = 0; i < 12; i++)
          StreamResult(
            url: '$prefix-$i',
            source: '$prefix${i.toString().padLeft(2, '0')} ($label)',
            quality: '1080',
          ),
    ];
    StreamResult? chosen;
    final print = debugPrint;
    var parses = 0;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message == 'DETAILS0222_PARSE_SOURCE_AUDIO') parses++;
    };
    addTearDown(() => debugPrint = print);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => chosen = await showStreamSourcePicker(
                context,
                sources,
                forDownload: true,
              ),
              child: const Text('Open variant picker'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open variant picker'));
    await tester.pumpAndSettle();
    expect(find.text('AS00'), findsOneWidget);
    final cold = parses;
    parses = 0;
    Future<void> tap(String option) async {
      await tester.tap(find.byKey(ValueKey('source-picker-$option')));
      await tester.pumpAndSettle();
    }

    for (var i = 0; i < 2; i++) {
      await tap('language-english');
      expect(find.text('ES00'), findsOneWidget);
      await tap('mode-dubbed');
      expect(find.text('ED00'), findsOneWidget);
      await tap('language-arabic');
      expect(find.text('AS00'), findsOneWidget);
      await tap('mode-dubbed');
      expect(find.text('AD00'), findsOneWidget);
      expect(find.textContaining('عربي مدبلج'), findsNothing);
    }
    if (const bool.fromEnvironment('AW_CYCLE0222_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0222_STOCK');
      expect(cold, stock ? greaterThan(48) : 48);
      expect(parses, stock ? greaterThan(480) : 0);
      print(
        'DETAILS0222 source audio parses cold=$cold, eight option toggles=$parses',
      );
    }
    await tester.tap(find.text('AD00'));
    await tester.pumpAndSettle();
    expect(chosen, same(sources[12]));
  });

  test('Server variants map to available languages and audio modes only', () {
    const sources = <StreamResult>[
      StreamResult(url: 'ar-sub', source: 'PD (عربي مترجم)', quality: '1080'),
      StreamResult(url: 'ar-dub', source: 'MF (عربي مدبلج)', quality: '720'),
      StreamResult(url: 'en-sub', source: 'ST (إنجليزي مترجم)', quality: '480'),
      StreamResult(url: 'unknown', source: 'Custom server', quality: '1080'),
    ];
    expect(streamSourceDisplayName(sources.first), 'PD');
    expect(streamSourceDisplayName(sources[1]), 'MF');
    expect(streamSourceDisplayName(sources.last), 'Custom server');
    expect(availableStreamSourceLanguages(sources), [
      StreamSourceLanguage.arabic,
      StreamSourceLanguage.english,
      StreamSourceLanguage.unknown,
    ]);
    final english = filterStreamSourcesByAudio(
      sources,
      language: StreamSourceLanguage.english,
    );
    expect(english.map((source) => source.url), ['en-sub']);
    expect(availableStreamSourceAudioTypes(english), [
      StreamSourceAudioType.subtitles,
    ]);
    final dubbed = filterStreamSourcesByAudio(
      sources,
      language: StreamSourceLanguage.arabic,
      audioType: StreamSourceAudioType.dubbed,
    );
    expect(dubbed.map((source) => source.url), ['ar-dub']);
    expect(
      availableStreamSourceAudioTypes(
        filterStreamSourcesByAudio(
          sources,
          language: StreamSourceLanguage.unknown,
        ),
      ),
      isEmpty,
    );
  });

  testWidgets('language and audio filters hide unavailable server variants', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                unawaited(
                  showStreamSourcePicker(context, const <StreamResult>[
                    StreamResult(
                      url: 'ar-sub',
                      source: 'PD (عربي مترجم)',
                      quality: '1080',
                    ),
                    StreamResult(
                      url: 'ar-dub',
                      source: 'MF (عربي مدبلج)',
                      quality: '720',
                    ),
                    StreamResult(
                      url: 'en-sub',
                      source: 'ST (إنجليزي مترجم)',
                      quality: '480',
                    ),
                  ], forDownload: true),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('source-picker-language-arabic')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('source-picker-language-english')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('source-picker-mode-subtitles')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('source-picker-mode-dubbed')),
      findsOneWidget,
    );
    expect(find.text('PD'), findsOneWidget);
    expect(find.text('MF'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('source-picker-mode-dubbed')));
    await tester.pumpAndSettle();
    expect(find.text('PD'), findsNothing);
    expect(find.text('MF'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('source-picker-language-english')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('source-picker-mode-dubbed')),
      findsNothing,
    );
    expect(find.text('ST'), findsOneWidget);
    expect(find.text('MF'), findsNothing);
    expect(find.textContaining('إنجليزي مترجم'), findsNothing);
  });

  group('sourcePickerHeader', () {
    test(
      'uses the server episode label instead of a generic source prompt',
      () {
        expect(sourcePickerHeader('الحلقة 10'), 'الحلقة 10');
        expect(sourcePickerHeader('الفيلم'), 'الفيلم');
        expect(sourcePickerHeader('مترجم'), 'مترجم');
        expect(sourcePickerHeader('  الحلقة ٠٠٢.٥  '), '  الحلقة ٠٠٢.٥  ');
      },
    );

    test('keeps the localized generic prompt when no episode is available', () {
      expect(sourcePickerHeader(null), 'اختر المصدر');
      expect(sourcePickerHeader('  '), 'اختر المصدر');
      expect(
        sourcePickerHeader('Episode 12: The Journey'),
        'Episode 12: The Journey',
      );
    });
  });

  group('episodePickerTitle', () {
    test('uses the primary server label, not the creative title', () {
      expect(
        episodePickerTitle(
          Episode(
            name: 'نهاية الرحلة',
            url: 'https://example.com/ep10',
            episode: 10,
            serverName: 'الحلقة 10',
          ),
        ),
        'الحلقة 10',
      );
      expect(
        episodePickerTitle(
          Episode(
            name: 'مدبلج',
            url: 'https://example.com/movie-dub',
            episode: 0,
            serverName: 'مدبلج',
          ),
        ),
        'مدبلج',
      );
    });

    test('returns null when there is no episode identity', () {
      expect(episodePickerTitle(null), isNull);
      expect(
        episodePickerTitle(
          Episode(name: '', url: 'https://example.com/unknown', episode: 0),
        ),
        isNull,
      );
    });
  });

  test('groups sources by quality exactly as the picker displays them', () {
    final groups = groupStreamSourcesByQuality(const <StreamResult>[
      StreamResult(url: 'mf-1080', source: 'MF2', quality: '1080'),
      StreamResult(url: 'pd-720', source: 'PD', quality: '720p'),
      StreamResult(url: 'st-1080', source: 'ST', quality: '1080p'),
      StreamResult(url: 'pd-1080', source: 'PD', quality: '1080'),
      StreamResult(url: 'sf-480', source: 'SF', quality: '480'),
    ]);

    expect(groups.map((group) => group.qualityLabel), <String>[
      '1080p',
      '720p',
      '480p',
    ]);
    expect(groups.first.sources.map((source) => source.source), <String>[
      'PD',
      'MF2',
      'ST',
    ]);
  });

  test('auto selection keeps quality ahead of server priority', () {
    final selected = selectPreferredStreamSource(
      const <StreamResult>[
        StreamResult(url: 'pd-720', source: 'PD', quality: '720'),
        StreamResult(url: 'mf-1080', source: 'MF', quality: '1080'),
        StreamResult(url: 'st-1080', source: 'ST', quality: '1080'),
        StreamResult(url: 'pd-480', source: 'PD', quality: '480'),
      ],
      qualityPriority: const <String>['1080p', '720p', '480p'],
      serverPriority: const <String>['PD', 'MF', 'ST'],
    );

    expect(selected?.url, 'mf-1080');
  });

  test('auto selection respects custom quality and server ordering', () {
    final selected = selectPreferredStreamSource(
      const <StreamResult>[
        StreamResult(url: 'pd-1080', source: 'PD', quality: '1080'),
        StreamResult(url: 'mf-720', source: 'MF2', quality: '720p'),
        StreamResult(url: 'st-720', source: 'ST', quality: '720'),
      ],
      qualityPriority: const <String>['720p', '1080p', '480p'],
      serverPriority: const <String>['ST', 'MF', 'PD'],
    );

    expect(selected?.url, 'st-720');
  });

  test(
    'automatic fallback exhausts servers at a quality before dropping quality',
    () async {
      final attempted = <String>[];
      final selected = await resolvePreferredStreamSource(
        const <StreamResult>[
          StreamResult(
            url: 'pd-1080-token',
            source: 'PD',
            quality: '1080',
            requiresResolution: true,
          ),
          StreamResult(
            url: 'mf-1080-token',
            source: 'MF',
            quality: '1080',
            requiresResolution: true,
          ),
          StreamResult(
            url: 'pd-720-token',
            source: 'PD',
            quality: '720',
            requiresResolution: true,
          ),
        ],
        qualityPriority: const <String>['1080p', '720p'],
        serverPriority: const <String>['PD', 'MF'],
        resolveCandidate: (StreamResult candidate) async {
          attempted.add(candidate.url);
          if (candidate.url == 'mf-1080-token') {
            return const <StreamResult>[
              StreamResult(
                url: 'mf-1080-direct',
                source: 'MF',
                quality: '1080',
              ),
            ];
          }
          return const <StreamResult>[];
        },
      );

      expect(selected?.url, 'mf-1080-direct');
      expect(attempted, <String>['pd-1080-token', 'mf-1080-token']);
    },
  );

  testWidgets('shows a loading state in the sheet until servers arrive', (
    tester,
  ) async {
    final pending = Completer<List<StreamResult>>();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(TestFonts.loadWalkthroughFonts);

    await tester.pumpWidget(
      RepaintBoundary(
        key: _shotKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            brightness: Brightness.dark,
            fontFamily: 'NotoSansArabic',
            scaffoldBackgroundColor: Colors.black,
            colorScheme: const ColorScheme.dark(
              primary: Color(0xFFEEC60A),
              surface: Color(0xFF1A1A1A),
            ),
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(
                    showStreamSourcePicker(
                      context,
                      const <StreamResult>[],
                      sourcesFuture: pending.future,
                      forDownload: false,
                      episodeLabel: 'حلقة 9',
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('حلقة 9'), findsOneWidget);
    expect(find.byType(SourcePickerSkeletonGroup), findsNWidgets(2));
    expect(find.bySemanticsLabel('جارٍ التحميل...'), findsOneWidget);
    expect(find.text('جارٍ الحل...'), findsNothing);
    expect(find.text('PD'), findsNothing);
    await tester.runAsync(
      () => _writeShot(tester, 'cw_server_sheet_loading.png'),
    );

    pending.complete(<StreamResult>[
      const StreamResult(url: 'src-pd', source: 'PD', quality: '1080'),
      const StreamResult(url: 'src-mf', source: 'MF', quality: '720'),
    ]);
    await tester.pumpAndSettle();

    expect(find.byType(SourcePickerSkeletonGroup), findsNothing);
    expect(find.text('PD'), findsOneWidget);
    expect(find.text('MF'), findsOneWidget);
    await tester.runAsync(() => _writeShot(tester, 'cw_server_sheet_rows.png'));
  });

  testWidgets('download loading uses the same quality and server skeletons', (
    tester,
  ) async {
    final pending = Completer<List<StreamResult>>();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(TestFonts.loadWalkthroughFonts);

    await tester.pumpWidget(
      RepaintBoundary(
        key: _shotKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            brightness: Brightness.dark,
            fontFamily: 'NotoSansArabic',
            scaffoldBackgroundColor: Colors.black,
            colorScheme: const ColorScheme.dark(
              primary: Color(0xFFEEC60A),
              surface: Color(0xFF1A1A1A),
            ),
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(
                    showStreamSourcePicker(
                      context,
                      const <StreamResult>[],
                      sourcesFuture: pending.future,
                      forDownload: true,
                      episodeLabel: 'الحلقة 9',
                    ),
                  );
                },
                child: const Text('download'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('download'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('الحلقة 9'), findsOneWidget);
    expect(find.byType(SourcePickerSkeletonGroup), findsNWidgets(2));
    expect(find.bySemanticsLabel('جارٍ التحميل...'), findsOneWidget);
    expect(find.text('جارٍ الحل...'), findsNothing);
    await tester.runAsync(
      () => _writeShot(tester, 'download_picker_sheet_loading.png'),
    );

    pending.complete(const <StreamResult>[
      StreamResult(url: 'src-pd', source: 'PD', quality: '1080'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('PD'), findsOneWidget);
    expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);
  });

  testWidgets('server rows stay tappable above a floating taskbar', (
    tester,
  ) async {
    var taskbarTaps = 0;
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(TestFonts.loadWalkthroughFonts);

    await tester.pumpWidget(
      RepaintBoundary(
        key: _shotKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            brightness: Brightness.dark,
            fontFamily: 'NotoSansArabic',
            scaffoldBackgroundColor: Colors.black,
            colorScheme: const ColorScheme.dark(
              primary: Color(0xFFEEC60A),
              surface: Color(0xFF1A1A1A),
            ),
          ),
          home: Scaffold(
            extendBody: true,
            body: Navigator(
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (context) => Center(
                  child: TextButton(
                    onPressed: () {
                      unawaited(
                        showStreamSourcePicker(
                          context,
                          const <StreamResult>[
                            StreamResult(
                              url: 'src-pd',
                              source: 'PD',
                              quality: '1080',
                            ),
                            StreamResult(
                              url: 'src-mf',
                              source: 'MF',
                              quality: '720',
                            ),
                          ],
                          forDownload: false,
                          episodeLabel: 'حلقة 9',
                        ),
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
            bottomNavigationBar: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
              child: SizedBox(
                height: 64,
                child: GestureDetector(
                  onTap: () => taskbarTaps++,
                  behavior: HitTestBehavior.opaque,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xCC1A1A1A),
                      borderRadius: BorderRadius.circular(32),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: const Center(child: Text('taskbar')),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('PD'), findsOneWidget);
    await tester.runAsync(
      () => _writeShot(tester, 'cw_server_sheet_above_nav.png'),
    );
    await tester.tap(find.text('PD'));
    await tester.pumpAndSettle();

    expect(find.text('PD'), findsNothing);
    expect(taskbarTaps, 0);
  });
}
