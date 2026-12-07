/// Geometric scaling only; does not change texture filtering in learned layers.
/// Used by both live mpv and its isolated offscreen preview context.
const mpvLanczos3Options = <String, String>{
  'scale': 'lanczos',
  'dscale': 'lanczos',
  'cscale': 'lanczos',
  'scale-radius': '3',
  'dscale-radius': '3',
  'cscale-radius': '3',
  'scale-antiring': '0.7',
  'dscale-antiring': '0.7',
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

/// mpv stringifies floating-point options differently between versions.
bool mpvScalingOptionMatches(String expected, String actual) =>
    expected == actual ||
    (double.tryParse(expected) is double &&
        double.tryParse(expected) == double.tryParse(actual));
