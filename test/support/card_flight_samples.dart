// Matched *positions*, not fractions of the wall clock. For the selected
// critical response (1 + u) exp(-u) with u = omega * t (omega = 24.44954 rad/s on
// opening and 27.53178 rad/s on ordinary Back), opening and Back pass the same pose
// at different times. Samples rounded to the nearest microsecond differ by
// <0.01pt on a phone.
abstract final class FlightSamples {
  // 12.63% expanded: both the face and the page are present.
  static const openBlend = Duration(microseconds: 25084);
  static const backBlend = Duration(microseconds: 130533);

  // 50% expanded: the full-opacity destination is projected by itself.
  static const openHalf = Duration(microseconds: 68645);
  static const backHalf = Duration(microseconds: 60960);
}
