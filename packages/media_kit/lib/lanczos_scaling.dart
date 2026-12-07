/// Image and chroma resampling; never changes filtering in learned layers.
/// Used unmodified for offscreen previews (software decode, no VideoToolbox).
const mpvLanczos3Options = <String, String>{
  'scale': 'lanczos',
  'dscale': 'lanczos',
  'cscale': 'lanczos',
  'scale-radius': '3',
  'dscale-radius': '3',
  'cscale-radius': '3',
  'scale-antiring': '0.7',
  // mpv's separable antiring uses the two center texels as bounds. For
  // minification they are narrower than the low-pass support, so clamping
  // reintroduces aliased detail. gpu-next already disables this combination.
  'dscale-antiring': '0',
  'cscale-antiring': '0.7',
  'correct-downscaling': 'yes',
  // Keep the neural layers and Clamp's saved neighborhood in the same,
  // encoded signal domain. These match the existing MediaKit color defaults;
  // no display transfer, tone map, or peak-luminance setting is changed.
  'linear-upscaling': 'no',
  'linear-downscaling': 'no',
  'sigmoid-upscaling': 'no',
};

/// mpv_render_sw uses zimg when available, otherwise libswscale. Some GPU-
/// only libmpv builds omit zimg options. Never fail GPU playback for these.
const mpvSoftwareLanczosOptions = <String, String>{
  'sws-scaler': 'lanczos',
  'zimg-scaler': 'lanczos',
  'zimg-scaler-chroma': 'lanczos',
};

/// Scaling policy for live playback, set once before attaching the video output.
/// The pinned iOS mpv 0.36.0 hardware mapper exposes NV12's Cb/Cr as GL
/// LUMINANCE_ALPHA: the raw sample is (Cb, Cb, Cb, Cr). Its non-bilinear
/// cscale pass reads the raw texture and discards alpha, reconstructing Cr
/// from Cb even with no shaders. The built-in bilinear chroma path instead
/// reads the correct .ra channels. Remove this exception only after testing
/// an updated mapper with independent Cb and Cr on an actual iOS device.
/// Luma/image geometry and software-renderer scaling still use Lanczos.
Map<String, String> mpvPlaybackScalingOptions({required bool legacyIosChroma}) {
  final options = {...mpvLanczos3Options, ...mpvSoftwareLanczosOptions};
  if (legacyIosChroma) options['cscale'] = 'bilinear';
  return options;
}

/// mpv stringifies floating-point options differently between versions.
bool mpvScalingOptionMatches(String expected, String actual) =>
    expected == actual ||
    (double.tryParse(expected) is double &&
        double.tryParse(expected) == double.tryParse(actual));
