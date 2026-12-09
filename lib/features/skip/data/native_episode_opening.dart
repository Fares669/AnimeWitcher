import '../../../core/extensions/providers/animewitcher_episode_intro.dart';
import 'skip_service.dart';

/// Integrate an opening for this exact native episode, without changing the
/// portable results we cache by MAL id. Never repair or clamp an unsafe seek.
List<SkipSegment> withNativeEpisodeOpening({
  required AnimeWitcherEpisodeIntro? intro,
  required int? fileDurationSec,
  required List<SkipSegment> fallback,
  List<double> chapterBoundaries = const [],
  List<SkipSegment> freshOpenings = const [],
  String verifiedUnit = const String.fromEnvironment(
    'ANIMEWITCHER_EPISODE_INTRO_UNIT',
  ),
}) {
  if (intro == null || fileDurationSec == null || fileDurationSec <= 0) {
    return fallback;
  }
  final openings = fallback.where((s) => s.type == SkipType.intro);
  final witnesses = freshOpenings.where((s) => s.type == SkipType.intro);
  bool near(double a, double b) => (a - b).abs() <= 1;
  final candidates = <SkipSegment>[];
  // There is no documented unit in the original APK. Treat these as
  // hypotheses, not a heuristic based on the size of a Firestore number.
  for (final unit in const ['seconds', 'milliseconds']) {
    if (verifiedUnit.isNotEmpty && verifiedUnit != unit) continue;
    final scale = unit == 'seconds' ? 1.0 : 1000.0;
    final start = intro.start / scale;
    final end = intro.end / scale;
    if (start < 0 ||
        end >= fileDurationSec ||
        !SkipSegment.isPlayableLength(end - start)) {
      continue;
    }

    double? earliestStart;
    double? latestEnd;
    var fileMatch = false;
    // A witness is any matching end after a matching start. Keep only the
    // earliest and latest candidates, even when chapter order is arbitrary.
    for (final boundary in chapterBoundaries) {
      if (near(start, boundary) &&
          (earliestStart == null || boundary < earliestStart)) {
        earliestStart = boundary;
      }
      if (near(end, boundary) && (latestEnd == null || boundary > latestEnd)) {
        latestEnd = boundary;
      }
      if (earliestStart != null &&
          latestEnd != null &&
          latestEnd > earliestStart) {
        fileMatch = true;
        break;
      }
    }
    bool agrees(SkipSegment s) =>
        near(start, s.startTime) && near(end, s.endTime);
    // A conflicting opening or a recap/ending inside this range can mean a
    // different edit on this server. Keep the original sources intact.
    if (openings.any((s) => !agrees(s)) ||
        witnesses.any((s) => !agrees(s)) ||
        [...fallback, ...freshOpenings].any(
          (s) =>
              s.type != SkipType.intro &&
              s.startTime < end &&
              s.endTime > start,
        )) {
      continue;
    }
    final witnessed = witnesses.any(agrees);
    if (verifiedUnit.isEmpty && !fileMatch && !witnessed) continue;
    final sameAutomaticSeek = witnesses.any(
      (s) => s.allowAutoSkip && s.startTime == start && s.endTime == end,
    );
    // A near match identifies the likely unit, but without file evidence
    // don't downgrade a working AniSkip auto-skip to a manual substitute.
    if (!fileMatch &&
        !sameAutomaticSeek &&
        openings.any((s) => s.allowAutoSkip)) {
      continue;
    }
    candidates.add(
      SkipSegment(
        type: SkipType.intro,
        startTime: start,
        endTime: end,
        // The native document identifies an episode, not a particular video
        // encoding. Do not automatically seek on its evidence alone.
        allowAutoSkip: fileMatch || sameAutomaticSeek,
      ),
    );
  }
  if (candidates.length != 1) return fallback;
  return [...fallback.where((s) => s.type != SkipType.intro), candidates.single]
    ..sort((a, b) => a.startTime.compareTo(b.startTime));
}
