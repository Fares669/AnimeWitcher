import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/providers/update_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/main.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:animewitcher/shared/widgets/interface_effects_scope.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
// MyApp exposes Flutter Material widgets, not material_ui widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'core/services/download_v2/download_v2_test_support.dart';
import 'support/memory_storage_service.dart';

const _frame = ValueKey('c62-app-root-frame');
const _page = ValueKey('c62-app-root-page');
const _composer = ValueKey('c62-app-root-composer');
const _field = ValueKey('c62-app-root-field');
const _dpr = 2.0;
const _safePadding = EdgeInsets.fromLTRB(6, 24, 4, 16);

class _Storage extends MemoryStorageService {
  _Storage(this.language);
  final String language;

  @override
  String getLanguage() => language;
}

class _Session extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _Gateway extends Fake implements BackgroundDownloaderGateway {
  @override
  Future<void> initialize() async {}

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => [];
}

class _Update extends UpdateController {
  @override
  UpdateState build() => UpdateInitial();

  @override
  Future<void> checkForUpdates() async {}
}

// A real route under MyApp's actual app builder, provider scope, router,
// toaster and effect scope. Only account/transfer/update I/O is faked.
class _EditorPage extends StatelessWidget {
  const _EditorPage({
    super.key,
    required this.editor,
    required this.focus,
    required this.label,
  });

  final TextEditingController editor;
  final FocusNode focus;
  final String label;

