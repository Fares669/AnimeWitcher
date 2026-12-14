// Matched *positions*, not fractions of the wall clock. For the selected
// critical response (1 + u) exp(-u) with u = 11.5 t / duration, the 300ms
// opening and 250ms Back pass the same pose at different times. Samples
// rounded to the nearest microsecond differ by <0.01pt on a phone.
abstract final class FlightSamples {
  // 12.63% expanded: both the face and the page are present.
  static const openBlend = Duration(milliseconds: 16);
  static const backBlend = Duration(microseconds: 78124);

  // 50% expanded: the full-opacity destination is projected by itself.
  static const openHalf = Duration(microseconds: 43783);
  static const backHalf = Duration(microseconds: 36486);
}
