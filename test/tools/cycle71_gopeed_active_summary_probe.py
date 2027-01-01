#!/usr/bin/env python3
"""Actual paired Gopeed accepted summary scans, retained active references.

The gateway already counts real visited handles in debug mode. Temporarily
count the actual candidate collector constructions, handle adds and reuse
branches, and expose its current reference count (not capacity or RAM).
Stock and candidate use the very same transport/clock/wire fixture.
"""

import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/services/gopeed/gopeed_download_gateway.dart"
TEST = ROOT / "test/core/services/gopeed/gopeed_download_gateway_test.dart"
WITNESS = TEST.with_name("cycle71_gopeed_active_summary_witness_test.dart")


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


def instrument(source: str, stock: bool) -> str:
    anchor = "  int get debugActiveSummaryHandleVisits => _debugActiveSummaryHandleVisits;\n"
    if stock:
        assert "_activeSummaryHandles" not in source
        return exact(
            source, anchor,
            anchor + "\n  String get c71ActiveSummaryWork => '0 0 0 -1';\n",
        )
    source = exact(
        source, anchor,
        anchor + """
  int _c71Builds = 0;
  int _c71Adds = 0;
  int _c71Uses = 0;
  String get c71ActiveSummaryWork =>
      '$_c71Builds $_c71Adds $_c71Uses ${_activeSummaryHandles?.length ?? -1}';
""",
    )
    source = exact(
        source,
        "    final Iterable<_GopeedDownloadTransportHandle> handles = !force && !rebuild",
        "    if (collected != null) _c71Builds++;\n"
        "    final Iterable<_GopeedDownloadTransportHandle> handles = !force && !rebuild",
    )
    source = exact(
        source,
        "        : _handles.values;\n    var activeCount = 0;",
        "        : _handles.values;\n"
        "    if (_activeSummaryHandles != null &&\n"
        "        identical(handles, _activeSummaryHandles)) _c71Uses++;\n"
        "    var activeCount = 0;",
    )
    return exact(
        source,
        "            collected.add(handle);",
        "            collected.add(handle);\n            _c71Adds++;",
    )


def instrument_test(source: str) -> str:
    return exact(
        source,
        "    print('C71_ACTIVE_PHASE $name $visits');",
        "    print('C71_ACTIVE_PHASE $name $visits ${gateway.c71ActiveSummaryWork}');",
    )


def verify(output: str, stock: bool) -> None:
    phases = {}
    wires = {}
    for line in output.splitlines():
        if line.startswith("C71_ACTIVE_PHASE "):
            _, name, *values = line.split()
            assert name not in phases, name
            phases[name] = tuple(map(int, values))
        elif line.startswith("C71_ACTIVE_WIRE "):
            _, name, digest = line.split()
            assert name not in wires and re.fullmatch(r"[0-9a-f]{64}", digest)
            wires[name] = digest

    # Each row is actual stock visits, candidate visits, cumulative
    # candidate actual collector allocations, added references, cache
    # selection count, current logical retained references (-1 absent).
    expected = {
        "initial": (122, 122, 1, 2, 0, 2),
        "steady": (29280, 480, 1, 2, 240, 2),
        "backward": (0, 0, 1, 2, 240, 2),
        "forced": (122, 122, 1, 2, 240, 2),
        "attach": (0, 0, 1, 2, 240, -1),
        "dirty-no-publish": (123, 123, 2, 4, 240, 2),
        "before-boundary": (0, 0, 2, 4, 240, 2),
        "boundary": (123, 2, 2, 4, 241, 2),
        "callback-remove": (245, 124, 3, 6, 242, 2),
        "retired-event": (0, 0, 3, 6, 242, 2),
        "disposed": (0, 0, 3, 6, 242, -1),
        "order-initial": (64, 64, 1, 3, 0, 3),
        "order-before": (64, 3, 1, 3, 1, 3),
        "order-replaced": (64, 64, 2, 6, 1, 3),
        "order-after": (64, 3, 2, 6, 2, 3),
        "order-retired": (0, 0, 2, 6, 2, 3),
        "order-disposed": (0, 0, 2, 6, 2, -1),
        "small-initial": (63, 63, 0, 0, 0, -1),
        "small-steady": (63, 63, 0, 0, 0, -1),
        "small-disposed": (0, 0, 0, 0, 0, -1),
        "half-initial": (64, 64, 1, 32, 0, 32),
        "half-steady": (64, 32, 1, 32, 1, 32),
        "half-disposed": (0, 0, 1, 32, 1, -1),
        "over-half-initial": (64, 64, 1, 32, 0, -1),
        "over-half-steady": (64, 64, 1, 32, 0, -1),
        "over-half-disposed": (0, 0, 1, 32, 0, -1),
        "dense-initial": (64, 64, 1, 32, 0, -1),
        "dense-steady": (64, 64, 1, 32, 0, -1),
        "dense-disposed": (0, 0, 1, 32, 0, -1),
        "clock-gate-initial": (64, 64, 1, 1, 0, 1),
        "clock-gate-reentered": (64, 64, 1, 1, 0, -1),
        "clock-publish-initial": (64, 64, 1, 1, 0, 1),
        "clock-publish-reentered": (64, 1, 1, 1, 1, -1),
    }
    assert list(phases) == list(expected), phases
    for name, (stock_visits, visits, builds, adds, uses, retained) in expected.items():
        wanted = (stock_visits, 0, 0, 0, -1) if stock else (
            visits, builds, adds, uses, retained,
        )
        assert phases[name] == wanted, (name, phases[name], wanted)

    assert list(wires) == [
        "minority", "order", "small", "half", "over-half", "dense",
        "clock-gate", "clock-publish",
    ], wires
    variant = "stock" if stock else "candidate"
    print(f"C71_ACTIVE_STEADY {variant} " + " ".join(map(str, phases["steady"])))
    print(f"C71_ACTIVE_OVERHEAD {variant} " + " ".join(map(str, phases["dense-initial"])))
    for name, digest in wires.items():
        print(f"C71_ACTIVE_PAIRED_WIRE {name} {digest}")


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
                f"--dart-define=AW_GOPEED_ACTIVE_SUMMARY_CACHE={'false' if args.stock else 'true'}",
                "--reporter", "expanded",
                "--plain-name",
                "C71 actual Gopeed active minority summaries preserve the ordered wire",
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
