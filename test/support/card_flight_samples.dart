// Matched *positions*, not fractions of the wall clock. For the selected
// critical response (1 + u) exp(-u) with u = omega * t (omega = 25 rad/s on
// opening and 28 rad/s on ordinary Back), opening and Back pass the same pose
// at different times. Samples rounded to the nearest microsecond differ by
// <0.01pt on a phone.
abstract final class FlightSamples {
  // 12.63% expanded: both the face and the page are present.
  static const openBlend = Duration(microseconds: 24533);
  static const backBlend = Duration(microseconds: 128346);

  // 50% expanded: the full-opacity destination is projected by itself.
  static const openHalf = Duration(microseconds: 67134);
  static const backHalf = Duration(microseconds: 59941);
}
