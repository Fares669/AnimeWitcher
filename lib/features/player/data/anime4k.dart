/// Anime4K shader pipelines for the mpv backend.
///
/// Anime4K is a set of GLSL shaders that restore and upscale anime in real
/// time on the GPU. mpv loads them through its `glsl-shaders` property, which
/// takes file paths — so the shaders themselves are files the viewer supplies,
/// downloaded once from https://github.com/bloc97/Anime4K (MIT). Nothing is
/// bundled with the app.
///
/// What this file does is decide *which* of those files to hand mpv, in what
/// order, for a chosen mode and quality — and to do it against the folder that
/// is actually there, so a partial download degrades instead of failing.
library;

/// The pipelines Anime4K documents, by what each is for.
enum Anime4kMode {
  /// Shaders off. mpv is told to clear the property.
  off,

  /// Restore then upscale. The general case for anime that has been through
  /// compression — most of what streams.
  a,

  /// A gentler restore, for sources that were downsampled rather than
  /// compressed hard, where mode A over-sharpens.
  b,

  /// Upscale with denoising and no restore pass, for material that is already
  /// clean.
  c,

  /// Mode A with a second restore after the upscale. Slower, for badly
  /// degraded sources.
  aa,

  /// Mode B doubled, the same way.
  bb,

  /// Mode C followed by a restore.
  ca,
}

/// The size of the convolutional network each shader uses.
///
/// Anime4K's own note: every step up roughly doubles the GPU time. S is meant
/// for phones and weak laptops, UL for a desktop card with headroom.
enum Anime4kQuality { s, m, l, vl, ul }

extension Anime4kQualitySuffix on Anime4kQuality {
  /// The suffix Anime4K puts on its filenames: `..._CNN_M.glsl`.
  String get suffix => switch (this) {
    Anime4kQuality.s => 'S',
    Anime4kQuality.m => 'M',
    Anime4kQuality.l => 'L',
    Anime4kQuality.vl => 'VL',
    Anime4kQuality.ul => 'UL',
  };

  static Anime4kQuality fromName(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      's' => Anime4kQuality.s,
      'l' => Anime4kQuality.l,
      'vl' => Anime4kQuality.vl,
      'ul' => Anime4kQuality.ul,
      _ => Anime4kQuality.m,
    };
  }
}

extension Anime4kModeName on Anime4kMode {
  /// How Anime4K labels the mode; kept in Latin because that is what its own
  /// documentation uses and what a viewer will be reading alongside this.
  String get label => switch (this) {
    Anime4kMode.off => 'Off',
    Anime4kMode.a => 'A',
    Anime4kMode.b => 'B',
    Anime4kMode.c => 'C',
    Anime4kMode.aa => 'A + A',
    Anime4kMode.bb => 'B + B',
    Anime4kMode.ca => 'C + A',
  };

  static Anime4kMode fromName(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'a' => Anime4kMode.a,
      'b' => Anime4kMode.b,
      'c' => Anime4kMode.c,
      'aa' => Anime4kMode.aa,
      'bb' => Anime4kMode.bb,
      'ca' => Anime4kMode.ca,
      _ => Anime4kMode.off,
    };
  }
}

/// Whether this device can be offered Anime4K at all.
///
/// Anime4K needs the native media_kit/libmpv renderer because mpv applies the
/// GLSL chain in its GPU video-output stage. Android, iOS, macOS, Windows and
/// Linux are eligible; the adaptive video_view backend is not because it has
/// no mpv GLSL stage.
bool anime4kAvailableOn({
  required bool isNativePlatform,
  required bool usingAdaptiveBackend,
}) {
  return isNativePlatform && !usingAdaptiveBackend;
}

/// Whether the active renderer can execute Anime4K GPU shaders.
///
/// mpv documents custom shaders for gpu, gpu-next and libmpv. Apple can also
/// use the native Metal compute backend. Keeping this check separate lets the
/// player reject fallback/software/no-shader outputs instead of accepting the
/// setting while drawing an unchanged picture.
bool anime4kGpuRendererSupportsShaders(String currentVo) {
  final vo = currentVo.trim().toLowerCase();
  return vo == 'gpu' ||
      vo == 'gpu-next' ||
      vo == 'libmpv' ||
      vo == 'metal';
}

/// Whether the feature is on, for a setting that may predate the flag.
///
/// The mode and the feature used to be one value, so "not off" was how being
/// switched on was recorded. An install from before the split has no flag to
/// read, and its mode is the only evidence of what the viewer chose — reading
/// a missing flag as false would silently turn Anime4K off for everyone
/// already using it.
bool anime4kEnabledFrom({required bool? stored, required Anime4kMode mode}) {
  return stored ?? (mode != Anime4kMode.off);
}

/// One shader in a pipeline, as a family plus whether it takes a size.
enum _Family {
  clampHighlights,
  restore,
  restoreSoft,
  upscale,
  upscaleDenoise,
  autoDownscalePreX2,
  autoDownscalePreX4,
}

