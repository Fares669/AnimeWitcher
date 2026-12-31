#!/usr/bin/env python3
"""Measure real active-queue delegate index work on the pinned pair.

The fixture drives the production DownloadsScreen. Instrumentation counts
actual map construction, actual visited entries and real delegate lookups;
explicit old/new delegate identity checks are outside the timed phases.
The same full-frame/geometry/command witness runs without source changes in
the ordinary widget suite. Restore all temporary instrumentation on exit.
"""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/features/library/presentation/widgets/downloads_tab.dart"
TEST = ROOT / "test/features/library/presentation/downloads_active_index_work_test.dart"
WITNESS = TEST.with_name("cycle50_active_queue_index_witness_test.dart")

SAME_SNAPSHOT = (
    "enter-selection",
    "toggle-selection",
    "clear-selection",
    "control-start",
    "control-finish",
)
OTHER = ("control-duplicate", "new-snapshot", "virtual-refresh")


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, old
    return source.replace(old, new, 1)


def instrument(source: str, stock: bool) -> str:
    anchor = (
        "class _ActiveDownloadsList extends StatelessWidget {"
        if stock
        else "class _ActiveDownloadsList extends StatefulWidget {"
    )
    prelude = (
        "// Temporary paired CI-only reconciliation work counters.\n"
        "int _c50QueueMapBuilds = 0;\n"
        "int _c50QueueMapEntries = 0;\n"
        "int _c50QueueLookups = 0;\n"
        "void c50QueueResetWork() {\n"
        "  _c50QueueMapBuilds = 0;\n"
        "  _c50QueueMapEntries = 0;\n"
        "  _c50QueueLookups = 0;\n"
        "}\n"
        "String c50QueueWork() => "
        "'$_c50QueueMapBuilds $_c50QueueMapEntries $_c50QueueLookups';\n"
    )
    if stock:
        prelude += (
            "int _c50QueueEntry(int index) {\n"
            "  _c50QueueMapEntries++;\n"
            "  return index;\n"
            "}\n"
            "Map<String, int> _c50StockQueueIndexes(\n"
            "  List<DownloadItem> items, int rowStart,\n"
            ") {\n"
            "  _c50QueueMapBuilds++;\n"
            "  return {\n"
            "    for (var i = 0; i < items.length; i++)\n"
            "      items[i].id: _c50QueueEntry(i + rowStart),\n"
            "  };\n"
            "}\n"
        )
    source = exact(source, anchor, prelude + "\n" + anchor)
    if stock:
        return exact(
            source,
            "          if (key is! ValueKey<String>) return null;\n"
            "          return (rowIndices ??= {\n"
            "            for (var i = 0; i < items.length; i++) items[i].id: i + rowStart,\n"
            "          })[key.value];\n",
            "          if (key is! ValueKey<String>) return null;\n"
            "          _c50QueueLookups++;\n"
            "          return (rowIndices ??= _c50StockQueueIndexes(items, rowStart))[key.value];\n",
        )
    source = exact(
        source,
        "    if (indexes == null) {\n"
        "      indexes = <String, int>{};\n"
        "      for (var i = 0; i < rows.length; i++) {\n"
        "        final row = rows[i];\n",
        "    if (indexes == null) {\n"
        "      _c50QueueMapBuilds++;\n"
        "      indexes = <String, int>{};\n"
        "      for (var i = 0; i < rows.length; i++) {\n"
        "        _c50QueueMapEntries++;\n"
        "        final row = rows[i];\n",
    )
    return exact(
        source,
        "          if (key is! ValueKey<String>) return null;\n"
        "          final index = rowIndices.find(key.value);\n",
        "          if (key is! ValueKey<String>) return null;\n"
        "          _c50QueueLookups++;\n"
        "          final index = rowIndices.find(key.value);\n",
    )


def instrument_test(source: str) -> str:
    source = exact(
        source,
        "import 'package:animewitcher/features/library/presentation/downloads_screen.dart';\n",
        "import 'package:animewitcher/features/library/presentation/downloads_screen.dart';\n"
        "import 'package:animewitcher/features/library/presentation/widgets/downloads_tab.dart';\n",
    )
    return exact(
        source,
        "  Future<void> phase(String name, Future<void> Function() action) async {\n"
        "    await action();\n"
        "    debugPrintSynchronously('C50_ACTIVE_INDEX_PHASE $name');\n",
        "  Future<void> phase(String name, Future<void> Function() action) async {\n"
        "    c50QueueResetWork();\n"
        "    await action();\n"
        "    debugPrintSynchronously('C50_ACTIVE_INDEX_PHASE $name');\n"
        "    debugPrintSynchronously('C50_ACTIVE_INDEX_COUNTS $name ${c50QueueWork()}');\n",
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
            [
                "flutter", "test", "--no-pub", "--reporter", "expanded",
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
    counts = {}
    regular = []
    virtual = []
    for line in result.stdout.splitlines():
        if line.startswith("C50_ACTIVE_INDEX_COUNTS "):
            _, phase, builds, entries, lookups = line.split()
            assert phase not in counts
            counts[phase] = tuple(map(int, (builds, entries, lookups)))
        elif line.startswith("C50_ACTIVE_INDEX_TRACE "):
            regular.append(json.loads(line.split(" ", 1)[1]))
        elif line.startswith("C50_ACTIVE_INDEX_VIRTUAL_TRACE "):
            virtual.append(json.loads(line.split(" ", 1)[1]))

    assert set(counts) == set(SAME_SNAPSHOT + OTHER), counts
    for phase in SAME_SNAPSHOT + OTHER:
        builds, entries, lookups = counts[phase]
        if phase in SAME_SNAPSHOT:
            # The widget has actual mounted keyed rows. The witness never
            # directly pokes their delegate while one of these phases runs.
            assert lookups > 0, (phase, counts[phase])
            if args.stock:
                assert builds >= (16 if phase == "toggle-selection" else 1)
                assert entries == 400 * builds
            else:
                assert (builds, entries) == (0, 0)
        elif phase == "control-duplicate":
            assert (builds, entries) == (0, 0)
        else:
            # A replaced inventory or a virtual ID has no reusable map. The
            # actual UI must reconcile those keys exactly as before.
            assert builds >= 1 and entries == 400 * builds and lookups > 0
        print(f"C50_ACTIVE_INDEX_WORK {variant} {phase} "
              f"{builds} {entries} {lookups}")

    assert len(regular) == len(virtual) == 1
    assert all(len(row["frame"]) == 64 for row in regular[0] + virtual[0])
    assert len(regular[0]) >= 17 and len(virtual[0]) == 2
    stable = json.dumps(
        {"queue": regular[0], "virtual": virtual[0]},
        ensure_ascii=False,
        separators=(",", ":"),
    ).encode()
    print(f"C50_ACTIVE_INDEX_WIRE {len(regular[0])} {len(virtual[0])} "
          f"{hashlib.sha256(stable).hexdigest()}")


if __name__ == "__main__":
    main()
