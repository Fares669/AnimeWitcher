#!/usr/bin/env bash
# Apple SDK + real Metal gate; does not silently pass a machine without a GPU.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
p="$root/native/anime4k_metal"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc "$p/CuNNyMetalModel.swift" "$p/CuNNyMetalModelTests.swift" -o "$tmp/model"
"$tmp/model" "$root/assets/cunny/metal"
sources=("$p/Anime4KMetalTelemetry.swift" "$p/CuNNyMetalModel.swift" "$p/CuNNyMetalKernels.swift"
         "$p/CuNNyMetalRuntime.swift" "$p/CuNNyMetalAdmission.swift" "$p/CuNNyMetalBridge.swift"
         "$p/CuNNyMetalPreview.swift")
xcrun -sdk macosx swiftc "${sources[@]}" "$p/CuNNyMetalTests.swift" -o "$tmp/test"
"$tmp/test" --emit-msl "$tmp/cunny.metal"
for sdk in macosx iphoneos; do
  xcrun -sdk "$sdk" metal -c "$tmp/cunny.metal" -o "$tmp/$sdk.air"
done
"$tmp/test" "$root/assets/cunny/metal" "$p/CuNNyMetalColorFixture.json" "$p/CuNNyMetalDSColorFixture.json"
xcrun -sdk macosx swiftc "${sources[@]}" "$p/CuNNyMetalPreviewTests.swift" -o "$tmp/preview"
"$tmp/preview" "$root/assets/cunny/metal" "$tmp"
