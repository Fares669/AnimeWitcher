#!/usr/bin/env python3
"""Paired actual physical Search key handler Unicode direction work.

Only temporary instrumentation in the exact accepted handler callsite
and the real Unicode letter/RTL regex operations, scoped to calls from
that handler. Field/layout text direction calculations are not counted.
The same real editor fixture and full event/frame wire run on both trees.
"""

import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
KEYBOARD = ROOT / "lib/features/search/presentation/search_query_keyboard.dart"
DIRECTION = ROOT / "lib/core/utils/catalog_text_direction.dart"
TEST = ROOT / "test/features/search/presentation/discovery/search_query_keyboard_direction_work_test.dart"
WITNESS = TEST.with_name("cycle55_search_query_direction_witness_test.dart")

COUNTERS = """
// Temporary paired CI-only counters, scoped to an actual handler invocation.
int c55KeyboardDirectionDepth = 0;
int c55KeyboardDirectionCalls = 0;
int _c55FirstLetterReads = 0;
int _c55GroupReads = 0;
int _c55RtlLetterReads = 0;

void c55ResetDirectionWork() {
  assert(c55KeyboardDirectionDepth == 0);
  c55KeyboardDirectionCalls = 0;
  _c55FirstLetterReads = 0;
  _c55GroupReads = 0;
  _c55RtlLetterReads = 0;
}

String c55DirectionWork() =>
    '$c55KeyboardDirectionCalls $_c55FirstLetterReads $_c55GroupReads $_c55RtlLetterReads';

"""

WRAPPER = """
TextDirection _c55CountedSearchDirection(
  String text, {
  required TextDirection fallback,
}) {
  c55KeyboardDirectionCalls++;
  c55KeyboardDirectionDepth++;
  try {
    return searchTextDirection(text, fallback: fallback);
  } finally {
    c55KeyboardDirectionDepth--;
  }
}

"""


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


def instrument_keyboard(source: str) -> str:
    # The exact single callsite exists in both revisions, with different
    # indent owing to the eligibility guard. Do not touch other callsites.
    source = exact(
        source,
        "final direction = searchTextDirection(\n",
        "final direction = _c55CountedSearchDirection(\n",
    )
    return exact(
        source,
        "import 'search_text_direction.dart';\n",
        "import '../../../core/utils/catalog_text_direction.dart';\n"
        "import 'search_text_direction.dart';\n" + WRAPPER,
    )


def instrument_direction(source: str) -> str:
    source = exact(
        source,
        "/// Chooses the direction of a catalog title or query from its first letter\n",
        COUNTERS + "/// Chooses the direction of a catalog title or query from its first letter\n",
    )
    source = exact(
        source,
        "  final first = _firstLetter.firstMatch(text)?.group(0);\n",
        "  if (c55KeyboardDirectionDepth > 0) _c55FirstLetterReads++;\n"
        "  final match = _firstLetter.firstMatch(text);\n"
        "  if (c55KeyboardDirectionDepth > 0 && match != null) _c55GroupReads++;\n"
        "  final first = match?.group(0);\n",
    )
    return exact(
        source,
        "  return _rtlLetter.hasMatch(first) ? TextDirection.rtl : TextDirection.ltr;\n",
        "  if (c55KeyboardDirectionDepth > 0) _c55RtlLetterReads++;\n"
        "  return _rtlLetter.hasMatch(first) ? TextDirection.rtl : TextDirection.ltr;\n",
    )


def instrument_test(source: str) -> str:
    source = exact(
        source,
        "import 'package:animewitcher/core/theme/app_theme.dart';\n",
        "import 'package:animewitcher/core/theme/app_theme.dart';\n"
        "import 'package:animewitcher/core/utils/catalog_text_direction.dart';\n",
    )
    return exact(
        source,
        "  debugPrintSynchronously('C55_SEARCH_DIRECTION_PHASE $name $downs');",
        "  if (name.endsWith('-initial')) c55ResetDirectionWork();\n"
        "  debugPrintSynchronously('C55_SEARCH_DIRECTION_PHASE $name $downs ${c55DirectionWork()}');",
    )


