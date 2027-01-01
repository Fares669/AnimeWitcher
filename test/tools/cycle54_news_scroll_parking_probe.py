#!/usr/bin/env python3
"""Measure the actual News pagination listener on pinned stock and candidate.

Reuse the previously verified Cycle 42 phone and TV-style widget fixture.
Only temporary instrumentation and a temporary fixture copy are changed:
the older Cycle 42 performance witness and production trace-free path stay
intact. Both revisions already reject blocked async loader entries.
"""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/features/news/presentation/news_list_screen.dart"
TEST = ROOT / "test/features/news/presentation/news_scroll_async_admission_work_test.dart"
WITNESS = TEST.with_name("cycle54_news_scroll_parking_witness_test.dart")


def exact(source: str, old: str, new: str, count: int = 1) -> str:
    assert source.count(old) == count, (old, source.count(old))
    return source.replace(old, new, count)


def instrument_source(source: str, stock: bool) -> str:
    source = exact(
        source,
        "  void _onScroll() {\n",
        "  void _onScroll() {\n    debugPrint('NEWS_SCROLL_ASYNC_DISPATCH');\n",
    )
    source = exact(
        source,
        "    if (_scrollController.position.extentAfter < 500 && _canLoadMore()) {\n",
        "    debugPrint('NEWS_SCROLL_PARK_EXTENT_READ');\n"
        "    if (_scrollController.position.extentAfter < 500 && _canLoadMore()) {\n",
    )
    source = exact(
        source,
        "  Future<void> _loadMore({bool retry = false}) async {\n",
        "  Future<void> _loadMore({bool retry = false}) async {\n"
        "    debugPrint('NEWS_SCROLL_ASYNC_LOADER_ENTRY');\n",
    )
    # Count actual attach/remove callsites, including active disposal. No
    # production-only telemetry or assumed listener registration count.
    if stock:
        source = exact(
            source,
            "    _scrollController = ScrollController()..addListener(_onScroll);\n",
            "    _scrollController = ScrollController();\n"
            "    _scrollController.addListener(_onScroll);\n"
            "    debugPrintSynchronously('C54_NEWS_SCROLL_ATTACH');\n",
        )
        return exact(
            source,
            "    _scrollController\n      ..removeListener(_onScroll)\n      ..dispose();\n",
            "    _scrollController.removeListener(_onScroll);\n"
            "    debugPrintSynchronously('C54_NEWS_SCROLL_REMOVE');\n"
            "    debugPrintSynchronously('C54_NEWS_SCROLL_DISPOSE_ACTIVE');\n"
            "    _scrollController.dispose();\n",
        )
    source = exact(
        source,
        "      _scrollController.addListener(_onScroll);\n",
        "      _scrollController.addListener(_onScroll);\n"
        "      debugPrintSynchronously('C54_NEWS_SCROLL_ATTACH');\n",
    )
    source = exact(
        source,
        "      _scrollController.removeListener(_onScroll);\n",
        "      _scrollController.removeListener(_onScroll);\n"
        "      debugPrintSynchronously('C54_NEWS_SCROLL_REMOVE');\n",
    )
    return exact(
        source,
        "    if (_observingScroll) _scrollController.removeListener(_onScroll);\n",
        "    if (_observingScroll) {\n"
        "      _scrollController.removeListener(_onScroll);\n"
        "      debugPrintSynchronously('C54_NEWS_SCROLL_REMOVE');\n"
        "      debugPrintSynchronously('C54_NEWS_SCROLL_DISPOSE_ACTIVE');\n"
        "    } else {\n"
        "      debugPrintSynchronously('C54_NEWS_SCROLL_DISPOSE_PARKED');\n"
        "    }\n",
    )


def instrument_test(source: str) -> str:
    source = exact(
        source,
        "const _entryMarker = 'NEWS_SCROLL_ASYNC_LOADER_ENTRY';\n",
        "const _entryMarker = 'NEWS_SCROLL_ASYNC_LOADER_ENTRY';\n"
        "const _extentMarker = 'NEWS_SCROLL_PARK_EXTENT_READ';\n"
        "const _parkStock = bool.fromEnvironment('NEWS_SCROLL_PARK_STOCK');\n",
    )
    source = exact(
        source,
        "typedef _Work = ({int events, int dispatches, int entries});",
        "typedef _Work = ({int events, int dispatches, int entries, int extentReads});",
    )
    source = exact(
        source,
        "    var dispatches = 0;\n",
        "    var dispatches = 0;\n    var extentReads = 0;\n",
        2,
    )
    source = exact(
        source,
        "        } else if (message == _entryMarker) {\n",
        "        } else if (message == _extentMarker) {\n"
        "          extentReads++;\n"
        "        } else if (message == _entryMarker) {\n",
        2,
    )
    source = exact(
        source,
        "    if (_instrumented) expect((dispatches, entries), (1, 1));",
        "    if (_instrumented) expect((dispatches, extentReads, entries), (1, 1, 1));",
    )
    source = exact(
        source,
        "      expect(dispatches, 60);\n",
        "      expect(dispatches, _parkStock ? 60 : 0);\n"
        "      expect(extentReads, _parkStock ? 60 : 0);\n",
    )
    source = exact(
        source,
        "    work[phase] = (events: events, dispatches: dispatches, entries: entries);",
        "    work[phase] = (events: events, dispatches: dispatches, entries: entries, extentReads: extentReads);",
    )
    # The historical trace closes the exhausted/parked route. Also close
    # an actual freshly reopened, nonterminal route without appending; its
    # controller must retire the still-active observation.
    return exact(
        source,
        "      await t.pumpWidget(const SizedBox.shrink());\n",
        """      await t.tap(find.byKey(_open));
      await t.pumpAndSettle();
      expect(f.row(newSeed.first).hitTestable(), findsOneWidget);
      expect(newSource.requests, [(40, 20)]);
      await t.tap(find.byType(AppBackButton).hitTestable());
      await t.pumpAndSettle();
      expect(f.screen, findsNothing);
      expect(newSource.requests, [(40, 20)]);
      expect(t.takeException(), isNull);
      print('C54_NEWS_SCROLL_ACTIVE_CONTROL wide=$wide');
      await t.pumpWidget(const SizedBox.shrink());
""",
    )


