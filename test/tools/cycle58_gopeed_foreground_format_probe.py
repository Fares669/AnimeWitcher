#!/usr/bin/env python3
"""Paired actual gateway/Android foreground notification formatting work.

Use the same fake-native adapter and real gateway/service on each pinned
revision. Count actual formatter entry and speed suffix entry; the test also
records every native running check, clock, text request, acknowledgement,
summary, snapshot and transport request. No retained production counters.
"""

import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/services/gopeed/gopeed_android_foreground_service.dart"
TEST = ROOT / "test/core/services/gopeed/gopeed_download_gateway_test.dart"
WITNESS = TEST.with_name("cycle58_gopeed_foreground_format_witness_test.dart")


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


def instrument(source: str) -> str:
    source = exact(
        source,
        "    final noun = activeCount == 1 ? 'download' : 'downloads';",
        "    _c58Notifications++;\n"
        "    final noun = activeCount == 1 ? 'download' : 'downloads';",
    )
    source = exact(
        source,
        "  static String _formatSpeed(double bytesPerSec) {\n",
        "  static String _formatSpeed(double bytesPerSec) {\n"
        "    _c58SpeedSuffixes++;\n",
    )
    return exact(
        source,
        "/// Manages the Android `dataSync` foreground service keeping `libgopeed` alive",
        "// Temporary paired CI-only counters at the actual formatting sites.\n"
        "int _c58Notifications = 0;\n"
        "int _c58SpeedSuffixes = 0;\n"
        "String c58ForegroundWork() => '$_c58Notifications $_c58SpeedSuffixes';\n\n"
        "/// Manages the Android `dataSync` foreground service keeping `libgopeed` alive",
    )


def instrument_test(source: str) -> str:
    return exact(
        source,
        "  print('C58_FOREGROUND_PHASE $name ${adapter.checks} ${adapter.clocks}');",
        "  print('C58_FOREGROUND_PHASE $name ${adapter.checks} ${adapter.clocks} "
        "${c58ForegroundWork()}');",
    )


def verify(output: str, stock: bool) -> None:
    phases = {}
    wires = []
    for line in output.splitlines():
        if line.startswith("C58_FOREGROUND_PHASE "):
            _, name, checks, clocks, notifications, suffixes = line.split()
            assert name not in phases, name
            phases[name] = tuple(map(int, (checks, clocks, notifications, suffixes)))
        elif line.startswith("C58_FOREGROUND_WIRE "):
            _, digest = line.split()
            assert re.fullmatch(r"[0-9a-f]{64}", digest), digest
            wires.append(digest)

    # The native running check and clock samples are not optimized away.
    # Gateway callbacks: initial 1, hidden 240, preference update + changing
    # 120, terminal+disposal 2 idle calls. Only formatting work can differ.
    expected = {
        "initial": (1, 1, 1, 0),
        "hidden": (241, 241, 241, 0) if stock else (241, 241, 1, 0),
        "changing": (362, 362, 362, 121) if stock else (362, 362, 62, 61),
        "terminal": (363, 362, 362, 121) if stock else (363, 362, 62, 61),
        "disposed": (364, 362, 362, 121) if stock else (364, 362, 62, 61),
    }
    # Exact deltas from each control: checks, clocks, stock text, stock
    # speed, candidate text, candidate speed. Rejected rounded values are
    # intentionally formatted again: only the truly acknowledged raw value
    # can skip, and every native/clock error retains the old semantics.
    controls = [
        ("start", 1, 1, 1, 0, 1, 0),
        ("throttle", 1, 1, 1, 1, 0, 0),
        ("hidden-zero", 1, 1, 1, 0, 0, 0),
        ("hidden-negative-zero", 1, 1, 1, 0, 0, 0),
        ("hidden-infinite-negative", 1, 1, 1, 0, 0, 0),
        ("first-speed", 1, 1, 1, 1, 1, 1),
        ("backward-clock", 1, 1, 1, 1, 0, 0),
        ("clock-reaches-throttle", 1, 1, 1, 1, 1, 1),
        ("exact-ack-speed", 1, 1, 1, 1, 0, 0),
        ("rounded-not-ack-speed", 1, 1, 1, 1, 1, 1),
        ("different-speed", 1, 1, 1, 1, 1, 1),
        ("count-bypasses-throttle", 1, 1, 1, 1, 1, 1),
        ("external-restart", 1, 1, 1, 1, 1, 1),
        ("count-one", 1, 1, 1, 1, 1, 1),
        ("failed-update", 1, 1, 1, 1, 1, 1),
        ("failed-throttled", 1, 1, 1, 1, 0, 0),
        ("failed-old-ack", 1, 1, 1, 1, 1, 1),
        ("failed-retry", 1, 1, 1, 1, 1, 1),
        ("missing-check", 1, 0, 0, 0, 0, 0),
        ("missing-retry", 1, 1, 1, 1, 1, 1),
        ("platform-update", 1, 1, 1, 1, 1, 1),
        ("platform-old-ack", 1, 1, 1, 1, 1, 1),
        ("platform-retry", 1, 1, 1, 1, 1, 1),
        ("nan", 1, 1, 1, 1, 1, 1),
        ("nan-repeat", 1, 1, 1, 1, 1, 1),
        ("positive-infinity", 1, 1, 1, 1, 1, 1),
        ("infinity-repeat", 1, 1, 1, 1, 0, 0),
        ("finite-huge", 1, 1, 1, 1, 1, 1),
        ("idle", 1, 0, 0, 0, 0, 0),
        ("failed-start", 1, 1, 1, 1, 1, 1),
        ("failed-start-throttled", 1, 1, 1, 1, 0, 0),
        ("failed-start-retry", 1, 1, 1, 1, 1, 1),
        ("clock-error", 1, 1, 1, 1, 0, 0),
        ("clock-error-retry", 1, 1, 1, 1, 0, 0),
        ("native-error", 1, 1, 1, 1, 1, 1),
        ("native-error-old-ack", 1, 1, 1, 1, 0, 0),
        ("serialized", 3, 3, 3, 3, 2, 2),
        ("final-stop", 1, 0, 0, 0, 0, 0),
    ]
    checks, clocks = 0, 0
    _, _, notifications, suffixes = expected["disposed"]
    for name, new_checks, new_clocks, st, ss, ct, cs in controls:
        checks += new_checks
        clocks += new_clocks
        notifications += st if stock else ct
        suffixes += ss if stock else cs
        expected[name] = (checks, clocks, notifications, suffixes)

    assert list(phases) == list(expected), phases
    for name, values in expected.items():
        assert phases[name] == values, (name, phases[name], values)
    assert len(wires) == 1, wires
    variant = "stock" if stock else "candidate"
    hidden = phases["hidden"]
    initial = phases["initial"]
    changing = phases["changing"]
    print(f"C58_FOREGROUND_HIDDEN {variant} "
          + " ".join(str(a - b) for a, b in zip(hidden, initial)))
    print(f"C58_FOREGROUND_CHANGING {variant} "
          + " ".join(str(a - b) for a, b in zip(changing, hidden)))
    print(f"C58_FOREGROUND_WORK {variant} "
          + " ".join(map(str, phases["disposed"])))
    print(f"C58_FOREGROUND_CONTROLS {variant} "
          + " ".join(map(str, phases["final-stop"])))
    print(f"C58_FOREGROUND_PAIRED_WIRE {wires[0]}")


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
            [
                "flutter", "test", "--no-pub",
                "--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key",
                "--reporter", "expanded",
                "--plain-name",
                "C58 actual Gopeed foreground formatting preserves the native adapter wire",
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
