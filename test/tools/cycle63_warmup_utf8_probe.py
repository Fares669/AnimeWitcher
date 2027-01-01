#!/usr/bin/env python3
"""Pair actual native warmup ID encodings and unchanged painted-grid wire."""

import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/shared/widgets/native_details_warmup.dart"
TEST = ROOT / "test/shared/widgets/native_details_warmup_utf8_work_test.dart"
WITNESS = TEST.with_name("cycle63_warmup_utf8_witness_test.dart")
PHASES = ("SHORT", "LONG", "GRID")


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


COUNTERS = """
// Temporary C63 paired CI actual validator/encoder/offer witnesses only.
int _c63ValidationCalls = 0;
int _c63Utf8Calls = 0;
int _c63Utf8Bytes = 0;
int _c63Offers = 0;

// Same deterministic marker wall clock in the pair, as in the older C46
// actual marker probe. Newly painted cells and ScrollPositions are real;
// no visibility/admission or cooldown rule is replaced.
final _c63MarkerNow = DateTime.utc(2026, 1);

void c63ResetWarmupWork() {
  _c63ValidationCalls = 0;
  _c63Utf8Calls = 0;
  _c63Utf8Bytes = 0;
  _c63Offers = 0;
}

String c63WarmupWork() =>
    '$_c63ValidationCalls $_c63Utf8Calls $_c63Utf8Bytes $_c63Offers';

int _c63Utf8Length(String id) {
  final bytes = utf8.encode(id);
  _c63Utf8Calls++;
  _c63Utf8Bytes += bytes.length;
  return bytes.length;
}

"""


def instrument(source: str, stock: bool) -> str:
    assert ("id.length > 500 && utf8.encode(id).length" not in source) == stock
    source = exact(
        source,
        "utf8.encode(id).length > 1500",
        "_c63Utf8Length(id) > 1500",
    )
    source = exact(
        source,
        "String? nativeDetailsWarmupId(MultimediaItem item) {\n",
        COUNTERS
        + "String? nativeDetailsWarmupId(MultimediaItem item) {\n"
        + "  _c63ValidationCalls++;\n",
    )
    source = exact(
        source,
        "    if (_disposed || nativeDetailsWarmupId(item) == null) return;\n",
        "    _c63Offers++;\n"
        "    if (_disposed || nativeDetailsWarmupId(item) == null) return;\n",
    )
    return exact(
        source,
        "    final now = DateTime.now();\n",
        "    final now = _c63MarkerNow;\n",
    )


def instrument_test(source: str) -> str:
    for phase in PHASES:
        for edge, code in (
            ("BEGIN", "c63ResetWarmupWork();"),
            ("END",
             f"debugPrintSynchronously('C63_WARMUP_WORK {phase} ${{c63WarmupWork()}}');"),
        ):
            indent = "    "
            marker = f"{indent}// C63_{phase}_WORK_{edge}\n"
            source = exact(source, marker, marker + f"{indent}{code}\n")
    return source


def verify(output: str, stock: bool) -> None:
    counts = {}
    boundary = []
    grid = []
    for line in output.splitlines():
        if line.startswith("C63_WARMUP_WORK "):
            _, phase, validations, encodes, size, offers = line.split()
            assert phase not in counts, phase
            counts[phase] = tuple(map(int, (validations, encodes, size, offers)))
        elif line.startswith("C63_WARMUP_BOUNDARY_WIRE "):
            _, cases, digest = line.split()
            assert int(cases) == 40, cases
            assert re.fullmatch(r"[0-9a-f]{64}", digest), digest
            boundary.append((cases, digest))
        elif line.startswith("C63_WARMUP_GRID_WIRE "):
            _, warmed, frames, digest = line.split()
            assert (int(warmed), int(frames)) == (369, 7)
            assert re.fullmatch(r"[0-9a-f]{64}", digest), digest
            grid.append((warmed, frames, digest))

    assert set(counts) == set(PHASES), counts
    assert len(boundary) == len(grid) == 1, (boundary, grid)
    short = counts["SHORT"]
    assert short[0] == 24 and short[3] == 0, short
    if stock:
        assert short[1] == 16 and short[2] > 0, short
    else:
        assert short[1:3] == (0, 0), short
    # Ten >500-unit IDs, including exact 1500-byte and just-over boundary
    # controls: the actual original encoder is invoked and returns the same
    # total bytes on both trees.
    assert counts["LONG"] == (10, 10, 14012, 0), counts["LONG"]
    validations, encodes, byte_count, offers = counts["GRID"]
    assert offers >= 360 and validations >= offers * 2, counts["GRID"]
    if stock:
        assert encodes == validations and byte_count == 20 * encodes, counts["GRID"]
    else:
        assert (encodes, byte_count) == (0, 0), counts["GRID"]
    variant = "stock" if stock else "candidate"
    for phase in PHASES:
        print(f"C63_WARMUP_COUNTS {variant} {phase} "
              + " ".join(map(str, counts[phase])))
    print(f"C63_WARMUP_PAIRED_GRID_ADMISSION {validations} {offers}")
    print("C63_WARMUP_PAIRED_LONG_WORK " + " ".join(map(str, counts["LONG"])))
    print("C63_WARMUP_PAIRED_BOUNDARY_WIRE " + " ".join(boundary[0]))
    print("C63_WARMUP_PAIRED_GRID_WIRE " + " ".join(grid[0]))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    original = SOURCE.read_text()
    witness = instrument_test(TEST.read_text())
    assert not WITNESS.exists(), WITNESS
    try:
        SOURCE.write_text(instrument(original, args.stock))
        WITNESS.write_text(witness)
        result = subprocess.run(
            [
                "flutter", "test", "--no-pub",
                "--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key",
                "--reporter", "expanded",
                "--name", "C63 actual",
                str(WITNESS.relative_to(ROOT)),
            ],
            cwd=ROOT, capture_output=True, text=True, timeout=360,
        )
    finally:
        SOURCE.write_text(original)
        if WITNESS.exists():
            WITNESS.unlink()
    print(result.stdout, end="")
    print(result.stderr, end="")
    result.check_returncode()
    verify(result.stdout, args.stock)


if __name__ == "__main__":
    main()
