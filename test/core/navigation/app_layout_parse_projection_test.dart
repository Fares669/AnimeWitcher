import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'stored layout name round-trips with legacy padding and narrow fallback',
    () {
      for (final style in AppLayoutStyle.values) {
        final parsed = AppLayoutStyle.fromName('\uFEFF ${style.name}\u2029');
        expect(parsed, style);
        expect(
          effectiveAppLayout(stored: parsed, isDesktopPlatform: true),
          style,
        );
        expect(
          effectiveAppLayout(stored: parsed, isDesktopPlatform: false),
          AppLayoutStyle.dock,
        );
      }
      expect(AppLayoutStyle.fromName('TopBar'), isNull);
      expect(AppLayoutStyle.fromName(null), isNull);
    },
  );
}