String _fileName(_Family family, Anime4kQuality quality) {
  return switch (family) {
    _Family.clampHighlights => 'Anime4K_Clamp_Highlights.glsl',
    _Family.restore => 'Anime4K_Restore_CNN_${quality.suffix}.glsl',
    _Family.restoreSoft => 'Anime4K_Restore_CNN_Soft_${quality.suffix}.glsl',
    _Family.upscale => 'Anime4K_Upscale_CNN_x2_${quality.suffix}.glsl',
    _Family.upscaleDenoise =>
      'Anime4K_Upscale_Denoise_CNN_x2_${quality.suffix}.glsl',
    _Family.autoDownscalePreX2 => 'Anime4K_AutoDownscalePre_x2.glsl',
    _Family.autoDownscalePreX4 => 'Anime4K_AutoDownscalePre_x4.glsl',
  };
}

bool _isOptionalOptimization(_Family family) =>
    family == _Family.autoDownscalePreX2 ||
    family == _Family.autoDownscalePreX4;

bool _isCnnFamily(_Family family) {
  return family == _Family.restore ||
      family == _Family.restoreSoft ||
      family == _Family.upscale ||
      family == _Family.upscaleDenoise;
}

bool _isX2Upscale(_Family family) =>
    family == _Family.upscale || family == _Family.upscaleDenoise;

/// Once a frame has already gone through a 2x CNN upscale, later CNN passes
/// work on four times as many pixels. Drop two network tiers for those stages
/// to keep the later passes from dominating frame time, while S remains the
/// floor. The user's selected quality is still used for the expensive first
/// pass and is always a hard upper bound.
Anime4kQuality _lateStageQuality(Anime4kQuality requested) {
  final index = Anime4kQuality.values.indexOf(requested);
  final lateIndex = (index - 2).clamp(0, Anime4kQuality.values.length - 1);
  return Anime4kQuality.values[lateIndex];
}

/// The steps of each mode, as Anime4K's optimized shader ordering describes
/// them. The AutoDownscalePre passes sit before the final upscale so a frame
/// that is already large enough for the target display is reduced before
/// another expensive CNN stage runs.
///
/// Clamp_Highlights leads every pipeline; it is what keeps the restore passes
/// from ringing around bright edges.
List<_Family> _steps(Anime4kMode mode) {
  return switch (mode) {
    Anime4kMode.off => const <_Family>[],
    Anime4kMode.a => const <_Family>[
      _Family.clampHighlights,
      _Family.restore,
      _Family.upscale,
      _Family.autoDownscalePreX2,
      _Family.autoDownscalePreX4,
      _Family.upscale,
    ],
    Anime4kMode.b => const <_Family>[
      _Family.clampHighlights,
      _Family.restoreSoft,
      _Family.upscale,
      _Family.autoDownscalePreX2,
      _Family.autoDownscalePreX4,
      _Family.upscale,
    ],
    Anime4kMode.c => const <_Family>[
      _Family.clampHighlights,
      _Family.upscaleDenoise,
      _Family.autoDownscalePreX2,
      _Family.autoDownscalePreX4,
      _Family.upscale,
    ],
    Anime4kMode.aa => const <_Family>[
      _Family.clampHighlights,
      _Family.restore,
      _Family.upscale,
      _Family.restore,
      _Family.autoDownscalePreX2,
      _Family.autoDownscalePreX4,
      _Family.upscale,
    ],
    Anime4kMode.bb => const <_Family>[
      _Family.clampHighlights,
      _Family.restoreSoft,
      _Family.upscale,
      _Family.restoreSoft,
      _Family.autoDownscalePreX2,
      _Family.autoDownscalePreX4,
      _Family.upscale,
    ],
    Anime4kMode.ca => const <_Family>[
      _Family.clampHighlights,
      _Family.upscaleDenoise,
      _Family.restore,
      _Family.autoDownscalePreX2,
      _Family.autoDownscalePreX4,
      _Family.upscale,
    ],
  };
}

/// What a mode resolved to against a real folder.
class Anime4kChain {
  const Anime4kChain({
    required this.files,
    required this.missing,
    this.optionalMissing = const <String>[],
    this.secondaryRestore,
  });

  /// The filenames to hand mpv, in order. Empty when nothing usable was
  /// found, which the caller treats as "leave the shaders off".
  final List<String> files;

  /// Required steps that had no file in the folder at any size. Shown to the
  /// viewer so a half-finished download is visible rather than silently doing
  /// less useful work.
  final List<String> missing;

  /// Optional performance-only stages that were unavailable.
  ///
  /// A chain without AutoDownscale still produces a correct picture, so these
  /// do not make [isComplete] false. Keeping them separate lets diagnostics
  /// explain why a pipeline may be heavier without falsely calling it broken.
  final List<String> optionalMissing;

