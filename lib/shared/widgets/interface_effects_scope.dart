import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/interface_effects_provider.dart';

/// Keep the preferences above the Navigator without rebuilding the app or
/// its router when a switch changes. Standalone widgets retain the defaults.
class InterfaceEffectsScope extends ConsumerWidget {
  const InterfaceEffectsScope({super.key, required this.child});

  final Widget child;

  static bool blurEnabledOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_InterfaceEffects>()
          ?.blurEnabled ??
      true;

  // Touch-down happens before a route is requested. Keep idle source
  // eligibility in sync, without retaining its BuildContext in a render box.
  static bool watchCardFlightEnabled(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_InterfaceEffects>()
          ?.cardFlightEnabled ??
      true;

  // A flight reads its preference once at launch, so changing a setting
  // cannot retime an in-progress route or an interactive dismissal.
  static bool cardFlightEnabledOf(BuildContext context) =>
      context
          .getInheritedWidgetOfExactType<_InterfaceEffects>()
          ?.cardFlightEnabled ??
      true;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _InterfaceEffects(
    blurEnabled: ref.watch(interfaceBlurProvider),
    cardFlightEnabled: ref.watch(cardFlightAnimationsProvider),
    child: child,
  );
}

class _InterfaceEffects extends InheritedWidget {
  const _InterfaceEffects({
    required this.blurEnabled,
    required this.cardFlightEnabled,
    required super.child,
  });

  final bool blurEnabled;
  final bool cardFlightEnabled;

  @override
  bool updateShouldNotify(_InterfaceEffects oldWidget) =>
      blurEnabled != oldWidget.blurEnabled ||
      cardFlightEnabled != oldWidget.cardFlightEnabled;
}
