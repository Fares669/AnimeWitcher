import '../../utils/airing_time.dart';

/// A lightweight account-scoped cache value. All timestamps are absolute;
/// the countdown itself is always calculated from the current local clock.
typedef NativeUpcomingAiringRecord = ({
  int? unixTime,
  bool ecchi,
  bool denied,
  int observedAtMs,
  int expiresAtMs,
});

Map<String, Object?> encodeNativeUpcomingAiring(NativeUpcomingAiringRecord value) => {
  'unixTime': value.unixTime,
  'ecchi': value.ecchi,
  'denied': value.denied,
  'observedAtMs': value.observedAtMs,
  'expiresAtMs': value.expiresAtMs,
};

NativeUpcomingAiringRecord? decodeNativeUpcomingAiring(Object? raw) {
  if (raw is! Map) return null;
  final unix = raw['unixTime'];
  final observed = raw['observedAtMs'];
  final expiry = raw['expiresAtMs'];
  final denied = raw['denied'];
  final ecchi = raw['ecchi'];
  if (observed is! int || expiry is! int ||
      observed <= 0 || expiry < observed ||
      expiry - observed > const Duration(minutes: 20).inMilliseconds ||
      denied is! bool || ecchi is! bool ||
      (unix != null && (unix is! int || airingInstantFromUnixTime(unix) == null)) ||
      (denied && unix != null)) {
    return null;
  }
  return (
    unixTime: unix as int?,
    ecchi: ecchi,
    denied: denied,
    observedAtMs: observed,
    expiresAtMs: expiry,
  );
}

bool nativeUpcomingAiringIsFresh(NativeUpcomingAiringRecord value, DateTime now) {
  final millis = now.millisecondsSinceEpoch;
  return value.observedAtMs <= millis &&
      value.expiresAtMs > millis &&
      (value.unixTime == null ||
          airingInstantFromUnixTime(value.unixTime!)?.isAfter(now) == true);
}
