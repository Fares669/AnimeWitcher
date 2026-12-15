#!/usr/bin/env python3
"""Stage Actions signing credentials and verify the actual Android release APK."""

import argparse
import base64
import binascii
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys


class SigningError(Exception):
    pass


def pinned_fingerprint():
    pin = os.environ.get("ANDROID_RELEASE_CERT_SHA256", "")
    if not re.fullmatch(r"[a-fA-F0-9]{64}", pin):
        raise SigningError("Set ANDROID_RELEASE_CERT_SHA256 to 64 hexadecimal characters.")
    return pin.lower()


def needed(name):
    value = os.environ.get(name)
    if not value:
        raise SigningError(f"Missing signing secret: {name}.")
    return value


def property_value(value):
    # Gradle reads java.util.Properties from a byte stream (ISO-8859-1).
    # Escaping the UTF-16 units also handles separators, spaces and newlines.
    utf16 = value.encode("utf-16-be")
    return "".join(
        "\\u" + utf16[i : i + 2].hex() for i in range(0, len(utf16), 2)
    )


def capture(command, failure):
    try:
        return subprocess.run(command, check=True, capture_output=True).stdout
    except (OSError, subprocess.CalledProcessError):
        # Do not echo tool diagnostics that may contain credential values.
        raise SigningError(failure) from None


def write_private(path, data):
    with open(path, "xb", opener=lambda name, flags: os.open(name, flags, 0o600)) as f:
        f.write(data)


def prepare():
    pin = pinned_fingerprint()
    encoded = needed("ANDROID_KEYSTORE_BASE64")
    alias = needed("ANDROID_KEY_ALIAS")
    store_password = needed("ANDROID_STORE_PASSWORD")
    key_password = needed("ANDROID_KEY_PASSWORD")
    try:
        data = base64.b64decode("".join(encoded.split()), validate=True)
    except (ValueError, binascii.Error):
        raise SigningError("Invalid base64 Android keystore.") from None
    if not data:
        raise SigningError("Android keystore is empty.")

    store = Path("android/app/release.jks")
    props = Path("android/key.properties")
    if os.path.lexists(store) or os.path.lexists(props):
        raise SigningError("Refusing to overwrite an existing Android signing file.")
    write_private(store, data)
    try:
        cert = capture(
            [
                "keytool", "-exportcert", "-keystore", str(store), "-alias", alias,
                "-storepass:env", "ANDROID_STORE_PASSWORD",
            ],
            "Cannot read the configured certificate from the Android keystore.",
        )
        if hashlib.sha256(cert).hexdigest() != pin:
            raise SigningError("Android keystore certificate does not match the pinned fingerprint.")
        values = {
            "storeFile": "release.jks",
            "storePassword": store_password,
            "keyPassword": key_password,
            "keyAlias": alias,
        }
        write_private(
            props,
            "".join(f"{key}={property_value(val)}\n" for key, val in values.items()).encode("ascii"),
        )
    except BaseException:
        store.unlink(missing_ok=True)
        raise


def sdk_tool(tool, directory):
    path = directory / tool
    if not path.is_file() or not os.access(path, os.X_OK):
        raise SigningError(f"Android build-tools executable missing: {tool}.")
    return str(path)


def sdk_build_tools(explicit):
    if explicit is not None:
        return explicit.resolve()
    sdk_home = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk_home:
        raise SigningError("Android SDK location is not configured.")
    parent = Path(sdk_home) / "build-tools"
    candidates = [
        path for path in parent.glob("*")
        if re.fullmatch(r"\d+(?:\.\d+)+", path.name)
        and all((path / tool).is_file() for tool in ("apksigner", "aapt"))
    ]
    if not candidates:
        raise SigningError("Android SDK build-tools (apksigner and aapt) are missing.")
    return max(candidates, key=lambda path: tuple(map(int, path.name.split("."))))


def verify(apk, build_tools):
    pin = pinned_fingerprint()
    if not apk.is_file() or apk.stat().st_size == 0:
        raise SigningError("Release APK is missing or empty.")
    signer = sdk_tool("apksigner", build_tools)
    aapt = sdk_tool("aapt", build_tools)
    signing = capture(
        [signer, "verify", "--verbose", "--print-certs", str(apk)],
        "Release APK signature verification failed.",
    ).decode()
    signer_count = re.findall(r"^Number of signers: (\d+)$", signing, re.MULTILINE)
    certs = re.findall(
        r"^Signer #(\d+) certificate SHA-256 digest: ([a-fA-F0-9]{64})$",
        signing, re.MULTILINE,
    )
    if signer_count != ["1"] or [(i, f.lower()) for i, f in certs] != [("1", pin)]:
        raise SigningError("Release APK does not have exactly the pinned signer.")
    if not re.search(r"^Verified using v2 scheme .*: true$", signing, re.MULTILINE):
        raise SigningError("Release APK must have an APK Signature Scheme v2 signature.")
    if re.search(r"^Signer #1 certificate DN: .*\bCN=Android Debug(?:,|$)", signing, re.MULTILINE):
        raise SigningError("Release APK uses an Android Debug certificate.")

    pubspec = Path("pubspec.yaml").read_text(encoding="utf-8")
    versions = re.findall(r"^version:\s+(\d+\.\d+\.\d+)\+([1-9]\d*)\s*$", pubspec, re.MULTILINE)
    if len(versions) != 1:
        raise SigningError("Expected one Android version name and code in pubspec.yaml.")
    expected_name, expected_code = versions[0]
    badging = capture(
        [aapt, "dump", "badging", str(apk)], "Cannot inspect the release APK manifest.",
    ).decode(errors="replace")
    metadata = re.findall(r"^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'", badging, re.MULTILINE)
    if metadata != [("com.animewitcher.app", expected_code, expected_name)]:
        raise SigningError("Release APK application ID, version name, or version code is incorrect.")
    print(f"Verified Android {expected_name}+{expected_code}, signer SHA-256 {pin}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("prepare")
    verify_args = commands.add_parser("verify")
    verify_args.add_argument("apk", type=Path)
    verify_args.add_argument("--android-build-tools", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "prepare":
            prepare()
        else:
            verify(args.apk, sdk_build_tools(args.android_build_tools))
    except SigningError as error:
        print(f"::error::{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