def verify(output: str, stock: bool) -> None:
    lines = output.splitlines()
    records = [
        line for line in lines if line.startswith("NEWS_SCROLL_ASYNC_WORK ")
    ]
    assert len(records) == 2, records
    wire = {}
    total_dispatches = total_reads = total_entries = total_events = 0
    for line in records:
        match = re.fullmatch(
            r"NEWS_SCROLL_ASYNC_WORK wide=(true|false) instrumented=true "
            r"work=\{(.*)\} admitted=(.*?) requests=(.*?) "
            r"trace_frames=(\d+) frames=([a-f0-9,]+) geometry=([a-f0-9]{64})",
            line,
        )
        assert match, line
        wide, work, admitted, requests, trace_frames, frames, geometry = match.groups()
        assert wide not in wire, wide
        phases = re.findall(r"(held|error|exhausted): \(([^()]+)\)", work)
        assert [name for name, _ in phases] == ["held", "error", "exhausted"], work
        for phase, fields in phases:
            values = dict(re.findall(r"(\w+): (\d+)", fields))
            expected = {
                "events": "60",
                "dispatches": "60" if stock else "0",
                "extentReads": "60" if stock else "0",
                "entries": "0",
            }
            assert values == expected, (wide, phase, values)
            total_events += int(values["events"])
            total_dispatches += int(values["dispatches"])
            total_reads += int(values["extentReads"])
            total_entries += int(values["entries"])
        assert admitted == "[(1, 1), (1, 1), (1, 1), (1, 1)]", admitted
        hashes = frames.split(",")
        assert len(hashes) > int(trace_frames) >= 20
        assert all(len(value) == 64 for value in hashes)
        wire[wide] = {
            "admitted": admitted,
            "requests": requests,
            "traceFrames": int(trace_frames),
            "frames": hashes,
            "geometry": geometry,
        }

    assert set(wire) == {"false", "true"}
    assert total_events == 360
    assert total_dispatches == total_reads == (360 if stock else 0)
    assert total_entries == 0
    controls = [
        line for line in lines if line.startswith("C54_NEWS_SCROLL_ACTIVE_CONTROL ")
    ]
    assert sorted(controls) == [
        "C54_NEWS_SCROLL_ACTIVE_CONTROL wide=false",
        "C54_NEWS_SCROLL_ACTIVE_CONTROL wide=true",
    ], controls
    attaches = lines.count("C54_NEWS_SCROLL_ATTACH")
    removals = lines.count("C54_NEWS_SCROLL_REMOVE")
    active_disposals = lines.count("C54_NEWS_SCROLL_DISPOSE_ACTIVE")
    parked_disposals = lines.count("C54_NEWS_SCROLL_DISPOSE_PARKED")
    assert attaches == removals and attaches >= 4, (attaches, removals)
    assert (active_disposals, parked_disposals) == ((4, 0) if stock else (2, 2))
    variant = "stock" if stock else "candidate"
    digest = hashlib.sha256(
        json.dumps(wire, sort_keys=True, separators=(",", ":")).encode()
    ).hexdigest()
    print(
        f"C54_NEWS_SCROLL_WORK {variant} {total_events} "
        f"{total_dispatches} {total_reads} {total_entries}"
    )
    print(f"C54_NEWS_SCROLL_WIRE {digest}")
    print(
        f"C54_NEWS_SCROLL_LIFETIME {variant} {attaches} {removals} "
        f"{active_disposals} {parked_disposals}"
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    original = SOURCE.read_text()
    witness = instrument_test(TEST.read_text())
    assert not WITNESS.exists(), WITNESS
    try:
        SOURCE.write_text(instrument_source(original, args.stock))
        WITNESS.write_text(witness)
        result = subprocess.run(
            [
                "flutter", "test", "--no-pub",
                "--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key",
                "--dart-define=NEWS_SCROLL_ASYNC_PROBE=true",
                "--dart-define=NEWS_SCROLL_ASYNC_BASELINE=false",
                f"--dart-define=NEWS_SCROLL_PARK_STOCK={'true' if args.stock else 'false'}",
                "--reporter", "expanded",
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
