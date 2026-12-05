# Native dependency versions

Native dependencies are not interchangeable with their Dart plugin versions.
The following applies to the dependency refresh against stable upstream versions
on December 5, 2026.

- **Windows x64:** Official upstream [mpv v0.42.0 LGPL release](https://github.com/mpv-player/mpv/releases/tag/v0.42.0).
  Preview and release CI use `scripts/windows_mpv.py` to check the archive and
  extract the exact `libmpv-2.dll` and LGPL text. CMake copies both into the
  bundle after plugin libraries; CI then checks the bundled files and opens the
  bundled library to confirm its version, client ABI, and render entrypoints.
  The source and build instructions for the binary are available from the
  linked upstream release. Keeping the DLL separate also leaves local
  substitution available through `ANIMEWITCHER_WINDOWS_MPV_DLL`. This replaces
  the CI dependency on a moving Shinchiro development snapshot; local builds
  without an override retain the package's fallback. The Flutter texture
  renderer still uses its existing libmpv render API instead of switching VO.
- **Android native playback:** The current pinned
  [media_kit v1.1.11 bundle](https://github.com/media-kit/libmpv-android-video-build/releases/tag/v1.1.11)
  is the latest compatible release of that bundle. Its
  [source pin](https://github.com/media-kit/libmpv-android-video-build/blob/v1.1.11/buildscripts/include/download-deps.sh)
  is mpv `78d43740f52db817d98bcf24fb30a76ab6fa13ff`, not mpv 0.42.0.
  It includes the media_kit JNI helper and the Java VM registration patch for
  hardware decoding. An arbitrary Android mpv APK, generic AAR or development
  fork is not a verified drop-in replacement; the four supported ABI archives
  and their original SHA-256 pins are unchanged.
- **Linux:** The release build uses the runner distribution's `libmpv-dev` and
  the app loads the runtime libmpv provided by the installation host (or a user
  override through `LIBMPV_LIBRARY_PATH`). Version and security maintenance
  therefore follow the distro. Do not copy a newer runner's library into the
  bundle: its glibc and multimedia dependencies may not exist on older
  supported hosts.

## Android build-tool pins

- The [Android Gradle Plugin 9.5.3](https://developer.android.com/build/releases/agp-9-5-0-release-notes)
  and [Gradle 9.9.3](https://docs.gradle.org/9.9.3/release-notes.html) updates
  remain in the existing minor lines. The wrapper verifies Gradle's published
  distribution checksum.
- AndroidX Media3 1.11.1, TVProvider 1.1.0, and desugar_jdk_libs 2.1.5 are
  already the highest stable entries in Google's Maven metadata.
- Kotlin remains 2.4.21: Kotlin 2.5.0 is stable, but this project's AGP 9.5 /
  Gradle 9.9 pair lies outside 2.5.0's
  [fully supported plugin matrix](https://kotlinlang.org/docs/gradle-configure-project.html).
  Do not assume compatibility on a project that still uses the external
  Kotlin Android plugin without an Android build.
