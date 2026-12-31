#!/usr/bin/env python3
"""Paired actual embedded Manga Details row reveal projection work.

Both revisions already contain ListRowRevealMotion (used by anime episodes).
Count the two production Tween/Animation construction sites separately.
The test mounts only the actual manga chapter list; controls animations,
fixture reference calculations and real row hit/visual behavior are untouched.
"""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/shared/widgets/list_row_reveal.dart"
TEST = ROOT / "test/features/manga/presentation/manga_chapter_reveal_motion_work_test.dart"
WITNESS = TEST.with_name("cycle53_manga_reveal_projection_witness_test.dart")

COUNTER = """
// Temporary paired CI-only actual row motion construction counters.
int _c53DirectMotions = 0;
int _c53SharedMotions = 0;
String c53MangaMotionWork() => '$_c53DirectMotions $_c53SharedMotions';
Animation<Offset> _c53CreateMotion(
  Animation<double> animation,
  Offset begin, {
  required bool shared,
}) {
  if (shared) {
    _c53SharedMotions++;
  } else {
    _c53DirectMotions++;
  }
  return Tween<Offset>(begin: begin, end: Offset.zero).animate(animation);
}

"""


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


def instrument(source: str) -> str:
    assert "final class ListRowRevealMotion" in source
    source = exact(
        source,
        "/// Applies the section animation to list controls without managing a ticker.\n",
        COUNTER + "/// Applies the section animation to list controls without managing a ticker.\n",
    )
    source = exact(
        source,
        "      Tween<Offset>(begin: begin, end: Offset.zero).animate(animation),\n",
        "      _c53CreateMotion(animation, begin, shared: false),\n",
    )
    return exact(
        source,
        "      Tween<Offset>(begin: _begin, end: Offset.zero).animate(_animation);\n",
        "      _c53CreateMotion(_animation, _begin, shared: true);\n",
    )


def instrument_test(source: str) -> str:
    return exact(
        source,
        "  debugPrintSynchronously('C53_MANGA_REVEAL_PHASE $name');",
        "  debugPrintSynchronously('C53_MANGA_REVEAL_PHASE $name ${c53MangaMotionWork()}');",
    )


def verify(output: str, stock: bool) -> None:
    phases = {}
    traces = []
    listeners = []
    resamples = []
    for line in output.splitlines():
        if line.startswith("C53_MANGA_REVEAL_PHASE "):
            _, phase, direct, shared = line.split()
            assert phase not in phases
            phases[phase] = (int(direct), int(shared))
        elif line.startswith("C53_MANGA_REVEAL_TRACE "):
            traces.append(json.loads(line.split(" ", 1)[1]))
        elif line.startswith("C53_MANGA_REVEAL_LISTENERS "):
            listeners.append([int(value) for value in line.split()[1:]])
        elif line.startswith("C53_MANGA_REVEAL_RESAMPLE "):
            resamples.append([int(value) for value in line.split()[1:]])

    expected_phases = [
        "empty-source", "loading", "ready-first", "scroll", "same-owner",
        "empty-query", "search-restored", "stable-browse", "replacement",
        "null-animation", "reattached", "retired-empty", "repopulated", "disposed",
    ]
    assert list(phases) == expected_phases, phases
    assert phases["empty-source"] == (0, 0)
    loading_direct, loading_shared = phases["loading"]
    assert loading_direct >= 8 and loading_shared == 0
    assert all(a[0] <= b[0] and a[1] <= b[1]
               for a, b in zip(phases.values(), list(phases.values())[1:]))

    if stock:
        assert all(shared == 0 for _, shared in phases.values())
        assert phases["ready-first"][0] > loading_direct
        # The actual widget independently requires at least 350 distinct
        # mounted rows while browsing all 400, without invoking a builder.
        assert phases["scroll"][0] - loading_direct >= 350
        assert phases["same-owner"][0] > phases["scroll"][0]
        assert phases["stable-browse"][0] > phases["search-restored"][0]
        assert phases["replacement"][0] > phases["stable-browse"][0]
        assert phases["reattached"][0] > phases["null-animation"][0]
        assert phases["repopulated"][0] > phases["retired-empty"][0]
    else:
        # The unchanged loading path is separate. Every ready row including
        # the entire scroll and same-owner silent resampling shares one pose.
        assert phases["ready-first"] == (loading_direct, 1)
        assert phases["scroll"] == phases["same-owner"] == phases["ready-first"]
        assert phases["empty-query"][1] == 1
        assert phases["search-restored"][1] == 2
        assert phases["stable-browse"][1] == 2
        assert phases["replacement"][1] == 3
        assert phases["null-animation"][1] == 3
        assert phases["reattached"][1] == 4
        assert phases["retired-empty"][1] == 4
        assert phases["repopulated"][1] == 5
        assert phases["disposed"][1] == 5

    assert len(traces) == len(listeners) == len(resamples) == 1
    a_add, a_remove, b_add, b_remove = listeners[0]
    assert a_add == a_remove and b_add == b_remove
    re_add, re_remove = resamples[0]
    assert re_add >= 0 and re_remove >= 0

    trace = traces[0]
    expected_frames = [
        "empty-source", "loading", "quarter", "forward", "reverse", "complete",
        "tail", "return", "silent-resample", "query", "empty-query",
        "search-restored", "descending", "ascending", "reading-progress",
        "selected", "unread-after-mark", "download-membership", "all-restored",
        "replacement", "replacement-progress", "hit", "null-animation",
        "reattached", "retired-empty", "repopulated",
    ]
    assert [frame["phase"] for frame in trace] == expected_frames
    assert all(len(frame["frame"]) == 64 for frame in trace)
    by_phase = {frame["phase"]: frame for frame in trace}
    assert len(by_phase["loading"]["loading"]) == 8
    for phase in ["empty-source", "loading", "empty-query", "retired-empty"]:
        assert not by_phase[phase]["rows"], phase
    assert by_phase["null-animation"]["listeners"] == [0, 0]
    assert by_phase["retired-empty"]["listeners"] == [0, 0]
    assert by_phase["hit"]["opened"] == ["c1"]
    assert by_phase["hit"]["started"] == ["c1"]
    assert by_phase["hit"]["deleted"] == ["saved-c3"]
    stable = json.dumps(trace, ensure_ascii=False, separators=(",", ":")).encode()
    variant = "stock" if stock else "candidate"
    print(f"C53_MANGA_REVEAL_WIRE {len(trace)} {hashlib.sha256(stable).hexdigest()}")
    for phase, (direct, shared) in phases.items():
        print(f"C53_MANGA_REVEAL_WORK {variant} {phase} {direct} {shared}")
    print(f"C53_MANGA_REVEAL_LISTENER_COUNTS {variant} "
          f"{a_add} {a_remove} {b_add} {b_remove} {re_add} {re_remove}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    original = SOURCE.read_text()
    witness = instrument_test(TEST.read_text())
    assert not WITNESS.exists(), WITNESS
    try:
        SOURCE.write_text(instrument(original))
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
    verify(result.stdout, args.stock)


if __name__ == "__main__":
    main()
