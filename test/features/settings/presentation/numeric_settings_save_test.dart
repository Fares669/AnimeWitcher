import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_dialogs.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/custom_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/debug_shots.dart';
import '../../../support/test_fonts.dart';

enum _Option { jobs, parts, seek, buffer }

class _Write {
  final values = <(_Option, int)>[];
  Completer<void>? gate;
  Future<void> put(_Option option, int value) async {
    values.add((option, value));
    await gate?.future;
  }
}

class _General extends GeneralSettingsNotifier {
  _General(this.storage);
  final _Write storage;
  @override
  GeneralSettings build() => const GeneralSettings();
  @override
  Future<void> setDownloadConcurrency(int value) =>
      storage.put(_Option.jobs, value);
  @override
  Future<void> setDownloadParallelParts(int value) =>
      storage.put(_Option.parts, value);
}

class _Playback extends PlayerSettingsNotifier {
  _Playback(this.storage);
  final _Write storage;
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
  @override
  Future<void> setSeekDuration(int seconds) =>
      storage.put(_Option.seek, seconds);
  @override
  Future<void> setReadaheadSeconds(int seconds) =>
      storage.put(_Option.buffer, seconds);
}

final _slider = find.byType(CustomSlider);
final _save = find.widgetWithText(CustomButton, 'حفظ');
final _cancel = find.text('إلغاء');
final _dialog = find.byType(AlertDialog);
const _shotBoundary = ValueKey('number-picker');
const _error = 'تعذّر الحفظ. حاول مرة أخرى.';

