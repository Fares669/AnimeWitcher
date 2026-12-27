#!/usr/bin/env bash
set -euo pipefail

# Build pinned libgopeed native artifacts for AnimeWitcher.
# Usage:
#   scripts/build_libgopeed.sh <target> [--output <path>]
#
# Targets:
#   android
#   ios
#   macos-arm64
#   macos-amd64
#   macos-universal
#   linux-amd64
#   linux-arm64
#
# Environment variables:
#   GOPEED_SRC_DIR              Reuse an existing Gopeed checkout instead of fetching.
#   GOPEED_CACHE_DIR            Managed checkout directory (default: build/gopeed-src).
#   GOPEED_ALLOW_COMMIT_MISMATCH=1  Skip strict HEAD == GOPEED_COMMIT check for GOPEED_SRC_DIR.
#   GOPEED_OUTPUT               Override output path (same as --output).
#   GO_BIN                      Path to go executable (defaults to go, or /usr/local/go/bin/go).
#   MACOSX_DEPLOYMENT_TARGET    macOS minimum version (default: 13.0, required by Go 1.27).
#   GOPEED_MACOS_ARM64_DYLIB    Prebuilt arm64 dylib input for macos-universal.
#   GOPEED_MACOS_AMD64_DYLIB    Prebuilt amd64 dylib input for macos-universal.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PIN_FILE="$REPO_ROOT/native/gopeed/PIN"

if [[ ! -f "$PIN_FILE" ]]; then
  echo "Missing pin file: $PIN_FILE" >&2
  exit 1
fi

# shellcheck disable=SC1090
source "$PIN_FILE"

usage() {
  sed -n '3,26p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
}

if [[ $# -lt 1 ]]; then
  usage
fi

TARGET="$1"
shift

OUTPUT_OVERRIDE="${GOPEED_OUTPUT:-}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output|-o)
      if [[ $# -lt 2 ]]; then
        echo "Missing argument for $1" >&2
        exit 1
      fi
      OUTPUT_OVERRIDE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage
      ;;
  esac
done

case "$TARGET" in
  android)
    DEFAULT_OUTPUT="$REPO_ROOT/android/app/libs/libgopeed.aar"
    ;;
  ios)
    DEFAULT_OUTPUT="$REPO_ROOT/ios/Frameworks/Libgopeed.xcframework"
    ;;
  macos-arm64|macos-amd64|macos-universal)
    DEFAULT_OUTPUT="$REPO_ROOT/macos/Frameworks/libgopeed.dylib"
    ;;
  linux-amd64|linux-arm64)
    DEFAULT_OUTPUT="$REPO_ROOT/linux/libgopeed.so"
    ;;
  *)
    echo "Unsupported target: $TARGET" >&2
    usage
    ;;
esac

OUTPUT_PATH="${OUTPUT_OVERRIDE:-$DEFAULT_OUTPUT}"
mkdir -p "$(dirname "$OUTPUT_PATH")"
OUTPUT_PATH="$(cd "$(dirname "$OUTPUT_PATH")" && pwd)/$(basename "$OUTPUT_PATH")"

if [[ -n "${GO_BIN:-}" ]]; then
  GO_CMD="$GO_BIN"
elif command -v go >/dev/null 2>&1; then
  GO_CMD="$(command -v go)"
elif [[ -x /usr/local/go/bin/go ]]; then
  GO_CMD="/usr/local/go/bin/go"
else
  echo "Go toolchain not found (expected Go ${GO_VERSION}). Install Go or set GO_BIN." >&2
  exit 1
fi

GO_BIN_DIR="$(dirname "$GO_CMD")"
GOPATH_DIR="$("$GO_CMD" env GOPATH)"
export PATH="$GO_BIN_DIR:$GOPATH_DIR/bin:$PATH"

echo "Using Go: $("$GO_CMD" version)"

USER_PROVIDED_SRC=0
if [[ -n "${GOPEED_SRC_DIR:-}" ]]; then
  SRC_DIR="$GOPEED_SRC_DIR"
  USER_PROVIDED_SRC=1
  if [[ ! -d "$SRC_DIR" ]]; then
    echo "GOPEED_SRC_DIR does not exist: $SRC_DIR" >&2
    exit 1
  fi
  if [[ -d "$SRC_DIR/.git" ]]; then
    ACTUAL_COMMIT="$(git -C "$SRC_DIR" rev-parse HEAD)"
    if [[ "$ACTUAL_COMMIT" != "$GOPEED_COMMIT" ]]; then
      if [[ "${GOPEED_ALLOW_COMMIT_MISMATCH:-0}" == "1" ]]; then
        echo "WARN: GOPEED_SRC_DIR commit ($ACTUAL_COMMIT) differs from pinned ($GOPEED_COMMIT)." >&2
      else
        echo "GOPEED_SRC_DIR commit ($ACTUAL_COMMIT) does not match pinned ($GOPEED_COMMIT)." >&2
        echo "Set GOPEED_ALLOW_COMMIT_MISMATCH=1 to override." >&2
        exit 1
      fi
    fi
  else
    echo "WARN: GOPEED_SRC_DIR ($SRC_DIR) is not a git repo; skipping commit verification." >&2
  fi
  echo "Reusing Gopeed source directory: $SRC_DIR"
