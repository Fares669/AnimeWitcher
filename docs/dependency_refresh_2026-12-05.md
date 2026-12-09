# Stable dependency refresh (2026-12-05)

Branch baseline: perf/autoresearch-100 at 685a5e3a05bdccac24b01f24640b0b69a1a9605a. The Flutter lockfile is resolved as a unit with the pinned Flutter 3.50.1 / Dart 3.14.0 SDK; it is not assembled from independent lockfile edits. This is a dependency refresh, not a Flutter SDK upgrade or a renderer replacement.

## Compatibility decisions

- **iOS/macOS playback:** Media Kit Dart/video packages are current stable releases already. The current, checksum-pinned Media Kit Darwin frameworks (v0.7.3) contain libmpv 0.36.0; the framework release number is not the mpv version. Keep the matching mpv headers and existing Media Kit/Metal integration. Upstream mpv 0.42.0 is not a drop-in iOS XCFramework for this pipeline.
- **Android playback:** The checked Media Kit binary bundle is v1.1.11, with mpv source commit 78d43740f52db817d98bcf24fb30a76ab6fa13ff. Its tag is not the mpv version. An Android update needs a newer verified bundle across the supported ABIs and validation with the hardware decode/render path. The stable Windows binary is not usable on Android.
- **Linux playback:** libmpv remains provided by the system package manager; there is no one version across distributions.
- **Downloads:** Do not roll out the 9.7-series background_downloader native storage migration without verifying existing/resumable downloads and upgrade/rollback on both mobile platforms. The upstream migration can consume/delete legacy pending or resume maps. App-local Hive records are a separate store.
- **Pinned transitives:** Do not override Flutter's test_api/material_color_utilities pins, file_picker/share_plus cross_file bounds, or the Flutter AVIF protobuf bound just to choose a newer major. Use the complete lockfile for exact selected versions.
- **Unchanged vendored resources:** HLS.js 1.7.4 and the Readex Pro 1.205 fonts were checked against their current published sources. Keep the corresponding notices and app-specific integrations.

## Selected updates

- go_router 18.1.5 and go_router_builder 4.5.4.
- cached_network_image 4.1.1, flutter_svg 2.5.1, lucide_icons_flutter 4.0.5,
  octo_image 2.3.0, screen_brightness 2.1.12, talker_flutter 5.3.0,
  and window_manager 0.7.2, plus compatible transitive upgrades.
- background_downloader 9.6.8, with the continued-session, resumable-failure,
  and child-progress CocoaPods patches tested against the published archive.
- Rust sha2 0.11.3 for the optional Linux digest, preserving its v1 C ABI.
- Official Windows x64 libmpv 0.42.0 with a verified archive and bundle
  check. See [native dependency versions](native_dependency_versions.md).

The Apple preview is unsigned. It is not a production release or proof of
playback behavior on a physical iPhone.