def verify(output: str, stock: bool) -> None:
    phases = {}
    wires = {}
    for line in output.splitlines():
        if line.startswith("C55_SEARCH_DIRECTION_PHASE "):
            _, name, downs, calls, first, groups, rtl = line.split()
            assert name not in phases, name
            phases[name] = (int(downs), (int(calls), int(first), int(groups), int(rtl)))
        elif line.startswith("C55_SEARCH_DIRECTION_WIRE "):
            _, name, events, frames, digest = line.split()
            assert name not in wires, name
            assert int(events) >= 200 and int(frames) >= 15
            assert re.fullmatch(r"[0-9a-f]{64}", digest), digest
            wires[name] = (int(events), int(frames), digest)

    expected = [
        f"{fixture}-{phase}"
        for fixture in ("desktop", "directional")
        for phase in ("initial", "blocked", "ime", "eligible", "navigation")
    ]
    assert list(phases) == expected, phases
    assert set(wires) == {"desktop", "directional"}, wires
    blocked_downs = blocked_calls = blocked_first = blocked_groups = blocked_rtl = 0
    for name in ("desktop", "directional"):
        initial = phases[f"{name}-initial"]
        blocked = phases[f"{name}-blocked"]
        ime = phases[f"{name}-ime"]
        eligible = phases[f"{name}-eligible"]
        navigation = phases[f"{name}-navigation"]
        assert initial == (0, (0, 0, 0, 0)), initial
        downs = blocked[0]
        assert downs >= 70, blocked
        assert blocked[1] == ((downs, downs, downs, downs) if stock else (0, 0, 0, 0)), blocked
        assert ime == (downs + 3, blocked[1]), (ime, blocked)
        assert eligible == (
            downs + 10,
            tuple(a + b for a, b in zip(ime[1], (7, 7, 6, 6))),
        ), (ime, eligible)
        assert navigation == (
            downs + 13,
            tuple(a + b for a, b in zip(eligible[1], (2, 2, 1, 1) if stock else (0, 0, 0, 0))),
        ), (eligible, navigation)
        blocked_downs += downs
        blocked_calls += blocked[1][0]
        blocked_first += blocked[1][1]
        blocked_groups += blocked[1][2]
        blocked_rtl += blocked[1][3]

    assert blocked_downs >= 140
    variant = "stock" if stock else "candidate"
    print(
        f"C55_SEARCH_DIRECTION_WORK {variant} {blocked_downs} "
        f"{blocked_calls} {blocked_first} {blocked_groups} {blocked_rtl}"
    )
    for name in ("desktop", "directional"):
        events, frames, digest = wires[name]
        print(f"C55_SEARCH_DIRECTION_PAIRED_WIRE {name} {events} {frames} {digest}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    originals = {KEYBOARD: KEYBOARD.read_text(), DIRECTION: DIRECTION.read_text()}
    witness = instrument_test(TEST.read_text())
    assert not WITNESS.exists(), WITNESS
    try:
        KEYBOARD.write_text(instrument_keyboard(originals[KEYBOARD]))
        DIRECTION.write_text(instrument_direction(originals[DIRECTION]))
        WITNESS.write_text(witness)
        result = subprocess.run(
            [
                "flutter", "test", "--no-pub",
                "--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key",
                "--reporter", "expanded",
                str(WITNESS.relative_to(ROOT)),
            ],
            cwd=ROOT, capture_output=True, text=True, timeout=360,
        )
    finally:
        for path, original in originals.items():
            path.write_text(original)
        if WITNESS.exists():
            WITNESS.unlink()
    print(result.stdout, end="")
    print(result.stderr, end="")
    result.check_returncode()
    verify(result.stdout, args.stock)


if __name__ == "__main__":
    main()
