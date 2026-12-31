#!/usr/bin/env python3
"""Pair actual lazy Details episode-row reveal projection construction.

Instrument only the source callsites that construct Tween<Offset>.animate for
episode rows, not the controls transition, not the test's reference Tween.
The real mounted list, actual parent AnimationController listener operations,
hit testing, and frame geometry run unchanged on each tree.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/shared/widgets/list_row_reveal.dart"
TEST = ROOT / "test/features/details/presentation/widgets/details_episode_reveal_motion_work_test.dart"
WITNESS = TEST.with_name("cycle50_episode_reveal_projection_witness_test.dart")

COUNTER = """
// Temporary CI-only real row projection construction count.
int _c50RowProjections = 0;
int c50RowProjectionWork() => _c50RowProjections;
Animation<Offset> _c50CreateRowProjection(
  Animation<double> animation, Offset begin,
) {
  _c50RowProjections++;
  return Tween<Offset>(begin: begin, end: Offset.zero).animate(animation);
}

"""


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, old
    return source.replace(old, new, 1)


def instrument(source: str, stock: bool) -> str:
    assert ("final class ListRowRevealMotion" not in source) == stock
    source = exact(
        source,
        "/// Applies the section animation to list controls without managing a ticker.\n",
        COUNTER + "/// Applies the section animation to list controls without managing a ticker.\n",
    )
    source = exact(
        source,
        "      Tween<Offset>(begin: begin, end: Offset.zero).animate(animation),\n",
        "      _c50CreateRowProjection(animation, begin),\n",
    )
    if not stock:
        source = exact(
            source,
            "      Tween<Offset>(begin: _begin, end: Offset.zero).animate(_animation);\n",
            "      _c50CreateRowProjection(_animation, _begin);\n",
        )
    return source


def instrument_test(source: str) -> str:
    for phase in ("empty", "scroll", "stable-owner", "disposed"):
        old = f"debugPrintSynchronously('C50_REVEAL_PHASE {phase}');"
        new = f"debugPrintSynchronously('C50_REVEAL_PHASE {phase} ${{c50RowProjectionWork()}}');"
        source = exact(source, old, new)
    return source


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
            cwd=ROOT, capture_output=True, text=True, timeout=360,
        )
    finally:
        SOURCE.write_text(original)
        if WITNESS.exists():
            WITNESS.unlink()

    print(result.stdout, end="")
    print(result.stderr, end="")
    result.check_returncode()

    phases = {}
    traces = []
    listener_rows = []
    reconfigured = []
    for line in result.stdout.splitlines():
        if line.startswith("C50_REVEAL_PHASE "):
            _, phase, count = line.split()
            assert phase not in phases
            phases[phase] = int(count)
        elif line.startswith("C50_REVEAL_TRACE "):
            traces.append(json.loads(line.split(" ", 1)[1]))
        elif line.startswith("C50_REVEAL_LISTENERS "):
            listener_rows.append(list(map(int, line.split()[1:])))
        elif line.startswith("C50_REVEAL_RECONFIGURE "):
            reconfigured.append(list(map(int, line.split()[1:])))

    assert list(phases) == ["empty", "scroll", "stable-owner", "disposed"]
    assert phases["empty"] == 0
    if args.stock:
        assert phases["scroll"] >= 125
        assert phases["stable-owner"] >= phases["scroll"]
        assert phases["disposed"] >= phases["stable-owner"]
    else:
        # One lazy projection for the first owner during all normal browse
        # operations; replacement offset, parent and reattachment are real
        # changes and must allocate their own independent projection.
        assert list(phases.values()) == [0, 1, 1, 4], phases

    assert len(listener_rows) == len(reconfigured) == len(traces) == 1
    a_add, a_remove, b_add, b_remove = listener_rows[0]
    assert a_add == a_remove and b_add == b_remove
    re_add, re_remove = reconfigured[0]
    assert re_add >= 0 and re_remove >= 0
    rows = traces[0]
    assert [row["phase"] for row in rows] == [
        "quarter", "forward", "reverse", "complete", "tail", "return",
        "configuration-resample", "filtered", "filter-restored", "new-offset",
        "replacement", "replacement-progress", "hit", "null-animation",
        "attached-again",
    ]
    assert all(row["geometry"] and len(row["frame"]) == 64 for row in rows)
    assert all(row["parentListeners"] == [0, 0]
               for row in rows if row["phase"] == "null-animation")
    stable = json.dumps(rows, ensure_ascii=False, separators=(",", ":")).encode()
    print(f"C50_REVEAL_WIRE {len(rows)} {hashlib.sha256(stable).hexdigest()}")
    print(f"C50_REVEAL_COUNTS {variant} " + " ".join(map(str, phases.values())))
    print(f"C50_REVEAL_LISTENER_COUNTS {variant} "
          f"{a_add} {a_remove} {b_add} {b_remove} {re_add} {re_remove}")


if __name__ == "__main__":
    main()