Future<_Write> _open(
  WidgetTester t,
  _Option o, {
  int? initial,
  Size size = const Size(390, 844),
  double scale = 1,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final storage = _Write();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        generalSettingsProvider.overrideWith(() => _General(storage)),
        playerSettingsProvider.overrideWith(() => _Playback(storage)),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => RepaintBoundary(
          key: _shotBoundary,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () {
                  switch (o) {
                    case _Option.jobs:
                      showDownloadConcurrencyDialog(context, ref, initial ?? 1);
                    case _Option.parts:
                      showDownloadPartsDialog(context, ref, initial ?? 0);
                    case _Option.seek:
                      showDurationDialog(context, ref, initial ?? 10);
                    case _Option.buffer:
                      showReadaheadDialog(context, ref, initial ?? 300);
                  }
                },
                child: const Text('فتح'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('فتح'));
  await t.pumpAndSettle();
  return storage;
}

Future<void> _select(WidgetTester t, double selected) async {
  t.widget<CustomSlider>(_slider).onChanged!(selected);
  await t.pump();
}

Future<void> _shot(WidgetTester t, String name) async {
  final dir = debugShotDirectory();
  if (dir == null) return;
  await t.runAsync(() async {
    final image = await t
        .renderObject<RenderRepaintBoundary>(find.byKey(_shotBoundary))
        .toImage(pixelRatio: 2);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${dir.path}/$name.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await TestFonts.loadFamily(AppTheme.appFontFamily, [
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
        'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
    ]);
    await TestFonts.loadFamily('MaterialIcons', [
      TestFonts.materialFont('MaterialIcons-Regular.otf'),
    ]);
  });

  testWidgets(
    'L051 two same-frame Save events issue one episode limit change',
    (t) async {
      final storage = await _open(t, _Option.jobs);
      storage.gate = Completer();
      await _select(t, 3);
      final save = t.widget<CustomButton>(_save).onPressed!;
      save();
      save();
      await t.pump();
      expect(storage.values, [(_Option.jobs, 3)]);
      storage.gate!.complete();
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(find.text('فتح'), findsOneWidget);
    },
  );

  testWidgets('L052 hardware Back waits for an in-flight connection change', (
    t,
  ) async {
    final storage = await _open(t, _Option.parts);
    storage.gate = Completer();
    await _select(t, 8);
    await t.tap(_save);
    await t.pump();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(_dialog, findsOneWidget);
    storage.gate!.complete();
    await t.pumpAndSettle();
    expect(storage.values, [(_Option.parts, 8)]);
    expect(_dialog, findsNothing);
  });
  testWidgets('L053 the shown seek choice cannot drift from a pending write', (
    t,
  ) async {
    final storage = await _open(t, _Option.seek);
    storage.gate = Completer();
    await _select(t, 2);
    final stale = t.widget<CustomSlider>(_slider).onChanged!;
    await t.tap(_save);
    stale(5);
    await t.pump();
    final selected = t.widget<CustomSlider>(_slider);
    expect(storage.values, [(_Option.seek, 15)]);
    expect(selected.value, 2);
    expect(selected.onChanged, isNull);
    storage.gate!.complete();
    await t.pumpAndSettle();
  });
  testWidgets('L054 saving shows progress and does not offer a false cancel', (
    t,
  ) async {
    final storage = await _open(t, _Option.jobs);
    storage.gate = Completer();
    await _select(t, 2);
    await t.tap(_save);
    await t.pump();
    await _shot(t, 'settings-download-busy');
    expect(
      t.widget<TextButton>(find.widgetWithText(TextButton, 'إلغاء')).onPressed,
      isNull,
    );
    expect(find.text('جارٍ الحفظ…'), findsOneWidget);
    storage.gate!.complete();
    await t.pumpAndSettle();
    expect(_dialog, findsNothing);
  });
  testWidgets(
    'L055 refused parts write leaves the edited value ready for retry',
    (t) async {
      final storage = await _open(t, _Option.parts);
      storage.gate = Completer();
      await _select(t, 7);
      await t.tap(_save);
      await t.pump();
      storage.gate!.completeError(StateError('private-fixture-value'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.textContaining('private-fixture-value'), findsNothing);
      expect(find.text(_error), findsOneWidget);
      expect(t.widget<CustomSlider>(_slider).value, 7);
      storage.gate = null;
      await t.tap(_save);
      await t.pumpAndSettle();
      expect(storage.values, [(_Option.parts, 7), (_Option.parts, 7)]);
      expect(_dialog, findsNothing);
    },
  );
  testWidgets(
    'L056 reverting a draft to its starting value avoids a redundant write',
    (t) async {
      final storage = await _open(t, _Option.buffer);
      await _select(t, 8);
      await _select(t, 5);
      await t.tap(_save);
      await t.pumpAndSettle();
      expect(storage.values, isEmpty);
      expect(_dialog, findsNothing);
    },
  );
  testWidgets(
    'L057 leaving manual connection mode commits exactly the Auto sentinel',
    (t) async {
      final storage = await _open(t, _Option.parts, initial: 12);
      await _select(t, 0);
      expect(find.text('تلقائي'), findsOneWidget);
      expect(storage.values, isEmpty);
      await t.tap(_save);
      await t.pumpAndSettle();
      expect(storage.values, [(_Option.parts, 0)]);
    },
  );
  testWidgets(
    'L058 Cancel retires any captured save callback for the dismissed draft',
    (t) async {
      final storage = await _open(t, _Option.jobs);
      await _select(t, 4);
      final obsolete = t.widget<CustomButton>(_save).onPressed!;
      await t.tap(_cancel);
      await t.pumpAndSettle();
      obsolete();
      await t.pumpAndSettle();
      expect(storage.values, isEmpty);
      expect(_dialog, findsNothing);
    },
  );
  testWidgets('L059 a delayed buffer save closes only its own dialog', (
    t,
  ) async {
    final storage = await _open(t, _Option.buffer);
    storage.gate = Completer();
    await _select(t, 11);
    await t.tap(_save);
    await t.pump();
    unawaited(
      Navigator.of(t.element(_dialog)).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('وجهة جديدة')),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    storage.gate!.complete();
    await t.pumpAndSettle();
    expect(storage.values, [(_Option.buffer, 660)]);
    expect(find.text('وجهة جديدة'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(_dialog, findsNothing);
    expect(find.text('فتح'), findsOneWidget);
  });
  testWidgets('L060 excessive saved minutes are normalized on explicit Save', (
    t,
  ) async {
    final storage = await _open(t, _Option.buffer, initial: 4600);
    expect(t.widget<CustomSlider>(_slider).value, 20);
    await t.tap(_save);
    await t.pumpAndSettle();
    expect(storage.values, [(_Option.buffer, 1200)]);
  });

  testWidgets('a modal barrier tap cannot discard the pending episode limit', (
    t,
  ) async {
    final storage = await _open(t, _Option.jobs);
    storage.gate = Completer();
    await _select(t, 3);
    await t.tap(_save);
    await t.pump();
    await t.tapAt(const Offset(10, 110));
    await t.pumpAndSettle();
    expect(_dialog, findsOneWidget);
    storage.gate!.complete();
    await t.pumpAndSettle();
    expect(storage.values, [(_Option.jobs, 3)]);
    expect(_dialog, findsNothing);
    expect(find.text('فتح'), findsOneWidget);
  });

  testWidgets(
    'an edited retry clears the previous failure before persisting a new draft',
    (t) async {
      final storage = await _open(t, _Option.seek);
      await _select(t, 6);
      storage.gate = Completer();
      await t.tap(_save);
      await t.pump();
      storage.gate!.completeError(StateError('rejected'));
      await t.pumpAndSettle();
      expect(find.text(_error), findsOneWidget);
      await _select(t, 3);
      expect(find.text(_error), findsNothing);
      expect(storage.values, [(_Option.seek, 120)]);
      storage.gate = null;
      await t.tap(_save);
      await t.pumpAndSettle();
      expect(storage.values, [(_Option.seek, 120), (_Option.seek, 20)]);
      expect(_dialog, findsNothing);
    },
  );

  testWidgets('a last-moment change and save use the latest buffer setting', (
    t,
  ) async {
    final storage = await _open(t, _Option.buffer);
    final slide = t.widget<CustomSlider>(_slider).onChanged!;
    final save = t.widget<CustomButton>(_save).onPressed!;
    slide(13);
    save();
    await t.pumpAndSettle();
    expect(storage.values, [(_Option.buffer, 780)]);
    expect(_dialog, findsNothing);
  });

  testWidgets('a covered draft cannot be submitted by a stale key callback', (
    t,
  ) async {
    final storage = await _open(t, _Option.parts);
    await _select(t, 5);
    final save = t.widget<CustomButton>(_save).onPressed!;
    unawaited(
      Navigator.of(t.element(_dialog)).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('وجهة جديدة')),
        ),
      ),
    );
    await t.pumpAndSettle();
    save();
    await t.pumpAndSettle();
    expect(storage.values, isEmpty);
    expect(find.text('وجهة جديدة'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(t.widget<CustomSlider>(_slider).value, 5);
  });
}
