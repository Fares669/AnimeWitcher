#!/usr/bin/env python3
"""Paired real SettingsTile focus edges, full builds and exact render wire."""

import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/features/settings/presentation/widgets/settings_widgets.dart"
TEST = ROOT / "test/features/settings/presentation/settings_tile_focus_work_test.dart"


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


def instrument(source: str) -> str:
    source = exact(
        source,
        "    final request = ++_focusRequest;\n",
        "    final request = ++_focusRequest;\n"
        "    debugPrint('C56_SETTINGS_TILE_EDGE');\n",
    )
    return exact(
        source,
        "  Widget build(BuildContext context) {\n"
        "    // Current values normally align in trailing pills.",
        "  Widget build(BuildContext context) {\n"
        "    debugPrint('C56_SETTINGS_TILE_BUILD');\n"
        "    // Current values normally align in trailing pills.",
    )


def verify(output: str, stock: bool) -> None:
    work = {}
    wire = {}
    for line in output.splitlines():
        match = re.fullmatch(
            r"C56_SETTINGS_FOCUS_WORK tv=(true|false) reduced=(true|false)"
            r" roots=(\d+) edges=(\d+) tiles=(\d+) outlines=(\d+)",
            line,
        )
        if match:
            tv, reduced, roots, edges, tiles, outlines = match.groups()
            mode = (tv, reduced)
            assert mode not in work, mode
            measured = tuple(map(int, (roots, edges, tiles, outlines)))
            expected = (64, 64, 64, 64) if stock else (0, 64, 0, 64)
            assert measured == expected, (mode, measured, expected)
            work[mode] = measured
        match = re.fullmatch(
            r"C56_SETTINGS_FOCUS_WIRE tv=(true|false) reduced=(true|false)"
            r" frames=(\d+) geometry=(\d+) ([0-9a-f]{64})",
            line,
        )
        if match:
            tv, reduced, frames, geometry, digest = match.groups()
            mode = (tv, reduced)
            assert mode not in wire, mode
            assert int(frames) >= 35 and int(geometry) >= 125
            wire[mode] = (frames, geometry, digest)
    modes = [(tv, reduced) for tv in ("false", "true") for reduced in ("false", "true")]
    assert set(work) == set(wire) == set(modes), (work, wire)
    variant = "stock" if stock else "candidate"
    totals = tuple(sum(work[mode][i] for mode in modes) for i in range(4))
    print(f"C56_SETTINGS_FOCUS_TOTAL {variant} {' '.join(map(str, totals))}")
    for tv, reduced in modes:
        frames, geometry, digest = wire[(tv, reduced)]
        print(f"C56_SETTINGS_FOCUS_PAIRED_WIRE {tv} {reduced} {frames} {geometry} {digest}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    original = SOURCE.read_text()
    try:
        SOURCE.write_text(instrument(original))
        result = subprocess.run(
            [
                "flutter", "test", "--no-pub",
                "--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key",
                "--dart-define=SETTINGS_TILE_FOCUS_PROBE=true",
                f"--dart-define=SETTINGS_TILE_FOCUS_STOCK={'true' if args.stock else 'false'}",
                "--reporter", "expanded",
                str(TEST.relative_to(ROOT)),
            ],
            cwd=ROOT, capture_output=True, text=True, timeout=360,
        )
    finally:
        SOURCE.write_text(original)
    print(result.stdout, end="")
    print(result.stderr, end="")
    result.check_returncode()
    verify(result.stdout, args.stock)


if __name__ == "__main__":
    main()
