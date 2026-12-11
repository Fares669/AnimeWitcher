import 'dart:async';
import 'dart:io' show Directory;

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/anime4k_download.dart';
import 'package:animewitcher/features/player/data/anime4k_shader_library.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/anime4k_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

const _folderKey = 'player_anime4k_shader_dir';
const _folderA = '/fixture/مسلسلات/Anime4K-v4';
const _folderB = '/fixture/Updated-A4K';
const _folderError = 'تعذّر اختيار المجلد. حاول مرة أخرى.';
const _networkError = 'تعذّر تنزيل الشيدرات. حاول مرة أخرى.';
const _readError = 'تعذّرت قراءة مجلد الشيدرات.';
const _savedError = 'نُزّلت الشيدرات، لكن تعذّر حفظ مسارها.';
const _status = 'تم العثور على 2 ملفات';
const _done = 'تم';
const _choose = 'لديّ الملفات';
const _change = 'تغيير المجلد';
const _get = 'تنزيل الشيدرات';
const _again = 'إعادة التنزيل';
const _frame = ValueKey('anime4k-setup-recovery');
const _buttonKey = ValueKey('anime4k-settings');

class _Store extends MemoryStorageService {
  final writes = <String>[];
  bool fail = false;
  Completer<void>? wait;
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;
  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    writes.add(key);
    await wait?.future;
    if (fail) throw StateError('fixture-store-unavailable');
    settings[key] = value;
  }
}

class _Folders extends FilePickerPlatform {
  int calls = 0;
  Completer<String?>? pending;
  String? selected;
  bool fail = false;
  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    calls++;
    if (fail) throw StateError('fixture-directory-unavailable');
    if (pending != null) return pending!.future;
    return selected;
  }
}

class _Read extends Fake implements Anime4kShaderLibrary {
  final checks = <(String, Anime4kMode, Anime4kQuality)>[];
  bool fail = false;
  Completer<Anime4kPipeline>? pending;
  @override
  Future<Anime4kPipeline> pipeline({
    required Anime4kMode mode,
    required Anime4kQuality quality,
    required String directory,
  }) async {
    checks.add((directory, mode, quality));
    if (fail) throw StateError('fixture-private-read');
    if (pending != null) return pending!.future;
    return const Anime4kPipeline(
      value: 'synthetic',
      files: ['one', 'two'],
      missing: [],
    );
  }
}

class _Package extends Fake implements Anime4kDownloader {
  int calls = 0;
  void Function(double?)? progress;
  Completer<Anime4kDownloadResult>? pending;
  bool fail = false;
  @override
  Future<Anime4kDownloadResult> download({
    Directory? into,
    void Function(double?)? onProgress,
  }) async {
    calls++;
    progress = onProgress;
    if (fail) throw StateError('fixture-private-path?signature=never-display');
    if (pending != null) return pending!.future;
    return _result;
  }
}

const _result = Anime4kDownloadResult(directory: _folderA, written: 17);

class _Player extends PlayerController {
  int built = 0;
  int updates = 0;
  @override
  PlayerState build() {
    built++;
    return const PlayerState();
  }

  @override
  Future<void> applyAnime4kShaders() async {
    updates++;
  }
}

// Enter through the actual Settings row with Anime4K initially off. No
// files, network transport, active player or video renderer are opened.
class _Setup {
  final picker = _Folders();
  final store = _Store();
  final library = _Read();
  final package = _Package();
  final player = _Player();
  late final ProviderContainer container;
  Future<void> open(
    WidgetTester t, {
    String? folder,
    Size size = const Size(390, 844),
    double scale = 1,
    bool listenToPlayer = false,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    if (folder != null) store.settings[_folderKey] = folder;
    final original = FilePickerPlatform.instance;
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = original);
    container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(store),
        anime4kShaderLibraryProvider.overrideWithValue(library),
        anime4kDownloaderProvider.overrideWithValue(package),
        playerControllerProvider.overrideWith(() => player),
      ],
    );
    addTearDown(container.dispose);
    if (listenToPlayer) container.listen(playerControllerProvider, (_, _) {});
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null)
              .copyWith(platform: TargetPlatform.iOS),
          builder: (context, child) => RepaintBoundary(
            key: _frame,
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
          ),
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: SingleChildScrollView(
                child: SettingsScreen.buildSection(
                  context,
                  ref,
                  SettingsSection.player,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final title = find.descendant(
      of: find.byKey(_buttonKey),
      matching: find.text('Anime4K'),
    );
    await t.ensureVisible(title);
    await t.pumpAndSettle();
    await t.tap(title.hitTestable());
    await t.pumpAndSettle();
    expect(find.byType(Anime4kDialog), findsOneWidget);
  }
}

Finder _action(String name) => find
    .ancestor(
      of: find.text(name),
      matching: find.bySubtype<ButtonStyleButton>(),
    )
    .first;
VoidCallback? _press(WidgetTester t, String name) =>
    t.widget<ButtonStyleButton>(_action(name)).onPressed;
Future<void> _tap(WidgetTester t, String name) async {
  final target = _action(name);
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target.hitTestable());
  await t.pumpAndSettle();
}

