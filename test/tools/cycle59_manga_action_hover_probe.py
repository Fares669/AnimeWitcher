#!/usr/bin/env python3
"""Paired actual chapter action hover edges, builds, and rendered trace."""

import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/features/details/presentation/widgets/episode_action_chip.dart"
TEST = ROOT / "test/features/manga/presentation/manga_chapter_action_hover_work_test.dart"


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


def instrument(source: str, stock: bool) -> str:
    source = exact(
        source,
        "  Widget build(BuildContext context) {\n",
        "  Widget build(BuildContext context) {\n"
        "    debugPrint('C59_CHAPTER_CHIP_BUILD');\n",
    )
    if stock:
        for value, name in (("true", "onEnter"), ("false", "onExit")):
            original = f"        {name}: (_) => setState(() => _hovered = {value}),\n"
            source = exact(
                source,
                original,
                f"        {name}: (_) {{\n"
                "          debugPrint('C59_CHAPTER_CHIP_HOVER_EDGE');\n"
                f"          setState(() => _hovered = {value});\n"
                "        },\n",
            )
        return source
    return exact(
        source,
        "  void _hoverChanged(bool hovered) {\n",
        "  void _hoverChanged(bool hovered) {\n"
        "    debugPrint('C59_CHAPTER_CHIP_HOVER_EDGE');\n",
    )


def verify(output: str, stock: bool) -> None:
    work = {}
    wire = {}
    for line in output.splitlines():
        match = re.fullmatch(
            r"C59_CHAPTER_HOVER_WORK ar=(true|false)"
            r" builds=([0-9,]+) configs=([0-9,]+)"
            r" rows=(\d+) edges=(\d+) root=(\d+)",
            line,
        )
        if match:
            ar, builds, configs, rows, edges, root = match.groups()
            assert ar not in work, ar
            measured = [int(x) for x in builds.split(",")]
            expected = [12] * 6 if stock else [0, 0, 0, 0, 12, 12]
            assert measured == [int(x) for x in configs.split(",")] == expected
            assert (int(rows), int(edges), int(root)) == (0, 72, sum(expected))
            work[ar] = (int(edges), sum(measured[:4]), sum(measured[4:]), int(rows))
        match = re.fullmatch(
            r"C59_CHAPTER_HOVER_WIRE ar=(true|false)"
            r" frames=(\d+) geometry=(\d+) ([0-9a-f]{64})",
            line,
        )
        if match:
            ar, frames, geometry, digest = match.groups()
            assert ar not in wire, ar
            assert int(frames) == int(geometry) and int(frames) >= 45
            wire[ar] = (frames, geometry, digest)
    assert set(work) == set(wire) == {"false", "true"}, (work, wire)
    variant = "stock" if stock else "candidate"
    totals = tuple(sum(work[ar][i] for ar in ("false", "true")) for i in range(4))
    print(f"C59_CHAPTER_HOVER_TOTAL {variant} {' '.join(map(str, totals))}")
    for ar in ("false", "true"):
        print(f"C59_CHAPTER_HOVER_PAIRED_WIRE {ar} {' '.join(wire[ar])}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    original = SOURCE.read_text()
    try:
        SOURCE.write_text(instrument(original, args.stock))
        result = subprocess.run(
            [
                "flutter", "test", "--no-pub",
                "--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key",
                "--dart-define=MANGA_CHIP_HOVER_PROBE=true",
                f"--dart-define=MANGA_CHIP_HOVER_STOCK={'true' if args.stock else 'false'}",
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
