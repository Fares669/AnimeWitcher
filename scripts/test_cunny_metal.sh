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
sources=("$p/Anime4KMetalTelemetry.swift" "$p/CuNNyMetalModel.swift" "$p/CuNNyMetalKernels.swift"
         "$p/CuNNyMetalRuntime.swift" "$p/CuNNyMetalAdmission.swift" "$p/CuNNyMetalBridge.swift"
         "$p/CuNNyMetalPreview.swift")
xcrun -sdk macosx swiftc "${sources[@]}" "$p/CuNNyMetalTests.swift" -o "$tmp/test"
"$tmp/test" --emit-msl "$tmp/cunny.metal"
for sdk in macosx iphoneos; do
  xcrun -sdk "$sdk" metal -c "$tmp/cunny.metal" -o "$tmp/$sdk.air"
done
xcrun -sdk macosx swiftc "${sources[@]}" "$p/CuNNyMetalPreviewTests.swift" -o "$tmp/preview"
# The shared comparison also exercises Anime4K's existing one-shot ABI with
# both its legacy sizing and the new bounded 2× output.
xcrun -sdk macosx swiftc "$p/Anime4KMetalShader.swift" "$p/Anime4KMetalTelemetry.swift" \
  "$p/Anime4KMetalRuntime.swift" "$p/Anime4KMediaKitBridge.swift" \
  "$p/Anime4KMetalCAPI.swift" "$p/Anime4KMetalCAPITests.swift" -o "$tmp/anime4k-preview"
if "$tmp/test" "$root/assets/cunny/metal" "$p/CuNNyMetalColorFixture.json" "$p/CuNNyMetalDSColorFixture.json"; then
  "$tmp/preview" "$root/assets/cunny/metal" "$tmp"
  "$tmp/anime4k-preview"
else
  status=$?
  if [[ "$status" == 77 && "${1:-}" == --allow-no-device ]]; then
    echo "::notice::Both SDK shader compilations and Swift binaries passed. No Metal device; GPU numerical execution and iPhone playback remain unverified."
    exit 0
  fi
  exit "$status"
fi
