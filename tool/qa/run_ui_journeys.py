#!/usr/bin/env python3
"""Run native Flutter widget journeys without installing test plugins in the app."""
from __future__ import annotations

import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def run(cmd: list[str], cwd: Path) -> None:
    print("+", *cmd, flush=True)
    subprocess.run(cmd, cwd=cwd, check=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list", action="store_true", help="List available test entry points")
    parser.add_argument("--scenario", help="Choose one scenario name from --list; default: all")
    parser.add_argument("--device", help="Flutter device ID, e.g. linux")
    parser.add_argument("--prepare-only", action="store_true", help="Generate the QA checkout but do not launch a device")
    parser.add_argument("--offline", action="store_true", help="Use only the existing Dart pub cache")
    parser.add_argument("--destination", type=Path, help="New directory outside the source checkout")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    suffix = "_test.dart.in"
    scenarios = sorted(p.name[:-len(suffix)] for p in (root / "integration_test").glob("*" + suffix))
    if args.list:
        print("\n".join(scenarios))
        return 0
    if not args.prepare_only and not args.device:
        parser.error("Pass --device <ID> or --prepare-only; use flutter devices to list devices.")
    if args.scenario and args.scenario not in scenarios:
        parser.error(f"Unknown scenario {args.scenario!r}; use --list.")
    flutter = shutil.which("flutter")
    dart = shutil.which("dart")
    if not flutter or not dart:
        parser.error("Use a Flutter SDK with flutter and its bundled dart on PATH.")
    if args.destination is None:
        checkout = Path(tempfile.mkdtemp(prefix="animewitcher-ui-qa-")) / "checkout"
    else:
        checkout = args.destination.expanduser().resolve()
        if checkout.exists() or checkout == root or root in checkout.parents:
            parser.error("--destination must be a NEW path outside the source checkout.")
    revision = subprocess.check_output(["git", "rev-parse", "--verify", "HEAD^{commit}"], cwd=root, text=True).strip()
    print(f"Testing committed snapshot {revision}; uncommitted changes are NOT copied.", flush=True)
    print(f"QA checkout: {checkout} (kept for review; the source checkout is not modified).", flush=True)
    run(["git", "worktree", "add", "--detach", str(checkout), revision], root)
    overlay = checkout / "tool" / "qa" / "integration-sdk.patch"
    run(["git", "apply", "--check", str(overlay)], checkout)
    run(["git", "apply", str(overlay)], checkout)
    generated: list[str] = []
    for template in sorted((checkout / "integration_test").glob("*" + suffix)):
        if args.scenario and template.name != args.scenario + suffix:
            continue
        target = template.with_suffix("")
        if target.exists():
            raise SystemExit(f"Unexpected existing generated target: {target}")
        target.write_bytes(template.read_bytes())
        generated.append(str(target.relative_to(checkout)))
    if not generated:
        raise SystemExit("No committed entry-point template matched. Commit the intended fixtures first.")
    cmd = [flutter, "pub", "get", "--enforce-lockfile"]
    if args.offline:
        cmd.append("--offline")
    run(cmd, checkout)
    run([flutter, "gen-l10n"], checkout)
    run([dart, "run", "build_runner", "build"], checkout)
    if not args.prepare_only:
        for target in generated:
            run([flutter, "test", "--no-pub", "-d", args.device, target,
                 "--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key"], checkout)
    print(f"Verified QA setup for {revision}: {', '.join(generated)}", flush=True)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
