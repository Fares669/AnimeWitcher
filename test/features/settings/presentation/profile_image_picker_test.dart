import 'dart:async';
import 'dart:typed_data';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/utils/account_profile_avatar.dart';
import 'package:animewitcher/features/settings/presentation/account_management_screens.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

final class _SelectedImage extends PlatformFile {
  _SelectedImage(this.bytes);

  final Uint8List bytes;
  bool wasRead = false;

  @override
  int lengthSync() => bytes.length;

  @override
  Uri get uri => Uri.file('/test/profile-preview.png');

  @override
  Stream<Uint8List> readAsByteStream() async* {
    wasRead = true;
    yield bytes;
  }

  @override
  Future<Uint8List> readAsBytes() async {
    wasRead = true;
    return bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _GeneratedImage extends PlatformFile {
  static const size = 8 * 1024 * 1024;
  int deliveredBytes = 0;

  @override
  Uri get uri => Uri.file('/test/large-profile.png');

  @override
  int lengthSync() => size;

  @override
  Future<Uint8List> readAsBytes() async {
    final bytes = Uint8List(size);
    deliveredBytes += bytes.length;
    return bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _StreamingSelection extends PlatformFile {
  _StreamingSelection() {
    controller = StreamController<Uint8List>(
      onListen: () => started = true,
      onCancel: () => stopped = true,
    );
  }

  static const chunkBytes = 1024 * 1024;
  late final StreamController<Uint8List> controller;
  bool started = false;
  bool stopped = false;
  int deliveredBytes = 0;

  @override
  Uri get uri => Uri.parse('content://fixture/large-profile.png');

  @override
  int lengthSync() => 9 * chunkBytes;

  @override
  Stream<Uint8List> readAsByteStream() => controller.stream;

  void deliverChunk() {
    if (stopped) return;
    final chunk = Uint8List(chunkBytes);
    deliveredBytes += chunk.length;
    controller.add(chunk);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ImagePicker extends FilePickerPlatform {
  PlatformFile? result;
  Completer<PlatformFile?>? pending;
  int calls = 0;
  FileType? requestedType;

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
  }) async {
    requestedType = type;
    calls++;
    final inProgress = pending;
    return inProgress == null ? result : await inProgress.future;
  }
}

void main() {
  late FilePickerPlatform originalPicker;
  late _ImagePicker picker;

  setUp(() {
    originalPicker = FilePickerPlatform.instance;
    picker = _ImagePicker();
    FilePickerPlatform.instance = picker;
  });
  tearDown(() => FilePickerPlatform.instance = originalPicker);

  Future<void> showProfile(WidgetTester tester, {GlobalKey? viewport}) {
    const app = ProviderScope(
      child: MaterialApp(
        locale: Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AnimeWitcherProfileEditScreen(
          profile: AnimeWitcherProfile(
            documentId: 'test-profile',
            uid: 'test-user',
            signInMethod: AnimeWitcherSignInMethod.email,
            userName: 'Viewer',
          ),
        ),
      ),
    );
    return tester.pumpWidget(
      viewport == null ? app : RepaintBoundary(key: viewport, child: app),
    );
  }

  testWidgets(
    'cancelling a single profile image pick leaves editing available',
    (tester) async {
      await showProfile(tester);
      await tester.tap(find.byTooltip('تغيير صورة الحساب'));
      await tester.pumpAndSettle();

      expect(picker.requestedType, FileType.image);
      expect(find.text('تعديل الملف الشخصي'), findsWidgets);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('replaced private avatars leave no editor cache entries', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0092_BASELINE');
    tester.view.physicalSize = const Size(800, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    imageCache
      ..clear()
      ..clearLiveImages();
    addTearDown(
      () => imageCache
        ..clear()
        ..clearLiveImages(),
    );
    final viewport = GlobalKey();
    await showProfile(tester, viewport: viewport);
    Future<String> viewportDigest() async {
      final render =
          viewport.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final screenshot = await render.toImage();
        try {
          return sha256
              .convert(Uint8List.sublistView((await screenshot.toByteData())!))
              .toString();
        } finally {
          screenshot.dispose();
        }
      }))!;
    }

    Future<void> waitFor(bool Function() ready) async {
      for (var i = 0; i < 500 && !ready(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 12)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(ready(), isTrue);
    }

    final keys = <Object>[];
    AccountProfileAvatar? previous;
    final avatar = find.byType(CircleAvatar);
    for (final red in [37, 103, 207]) {
      final image = img.Image(width: 132, height: 126, numChannels: 3);
      img.fill(image, color: img.ColorRgb8(red, 70, 91));
      final selected = _SelectedImage(img.encodePng(image));
      picker.result = selected;
      await tester.tap(find.byTooltip('تغيير صورة الحساب'));
      await tester.pump();
      final use = find.widgetWithText(FilledButton, 'استخدام الصورة');
      await waitFor(
        () =>
            use.evaluate().isNotEmpty &&
            tester.widget<FilledButton>(use).onPressed != null,
      );
      await tester.pumpAndSettle();
      await tester.tap(use);
      await waitFor(() {
        final avatars = avatar.evaluate();
        if (avatars.length != 1) return false;
        final provider = tester.widget<CircleAvatar>(avatar).foregroundImage;
        return provider is AccountProfileAvatar && provider != previous;
      });
      await tester.pumpAndSettle();
      final provider =
          tester.widget<CircleAvatar>(avatar).foregroundImage!
              as AccountProfileAvatar;
      final decoded = img.decodeJpg((provider.source as MemoryImage).bytes)!;
      expect(decoded.getPixel(0, 0).r, closeTo(red, 3));
      previous = provider;
      await tester.runAsync(
        () => precacheImage(
          provider,
          tester.element(avatar),
        ).timeout(const Duration(seconds: 9)),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      final key = await provider.obtainKey(
        createLocalImageConfiguration(tester.element(avatar)),
      );
      keys.add(key);
      expect(imageCache.statusForKey(key).keepAlive, isTrue);
      for (final old in keys.take(keys.length - 1)) {
        expect(imageCache.statusForKey(old).keepAlive, baseline);
      }
      if (red == 37) {
        const stockReuse = bool.fromEnvironment('STOCK_LOCAL_AVATAR_REUSE');
        final photoButton = find.byWidgetPredicate(
          (w) => w is IconButton && w.tooltip == 'تغيير صورة الحساب',
        );
        var last = provider;
        var replacements = 0;
        void countProvider() {
          final thisFrame =
              tester.widget<CircleAvatar>(avatar).foregroundImage!
                  as AccountProfileAvatar;
          expect(thisFrame, provider);
          if (!identical(thisFrame, last)) replacements++;
          last = thisFrame;
        }

        for (var visit = 0; visit < 6; visit++) {
          final holdingPicker = Completer<PlatformFile?>();
          picker.pending = holdingPicker;
          await tester.tap(photoButton);
          await tester.pump();
          expect(tester.widget<IconButton>(photoButton).onPressed, isNull);
          countProvider();
          holdingPicker.complete(null);
          picker.pending = null;
          await tester.pumpAndSettle();
          expect(tester.widget<IconButton>(photoButton).onPressed, isNotNull);
          countProvider();
        }
        expect(replacements, stockReuse ? 12 : 0);
        final initialPixels = await viewportDigest();

        // Density changes get a new decode key even when the editor bytes
        // and provider stay the same. Prior keys retire without leaking.
        Object? highDensityKey;
        for (final dpr in [2.0, 1.0]) {
          tester.view.devicePixelRatio = dpr;
          tester.view.physicalSize = Size(800 * dpr, 700 * dpr);
          await tester.pump();
          final current =
              tester.widget<CircleAvatar>(avatar).foregroundImage!
                  as AccountProfileAvatar;
          expect(current, provider);
          final target = await current.obtainKey(
            createLocalImageConfiguration(tester.element(avatar)),
          );
          expect(target.diameter, (116 * dpr).ceil());
          expect(target.source, key.source);
          await tester.runAsync(
            () => precacheImage(
              current,
              tester.element(avatar),
            ).timeout(const Duration(seconds: 9)),
          );
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pumpAndSettle();
          expect(imageCache.statusForKey(target).keepAlive, isTrue);
          if (dpr == 2) {
            highDensityKey = target;
            expect(imageCache.statusForKey(key).keepAlive, isFalse);
          } else {
            expect(imageCache.statusForKey(highDensityKey!).keepAlive, isFalse);
          }
        }
        debugPrint(
          'ARTWORK06_LOCAL_AVATAR provider_replacements=$replacements',
        );
        debugPrint('ARTWORK06_PIXELS $initialPixels ${await viewportDigest()}');
      }
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    final retained = keys
        .where((key) => imageCache.statusForKey(key).keepAlive)
        .length;
    debugPrint('ARTWORK_0092_EDIT_CACHE afterClose=$retained');
    expect(retained, baseline ? 3 : 0);
    expect(keys.toSet(), hasLength(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('one system picker opens for two same-frame actions', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0069_BASELINE');
    await showProfile(tester);
    final field = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == 'تغيير صورة الحساب',
    );
    final action = tester.widget<IconButton>(field).onPressed!;
    final hold = Completer<PlatformFile?>();
    picker.pending = hold;
    action();
    action();
    await tester.pump();
    expect(picker.requestedType, FileType.image);
    final initial = picker.calls;
    expect(initial, baseline ? 2 : 1);
    debugPrint('ARTWORK_0069_SYSTEM_CALLS $initial');
    hold.complete(null);
    picker.pending = null;
    await tester.pumpAndSettle();
    expect(find.text('تعديل الملف الشخصي'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tap(find.byTooltip('تغيير صورة الحساب'));
    await tester.pumpAndSettle();
    expect(picker.calls, initial + 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a late native choice after editor disposal does not read it', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0086_BASELINE');
    final pending = Completer<PlatformFile?>();
    picker.pending = pending;
    await showProfile(tester);
    await tester.tap(find.byTooltip('تغيير صورة الحساب'));
    await tester.pump();
    expect(picker.calls, 1);
    final editor = tester.element(find.byType(AnimeWitcherProfileEditScreen));
    await tester.pumpWidget(const SizedBox());
    expect(editor.mounted, isFalse);
    final selection = _GeneratedImage();
    pending.complete(selection);
    await tester.pumpAndSettle();
    debugPrint('ARTWORK_0086_IMAGE_BYTES ${selection.deliveredBytes}');
    expect(selection.deliveredBytes, baseline ? _GeneratedImage.size : 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disposed editor cancels an already started provider stream', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0087_BASELINE');
    final selection = _StreamingSelection();
    picker.result = selection;
    await showProfile(tester);
    await tester.tap(find.byTooltip('تغيير صورة الحساب'));
    await tester.pump();
    expect(selection.started, isTrue);
    selection.deliverChunk();
    await tester.pump();
    expect(selection.deliveredBytes, _StreamingSelection.chunkBytes);
    expect(selection.stopped, isFalse);

    final editor = tester.element(find.byType(AnimeWitcherProfileEditScreen));
    await tester.pumpWidget(const SizedBox());
    expect(editor.mounted, isFalse);
    expect(selection.stopped, !baseline);
    for (var i = 0; i < 8; i++) {
      selection.deliverChunk();
      await tester.pump();
    }
    unawaited(selection.controller.close());
    await tester.pumpAndSettle();
    debugPrint('ARTWORK_0087_IMAGE_BYTES ${selection.deliveredBytes}');
    expect(
      selection.deliveredBytes,
      (baseline ? 9 : 1) * _StreamingSelection.chunkBytes,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('selected profile image is read using the stable picker API', (
    tester,
  ) async {
    final selected = _SelectedImage(Uint8List(0));
    picker.result = selected;
    await showProfile(tester);
    await tester.tap(find.byTooltip('تغيير صورة الحساب'));
    await tester.pump();

    expect(selected.wasRead, isTrue);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AnimeWitcherProfileEditScreen)),
    );
    final notifications = container.read(notificationServiceProvider);
    for (var frame = 0; frame < 5 && notifications.toasts.isEmpty; frame++) {
      await tester.pump();
    }
    expect(notifications.toasts.single.message, 'اختر صورة صالحة.');
    notifications.clearToasts();
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
