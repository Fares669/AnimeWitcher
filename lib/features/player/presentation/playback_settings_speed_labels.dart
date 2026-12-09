/// Fixed desktop/player-settings speeds and their existing display strings.
const playerSettingsSpeeds = <double>[0.5, 0.75, 1, 1.25, 1.5, 1.75, 2];

const _labels = <String>['0.5x', '0.75x', '1x', '1.25x', '1.5x', '1.75x', '2x'];

/// The selector only passes one of [playerSettingsSpeeds].
String playerSettingsSpeedLabel(double speed) =>
    _labels[(speed * 4).toInt() - 2];
