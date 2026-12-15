# Android release signing

Published APKs use the same release signer starting with 1.6.8. The GitHub
Actions environment `android-release-signing` must only allow deployments
from the `main` branch. Set these **environment secrets**, not repository-wide
secrets, so untrusted preview branch builds do not receive the production key:

- `ANDROID_KEYSTORE_BASE64`: the Base64-encoded keystore file.
- `ANDROID_KEY_ALIAS`: the private-key entry alias.
- `ANDROID_STORE_PASSWORD` and `ANDROID_KEY_PASSWORD`: the keystore and entry
  passwords.

Set the repository Actions variable `ANDROID_RELEASE_CERT_SHA256` to the
signing certificate fingerprint (64 hexadecimal characters, no colons).
This fingerprint is public; the private key and passwords are not. Store
an encrypted recovery copy in owner-controlled storage and don't generate
a new key for each build. Do not commit the keystore or pass it over chat.

The release job fails if the key is missing or differs from the pinned
certificate. It verifies the actual APK signature, package and version before
upload; publication requires a successful Android upload. Preview/CI APKs
can still use disposable debug signing and are **not** release updates.

For a signed APK with no edits to an existing GitHub Release or to its other
platforms, run **Build & Release** on `main` with `android_artifact_only=true`.
This mode ignores the other switches and only uploads
`android-signed-universal-vX.Y.Z` as a workflow-run artifact. Review it before
replacing any draft attachment.