  /// Only the second selected Restore in A+A/B+B. The primary selection (and
  /// C+A's sole Restore) must not disappear when no enlargement is performed.
  final String? secondaryRestore;

  bool get isEmpty => files.isEmpty;
  bool get isComplete => missing.isEmpty && files.isNotEmpty;
}

/// Builds the shader chain for [mode] from the files actually present.
///
/// [available] is the filenames in the viewer's shader folder. CNN work before
/// the first successful 2x upscale uses [quality]. CNN work after that upscale
/// uses a smaller stage-aware ceiling because it runs over many more pixels.
/// Missing CNN files may fall downward only; they never exceed the viewer's
/// selected quality.
///
/// A file is never used twice: Anime4K states a shader may appear once in a
/// pipeline. At the S floor, a repeated pass is therefore skipped rather than
/// silently upgrading to a larger network.
Anime4kChain resolveAnime4kChain({
  required Anime4kMode mode,
  required Anime4kQuality quality,
  required Iterable<String> available,
}) {
  if (mode == Anime4kMode.off) {
    return const Anime4kChain(files: <String>[], missing: <String>[]);
  }
  return resolveAnime4kChainFromNames(
    mode: mode,
    quality: quality,
    present: normalizedAnime4kNames(available),
  );
}

/// Canonical shader inventory; an immutable manifest may retain this projection.
Set<String> normalizedAnime4kNames(Iterable<String> available) => available
    .map((name) => name.trim())
    .where((name) => name.isNotEmpty)
    .toSet();

/// Resolves against the normalized names associated with an immutable manifest.
Anime4kChain resolveAnime4kChainFromNames({
  required Anime4kMode mode,
  required Anime4kQuality quality,
  required Set<String> present,
}) {
  if (mode == Anime4kMode.off) {
    return const Anime4kChain(files: <String>[], missing: <String>[]);
  }
  final files = <String>[];
  final used = <String>{};
  final missing = <String>[];
  final optionalMissing = <String>[];
  var hasUpscaled = false;
  _Family? firstRestore;
  String? secondaryRestore;

  for (final family in _steps(mode)) {
    final stageQuality = hasUpscaled && _isCnnFamily(family)
        ? _lateStageQuality(quality)
        : quality;
    String? chosen;
    // Whether the folder holds a usable candidate for this stage separately
    // from whether that exact shader was already consumed. A repeated step at
    // the S floor can legitimately have no unused candidate; that is the
    // one-use rule working, not a missing download.
    var familyPresent = false;
    // Walk the enum's static values without a temporary list for each stage.
    for (var index = stageQuality.index; index >= 0; index--) {
      final name = _fileName(family, Anime4kQuality.values[index]);
      if (!present.contains(name)) continue;
      familyPresent = true;
      if (used.contains(name)) continue;
      chosen = name;
      break;
    }
    if (chosen == null) {
      if (!familyPresent) {
        final wanted = _fileName(family, stageQuality);
        final target = _isOptionalOptimization(family)
            ? optionalMissing
            : missing;
        if (!target.contains(wanted)) target.add(wanted);
      }
      continue;
    }
    used.add(chosen);
    files.add(chosen);
    if (_isX2Upscale(family)) hasUpscaled = true;
    if (family == _Family.restore || family == _Family.restoreSoft) {
      if (firstRestore == family) secondaryRestore = chosen;
      firstRestore ??= family;
    }
  }

  // Clamp_Highlights on its own does nothing worth a pipeline; it only makes
  // sense guarding a restore or upscale that is actually there.
  if (files.length == 1 &&
      files.first == _fileName(_Family.clampHighlights, quality)) {
    return Anime4kChain(
      files: const <String>[],
      missing: missing,
      optionalMissing: optionalMissing,
    );
  }

  return Anime4kChain(
    files: files,
    missing: missing,
    optionalMissing: optionalMissing,
    secondaryRestore: secondaryRestore,
  );
}

/// The character mpv splits its file-list options on.
///
/// From mpv's manual: "most path or file list options use `:` (Unix) or `;`
/// (Windows) as separator". The colon cannot be it on Windows, where every
/// absolute path carries a drive colon of its own.
String anime4kListSeparator({required bool onWindows}) => onWindows ? ';' : ':';

/// The value mpv's `glsl-shaders` property expects.
///
/// Only the separator itself is escaped — both characters are legal inside a
/// filename on their own platform. On Windows the drive colon is left exactly
/// as it is: escaping it produced `C\\:\\shaders\\...`, which is not a path any
/// system can open.
///
/// Getting this wrong does not fail loudly. mpv takes the string, finds
/// nothing it can load, and renders the picture untouched — which from the
/// sofa is indistinguishable from Anime4K simply not doing much.
String anime4kGlslShadersValue(
  Iterable<String> paths, {
  required bool onWindows,
}) {
  final separator = anime4kListSeparator(onWindows: onWindows);
  return paths
      .map((path) => path.replaceAll(separator, '\\$separator'))
      .join(separator);
}
