#!/usr/bin/env python3
"""Pair actual private-inbox scroll dispatch with its paging callback work.

The same offline inbox widget runs against each tree. Instrument only the
real paging callback and test-local phase reset/observation; preserve request
admission, source state and layout. Restore source even when the probe fails.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/features/notifications/presentation/animewitcher_notifications_screen.dart"
TEST = ROOT / "test/features/notifications/inbox_scroll_demand_work_test.dart"
WITNESS = TEST.with_name("cycle48_inbox_scroll_witness_test.dart")
PHASES = ("held-append", "append-error", "exhausted", "held-refresh")


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, old
    return source.replace(old, new, 1)


def instrument(source: str, stock: bool) -> str:
    assert ("bool _observingScroll = false;" not in source) == stock
    anchor = "class _NotificationsState\n"
    source = exact(
        source, anchor,
        "// Temporary paired CI-only callback count.\n"
        "int _c48InboxPageScrollCallbacks = 0;\n"
        "void c48InboxResetScrollWork() => _c48InboxPageScrollCallbacks = 0;\n"
        "int c48InboxScrollWork() => _c48InboxPageScrollCallbacks;\n\n"
        + anchor,
    )
    return exact(
        source,
        "  void _onScroll() {\n",
        "  void _onScroll() {\n    _c48InboxPageScrollCallbacks++;\n",
    )


def instrument_test(source: str) -> str:
    source = exact(
        source,
        "    Future<void> sweep(String phase) async {\n",
        "    Future<void> sweep(String phase) async {\n"
        "      c48InboxResetScrollWork();\n",
    )
    return exact(
        source,
        "      debugPrintSynchronously('C48_INBOX_OFFSETS $phase $dispatches');\n",
        "      debugPrintSynchronously('C48_INBOX_OFFSETS $phase $dispatches');\n"
        "      debugPrintSynchronously('C48_INBOX_CALLBACKS $phase ${c48InboxScrollWork()}');\n",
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
            cwd=ROOT, capture_output=True, text=True, timeout=300,
        )
    finally:
        SOURCE.write_text(original)
        if WITNESS.exists():
            WITNESS.unlink()

    print(result.stdout, end="")
    print(result.stderr, end="")
    result.check_returncode()

    traces = []
    offsets = {}
    callbacks = {}
    for line in result.stdout.splitlines():
        if line.startswith("C48_INBOX_TRACE "):
            traces.append(json.loads(line.split(" ", 1)[1]))
        elif line.startswith("C48_INBOX_OFFSETS "):
            _, phase, count = line.split()
            assert phase not in offsets
            offsets[phase] = int(count)
        elif line.startswith("C48_INBOX_CALLBACKS "):
            _, phase, count = line.split()
            assert phase not in callbacks
            callbacks[phase] = int(count)

    assert set(offsets) == set(callbacks) == set(PHASES)
    for phase in PHASES:
        assert offsets[phase] >= 64
        assert callbacks[phase] == (offsets[phase] if args.stock else 0)
        print(f"C48_INBOX_COUNTS {variant} {phase} "
              f"{offsets[phase]} {callbacks[phase]}")

    assert len(traces) == 1
    rows = traces[0]
    assert [row["phase"] for row in rows] == [
        "held-append", "append-error", "exhausted", "exhausted-tail",
        "held-refresh", "replacement", "replacement-rearmed",
    ]
    assert all(row["visible"] and len(row["frame"]) == 64 for row in rows)
    stable = json.dumps(rows, ensure_ascii=False, separators=(",", ":")).encode()
    print(f"C48_INBOX_WIRE {len(rows)} {hashlib.sha256(stable).hexdigest()}")


if __name__ == "__main__":
    main()
