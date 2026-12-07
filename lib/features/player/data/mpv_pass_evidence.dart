/// Positively timed Classic pass evidence, never shader registration or an echo.
class MpvPassEvidence {
  MpvPassEvidence.forClassicShader(String description)
    : _exactClassicPass = 'user shader: $description (rgb)';

  final String _exactClassicPass;
  bool _sawClassicPass = false;
  bool _failed = false;
  bool get accepted => !_failed && _sawClassicPass;
  bool get failed => _failed;

  static final _timing = RegExp(r"^pass '([^']+)': last ([0-9]+)us ");
  void record({
    required String prefix,
    required int level,
    required String line,
  }) {
    if (prefix == 'overflow') {
      _failed = true;
      return;
    }
    if (!isRenderer(prefix)) return;
    if (level > 0 && level <= 20) {
      _failed = true;
      return;
    }
    if (level != 70 || !line.startsWith('pass ')) return;
    final match = _timing.firstMatch(line);
    if (match == null || int.tryParse(match[2]!) == 0) return;
    _sawClassicPass |= match[1] == _exactClassicPass;
  }

  static bool isRenderer(String prefix) =>
      prefix == 'libmpv_render' ||
      prefix.startsWith('libmpv_render/') ||
      prefix == 'vo/gpu' ||
      prefix.startsWith('vo/gpu/');
}
