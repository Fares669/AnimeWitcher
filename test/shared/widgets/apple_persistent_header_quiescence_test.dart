import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _quiescent = bool.fromEnvironment(
  'AW_RETIRED_HEADER_QUIESCENT',
  defaultValue: true,
);
const _channel = MethodChannel('com.animewitcher.app/persistent_glass_header');

// Count the actual widgets' callback scheduling/execution on the same
// binding as the real frame, not a stand-in controller or animation.
class _HeaderBinding extends AutomatedTestWidgetsFlutterBinding {
  int scopeQueued = 0;
  int scopeRan = 0;
  int overlayQueued = 0;
  int overlayRan = 0;

  @override
  void addPostFrameCallback(
    FrameCallback callback, {
    String debugLabel = 'callback',
  }) {
    final trace = StackTrace.current.toString();
    final scope = trace.contains('_ApplePersistentGlassHeaderScopeState.build');
    final overlay = trace.contains('_ApplePersistentGlassHeaderOverlayState.');
    if (scope) scopeQueued++;
    if (overlay) overlayQueued++;
    super.addPostFrameCallback((time) {
      if (scope) scopeRan++;
      if (overlay) overlayRan++;
      callback(time);
    }, debugLabel: debugLabel);
  }
}

void main() {
  final binding = _HeaderBinding();

  for (final platform in [TargetPlatform.iOS, TargetPlatform.linux]) {
    testWidgets('retired native header is idle on ${platform.name}', (t) async {
      expect(appleUsesPersistentLiquidGlassHeader, isFalse);
      final controller = applePersistentGlassHeaderController;
      expect(controller.value, isNull);
      final revision = ValueNotifier(0);
      addTearDown(revision.dispose);
      var actionCalls = 0;
      var sentinelCalls = 0;
      var nativeUpdates = 0;
      // The retired overlay should not take ownership of this native-message
      // handler at all when it does not render a native view.
      _channel.setMethodCallHandler((call) async {
        expect(call.method, 'fixture-probe');
        sentinelCalls++;
        return null;
      });
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
        call,
      ) async {
        nativeUpdates++;
        return null;
      });
      addTearDown(() {
        _channel.setMethodCallHandler(null);
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          _channel,
          null,
        );
      });
      Future<void> probe() async {
        await t.binding.defaultBinaryMessenger.handlePlatformMessage(
          _channel.name,
          _channel.codec.encodeMethodCall(const MethodCall('fixture-probe')),
          (_) {},
        );
      }

      var beforeOverlay = binding.overlayQueued;
      var beforeOverlayRan = binding.overlayRan;
      var beforeScope = binding.scopeQueued;
      var beforeScopeRan = binding.scopeRan;
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          builder: (_, child) => ApplePersistentGlassHeaderOverlay(child: child!),
          home: Scaffold(
            body: ValueListenableBuilder<int>(
              valueListenable: revision,
              builder: (_, value, _) => Column(
                children: [
                  for (var i = 0; i < 4; i++)
                    ApplePersistentGlassHeaderScope(
                      key: ValueKey(i),
                      onBack: () => actionCalls++,
                      child: TextButton(
                        onPressed: () => actionCalls++,
                        child: Text('Route $i: $value'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final startupOverlay = binding.overlayQueued - beforeOverlay;
      final startupScope = binding.scopeQueued - beforeScope;
      expect(startupOverlay, _quiescent ? 0 : 2);
      expect(binding.overlayRan - beforeOverlayRan, startupOverlay);
      expect(startupScope, _quiescent ? 0 : 4);
      expect(binding.scopeRan - beforeScopeRan, startupScope);
      await probe();
      expect(sentinelCalls, _quiescent ? 1 : 0);
      expect(controller.value, isNull);

      beforeScope = binding.scopeQueued;
      beforeScopeRan = binding.scopeRan;
      for (var i = 1; i <= 12; i++) {
        revision.value = i;
        await t.pump();
        expect(find.text('Route 0: $i'), findsOneWidget);
      }
      final repeatedScope = binding.scopeQueued - beforeScope;
      expect(repeatedScope, _quiescent ? 0 : 48);
      expect(binding.scopeRan - beforeScopeRan, repeatedScope);
      // Flutter-native route content and actions are unchanged.
      await t.tap(find.text('Route 0: 12'));
      await t.pumpAndSettle();
      expect(actionCalls, 1);
      expect(nativeUpdates, 0);
      expect(controller.value, isNull);

      // Public controller operations still work, but an inactive overlay
      // should not queue native-sync frames on those changes.
      final owner = Object();
      addTearDown(() => controller.hide(owner));
      beforeOverlay = binding.overlayQueued;
      beforeOverlayRan = binding.overlayRan;
      final config = ApplePersistentGlassHeaderConfig(owner: owner);
      controller.show(config);
      expect(controller.value, same(config));
      binding.scheduleFrame();
      await t.pump();
      controller.hide(owner);
      expect(controller.value, isNull);
      binding.scheduleFrame();
      await t.pump();
      final controllerOverlay = binding.overlayQueued - beforeOverlay;
      expect(controllerOverlay, _quiescent ? 0 : 2);
      expect(binding.overlayRan - beforeOverlayRan, controllerOverlay);

      // Keep the scope's ordinary owner teardown, even for an externally
      // registered item. Disposal must not clear an unrelated message handler.
      final scopeOwner = t.state(
        find.byType(ApplePersistentGlassHeaderScope).first,
      );
      addTearDown(() => controller.hide(scopeOwner));
      controller.show(ApplePersistentGlassHeaderConfig(owner: scopeOwner));
      expect(controller.value?.owner, same(scopeOwner));
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      expect(controller.value, isNull);
      await probe();
      expect(sentinelCalls, _quiescent ? 2 : 0);
      expect(nativeUpdates, 0);
      expect(t.takeException(), isNull);
      debugPrint(
        'RETIRED_HEADER_WORK ${platform.name} startup_overlay=$startupOverlay '
        'startup_scope=$startupScope repeat_scope=$repeatedScope '
        'controller_overlay=$controllerOverlay sentinel=$sentinelCalls',
      );
    });
  }
}