Future<void> _cover(WidgetTester t) async {
  final nav = Navigator.of(t.element(find.byType(Anime4kDialog)));
  unawaited(
    nav.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('واجهة أخرى')),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'A pending system folder chooser opens only once on repeated taps',
    (t) async {
      final r = _Setup();
      r.picker.pending = Completer<String?>();
      await r.open(t);
      final pick = _press(t, _choose)!;
      pick();
      pick();
      await t.pump();
      final enabled = _press(t, _choose) != null;
      r.picker.pending!.complete(_folderA);
      await t.pumpAndSettle();
      expect((r.picker.calls, enabled), (1, false));
      expect(r.store.writes, [_folderKey]);
      expect(r.library.checks.single.$1, _folderA);
    },
  );
  testWidgets(
    'An existing download callback cannot race a live system chooser',
    (t) async {
      final r = _Setup();
      r.picker.pending = Completer<String?>();
      await r.open(t);
      final fetch = _press(t, _get)!;
      _press(t, _choose)!();
      fetch();
      await t.pump();
      r.picker.pending!.complete(_folderB);
      await t.pumpAndSettle();
      expect(r.package.calls, 0);
      expect(r.store.settings[_folderKey], _folderB);
    },
  );
  testWidgets(
    'Folder picker errors are local, readable and allow a fresh selection',
    (t) async {
      final r = _Setup();
      r.picker.fail = true;
      await r.open(t);
      await _tap(t, _choose);
      expect(t.takeException(), isNull);
      expect(find.text(_folderError), findsOneWidget);
      expect(find.textContaining('fixture-directory'), findsNothing);
      r.picker.fail = false;
      r.picker.selected = _folderB;
      await _tap(t, _choose);
      expect(find.text(_folderError), findsNothing);
      expect(r.store.settings[_folderKey], _folderB);
      expect(find.text(_status), findsOneWidget);
    },
  );
  testWidgets(
    'Cancelling a folder choice preserves the current checked folder',
    (t) async {
      final r = _Setup();
      await r.open(t, folder: _folderA);
      await _tap(t, _change);
      expect(find.text(_folderA), findsOneWidget);
      expect(find.text(_status), findsOneWidget);
      expect(r.store.writes, isEmpty);
      expect(r.library.checks, hasLength(1));
    },
  );
  testWidgets('A blank picker result does not clear a working shader path', (
    t,
  ) async {
    final r = _Setup();
    r.picker.selected = '    ';
    await r.open(t, folder: _folderA);
    await _tap(t, _change);
    expect(r.store.settings[_folderKey], _folderA);
    expect(r.store.writes, isEmpty);
    expect(find.text(_status), findsOneWidget);
  });
  testWidgets(
    'A delayed chooser result cannot replace the selection behind another route',
    (t) async {
      final r = _Setup();
      r.picker.pending = Completer<String?>();
      await r.open(t, folder: _folderA);
      _press(t, _change)!();
      await _cover(t);
      r.picker.pending!.complete(_folderB);
      await t.pumpAndSettle();
      expect(r.store.writes, isEmpty);
      expect(find.text('واجهة أخرى'), findsOneWidget);
    },
  );
  testWidgets(
    'A retained Done command never pops the screen covering Anime4K',
    (t) async {
      final r = _Setup();
      await r.open(t);
      final done = _press(t, _done)!;
      await _cover(t);
      done();
      await t.pumpAndSettle();
      expect(find.text('واجهة أخرى'), findsOneWidget);
    },
  );
  testWidgets(
    'A folder chooser completing after Done does not write or reopen controls',
    (t) async {
      final r = _Setup();
      r.picker.pending = Completer<String?>();
      await r.open(t);
      _press(t, _choose)!();
      await _tap(t, _done);
      r.picker.pending!.complete(_folderB);
      await t.pumpAndSettle();
      expect(find.byType(Anime4kDialog), findsNothing);
      expect(r.store.writes, isEmpty);
    },
  );
  testWidgets('Repeated download taps cannot install a package twice', (
    t,
  ) async {
    final r = _Setup();
    r.package.pending = Completer<Anime4kDownloadResult>();
    await r.open(t);
    final download = _press(t, _get)!;
    download();
    download();
    await t.pump();
    r.package.pending!.complete(_result);
    await t.pumpAndSettle();
    expect(r.package.calls, 1);
    expect(r.store.writes, [_folderKey]);
    expect(r.library.checks, hasLength(1));
  });
  testWidgets(
    'Failed package install never prints raw transport or path data',
    (t) async {
      final r = _Setup();
      r.package.fail = true;
      await r.open(t);
      await _tap(t, _get);
      await captureArabicSurface(t, _frame, 'shader-install-failed');
      expect(find.textContaining('never-display'), findsNothing);
      expect(find.text(_networkError), findsOneWidget);
      expect(r.store.writes, isEmpty);
      r.package.fail = false;
      await _tap(t, _get);
      expect(find.text(_networkError), findsNothing);
      expect(find.text('تم تنزيل 17 ملفًا'), findsOneWidget);
    },
  );
  testWidgets(
    'An indeterminate transfer survives malformed transport progress',
    (t) async {
      final r = _Setup();
      r.package.pending = Completer<Anime4kDownloadResult>();
      await r.open(t);
      _press(t, _get)!();
      r.package.progress!(double.nan);
      await t.pump();
      expect(t.takeException(), isNull);
      expect(find.text('جارٍ التنزيل…'), findsOneWidget);
      r.package.progress!(0.75);
      await t.pump();
      expect(find.text('جارٍ التنزيل 75٪'), findsOneWidget);
      r.package.pending!.complete(_result);
      await t.pumpAndSettle();
    },
  );
  testWidgets(
    'Compact Arabic transfer status wraps and never reports over 100 percent',
    (t) async {
      final r = _Setup();
      r.package.pending = Completer<Anime4kDownloadResult>();
      await r.open(t, size: const Size(320, 640), scale: 2.1);
      _press(t, _get)!();
      r.package.progress!(1.03);
      await t.pump();
      expect(t.takeException(), isNull);
      expect(find.text('جارٍ التنزيل 100٪'), findsOneWidget);
      r.package.pending!.complete(_result);
      await t.pumpAndSettle();
    },
  );
  testWidgets(
    'A downloaded package that failed to save its path is not a network error',
    (t) async {
      final r = _Setup();
      r.store.fail = true;
      await r.open(t, folder: _folderB);
      await _tap(t, _again);
      expect(find.text(_savedError), findsOneWidget);
      expect(find.textContaining('fixture-store'), findsNothing);
      expect(r.store.settings[_folderKey], _folderB);
      expect(r.library.checks, hasLength(1));
    },
  );
  testWidgets(
    'A manual folder change retires a previous package success count',
    (t) async {
      final r = _Setup();
      await r.open(t);
      await _tap(t, _get);
      expect(find.text('تم تنزيل 17 ملفًا'), findsOneWidget);
      r.picker.selected = _folderB;
      await _tap(t, _change);
      expect(find.text('تم تنزيل 17 ملفًا'), findsNothing);
      expect(find.text(_folderB), findsOneWidget);
      expect(find.text(_status), findsOneWidget);
    },
  );
  testWidgets(
    'A valid local folder replaces a failed package status without another download',
    (t) async {
      final r = _Setup();
      r.package.fail = true;
      await r.open(t);
      await _tap(t, _get);
      r.picker.selected = _folderB;
      await _tap(t, _choose);
      expect(find.textContaining('never-display'), findsNothing);
      expect(find.text(_networkError), findsNothing);
      expect(find.text(_status), findsOneWidget);
      expect(r.package.calls, 1);
    },
  );
  testWidgets(
    'A shader scan failure leaves a retry rather than an endless reading state',
    (t) async {
      final r = _Setup();
      r.library.fail = true;
      await r.open(t, folder: _folderA);
      expect(t.takeException(), isNull);
      expect(find.text('جارٍ القراءة…'), findsNothing);
      expect(find.text(_readError), findsOneWidget);
      r.library.fail = false;
      await _tap(t, 'إعادة المحاولة');
      expect(r.library.checks, hasLength(2));
      expect(find.text(_status), findsOneWidget);
    },
  );
  testWidgets(
    'A changed folder invalidates a pending scan of the previous location',
    (t) async {
      final r = _Setup();
      final first = r.library.pending = Completer<Anime4kPipeline>();
      await r.open(t, folder: _folderA);
      expect(find.text('جارٍ القراءة…'), findsOneWidget);
      r.library.pending = null;
      await r.container
          .read(playerSettingsProvider.notifier)
          .setAnime4kShaderDirectory(_folderB);
      await t.pumpAndSettle();
      first.complete(const Anime4kPipeline.none());
      await t.pumpAndSettle();
      expect(find.text(_folderB), findsOneWidget);
      expect(find.text(_status), findsOneWidget);
      expect(r.library.checks.map((row) => row.$1), [_folderA, _folderB]);
    },
  );
  testWidgets(
    'Refreshing shaders in place must not construct an idle playback controller',
    (t) async {
      final r = _Setup();
      await r.open(t, folder: _folderA);
      await _tap(t, _again);
      expect(r.player.built, 0);
      expect(r.player.updates, 0);
      expect(r.library.checks, hasLength(2));
    },
  );
  testWidgets(
    'A running player still receives one reapply after a same-folder refresh',
    (t) async {
      final r = _Setup();
      await r.open(t, folder: _folderA, listenToPlayer: true);
      await _tap(t, _again);
      expect(r.player.built, 1);
      expect(r.player.updates, 1);
    },
  );
  testWidgets('A mixed Arabic and Latin shader path keeps filesystem order', (
    t,
  ) async {
    final r = _Setup();
    await r.open(t, folder: _folderA);
    final path = t.widget<Text>(find.text(_folderA));
    expect(path.textDirection, TextDirection.ltr);
    expect(
      Directionality.of(t.element(find.text('مجلد الشيدرات'))),
      TextDirection.rtl,
    );
  });
}
