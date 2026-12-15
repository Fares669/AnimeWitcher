import 'player_shortcuts.dart' show playbackSpeedLabel;

/// Fixed labels keep the common menu path free of per-chip formatting.
final _labels = <double, String>{
  0.25: '0.25x',
  0.5: '0.5x',
  0.75: '0.75x',
  1: '1x',
  1.25: '1.25x',
  1.5: '1.5x',
  1.75: '1.75x',
  2: '2x',
  2.25: '2.25x',
  2.5: '2.5x',
  2.75: '2.75x',
  3: '3x',
};

/// A slider value between presets still needs a selected option on mobile.
List<double> playerSettingsSpeedChoices({
  required double min,
  required double max,
  required double selected,
}) {
  final choices = [
    for (final rate in _labels.keys)
      if (rate >= min && rate <= max) rate,
  ];
  if (selected >= min && selected <= max && !_labels.containsKey(selected)) {
    final next = choices.indexWhere((rate) => rate > selected);
    choices.insert(next < 0 ? choices.length : next, selected);
  }
  return choices;
}

String playerSettingsSpeedLabel(double speed) =>
    _labels[speed] ?? playbackSpeedLabel(speed);
