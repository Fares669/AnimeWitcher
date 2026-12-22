import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/features/details/presentation/download_launcher.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _source = 'https://fixture.invalid/server/episode';
const _link = 'https://fixture.invalid/episode.mp4?quality=1080&sig=a%2Bb%3D';

class _LocalVideoSource extends WitanimeProvider {
  _LocalVideoSource()
    : super((uri, {cancelToken}) async {
        throw StateError('Unexpected external catalog request: $uri');
      });

  @override
  String get packageName => 'fixture.single-download';

  final requested = <String>[];

  @override
  Future<List<StreamResult>> loadDownloadStreamSources(String url) async =>
      const [
        StreamResult(
          url: _source,
          source: 'Test server',
          quality: '1080p',
          requiresResolution: true,
        ),
      ];

  @override
  Future<List<StreamResult>> loadDownloadStreams(String url) async {
    requested.add(url);
    return const [
      StreamResult(url: _link, source: 'Test server', quality: '1080p'),
    ];
  }
}

class _Extensions extends ExtensionManager {
  _Extensions(this.source);

  final _LocalVideoSource source;

  @override
  List<AnimeWitcherProvider> build() => [source];
}

void main() {
  testWidgets(
    'the real single-download confirmation shows and copies the full verified URL',
    (tester) async {
      final source = _LocalVideoSource();
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final probes = <String>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            probes.add(options.uri.toString());
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: options.method == 'HEAD' ? 200 : 206,
                headers: Headers.fromMap({
                  'content-length': ['45000'],
                  'content-range': ['bytes 0-0/45000'],
                  'content-type': ['video/mp4'],
                }),
              ),
            );
          },
        ),
      );
      final copied = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(
            (call.arguments as Map<dynamic, dynamic>)['text'] as String,
          );
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
            dioClientProvider.overrideWithValue(dio),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
            extensionManagerProvider.overrideWith(() => _Extensions(source)),
            activeProviderProvider.overrideWithValue(source),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (_, child) => M3ToastOverlay(child: child!),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => ref
                      .read(downloadLauncherProvider)
                      .launch(
                        context,
                        MultimediaItem(
                          title: 'Single episode',
                          url: 'episode',
                          posterUrl: '',
                          provider: source.packageName,
                        ),
                      ),
                  child: const Text('Open download confirmation'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open download confirmation'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test server').hitTestable());
      await tester.pumpAndSettle();

      final dialog = find.byType(AlertDialog);
      final url = find.descendant(of: dialog, matching: find.text(_link));
      expect(dialog, findsOneWidget);
      expect(url, findsOneWidget);
      expect(find.text(_source), findsNothing);
      expect(source.requested, [_source]);
      expect(probes, isNotEmpty);
      expect(probes, everyElement(_link));
      expect(Directionality.of(tester.element(url)), TextDirection.ltr);
      final row = find.ancestor(of: url, matching: find.byType(Row)).first;
      expect(tester.widget<Row>(row).textDirection, TextDirection.rtl);

      final copy = find.descendant(
        of: dialog,
        matching: find.byTooltip('نسخ الرابط'),
      );
      expect(copy.hitTestable(), findsOneWidget);
      await tester.tap(copy);
      await tester.pumpAndSettle();

      expect(copied, [_link]);
      expect(dialog, findsOneWidget);
      expect(url, findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('تم نسخ الرابط'),
          matching: find.byType(M3FeedbackPill),
        ),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
      final cancel = AppLocalizations.of(tester.element(url))!.cancel;
      await tester.tap(find.widgetWithText(TextButton, cancel).hitTestable());
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
