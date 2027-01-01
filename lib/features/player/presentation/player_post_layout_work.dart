import 'package:flutter/widgets.dart';

/// Coalesce metrics and layout notifications into one read of the final
/// viewport. Unowned renderer work never needs a wakeup in the first place.
final class PlayerPostLayoutWork {
  PlayerPostLayoutWork({required this.enabled, required this.update});

  final bool Function() enabled;
  final VoidCallback update;
  bool _scheduled = false;

  void request() {
    if (_scheduled || !enabled()) return;
    _scheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _scheduled = false;
      if (enabled()) update();
    });
    binding.ensureVisualUpdate();
  }
}
