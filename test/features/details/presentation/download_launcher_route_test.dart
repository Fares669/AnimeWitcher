import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/features/details/presentation/download_launcher.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/loading_dialog.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _cover = 'وجهة أخرى أثناء فحص التحميل';
const _open = 'اختر تنزيل الحلقة';
const _stream = StreamResult(
  url: 'https://example.test/download/episode-4.mp4',
  source: 'Test source',
  quality: '720p',
);
const _resolver = StreamResult(
  url: 'example-resolver://episode-4',
  source: 'Test source',
  quality: '720p',
  requiresResolution: true,
);

class _Provider extends AnimeWitcherProvider {
  _Provider(this.sources, this.resolved);
  final Future<List<StreamResult>> sources;
  final Future<List<StreamResult>> resolved;
  int loads = 0;
  @override
  String get name => 'Fixture';
  @override
  String get mainUrl => 'https://example.test';
  @override
  String get version => '1';
  @override
  String get packageName => 'fixture.download';
  @override
  List<String> get languages => const ['ar'];
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};
  @override
  Future<MultimediaItem> getDetails(String url) async =>
      throw UnsupportedError('library metadata not needed');
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};
  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
  @override
  Future<List<StreamResult>> loadStreams(String url) async =>
      throw UnsupportedError('playback not needed');
  @override
  Future<List<StreamResult>> loadDownloadStreamSources(String url) => sources;
  @override
  Future<List<StreamResult>> loadDownloadStreams(String url) {
    loads++;
    expect(url, _resolver.url);
    return resolved;
  }
}

class _General extends GeneralSettingsNotifier {
  _General(this.auto);
  final bool auto;
  @override
  GeneralSettings build() => GeneralSettings(autoSelectStreamSource: auto);
}

class _Notices extends NotificationService {
  final errors = <String>[];
  @override
  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) => errors.add(message);
}

class _Harness {
  final nav = GlobalKey<NavigatorState>();
  final sources = Completer<List<StreamResult>>();
  final resolve = Completer<List<StreamResult>>();
  final probe = Completer<void>();
  final notices = _Notices();
  final requested = <String>[];
  late final _Provider provider = _Provider(sources.future, resolve.future);
  final Dio dio = Dio();

  Future<void> mount(WidgetTester tester, {bool auto = false}) async {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          expect(options.uri, Uri.parse(_stream.url));
          requested.add(options.method);
          await probe.future;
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
    addTearDown(() => dio.close(force: true));
    addTearDown(notices.dispose);
    final episode = Episode(
      url: 'fixture://episode/4',
      name: 'الحلقة الرابعة',
      episode: 4,
    );
    final item = MultimediaItem(
      title: 'العنوان',
      url: 'fixture://anime/1',
      posterUrl: '',
      provider: provider.packageName,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          itemSourceProvider(provider.packageName).overrideWithValue(provider),
          generalSettingsProvider.overrideWith(() => _General(auto)),
          notificationServiceProvider.overrideWithValue(notices),
          dioClientProvider.overrideWithValue(dio),
        ],
        child: MaterialApp(
          navigatorKey: nav,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: TextButton(
                onPressed: () => unawaited(
                  ref
                      .read(downloadLauncherProvider)
                      .launch(context, item, episode: episode),
                ),
                child: const Text(_open),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text(_open).hitTestable());
    await tester.pump();
  }

  Future<void> pick(WidgetTester tester, StreamResult source) async {
    sources.complete([source]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test source').hitTestable());
    await settleTransition(tester);
  }

  Future<void> cover(WidgetTester tester) async {
    unawaited(
      nav.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text(_cover))),
        ),
      ),
    );
    await settleTransition(tester);
    expect(find.text(_cover).hitTestable(), findsOneWidget);
  }

  Future<void> settleTransition(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }
}

void main() {
  testWidgets(
    'C486 late server resolution cannot remove a covering screen or start size verification',
    (tester) async {
      final h = _Harness();
      await h.mount(tester);
      await h.pick(tester, _resolver);
      expect(find.byType(LoadingDialog).hitTestable(), findsOneWidget);
      expect(h.provider.loads, 1);
      await h.cover(tester);
      h.probe.complete();
      h.resolve.complete([_stream]);
      await h.settleTransition(tester);
      expect(find.text(_cover).hitTestable(), findsOneWidget);
      expect(h.requested, isEmpty);
      h.nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text(_open).hitTestable(), findsOneWidget);
      expect(find.byType(LoadingDialog, skipOffstage: false), findsNothing);
    },
  );

  testWidgets(
    'C487 covered failed server resolution removes only its loader and leaves no unrelated toast',
    (tester) async {
      final h = _Harness();
      await h.mount(tester);
      await h.pick(tester, _resolver);
      await h.cover(tester);
      h.resolve.completeError(StateError('fixture resolution failed'));
      await h.settleTransition(tester);
      expect(h.notices.errors, isEmpty);
      expect(find.text(_cover).hitTestable(), findsOneWidget);
      h.nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text(_open).hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'C488 a verified file cannot pop a covering route and open download confirmation over it',
    (tester) async {
      final h = _Harness();
      await h.mount(tester);
      await h.pick(tester, _stream);
      expect(h.requested, ['HEAD']);
      expect(find.byType(AlertDialog), findsOneWidget);
      await h.cover(tester);
      h.probe.complete();
      await h.settleTransition(tester);
      expect(h.requested, ['HEAD', 'GET']);
      expect(find.text(_cover).hitTestable(), findsOneWidget);
      h.nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text(_open).hitTestable(), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets(
    'C489 ordinary full preflight retains the matched file and the explicit confirmation step',
    (tester) async {
      final h = _Harness();
      await h.mount(tester);
      await h.pick(tester, _stream);
      h.probe.complete();
      await tester.pumpAndSettle();
      expect(h.requested, ['HEAD', 'GET']);
      expect(find.text(_stream.url).hitTestable(), findsOneWidget);
      expect(find.text('تنزيل الآن').hitTestable(), findsOneWidget);
      await tester.tap(find.text('إلغاء').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text(_open).hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'C490 cancelling a visible file verification prevents late download confirmation',
    (tester) async {
      final h = _Harness();
      await h.mount(tester);
      await h.pick(tester, _stream);
      expect(h.requested, ['HEAD']);
      await tester.tap(find.text('إلغاء').hitTestable());
      await tester.pumpAndSettle();
      h.probe.complete();
      await tester.pumpAndSettle();
      expect(find.text(_open).hitTestable(), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets(
    'C491 an automatic source selection failure stays silent when the originating route was covered',
    (tester) async {
      final h = _Harness();
      await h.mount(tester, auto: true);
      await h.cover(tester);
      h.sources.completeError(StateError('fixture sources failed'));
      await tester.pumpAndSettle();
      expect(h.notices.errors, isEmpty);
      expect(find.text(_cover).hitTestable(), findsOneWidget);
      expect(h.requested, isEmpty);
    },
  );
}
