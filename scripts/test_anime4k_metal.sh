#!/usr/bin/env bash
# Portable math/translation tests plus the Classic Apple SDK and GPU suites.
# Native validation never turns the absence of an Apple GPU into a GPU pass.
set -euo pipefail
case "${1:-}" in
  ""|--allow-no-device|--portable-only) ;;
  *) echo "usage: $0 [--allow-no-device|--portable-only]" >&2; exit 2 ;;
esac
mode="${1:-}"
root="$(cd "$(dirname "$0")/.." && pwd)"
p="$root/native/anime4k_metal"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if [[ "$mode" == --portable-only ]]; then
  swift=("${AW_SWIFTC:-swiftc}")
else
  if ! command -v xcrun >/dev/null 2>&1; then
    echo "Apple SDK tools unavailable; use --portable-only for CPU validation" >&2
    exit 77
  fi
  swift=(xcrun -sdk macosx swiftc)
fi
swift+=(-module-cache-path "$tmp/modules")

"${swift[@]}" "$p/Anime4KMetalShader.swift" "$p/Anime4KMetalShaderTests.swift" -o "$tmp/shader"
"$tmp/shader"
"${swift[@]}" -parse-as-library "$p/Anime4KMetalPrecisionTests.swift" -o "$tmp/precision"
"$tmp/precision"
"${swift[@]}" "$p/Anime4KMetalTelemetry.swift" "$p/Anime4KMetalTelemetryTests.swift" -o "$tmp/telemetry"
"$tmp/telemetry"
"${swift[@]}" "$p/Anime4KMetalLanczos.swift" "$p/Anime4KMetalLanczosTests.swift" -o "$tmp/lanczos"
"$tmp/lanczos" --cpu-only

if [[ "$mode" == --portable-only ]]; then
  echo "Portable Anime4K tests passed; Apple SDK compilation and Metal execution not run"
  exit 0
fi

"$tmp/lanczos" --emit-msl "$tmp/lanczos.metal"
for sdk in macosx iphoneos; do
  xcrun -sdk "$sdk" metal -c "$tmp/lanczos.metal" -o "$tmp/$sdk-resize.air"
done
runtime_sources=("$p/Anime4KMetalShader.swift" "$p/Anime4KMetalTelemetry.swift"
                 "$p/Anime4KMetalLanczos.swift" "$p/Anime4KMetalRuntime.swift")

"${swift[@]}" "${runtime_sources[@]}" "$p/Anime4KMetalParityTests.swift" -o "$tmp/parity"
"${swift[@]}" "${runtime_sources[@]}" "$p/Anime4KMetalRuntimeTests.swift" -o "$tmp/runtime"
"${swift[@]}" "${runtime_sources[@]}" "$p/Anime4KMetalRuntimeTelemetryIntegrationTests.swift" -o "$tmp/runtime-telemetry"
"${swift[@]}" "${runtime_sources[@]}" "$p/Anime4KMediaKitBridge.swift" \
  "$p/Anime4KMetalCAPI.swift" "$p/Anime4KMetalCAPITests.swift" -o "$tmp/preview"
"${swift[@]}" "${runtime_sources[@]}" "$p/Anime4KMediaKitBridge.swift" \
  "$p/Anime4KMediaKitBridgeTests.swift" -o "$tmp/bridge"

cat > "$tmp/device.swift" <<'SWIFT'
import Darwin
import Metal
guard let device = MTLCreateSystemDefaultDevice() else { exit(77) }
print("Anime4K GPU test device: \(device.name)")
SWIFT
"${swift[@]}" "$tmp/device.swift" -o "$tmp/device"
if "$tmp/device"; then
  "$tmp/lanczos"
  unzip -q "$root/assets/anime4k-preview/Anime4K_v4.0.zip" 'Anime4K_*.glsl' -d "$tmp/shaders"
  "$tmp/preview" "$root/assets/images/anime4k_sample.jpg" "$tmp/shaders"
  "$tmp/runtime"
  "$tmp/runtime-telemetry"
  "$tmp/bridge"
  "$tmp/parity" "$tmp/shaders" "$p/Anime4KMetalParityFixture.json"
  "$tmp/parity" "$tmp/shaders" "$p/Anime4KMetalAdaptiveLinesFixture.json"
else
  status=$?
  if [[ "$status" == 77 && "$mode" == --allow-no-device ]]; then
    echo "::notice::Both SDK resize shader compilations and Classic Swift test binaries passed. No Metal device; GPU numerical execution and iPhone playback remain unverified."
    exit 0
  fi
  exit "$status"
fi
