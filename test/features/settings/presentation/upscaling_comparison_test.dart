import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/settings/presentation/widgets/upscaling_comparison.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/widget_completion.dart';

const _root = 'assets/images/upscaling/';
const _defaultPreview = UpscalingComparisonDialog(
  initialEngine: UpscalingEngine.off,
  anime4kMode: Anime4kMode.off,
  anime4kQuality: Anime4kQuality.m,
  softPreset: CunnyPreset.balanced,
  dsPreset: CunnyPreset.quality,
);

Widget host(Widget preview) => MaterialApp(
  locale: const Locale('ar'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: preview),
);

Finder key(String name) => find.byKey(ValueKey('preview-$name'));
Finder inSample(Type type) =>
    find.descendant(of: key('image-drag'), matching: find.byType(type));

List<String> photoNames(WidgetTester tester) => tester
    .widgetList<Image>(inSample(Image))
    .map((i) => (i.image as AssetImage).assetName.substring(_root.length))
    .toList();

Future<void> pick(WidgetTester tester, String name) async {
  final target = key(name);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> decoded(WidgetTester tester, int width) async {
  await pumpUntil(tester, () {
    final rendered = tester.widgetList<RawImage>(inSample(RawImage)).toList();
    return rendered.length == 2 &&
        rendered.every(
          (r) => r.image?.width == width && r.image?.height == width,
        );
  }, 'both sample textures at $width × $width');
}

void main() {
  testWidgets(
    'official pairs have packaged images for every supported mode, model and 1x path',
    (tester) async {
      final manifest = await tester.runAsync(
        () => AssetManifest.loadFromAssetBundle(rootBundle),
      );
      final paths = manifest!
          .listAssets()
          .where((p) => p.startsWith(_root))
          .toSet();
      expect(paths, {
        for (final m in Anime4kMode.values.where((m) => m != Anime4kMode.off))
          for (final q in Anime4kQuality.values)
            '${_root}anime4k-${m.name}-${q.name}.webp',
        for (final m in ['veryfast', 'faster', 'fast', '4x12', '4x16'])
          '${_root}soft-$m.webp',
        for (final m in ['faster', 'fast', '2x12', '4x12', '4x16'])
          for (final prefix in ['', 'native-']) '${_root}${prefix}ds-$m.webp',
        '${_root}original.webp',
        '${_root}native-original.webp',
      });
    },
  );

  testWidgets(
    'every family can be compared with the matched original, including unscaled DS',
    (tester) async {
      await tester.pumpWidget(host(_defaultPreview));
      await tester.pumpAndSettle();
      expect(photoNames(tester), ['anime4k-a-m.webp', 'original.webp']);
      await pick(tester, 'mode-bb');
      await pick(tester, 'quality-ul');
      expect(photoNames(tester), ['anime4k-bb-ul.webp', 'original.webp']);
      await pick(tester, 'engine-cunny');
      expect(photoNames(tester), ['soft-fast.webp', 'original.webp']);
      await pick(tester, 'preset-ultraPerformance');
      expect(photoNames(tester), ['soft-veryfast.webp', 'original.webp']);
      await pick(tester, 'engine-cunnyDs');
      expect(photoNames(tester), ['ds-4x12.webp', 'original.webp']);
      await pick(tester, 'preset-ultraPerformance');
      expect(photoNames(tester), ['ds-faster.webp', 'original.webp']);
      await pick(tester, '1x');
      expect(photoNames(tester), [
        'native-ds-faster.webp',
        'native-original.webp',
      ]);
      await decoded(tester, 256);
      await pick(tester, 'preset-balanced');
      expect(photoNames(tester), [
        'native-ds-2x12.webp',
        'native-original.webp',
      ]);
      await pick(tester, 'engine-cunny');
      expect(photoNames(tester), ['soft-veryfast.webp', 'original.webp']);
      expect(key('1x'), findsNothing);
      await decoded(tester, 512);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'RTL wipe endpoints and image drag do not rebuild or keep unloaded model textures',
    (tester) async {
      await tester.pumpWidget(host(_defaultPreview));
      await tester.pumpAndSettle();
      await decoded(tester, 512);
      final cache = PaintingBinding.instance.imageCache;
      final config = createLocalImageConfiguration(
        tester.element(inSample(Image).first),
      );
      final before = tester.widgetList<Image>(inSample(Image)).toList();
      // AssetImage may resolve keys with SynchronousFuture from the hot cache.
      final cacheKeys = [
        for (final w in before) await w.image.obtainKey(config),
      ];
      double fraction() => tester.widget<Slider>(key('divider')).value;
      for (final (name, value) in [('original', 1.0), ('processed', 0.0)]) {
        await pick(tester, name);
        expect(fraction(), value);
        final after = tester.widgetList<Image>(inSample(Image)).toList();
        expect(
          identical(before.first, after.first) &&
              identical(before.last, after.last),
          isTrue,
        );
      }
      await tester.ensureVisible(key('image-drag'));
      await tester.pumpAndSettle();
      final rect = tester.getRect(key('image-drag'));
      await tester.dragFrom(
        Offset(rect.left + rect.width * .2, rect.center.dy),
        Offset(rect.width * .4, 0),
      );
      await tester.pumpAndSettle();
      expect(fraction(), closeTo(.6, .015));
      await pick(tester, 'engine-cunnyDs');
      await decoded(tester, 512);
      final newKey = await tester
          .widget<Image>(inSample(Image).first)
          .image
          .obtainKey(config);
      expect(cache.statusForKey(cacheKeys.first).untracked, isTrue);
      expect(cache.statusForKey(cacheKeys.last).live, isTrue);
      expect(cache.statusForKey(newKey).live, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await pumpUntil(
        tester,
        () => [
          newKey,
          ...cacheKeys,
        ].every((k) => cache.statusForKey(k).untracked),
        'route-only texture eviction',
      );
    },
  );

  testWidgets(
    'embedded preview follows newly selected external settings without overflow on a narrow phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Widget embedded(UpscalingEngine engine, CunnyPreset ds) => host(
        SingleChildScrollView(
          child: UpscalingComparisonDialog(
            initialEngine: engine,
            softPreset: CunnyPreset.quality,
            dsPreset: ds,
            anime4kMode: Anime4kMode.ca,
            anime4kQuality: Anime4kQuality.l,
            embedded: true,
            initialNativeSize: engine == UpscalingEngine.cunnyDs,
          ),
        ),
      );
      await tester.pumpWidget(
        embedded(UpscalingEngine.cunny, CunnyPreset.performance),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(photoNames(tester), ['soft-4x12.webp', 'original.webp']);
      await tester.pumpWidget(
        embedded(UpscalingEngine.cunnyDs, CunnyPreset.ultraQuality),
      );
      await tester.pumpAndSettle();
      expect(photoNames(tester), [
        'native-ds-4x16.webp',
        'native-original.webp',
      ]);
      expect(tester.takeException(), isNull);
    },
  );
}
