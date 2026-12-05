#!/usr/bin/env bash
set -euo pipefail

readonly repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly version="v0.36.0"
readonly checksum="29abc44f8ebee013bb2f9fe14d80b30db19b534c679056e4851ceadf5a5e8bf6"
temp_dir="$(mktemp -d)"
trap 'rm -rf "$temp_dir"' EXIT

export PUB_CACHE="$temp_dir/pub cache"
readonly package="$PUB_CACHE/hosted/pub.dev/media_kit_video-2.0.1"
readonly makefile="$package/common/darwin/Makefile"
mkdir -p "$(dirname "$makefile")"

prepare() {
  bash "$repo_root/scripts/prepare_media_kit_ios_headers.sh"
}

# Verify offline preparation, and then retry without a fresh pub cache.
printf 'all:\n\t@exit 99\nMPV_HEADERS_VERSION=%s\nMPV_HEADERS_SHA256SUM=%s\n' \
  "$version" "$checksum" > "$makefile"
prepare
cp "$makefile" "$temp_dir/first-makefile"
prepare
cmp "$makefile" "$temp_dir/first-makefile"

# Simulate older app builds which replaced the Makefile without the pins.
sed -n '/^all:/,$p' "$makefile" > "$temp_dir/legacy"
cp "$temp_dir/legacy" "$makefile"
rm "$package/ios/Headers/mpv/render.h"
prepare
cmp "$makefile" "$temp_dir/first-makefile"
for header in client.h render.h render_gl.h stream_cb.h; do
  cmp "$package/ios/Headers/mpv/$header" "$repo_root/third_party/mpv/$version/$header"
done

# Fail closed on a different upstream version or archive digest.
for bad_pin in "$version-other $checksum" "$version bad-checksum"; do
  read -r bad_version bad_checksum <<< "$bad_pin"
  printf 'MPV_HEADERS_VERSION=%s\nMPV_HEADERS_SHA256SUM=%s\n' \
    "$bad_version" "$bad_checksum" > "$makefile"
  cp "$makefile" "$temp_dir/mismatch"
  if prepare >"$temp_dir/rejected" 2>&1; then
    echo "Expected the mismatched mpv pin to fail." >&2
    exit 1
  fi
  cmp "$makefile" "$temp_dir/mismatch"
  grep -Fq 'media_kit ios header preparation failed:' "$temp_dir/rejected"
done

echo 'MediaKitIOSHeadersTests: PASS'
