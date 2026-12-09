import 'package:animewitcher/core/domain/stream_source_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('unconfigured priorities use immutable built-in settings', () {
    final builtIn = normalizeStreamPriority(null, defaultStreamServerPriority);
    expect(builtIn, orderedEquals(defaultStreamServerPriority));
    expect(() => builtIn.add('other'), throwsUnsupportedError);
    expect(normalizeStreamPriority(null, ['Legacy', 'LEGACY', 'other']), [
      'Legacy',
      'other',
    ]);
    expect(
      normalizeStreamPriority([
        ' mf ',
        'MF',
        'PD',
      ], defaultStreamServerPriority),
      ['mf', 'PD', 'ST', 'SF', 'GF', 'KF'],
    );
  });
}
