# Vendored background_downloader 9.8.1

* Repository: https://github.com/781flyingdutchman/background_downloader
* Tag: V9.8.1, commit `8d87f1f99e8347d0b5e056d06477a6d97cb0169f`.
* Reference hosted archive SHA-256: `1e34af925059cc2a3135c57bd1d894f661ccf2084dac10cb353138f8ea09aa10`.
* The runtime source and license were exported from that Git commit: `git
  archive 8d87f1f99 LICENSE lib android ios pubspec.yaml`. The app uses it
  via a path dependency. This is not a newer package version.
* Keep the upstream license and third-party attribution; no toolchains,
  examples, binaries, or upstream workflows are vendored.
* The app retains the hosted package's native workers, retry/resume/cancel,
  and task persistence. Local changes add disposable early assembly in the
  existing desktop and Android multipart owners. Dart FFI uses the already
  pinned dependency for destination-volume size and native no-replace
  publication. iOS vendor source stays unchanged; the established CocoaPods
  patch hooks only edit a generated copy under `ios/.symlinks`. `UPSTREAM-IOS.sha256` records that frozen
  iOS source tree for the existing compatibility job.
