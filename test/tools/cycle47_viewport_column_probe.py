#!/usr/bin/env python3
"""Pair actual desktop rail viewport lookup and column-width evaluations.

Temporarily instrument the unchanged width solver and actual viewport callsite,
then run the same real Home shelf and nested-viewport tests against each tree.
No production counters, alternate arithmetic, or simulated CPU timings.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/utils/responsive_breakpoints.dart"
TEST = ROOT / "test/features/home/presentation/widgets/desktop_rail_viewport_work_test.dart"
WITNESS = TEST.with_name("cycle47_viewport_column_witness_test.dart")

COUNTERS = """
// Temporary CI-only viewport calculation witness.
int _c47ViewportLookups = 0;
int _c47ColumnSolverCalls = 0;
int _c47WidthEvaluations = 0;
void c47ViewportResetWork() {
  _c47ViewportLookups = 0;
  _c47ColumnSolverCalls = 0;
  _c47WidthEvaluations = 0;
}
List<int> c47ViewportWork() => [
  _c47ViewportLookups,
  _c47ColumnSolverCalls,
  _c47WidthEvaluations,
];

"""


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, old
    return source.replace(old, new, 1)


def instrument(source: str, stock: bool) -> str:
    assert ("static double _lastReferenceWidth" not in source) == stock
    source = exact(
        source,
        "class ResponsiveBreakpoints {\n",
        COUNTERS + "class ResponsiveBreakpoints {\n",
    )
    source = exact(
        source,
        "  }) {\n    if (!availableWidth.isFinite || availableWidth <= 0) {\n",
        "  }) {\n    _c47ColumnSolverCalls++;\n"
        "    if (!availableWidth.isFinite || availableWidth <= 0) {\n",
    )
    source = exact(
        source,
        "    double cardWidthFor(int columns) =>\n"
        "        (availableWidth - spacing * (columns - 1)) / columns;\n",
        "    double cardWidthFor(int columns) {\n"
        "      _c47WidthEvaluations++;\n"
        "      return (availableWidth - spacing * (columns - 1)) / columns;\n"
        "    }\n",
    )
    return exact(
        source,
        "  static int desktopLandscapeColumnsForViewport(BuildContext context) {\n",
        "  static int desktopLandscapeColumnsForViewport(BuildContext context) {\n"
        "    _c47ViewportLookups++;\n",
    )


def instrument_test(source: str) -> str:
    source = exact(
        source,
        "    final trace = <Map<String, Object?>>[];\n",
        "    c47ViewportResetWork();\n"
        "    final trace = <Map<String, Object?>>[];\n",
    )
    return exact(
        source,
        "    debugPrintSynchronously('C47_VIEWPORT_TRACE ${jsonEncode(trace)}');\n",
        "    debugPrintSynchronously('C47_VIEWPORT_TRACE ${jsonEncode(trace)}');\n"
        "    debugPrintSynchronously('C47_VIEWPORT_WORK ${c47ViewportWork().join(\" \")}');\n",
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    variant = "stock" if args.stock else "candidate"

    original = SOURCE.read_text()
    witness = instrument_test(TEST.read_text())
    assert not WITNESS.exists(), WITNESS
    try:
        SOURCE.write_text(instrument(original, args.stock))
        WITNESS.write_text(witness)
        result = subprocess.run(
            ["flutter", "test", "--no-pub", "--reporter", "expanded",
             str(WITNESS.relative_to(ROOT))],
            cwd=ROOT, capture_output=True, text=True, timeout=240,
        )
    finally:
        SOURCE.write_text(original)
        if WITNESS.exists():
            WITNESS.unlink()

    print(result.stdout, end="")
    print(result.stderr, end="")
    result.check_returncode()

    lines = result.stdout.splitlines()
    traces = [line for line in lines if line.startswith("C47_VIEWPORT_TRACE ")]
    counts = [line for line in lines if line.startswith("C47_VIEWPORT_WORK ")]
    assert len(traces) == len(counts) == 1
    rows = json.loads(traces[0].split(" ", 1)[1])
    phases = [row["phase"] for row in rows if "phase" in row]
    assert phases == ["1280-head", *[f"1280-scroll-{i}" for i in range(1, 9)],
                      "1600-resize", "1280-resize-back", "1280-en-light"]
    assert len(rows) == len(phases) + 1 and "opened" in rows[-1]
    for row in rows[:-1]:
        assert row["cards"] and len(row["frame"]) == 64
    stable = json.dumps(rows, ensure_ascii=False, separators=(",", ":")).encode()
    print(f"C47_VIEWPORT_WIRE {len(rows)} {hashlib.sha256(stable).hexdigest()}")

    lookups, solvers, evaluations = map(int, counts[0].split()[1:])
    assert lookups >= 30 and evaluations == solvers * 21
    if args.stock:
        assert solvers == lookups
    else:
        assert 3 <= solvers <= lookups
    print(f"C47_VIEWPORT_COUNTS {variant} {lookups} {solvers} {evaluations}")


if __name__ == "__main__":
    main()
