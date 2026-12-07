#!/usr/bin/env bash
# SDK compilation never requires a live GPU. On ordinary invocations absence
# of a Metal device returns 77. CI may request an explicitly reported skip.
set -euo pipefail
case "${1:-}" in
  ""|--allow-no-device) ;;
  *) echo "usage: $0 [--allow-no-device]" >&2; exit 2 ;;
esac
root="$(cd "$(dirname "$0")/.." && pwd)"
p="$root/native/anime4k_metal"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc "$p/CuNNyMetalModel.swift" "$p/CuNNyMetalModelTests.swift" -o "$tmp/model"
"$tmp/model" "$root/assets/cunny/metal"
xcrun swiftc "$p/Anime4KMetalLanczos.swift" "$p/Anime4KMetalLanczosTests.swift" -o "$tmp/lanczos"
"$tmp/lanczos"
sources=("$p/Anime4KMetalTelemetry.swift" "$p/Anime4KMetalLanczos.swift" "$p/CuNNyMetalModel.swift" "$p/CuNNyMetalKernels.swift"
         "$p/CuNNyMetalHybridTables.swift" "$p/CuNNyMetalHybrid.swift"
         "$p/CuNNyMetalRuntime.swift" "$p/CuNNyMetalAdmission.swift" "$p/CuNNyMetalBridge.swift"
         "$p/CuNNyMetalPreview.swift")
xcrun -sdk macosx swiftc "${sources[@]}" "$p/CuNNyMetalTests.swift" -o "$tmp/test"
"$tmp/test" --emit-msl "$tmp/cunny.metal"
"$tmp/lanczos" --emit-msl "$tmp/lanczos.metal"
for sdk in macosx iphoneos; do
  xcrun -sdk "$sdk" metal -DAW_ENABLE_LINES=1 -c "$tmp/cunny.metal" -o "$tmp/$sdk-adaptive.air"
  xcrun -sdk "$sdk" metal -c "$tmp/cunny.metal" -o "$tmp/$sdk.air"
  xcrun -sdk "$sdk" metal -c "$tmp/lanczos.metal" -o "$tmp/$sdk-resize.air"
done
xcrun -sdk macosx swiftc "${sources[@]}" "$p/CuNNyMetalPreviewTests.swift" -o "$tmp/preview"
# The shared comparison also exercises Anime4K's existing one-shot ABI with
# both its legacy sizing and the new bounded 2× output.
xcrun -sdk macosx swiftc "$p/Anime4KMetalShader.swift" \
  "$p/Anime4KMetalShaderTests.swift" -o "$tmp/anime4k-shader"
"$tmp/anime4k-shader"
xcrun -sdk macosx swiftc "$p/Anime4KMetalShader.swift" "$p/Anime4KMetalTelemetry.swift" \
  "$p/Anime4KMetalLanczos.swift" "$p/Anime4KMetalRuntime.swift" "$p/Anime4KMetalParityTests.swift" -o "$tmp/anime4k-parity"
xcrun -sdk macosx swiftc "$p/Anime4KMetalShader.swift" "$p/Anime4KMetalTelemetry.swift" \
  "$p/Anime4KMetalLanczos.swift" "$p/Anime4KMetalRuntime.swift" "$p/Anime4KMetalRuntimeTests.swift" -o "$tmp/anime4k-runtime"
xcrun -sdk macosx swiftc "$p/Anime4KMetalShader.swift" "$p/Anime4KMetalTelemetry.swift" \
  "$p/Anime4KMetalLanczos.swift" "$p/Anime4KMetalRuntime.swift" "$p/Anime4KMediaKitBridge.swift" \
  "$p/Anime4KMetalCAPI.swift" "$p/Anime4KMetalCAPITests.swift" -o "$tmp/anime4k-preview"
xcrun -sdk macosx swiftc "$p/Anime4KMetalShader.swift" "$p/Anime4KMetalTelemetry.swift" \
  "$p/Anime4KMetalLanczos.swift" "$p/Anime4KMetalRuntime.swift" "$p/Anime4KMediaKitBridge.swift" \
  "$p/Anime4KMediaKitBridgeTests.swift" -o "$tmp/anime4k-bridge"
if "$tmp/test" "$root/assets/cunny/metal" "$p/CuNNyMetalColorFixture.json" "$p/CuNNyMetalDSColorFixture.json" "$p/CuNNyMetalHybridFixture.json" "$p/CuNNyMetalAdaptiveHybridFixture.json"; then
  # Match the Flutter materializer: each NVL model sits beside the shipped
  # NVL-only witness, not the larger archived DS/SOFT parity fixture.
  mkdir "$tmp/packaged-nvl"
  cp "$root/assets/cunny/nvl/metal/goldens.json" "$root/assets/cunny/metal"/CuNNy2-*-NVL.cny "$tmp/packaged-nvl/"
  "$tmp/preview" "$root/assets/cunny/metal" "$tmp" "$tmp/packaged-nvl"
  unzip -q "$root/assets/anime4k-preview/Anime4K_v4.0.zip" 'Anime4K_*.glsl' -d "$tmp/anime4k-shaders"
  "$tmp/anime4k-preview" "$root/assets/images/anime4k_sample.jpg" "$tmp/anime4k-shaders"
  "$tmp/anime4k-runtime"
  "$tmp/anime4k-bridge"
  "$tmp/anime4k-parity" "$tmp/anime4k-shaders" "$p/Anime4KMetalParityFixture.json"
  "$tmp/anime4k-parity" "$tmp/anime4k-shaders" "$p/Anime4KMetalAdaptiveLinesFixture.json"
  # Identical synthetic frame sequence, scale and NVL weights, isolated
  # processes, both orders. NOT an iPhone, video decode or battery benchmark.
  python3 - "$tmp/synthetic.bgra" <<'PYBENCH'
import sys
with open(sys.argv[1], 'wb') as f:
    for frame in range(24):
        row = bytearray(320 * 4)
        for y in range(180):
            for x in range(320):
                i = x * 4
                row[i:i+4] = bytes(((x + frame) % 256, (y*3 + x//3) % 256,
                                    (40 + 140 * ((x//17 + y//13 + frame//2) % 2)) % 256, 255))
            f.write(row)
PYBENCH
  echo 'Synthetic Apple offscreen compute only: 320x180 → 480x270, 24 frames, 8 warmups, alternating NVL / Hybrid'
  AW_BENCH_PAIR=hybrid-nvl AW_BENCH_ORDER=ABBA bash "$root/scripts/bench_cunny_apple.sh" \
    "$tmp/synthetic.bgra" 320 180 480 270 bt.709 full "$root/assets/cunny/metal/CuNNy2-fast-NVL.cny" || {
      status=$?
      if [[ "$status" != 77 ]]; then exit "$status"; fi
      echo "::notice::Rendering passed; device did not expose Metal GPU timestamps."
    }
else
  status=$?
  if [[ "$status" == 77 && "${1:-}" == --allow-no-device ]]; then
    echo "::notice::Both SDK shader compilations and Swift binaries passed. No Metal device; GPU numerical execution and iPhone playback remain unverified."
    exit 0
  fi
  exit "$status"
fi