else
  SRC_DIR="${GOPEED_CACHE_DIR:-$REPO_ROOT/build/gopeed-src}"
  NEED_FETCH=1
  if [[ -d "$SRC_DIR/.git" ]]; then
    CURRENT_COMMIT="$(git -C "$SRC_DIR" rev-parse HEAD 2>/dev/null || true)"
    if [[ "$CURRENT_COMMIT" == "$GOPEED_COMMIT" ]]; then
      NEED_FETCH=0
      echo "Using cached Gopeed checkout at $GOPEED_COMMIT: $SRC_DIR"
    fi
  fi

  if [[ "$NEED_FETCH" == "1" ]]; then
    echo "Fetching $GOPEED_REPO at $GOPEED_COMMIT into $SRC_DIR"
    mkdir -p "$SRC_DIR"
    if [[ ! -d "$SRC_DIR/.git" ]]; then
      git init -q "$SRC_DIR"
    fi
    if git -C "$SRC_DIR" remote get-url origin >/dev/null 2>&1; then
      git -C "$SRC_DIR" remote set-url origin "$GOPEED_REPO"
    else
      git -C "$SRC_DIR" remote add origin "$GOPEED_REPO"
    fi
    git -C "$SRC_DIR" fetch --depth 1 origin "$GOPEED_COMMIT"
    git -C "$SRC_DIR" checkout -q --detach FETCH_HEAD
  fi
fi

SLIM_DIR="$REPO_ROOT/native/gopeed/slim"
SLIM_UPSTREAM_PACKAGES=(
  pkg/base
  pkg/util
  pkg/protocol/http
  internal/controller
  internal/fetcher
  internal/githubmirror
  internal/httpclient
  internal/logger
  internal/production
  internal/tempfiles
  internal/protocol/http
  internal/protocol/hls
)

# Assemble a slim HTTP+HLS-only Go module from the pinned upstream checkout
# overlaid with native/gopeed/slim/ (omits BT, ed2k, FTP, extensions, goja,
# wazero, go-git, archives, ffmpreg, MCP, REST server, and webview_go).
BUILD_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$BUILD_DIR"
}
trap cleanup EXIT

if [[ ! -d "$SLIM_DIR" ]]; then
  echo "Missing slim overlay directory: $SLIM_DIR" >&2
  exit 1
fi

echo "Assembling slim Gopeed workspace (HTTP + HLS only) in $BUILD_DIR"
for pkg in "${SLIM_UPSTREAM_PACKAGES[@]}"; do
  mkdir -p "$BUILD_DIR/$(dirname "$pkg")"
  cp -a "$SRC_DIR/$pkg" "$BUILD_DIR/$pkg"
  find "$BUILD_DIR/$pkg" -type f -name '*_test.go' -delete
done
cp -a "$SLIM_DIR/." "$BUILD_DIR/"

# Use the slim workspace for all subsequent Go / gomobile commands.
SRC_DIR="$BUILD_DIR"

VERSION_LDFLAG="-X github.com/GopeedLab/gopeed/pkg/base.Version=${GOPEED_VERSION}"

ensure_gomobile() {
  if ! command -v gomobile >/dev/null 2>&1; then
    echo "Installing gomobile..."
    "$GO_CMD" install golang.org/x/mobile/cmd/gomobile@latest
  fi
  if ! grep -q 'golang.org/x/mobile' "$SRC_DIR/go.mod"; then
    (cd "$SRC_DIR" && "$GO_CMD" get golang.org/x/mobile/bind)
  fi
  gomobile init
}

