/// Legacy mpv inserts hook source *after* uniforms. Some GL compilers reject
/// #extension in that position, regardless of FP16 availability. Select
/// upstream's exact FP32 fallback. Fail closed if its source template changes.
String cunnyLegacyGlSource(String original) {
  const block =
      '#extension GL_EXT_shader_explicit_arithmetic_types_float16 : enable\n'
      '#ifdef GL_EXT_shader_explicit_arithmetic_types_float16\n'
      '#\tdefine V4 f16vec4\n#\tdefine M4 f16mat4\n#\tdefine F float16_t\n'
      '#else\n#\tdefine V4 vec4\n#\tdefine M4 mat4\n#\tdefine F float\n#endif';
  // The NVL exporter declares a 3-vector and a 3×4 matrix in its input
  // pass even when that checkpoint processes only luma. Keep those types
  // in the exact FP32 fallback without changing any coefficients.
  final rgbBlock = block
      .replaceFirst(
        '#else',
        '#\tdefine M3x4 f16mat3x4\n#\tdefine V3 f16vec3\n#else',
      )
      .replaceFirst(
        '#endif',
        '#\tdefine M3x4 mat3x4\n#\tdefine V3 vec3\n#endif',
      );
  final normalized = original.replaceAll('\r\n', '\n');
  final passes = RegExp(
    r'^//!COMPUTE ',
    multiLine: true,
  ).allMatches(normalized).length;
  final rgbInputs = rgbBlock.allMatches(normalized).length;
  final usesNvlExporter = RegExp(
    r'^//!DESC CuNNy-(?:veryfast|faster|fast|4x12|4x16)-NVL : in ',
    multiLine: true,
  ).hasMatch(normalized);
  if (passes < 1 ||
      rgbInputs !=
          (usesNvlExporter || normalized.contains('//!HOOK MAIN\n') ? 1 : 0) ||
      block.allMatches(normalized).length + rgbInputs != passes) {
    throw const FormatException('Unknown CuNNy hook format');
  }
  const fp32 = '#define V4 vec4\n#define M4 mat4\n#define F float';
  final result = normalized
      .replaceAll(rgbBlock, '$fp32\n#define M3x4 mat3x4\n#define V3 vec3')
      .replaceAll(block, fp32);
  if (result.contains('#extension')) {
    throw const FormatException('Unexpected GLSL extension directive');
  }
  return '// AnimeWitcher adaptation (2026-12-05): select upstream FP32 fallback.\n$result';
}
