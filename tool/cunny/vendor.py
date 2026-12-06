#!/usr/bin/env python3
"""Verify (default), or rebuild from exact Git blobs, the shipped CuNNy assets.

Does not download or edit Git history. Offline verification needs only the
standard library and does not execute upstream code or open a pickle. Supply
--upstream to additionally compare SOFT/DS originals and regenerate the NVL
GLSL using exact, digest-checked exporter and checkpoint Git blobs (NumPy
required only for this developer operation).
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

from models import pack_metal, parse_glsl
import nvl

ROOT = Path(__file__).resolve().parents[2]
REVISION = nvl.REVISION
# Only pinned published models. There is deliberately no veryfast-DS:
# the upstream revision has no such shader. Do not substitute SOFT weights.
MODELS = {
    "soft": ("veryfast", "faster", "fast", "4x12", "4x16"),
    "ds": ("faster", "fast", "2x12", "4x12", "4x16"),
}
MANIFEST = ROOT / "assets/cunny/models.json"


def git_blob(checkout, path):
    return subprocess.check_output(["git", "-C", str(checkout), "show", f"{REVISION}:{path}"])


def runtime_indexes(manifest: dict, all_goldens: dict):
    """Distribute NVL only; retain the full generated indexes for offline parity."""
    stems = {p.stem for p in nvl.PROFILES.values()}
    names = {p.source for p in nvl.PROFILES.values()} | {
        f"assets/cunny/metal/{stem}.cny" for stem in stems}
    golden_path = "assets/cunny/nvl/metal/goldens.json"
    golden = {k: all_goldens[k] for k in ("schema", "width", "height", "input", "rgbInput")}
    for k in ("expected", "rgbExpected", "rgbFractionalExpected"):
        golden[k] = {stem: data for stem, data in all_goldens[k].items() if stem in stems}
    if set(golden["expected"]) | set(golden["rgbExpected"]) != stems:
        raise ValueError("incomplete NVL witnesses")
    golden_text = json.dumps(golden, separators=(",", ":"), sort_keys=True) + "\n"
    runtime = dict(manifest, files={
        **{k: manifest["files"][k] for k in names},
        golden_path: hashlib.sha256(golden_text.encode()).hexdigest(),
    })
    return {
        golden_path: golden_text,
        "assets/cunny/nvl/models.json": json.dumps(runtime, indent=2, sort_keys=True) + "\n",
    }


def process(repo: Path | None, write: bool):
    if write and repo is None:
        raise ValueError("--write requires --upstream; refusing to bless local edits")
    digests = {}
    def check_file(relative, expected):
        path = ROOT / relative
        if write:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(expected)
        elif path.read_bytes() != expected:
            raise ValueError(f"{relative} differs from its source")
        digests[relative] = hashlib.sha256(expected).hexdigest()

    def original(src, dest):
        blob = git_blob(repo, src) if repo is not None else (ROOT / dest).read_bytes()
        check_file(dest, blob)
        return blob

    for family, models in MODELS.items():
        for model in models:
            base = f"CuNNy-{model}-{family.upper()}"
            raw = original(f"mpv/{family}/{base}.glsl",
                           f"assets/cunny/{family}/float/{base}.glsl")
            if b"version 3.0 of the License, or (at your option) any later version." not in raw:
                raise ValueError(f"unrecognized license: {base}")
            check_file(f"assets/cunny/metal/{base}.cny", pack_metal(parse_glsl(raw.decode())))
    for profile in nvl.PROFILES.values():
        raw = nvl.generate(repo, profile) if repo is not None else (ROOT / profile.source).read_bytes()
        if hashlib.sha256(raw).hexdigest() != profile.source_sha256:
            raise ValueError(f"{profile.stem} shader differs from the pinned export")
        if b"version 3.0 of the License, or (at your option) any later version." not in raw:
            raise ValueError(f"unrecognized license: {profile.stem}")
        check_file(profile.source, raw)
        check_file(f"assets/cunny/metal/{profile.stem}.cny", pack_metal(parse_glsl(raw.decode())))
    original("LICENSE", "assets/cunny/licenses/COPYING.LESSER")
    # Witness data are verified numerically in goldens.py; fingerprint for the runtime loader.
    golden_path = "assets/cunny/metal/goldens.json"
    digests[golden_path] = hashlib.sha256((ROOT / golden_path).read_bytes()).hexdigest()
    manifest = dict(schema=1, upstream="https://github.com/funnyplanter/CuNNy",
                    upstreamRevision=REVISION, license="LGPL-3.0-or-later", files=digests)
    encoded = json.dumps(manifest, indent=2, sort_keys=True) + "\n"
    if write:
        MANIFEST.write_text(encoded, encoding="utf-8")
    elif MANIFEST.read_text(encoding="utf-8") != encoded:
        raise ValueError("manifest differs from actual bytes; verify source or rebuild")
    for relative, expected in runtime_indexes(manifest, json.loads((ROOT / golden_path).read_text())).items():
        if write:
            dest = ROOT / relative
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(expected, encoding="utf-8")
        elif (ROOT / relative).read_bytes() != expected.encode():
            raise ValueError(f"{relative} differs from pinned NVL-only runtime indexes")
    return len(digests)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, help="clone containing the exact pinned commit")
    parser.add_argument("--write", action="store_true", help="restore only the listed files")
    args = parser.parse_args()
    try:
        count = process(args.upstream, args.write)
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
    print(f"{count} checked assets; CuNNy {REVISION}")