build_macos_slice() {
  local goarch="$1"
  local clang_arch="$2"
  local out_file="$3"
  local min_os="${MACOSX_DEPLOYMENT_TARGET:-13.0}"

  mkdir -p "$(dirname "$out_file")"
  (
    cd "$SRC_DIR"
    MACOSX_DEPLOYMENT_TARGET="$min_os" \
    CGO_ENABLED=1 \
    GOOS=darwin \
    GOARCH="$goarch" \
    CC="clang -arch ${clang_arch}" \
    CXX="clang++ -arch ${clang_arch}" \
    CGO_CFLAGS="-O2 -g -arch ${clang_arch} -mmacosx-version-min=${min_os}" \
    CGO_CXXFLAGS="-O2 -g -arch ${clang_arch} -mmacosx-version-min=${min_os}" \
    CGO_LDFLAGS="-arch ${clang_arch} -mmacosx-version-min=${min_os}" \
    "$GO_CMD" build \
      -tags nosqlite \
      -ldflags="-w -s ${VERSION_LDFLAG}" \
      -buildmode=c-shared \
      -o "$out_file" \
      github.com/GopeedLab/gopeed/bind/desktop
  )
}

echo "Building libgopeed ($TARGET) -> $OUTPUT_PATH"

case "$TARGET" in
  android)
    ensure_gomobile
    rm -f "$OUTPUT_PATH" "${OUTPUT_PATH%.aar}-sources.jar"
    # Explicit 16 KB page-size alignment for arm64/x86_64 Android devices when
    # linking with NDK versions older than r28.
    (
      cd "$SRC_DIR"
      gomobile bind \
        -tags nosqlite \
        -ldflags="-w -s -checklinkname=0 -extldflags=-Wl,-z,max-page-size=16384 ${VERSION_LDFLAG}" \
        -o "$OUTPUT_PATH" \
        -target=android \
        -androidapi 21 \
        -javapkg=com.gopeed \
        github.com/GopeedLab/gopeed/bind/mobile
    )
    ;;

  ios)
    ensure_gomobile
    rm -rf "$OUTPUT_PATH"
    (
      cd "$SRC_DIR"
      gomobile bind \
        -tags nosqlite \
        -ldflags="-w -s ${VERSION_LDFLAG}" \
        -o "$OUTPUT_PATH" \
        -target=ios \
        github.com/GopeedLab/gopeed/bind/mobile
    )
    ;;

  macos-arm64)
    build_macos_slice arm64 arm64 "$OUTPUT_PATH"
    ;;

  macos-amd64)
    build_macos_slice amd64 x86_64 "$OUTPUT_PATH"
    ;;

  macos-universal)
    TEMP_DIR="$(mktemp -d)"
    cleanup() {
      rm -rf "$BUILD_DIR" "$TEMP_DIR"
    }
    ARM64_DYLIB="${GOPEED_MACOS_ARM64_DYLIB:-}"
    AMD64_DYLIB="${GOPEED_MACOS_AMD64_DYLIB:-}"
    if [[ -z "$ARM64_DYLIB" ]]; then
      ARM64_DYLIB="$TEMP_DIR/libgopeed.arm64.dylib"
      build_macos_slice arm64 arm64 "$ARM64_DYLIB"
    fi
    if [[ -z "$AMD64_DYLIB" ]]; then
      AMD64_DYLIB="$TEMP_DIR/libgopeed.amd64.dylib"
      build_macos_slice amd64 x86_64 "$AMD64_DYLIB"
    fi
    lipo -create -output "$OUTPUT_PATH" "$ARM64_DYLIB" "$AMD64_DYLIB"
    if [[ -f "${ARM64_DYLIB%.dylib}.h" ]]; then
      cp "${ARM64_DYLIB%.dylib}.h" "${OUTPUT_PATH%.dylib}.h"
    fi
    ;;

  linux-amd64)
    (
      cd "$SRC_DIR"
      CGO_ENABLED=1 \
      GOOS=linux \
      GOARCH=amd64 \
      "$GO_CMD" build \
        -tags nosqlite \
        -ldflags="-w -s ${VERSION_LDFLAG}" \
        -buildmode=c-shared \
        -o "$OUTPUT_PATH" \
        github.com/GopeedLab/gopeed/bind/desktop
    )
    ;;

  linux-arm64)
    (
      cd "$SRC_DIR"
      CGO_ENABLED=1 \
      GOOS=linux \
      GOARCH=arm64 \
      "$GO_CMD" build \
        -tags nosqlite \
        -ldflags="-w -s ${VERSION_LDFLAG}" \
        -buildmode=c-shared \
        -o "$OUTPUT_PATH" \
        github.com/GopeedLab/gopeed/bind/desktop
    )
    ;;
esac

if [[ ! -e "$OUTPUT_PATH" ]]; then
  echo "Expected output was not created: $OUTPUT_PATH" >&2
  exit 1
fi

echo "Built $OUTPUT_PATH ($(du -sh "$OUTPUT_PATH" | cut -f1))"