  @override
  Widget build(BuildContext context) => Scaffold(
    resizeToAvoidBottomInset: true,
    body: SafeArea(
      child: Column(
        children: [
          Expanded(child: Center(child: Text(label))),
          M3ToastBottomClearance(
            child: Padding(
              key: _composer,
              padding: const EdgeInsets.all(10),
              child: TextField(
                key: _field,
                controller: editor,
                focusNode: focus,
                showCursor: false,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

List<double> _rect(Rect r) => [r.left, r.top, r.width, r.height];

List<double> _edges(EdgeInsets e) => [e.left, e.top, e.right, e.bottom];

Future<String> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1).timeout(
      const Duration(seconds: 5),
    );
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256.convert(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      ).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await readex.load();
    await (FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final tv in [false, true]) {
    final mode = tv ? 'tv' : 'phone';
    testWidgets('C62 actual MyApp stable $mode keyboard and toast metrics', (
      tester,
    ) async {
      final oldPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride =
          tv ? TargetPlatform.android : TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = oldPlatform);
      addTearDown(tester.view.reset);
      final dispatcher = tester.platformDispatcher;
      dispatcher.textScaleFactorTestValue = 1.25;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(dispatcher.clearTextScaleFactorTestValue);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);

      var size = tv ? const Size(1024, 576) : const Size(390, 844);
      var systemScale = 1.25;
      var profile = DeviceProfile(isTv: tv);
      tester.view.devicePixelRatio = _dpr;
      tester.view.physicalSize = size * _dpr;
      tester.view.viewPadding = const FakeViewPadding(
        left: 12, top: 48, right: 8, bottom: 32,
      );
      void updateInsets(double bottom) {
        tester.view.viewInsets = FakeViewPadding(bottom: bottom * _dpr);
        tester.view.padding = FakeViewPadding(
          left: 12, top: 48, right: 8,
          bottom: math.max(0.0, (_safePadding.bottom - bottom) * _dpr),
        );
      }
      updateInsets(0);

      final editor = TextEditingController();
      final focus = FocusNode(debugLabel: 'C62 real route editor');
      addTearDown(editor.dispose);
      addTearDown(focus.dispose);
      final notifications = NotificationService();
      addTearDown(notifications.dispose);
      final manager = DownloadManagerV2(
        store: InMemoryLogicalDownloadStoreV2(),
        gateway: _Gateway(),
        sourceResolver: StaticSourceResolverV2(),
      );
      addTearDown(manager.dispose);
      final route = _EditorPage(
        key: _page,
        editor: editor,
        focus: focus,
        label: tv ? 'Episode details' : 'تفاصيل الحلقة',
      );
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (_, _) => route),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(
            _Storage(tv ? 'en' : 'ar')
              ..settings[AppThemeStyleNotifier.storageKey] = 'dark',
          ),
          appRouterProvider.overrideWith((_) => router),
          animeWitcherAccountControllerProvider.overrideWith(_Session.new),
          deviceProfileProvider.overrideWith((_) async => profile),
          downloadManagerV2Provider.overrideWithValue(manager),
          notificationServiceProvider.overrideWithValue(notifications),
          updateControllerProvider.overrideWith(_Update.new),
          generalSettingsProvider.overrideWithBuild(
            (_, _) => const GeneralSettings(),
          ),
        ],
        child: const RepaintBoundary(key: _frame, child: MyApp()),
      ));
      await tester.pumpAndSettle();
      final page = find.byKey(_page);
      final field = find.byKey(_field);
      final composer = find.byKey(_composer);
      final toast = find.byType(M3FeedbackPill);
      final retryLabel = tv ? 'Retry' : 'إعادة المحاولة';
      final retry = find.widgetWithText(TextButton, retryLabel);
      final root = tester.state(find.byType(MyApp));
      final shell = tester.widget<MaterialApp>(find.byType(MaterialApp));
      final routeElement = tester.element(page);
      final overlay = tester.state(find.byType(M3ToastOverlay));
      final apple = tester.state(find.byType(ApplePersistentGlassHeaderOverlay));
      final scopeElement = tester.element(find.byType(InterfaceEffectsScope));
      final container = ProviderScope.containerOf(routeElement);
      final query = tv ? 'Fixture title' : 'عنوان تجريبي';
      await tester.enterText(field, query);
      await tester.pumpAndSettle();
      expect(editor.text, query);
      expect(focus.hasFocus, isTrue);
      final editing = editor.value;
      final wire = <Map<String, Object?>>[];
      var frameCount = 0;
      var retries = 0;

      Future<void> frames() async {
        await tester.pump(const Duration(milliseconds: 16));
        // The measured root toast clearance is published after layout.
        await tester.pump();
        await tester.pump();
      }

      List<Widget> configurations() => [
        tester.widget<ApplePersistentGlassHeaderOverlay>(
          find.byType(ApplePersistentGlassHeaderOverlay),
        ),
        tester.widget<InterfaceEffectsScope>(
          find.byType(InterfaceEffectsScope),
        ),
        tester.widget<M3ToastOverlay>(find.byType(M3ToastOverlay)),
      ];

      Future<void> sample(
        String phase,
        double bottom, {
        required bool toastVisible,
        required bool isTv,
        required bool raster,
        bool stableShell = true,
      }) async {
        expect(tester.state(find.byType(MyApp)), same(root));
        if (stableShell) {
          expect(tester.widget<MaterialApp>(find.byType(MaterialApp)), same(shell));
          expect(tester.element(page), same(routeElement));
        }
        expect(tester.state(find.byType(M3ToastOverlay)), same(overlay));
        expect(
          tester.state(find.byType(ApplePersistentGlassHeaderOverlay)),
          same(apple),
        );
        expect(
          tester.element(find.byType(InterfaceEffectsScope)),
          same(scopeElement),
        );
        expect(tester.widget<TextField>(field).controller, same(editor));
        expect(tester.widget<TextField>(field).focusNode, same(focus));
        expect(FocusManager.instance.primaryFocus, same(focus));
        expect(editor.value, editing);
        expect(field.hitTestable(), findsOneWidget);
        final context = tester.element(page);
        final media = context.getInheritedWidgetOfExactType<MediaQuery>()!.data;
        expect(media.size, size);
        expect(media.devicePixelRatio, isTv ? 1.0 : _dpr);
        expect(media.textScaler.scale(16), closeTo(
          16 * (isTv ? 1.0 : systemScale), 0.0001,
        ));
        expect(media.viewPadding, _safePadding);
        expect(media.padding, _safePadding.copyWith(
          bottom: math.max(0.0, _safePadding.bottom - bottom),
        ));
        expect(media.viewInsets, EdgeInsets.only(bottom: bottom));
        expect(Directionality.of(context), tv ? TextDirection.ltr : TextDirection.rtl);
        final composerBounds = tester.getRect(composer);
        expect(composerBounds.bottom, lessThanOrEqualTo(size.height - bottom + 0.1));
        Rect? toastBounds;
        if (toastVisible) {
          expect(toast.hitTestable(), findsOneWidget);
          expect(retry.hitTestable(), findsOneWidget);
          toastBounds = tester.getRect(toast);
          // Positive clearance: root overlay still measures the actual
          // keyboard and the pinned editor after Scaffold consumes insets.
          expect(toastBounds.bottom, lessThan(composerBounds.top));
          expect(notifications.toasts, hasLength(1));
        } else {
          expect(toast, findsNothing);
          expect(notifications.toasts, isEmpty);
        }
        wire.add({
          'phase': phase,
          'bottom': bottom,
          'size': [media.size.width, media.size.height],
          'dpr': media.devicePixelRatio,
          'scale': media.textScaler.scale(16),
          'padding': _edges(media.padding),
          'safe': _edges(media.viewPadding),
          'ime': _edges(media.viewInsets),
          'direction': Directionality.of(context).name,
          'text': editor.text,
          'selection': [
            editor.selection.baseOffset, editor.selection.extentOffset,
            editor.selection.affinity.name, editor.selection.isDirectional,
          ],
          'composing': [editor.value.composing.start, editor.value.composing.end],
          'focus': focus.hasFocus,
          'field': _rect(tester.getRect(field)),
          'composer': _rect(composerBounds),
          'toast': toastBounds == null ? null : _rect(toastBounds),
          'retries': retries,
          if (raster) 'frame': await _pixels(tester),
        });
        if (raster) frameCount++;
      }

      Future<void> ramp(String phase, {required bool toastVisible}) async {
        await sample('$phase-initial', 0,
          toastVisible: toastVisible, isTv: tv, raster: true,
        );
        final startRect = tester.getRect(composer);
        var previousWidgets = configurations();
        final replacements = List<int>.filled(previousWidgets.length, 0);
        final insets = <double>[
          for (var i = 1; i <= 15; i++) i * 18.0,
          for (var i = 14; i >= 0; i--) i * 18.0,
        ];
        var previousBottom = 0.0;
        // C62_ROOT_INSET_COUNT_BEGIN
        for (var i = 0; i < insets.length; i++) {
          final bottom = insets[i];
          expect(bottom, isNot(previousBottom));
          updateInsets(bottom);
          await frames();
          final currentWidgets = configurations();
          for (var index = 0; index < replacements.length; index++) {
            if (!identical(previousWidgets[index], currentWidgets[index])) {
              replacements[index]++;
            }
          }
          previousWidgets = currentWidgets;
          previousBottom = bottom;
          await sample(phase, bottom,
            toastVisible: toastVisible, isTv: tv,
            raster: i % 5 == 4,
          );
          if (i == 14) {
            expect(tester.getRect(composer).top,
              lessThan(startRect.top - 200),
            );
          }
        }
        // C62_ROOT_INSET_COUNT_END
        expect(tester.getRect(composer), startRect);
        expect(insets, hasLength(30));
        // The paired probe checks actual construction/configuration counts;
        // normal tests also exercise the complete behavior on either tree.
        debugPrintSynchronously(
          'C62_ROOT_CONFIGS $mode $phase ${insets.length} '
          '${replacements.join(" ")}',
        );
      }

      await ramp('empty', toastVisible: false);
      notifications.showToast(
        message: tv ? 'Could not load' : 'تعذر التحميل',
        type: ToastType.error,
        actionLabel: retryLabel,
        onAction: () => retries++,
        duration: const Duration(seconds: 60),
      );
      await tester.pump();
      await tester.pumpAndSettle();
      await ramp('visible', toastVisible: true);
      await tester.tap(retry.hitTestable());
      await tester.pumpAndSettle();
      expect(retries, 1);
      expect(notifications.toasts, isEmpty);
      expect(toast, findsNothing);
      focus.requestFocus();
      await tester.pumpAndSettle();

      // Positive resize/text-scale metrics. On true TV the existing density
      // override still copies the full latest MediaQuery, including padding.
      systemScale = 1.5;
      dispatcher.textScaleFactorTestValue = systemScale;
      size = Size(size.width + 40, size.height + 24);
      tester.view.physicalSize = size * _dpr;
      await frames();
      await sample('resize', 0,
        toastVisible: false, isTv: tv, raster: true,
      );

      // A TV profile can resolve or change later. This tests behavior, not
      // a claim that Flutter forgets a previously registered dependency.
      for (final nextTv in [!tv, tv]) {
        profile = DeviceProfile(isTv: nextTv);
        container.invalidate(deviceProfileProvider);
        await tester.pumpAndSettle();
        await sample('profile-$nextTv', 0,
          toastVisible: false, isTv: nextTv, raster: true, stableShell: false,
        );
      }

      expect(wire, hasLength(65));
      expect(frameCount, 17);
      expect(tester.takeException(), isNull);
      debugPrintSynchronously(
        'C62_ROOT_WIRE $mode ${wire.length} $frameCount '
        '${sha256.convert(utf8.encode(jsonEncode(wire)))}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
