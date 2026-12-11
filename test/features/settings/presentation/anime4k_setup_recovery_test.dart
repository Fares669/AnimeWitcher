import 'dart:async';
import 'dart:io' show Directory;

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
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
class _Preview implements UpscalingPreviewRenderer {
  @override
  Future<UpscalingPreviewResult> render(
    UpscalingPreviewRequest request, {
    bool Function()? isCancelled,
  }) async => const UpscalingPreviewResult.unavailable(
    UpscalingPreviewUnavailable.unsupported,
  );
}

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
    bool enterDialog = true,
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
        upscalingPreviewRendererProvider.overrideWithValue(_Preview()),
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
    if (enterDialog) {
      await t.ensureVisible(title);
    } else {
      await Scrollable.ensureVisible(t.element(title), alignment: 0.35);
    }
    await t.pumpAndSettle();
    if (!enterDialog) return;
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
  group('Anime4K quick settings', () {
    const mode = 'player_anime4k_mode';
    const enabled = 'player_anime4k_enabled';
    const saving = 'جارٍ الحفظ…';
    const retry = 'تعذّر الحفظ. حاول مرة أخرى.';
    final tile = find.byKey(_buttonKey);
    final toggle = find.descendant(of: tile, matching: find.byType(Switch));
    Finder chip(String label) => find.descendant(
      of: tile,
      matching: find.widgetWithText(ChoiceChip, label),
    );
    Future<_Setup> inline(
      WidgetTester t, {
      String? folder = _folderA,
      bool active = false,
      String choice = 'b',
    }) async {
      final r = _Setup();
      r.store.settings.addAll({mode: choice, enabled: active});
      await r.open(t, enterDialog: false, folder: folder);
      expect(t.widget<Switch>(toggle).value, active);
      return r;
    }

    // A real preview can animate without settling when a package is absent.
    // These checks only need the route transition and completed writes.
    Future<void> finishTransition(WidgetTester t) async {
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
    }

    testWidgets(
      'Rapid inline activation writes a single switch and compatibility key',
      (t) async {
        final r = await inline(t);
        final gate = r.store.wait = Completer<void>();
        await t.tap(toggle);
        await t.tap(toggle);
        await t.pumpAndSettle();
        gate.complete();
        await t.pumpAndSettle();
        expect(r.store.writes, [enabled, 'player_upscaling_engine']);
        expect(t.widget<Switch>(toggle).value, isTrue);
        expect(find.byType(Anime4kDialog), findsNothing);
      },
    );

    testWidgets(
      'The inline switch reports its own pending state without marking On early',
      (t) async {
        final r = await inline(t);
        final gate = r.store.wait = Completer<void>();
        await t.tap(toggle);
        await t.pumpAndSettle();
        final control = t.widget<Switch>(toggle);
        final feedback = find
            .descendant(of: tile, matching: find.text(saving))
            .evaluate()
            .length;
        await captureArabicSurface(t, _frame, 'anime4k-quick-saving');
        gate.complete();
        await t.pumpAndSettle();
        expect(
          (control.value, control.onChanged == null, feedback),
          (false, true, 1),
        );
        expect(find.text(saving), findsNothing);
      },
    );

    testWidgets(
      'When enabling fails the same quick switch remains available for retry',
      (t) async {
        final r = await inline(t);
        r.store.fail = true;
        await t.tap(toggle);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.text(retry), findsOneWidget);
        expect(t.widget<Switch>(toggle).value, isFalse);
        expect(find.textContaining('fixture-store'), findsNothing);
        r.store.fail = false;
        await t.tap(toggle);
        await t.pumpAndSettle();
        expect(find.text(retry), findsNothing);
        expect(t.widget<Switch>(toggle).value, isTrue);
      },
    );

    testWidgets(
      'First enable with no folder opens setup exactly once in mode A',
      (t) async {
        final r = await inline(t, folder: null, choice: 'off');
        await t.tap(toggle);
        await t.pumpAndSettle();
        expect(r.store.settings[mode], 'a');
        expect(r.store.settings[enabled], isTrue);
        expect(find.byType(Anime4kDialog), findsOneWidget);
        expect(r.package.calls, 0);
        expect(r.player.built, 0);
      },
    );

    testWidgets('Pending first enable cannot place setup over a newer route', (
      t,
    ) async {
      final r = await inline(t, folder: null);
      final gate = r.store.wait = Completer<void>();
      await t.tap(toggle);
      await t.pumpAndSettle();
      final nav = Navigator.of(t.element(tile));
      unawaited(
        nav.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('وجهة جديدة')),
          ),
        ),
      );
      await t.pumpAndSettle();
      gate.complete();
      await t.pumpAndSettle();
      expect(find.byType(Anime4kDialog), findsNothing);
      expect(find.text('وجهة جديدة'), findsOneWidget);
      expect(r.store.settings[enabled], isTrue);
    });

    testWidgets(
      'A folder saved while enabling prevents an unnecessary setup prompt',
      (t) async {
        final r = await inline(t, folder: null);
        final gate = r.store.wait = Completer<void>();
        await t.tap(toggle);
        await t.pumpAndSettle();
        r.store.wait = null;
        await r.container
            .read(playerSettingsProvider.notifier)
            .setAnime4kShaderDirectory(_folderB);
        gate.complete();
        await finishTransition(t);
        expect(find.byType(Anime4kDialog), findsNothing);
        expect(r.store.settings[_folderKey], _folderB);
      },
    );

    testWidgets('A quick mode already in use is read-only on a repeat press', (
      t,
    ) async {
      final r = await inline(t, active: true);
      await t.tap(chip('B'));
      await t.pumpAndSettle();
      expect(r.store.writes, isEmpty);
      expect(t.widget<ChoiceChip>(chip('B')).selected, isTrue);
    });

    testWidgets('A second mode cannot overtake the first pending preset', (
      t,
    ) async {
      final r = await inline(t, active: true);
      final gate = r.store.wait = Completer<void>();
      await t.tap(chip('C'));
      await t.tap(chip('A'));
      await t.pumpAndSettle();
      final blocked = t.widget<ChoiceChip>(chip('A')).onSelected == null;
      gate.complete();
      await t.pumpAndSettle();
      expect(r.store.writes, [mode]);
      expect(blocked, isTrue);
      expect(r.store.settings[mode], 'c');
    });

    testWidgets(
      'A failed quick preset keeps the previous selection and can retry',
      (t) async {
        final r = await inline(t, active: true);
        r.store.fail = true;
        await t.tap(chip('C'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.text(retry), findsOneWidget);
        expect(t.widget<ChoiceChip>(chip('B')).selected, isTrue);
        r.store.fail = false;
        await t.tap(chip('C'));
        await t.pumpAndSettle();
        expect(find.text(retry), findsNothing);
        expect(t.widget<ChoiceChip>(chip('C')).selected, isTrue);
      },
    );

    testWidgets(
      'Mode presses during Off do not change the stored last-used preset',
      (t) async {
        final r = await inline(t, active: true);
        final gate = r.store.wait = Completer<void>();
        await t.tap(toggle);
        await t.tap(chip('C'));
        await t.pumpAndSettle();
        gate.complete();
        await t.pumpAndSettle();
        expect(chip('B'), findsNothing);
        expect(r.store.settings[mode], 'b');
        expect(r.store.settings[enabled], isFalse);
      },
    );

    testWidgets(
      'An expired inline toggle cannot change playback while the setup dialog is open',
      (t) async {
        final r = await inline(t);
        final old = t.widget<Switch>(toggle).onChanged!;
        await t.tap(find.descendant(of: tile, matching: find.text('Anime4K')));
        await t.pumpAndSettle();
        expect(find.byType(Anime4kDialog), findsOneWidget);
        old(true);
        await finishTransition(t);
        expect(r.store.writes, isEmpty);
      },
    );

    testWidgets('The same row cannot open setup during a quick save', (
      t,
    ) async {
      final r = await inline(t);
      final gate = r.store.wait = Completer<void>();
      await t.tap(toggle);
      await t.tap(find.descendant(of: tile, matching: find.text('Anime4K')));
      await t.pumpAndSettle();
      final opened = find.byType(Anime4kDialog).evaluate().length;
      gate.complete();
      await finishTransition(t);
      expect(opened, 0);
    });

    testWidgets(
      'The button opens settings while its independent switch has a spoken purpose',
      (t) async {
        final r = await inline(t);
        await t.pumpAndSettle();
        expect(t.getSemantics(toggle).label, contains('تشغيل Anime4K'));
        await t.tap(find.descendant(of: tile, matching: find.text('Anime4K')));
        await t.pumpAndSettle();
        expect(find.byType(Anime4kDialog), findsOneWidget);
        expect(r.store.writes, isEmpty);
      },
    );

    testWidgets(
      'Switching off then on restores the previous stronger model without a download',
      (t) async {
        final r = await inline(t, active: true, choice: 'aa');
        await t.tap(toggle);
        await t.pumpAndSettle();
        expect(chip('A + A'), findsNothing);
        await t.tap(toggle);
        await t.pumpAndSettle();
        expect(t.widget<ChoiceChip>(chip('A + A')).selected, isTrue);
        expect(r.package.calls, 0);
        expect(find.byType(Anime4kDialog), findsNothing);
        expect(r.store.writes, isNot(contains(mode)));
      },
    );
  });
}
