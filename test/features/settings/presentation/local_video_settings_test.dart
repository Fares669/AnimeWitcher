import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/widget_completion.dart';

final class _ChosenVideo extends PlatformFile {
  _ChosenVideo(this.uri);

  @override
  final Uri uri;

  @override
  Future<Uint8List> readAsBytes() =>
      throw StateError('The picker must not load this video into Dart memory.');

  @override
  Stream<Uint8List> readAsByteStream() =>
      throw StateError('The player should open the file by its URI.');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker extends FilePickerPlatform {
  Future<PlatformFile?> Function() result = () async => null;
  int calls = 0;
  FileType? usedType;
  List<String>? allowed;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    dynamic Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) {
    calls++;
    usedType = type;
    allowed = allowedExtensions;
    expect(compressionQuality, 0);
    return result();
  }
}

final _action = find.byKey(const ValueKey('settings-play-local-video'));

void main() {
  late _Picker picker;
  late GoRouter router;
  late NotificationService notifications;
  late List<PlayerRouteExtra> presented;

  setUp(() {
    final original = FilePickerPlatform.instance;
    picker = _Picker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = original);

    notifications = NotificationService();
    addTearDown(notifications.dispose);
    presented = [];
    router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
        // Observe the actual PlayerRoute handoff without starting a native
        // renderer in a widget test. The controller has separate coverage.
        GoRoute(
          path: '/player',
          builder: (_, state) {
            expect(state.uri.toString(), '/player');
            final extra = state.extra! as PlayerRouteExtra;
            if (presented.isEmpty || !identical(presented.last, extra)) {
              presented.add(extra);
            }
            return Scaffold(body: Text(extra.item.title));
          },
        ),
      ],
    );
    addTearDown(router.dispose);
  });

  Future<void> mount(
    WidgetTester tester, {
    Locale locale = const Locale('ar'),
  }) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    return tester.pumpWidget(
      ProviderScope(
        overrides: [
          notificationServiceProvider.overrideWithValue(notifications),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
  }

  testWidgets(
    'Arabic Files action follows Manga Reader and cancellation is quiet',
    (tester) async {
      await mount(tester);
      await tester.pumpAndSettle();
      expect(find.text('تشغيل فيديو محلي'), findsOneWidget);
      expect(
        tester.getTopLeft(_action).dy,
        greaterThan(tester.getTopLeft(find.text('قارئ المانجا')).dy),
      );
      expect(
        tester.getTopLeft(_action).dy,
        lessThan(tester.getTopLeft(find.text('التخصيص')).dy),
      );
      await tester.tap(_action);
      await tester.pumpAndSettle();
      expect(picker.usedType, FileType.custom);
      expect(picker.allowed, containsAll(['mp4', 'mkv', 'mov']));
      expect(presented, isEmpty);
      expect(notifications.toasts, isEmpty);
    },
  );

  testWidgets('chosen local path goes only into the internal player extra', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('local-video-settings-');
    addTearDown(() => folder.deleteSync(recursive: true));
    const name = 'مشهد #1 100%.mkv';
    final file = File('${folder.path}${Platform.pathSeparator}$name');
    final writer = file.openSync(mode: FileMode.writeOnly);
    // A sparse large fixture. The app only stats and opens it, never copies
    // it or reads its contents to get it to the player.
    writer.truncateSync(1024 * 1024 * 1024);
    writer.closeSync();

    final pending = Completer<PlatformFile?>();
    picker.result = () => pending.future;
    await mount(tester, locale: const Locale('en'));
    await tester.pumpAndSettle();
    expect(find.text('Play a local video'), findsOneWidget);
    await tester.tap(_action);
    await tester.tap(_action);
    expect(picker.calls, 1);
    pending.complete(_ChosenVideo(file.uri));

    await pumpUntil(tester, () => presented.isNotEmpty, 'local player route');
    final extra = presented.single;
    expect(extra.videoUrl, file.uri.toString());
    expect(extra.item.title, name);
    expect(extra.item.provider, 'Local');
    expect(extra.item.contentType, MultimediaContentType.other);
    expect(extra.item.url, isEmpty);
    expect(extra.episode, isNull);
    expect(extra.sourceResolution, isNull);
    expect(extra.autoSelectEpisodeSource, isFalse);
    expect(notifications.toasts, isEmpty);

    router.pop();
    await tester.pumpAndSettle();
    expect(_action, findsOneWidget);
    expect(file.existsSync(), isTrue);
  });

  testWidgets('an unreachable file shows an error without opening a player', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('local-video-missing-');
    addTearDown(() => folder.deleteSync());
    picker.result = () async => _ChosenVideo(
      File('${folder.path}${Platform.pathSeparator}none.mp4').uri,
    );
    await mount(tester, locale: const Locale('en'));
    await tester.pumpAndSettle();
    await tester.tap(_action);
    await pumpUntil(
      tester,
      () => notifications.toasts.isNotEmpty,
      'file error',
    );
    expect(notifications.toasts.single.type, ToastType.error);
    expect(presented, isEmpty);
    notifications.dismissToast(notifications.toasts.single.id);
  });
}
