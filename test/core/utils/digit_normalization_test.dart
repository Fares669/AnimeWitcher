import 'package:animewitcher/core/utils/digit_normalization.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('changes only Arabic-Indic and Eastern Arabic-Indic digits', () {
    expect(
      normalizeLocalizedDigits('🎬 الحلقة ٠١٢٣٤٥٦٧٨٩ / ۰۱۲۳۴۵۶۷۸۹'),
      '🎬 الحلقة 0123456789 / 0123456789',
    );
    expect(normalizeLocalizedDigits('１２:٤٫۵'), '１２:4٫5');
    expect(normalizeLocalizedDigits('12'), '12');
    expect(normalizeLocalizedDigits(''), '');
  });
  test('preserves the UTF-16 units between adjacent localized digits', () {
    final value = String.fromCharCodes([
      0x0660, 0x06f9, 0xd83c, 0xdfac, 0x0669, 0x066a, 0x06ef, 0x06f0,
    ]);
    final expected = String.fromCharCodes([
      0x0030, 0x0039, 0xd83c, 0xdfac, 0x0039, 0x066a, 0x06ef, 0x0030,
    ]);
    expect(normalizeLocalizedDigits(value), expected);
  });
}
