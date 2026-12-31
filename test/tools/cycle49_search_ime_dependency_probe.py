#!/usr/bin/env python3
"""Pair real SearchScreen work during Android-style IME inset animation.

The Linux Flutter host cannot satisfy dart:io Platform.isAndroid. Only that
existing predicate in ResponsiveContext.isTv is replaced temporarily with the
test's Android target override. Both variants run the same real widget,
MediaQuery inheritance, keyboard/focus, layout and raster checks. No
production platform test seam or simulated build counters is added.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/utils/responsive_breakpoints.dart"
TEST = ROOT / "test/features/search/presentation/search_ime_platform_dependency_work_test.dart"


def instrument(source: str, stock: bool) -> str:
    old = "MediaQuery.of(this).size.aspectRatio > 1.0"
    new = "MediaQuery.sizeOf(this).aspectRatio > 1.0"
    assert (old in source) == stock
    assert (new in source) != stock
    anchor = "(Platform.isAndroid &&\n"
    assert source.count(anchor) == 1
    return source.replace(
        anchor,
        "(defaultTargetPlatform == TargetPlatform.android &&\n",
        1,
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    variant = "stock" if args.stock else "candidate"
    original = SOURCE.read_text()
    try:
        SOURCE.write_text(instrument(original, args.stock))
        result = subprocess.run(
            ["flutter", "test", "--no-pub", "--reporter", "expanded",
             "--dart-define=C49_SIMULATED_ANDROID_HOST=true",
             str(TEST.relative_to(ROOT))],
            cwd=ROOT, capture_output=True, text=True, timeout=300,
        )
    finally:
        SOURCE.write_text(original)

    print(result.stdout, end="")
    print(result.stderr, end="")
    result.check_returncode()

    lines = result.stdout.splitlines()
    counts = [line for line in lines if line.startswith("C49_IME_WORK ")]
    traces = [line for line in lines if line.startswith("C49_IME_TRACE ")]
    flags = [line for line in lines if line.startswith("C49_TV_FLAGS ")]
    assert len(counts) == len(traces) == len(flags) == 1
    steps, roots, sections, cards, suggestions = map(int, counts[0].split()[1:])
    assert steps == 30 and all(x >= 0 for x in (roots, sections, cards, suggestions))
    if args.stock:
        assert roots >= 24, counts[0]

    rows = json.loads(traces[0].split(" ", 1)[1])
    expected_insets = [0, *range(20, 301, 20), *range(280, -1, -20)]
    assert [row["keyboard"] for row in rows] == expected_insets
    assert all(row["focus"] and row["resultCount"] == 30 for row in rows)
    frames = [row["frame"] for row in rows if "frame" in row]
    assert len(frames) == 7 and all(len(frame) == 64 for frame in frames)
    assert len(set(frames)) > 1
    tv_flags = json.loads(flags[0].split(" ", 1)[1])
    assert tv_flags == [False, False, False, True, True, False, True, False, False, True]

    stable = json.dumps(
        {"geometry": rows, "tv": tv_flags},
        ensure_ascii=False, separators=(",", ":"),
    ).encode()
    print(f"C49_IME_WIRE {len(rows)} {len(frames)} {hashlib.sha256(stable).hexdigest()}")
    print(f"C49_IME_COUNTS {variant} {steps} {roots} {sections} {cards} {suggestions}")


if __name__ == "__main__":
    main()
