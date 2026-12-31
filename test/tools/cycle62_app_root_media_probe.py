#!/usr/bin/env python3
"""Pair actual MyApp builder work against unchanged live route/overlay wire."""

import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/main.dart"
TEST = ROOT / "test/app_root_media_query_work_test.dart"
WITNESS = TEST.with_name("cycle62_app_root_media_query_witness_test.dart")
MODES = ("phone", "tv")
PHASES = ("empty", "visible")


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


COUNTERS = """// Temporary paired CI-only actual app-root builder and MQ reads.
int _c62RootBuilderEntries = 0;
int _c62RootMediaReads = 0;

void c62ResetRootInsetWork() {
  _c62RootBuilderEntries = 0;
  _c62RootMediaReads = 0;
}

String c62RootInsetWork() =>
    '$_c62RootBuilderEntries $_c62RootMediaReads';

"""


def instrument(source: str, stock: bool) -> str:
    anchor = "class MyApp extends ConsumerStatefulWidget {"
    assert source.count(anchor) == 1
    start = source.index(anchor)
    head = source[:start]
    tail = source[start:]
    stock_read = "\n        final mq = MediaQuery.of(context);\n"
    tv_read = "\n          final mq = MediaQuery.of(context);\n"
    assert (stock_read in tail) == stock
    assert (tv_read in tail) != stock
    tail = exact(
        tail,
        "      builder: (context, child) {\n",
        "      builder: (context, child) {\n"
        "        _c62RootBuilderEntries++;\n",
    )
    indent = "        " if stock else "          "
    tail = exact(
        tail,
        "\n" + indent + "final mq = MediaQuery.of(context);\n",
        "\n" + indent + "_c62RootMediaReads++;\n"
        + indent + "final mq = MediaQuery.of(context);\n",
    )
    return head + COUNTERS + tail


def instrument_test(source: str) -> str:
    source = exact(
        source,
        "        // C62_ROOT_INSET_COUNT_BEGIN\n",
        "        // C62_ROOT_INSET_COUNT_BEGIN\n"
        "        c62ResetRootInsetWork();\n",
    )
    return exact(
        source,
        "        // C62_ROOT_INSET_COUNT_END\n",
        "        // C62_ROOT_INSET_COUNT_END\n"
        "        debugPrintSynchronously(\n"
        "          'C62_ROOT_ACTUAL $mode $phase ${c62RootInsetWork()}',\n"
        "        );\n",
    )


def verify(output: str, stock: bool) -> None:
    actual = {}
    config = {}
    wires = {}
    for line in output.splitlines():
        if line.startswith("C62_ROOT_ACTUAL "):
            _, mode, phase, entries, reads = line.split()
            key = (mode, phase)
            assert key not in actual, key
            actual[key] = tuple(map(int, (entries, reads)))
        elif line.startswith("C62_ROOT_CONFIGS "):
            _, mode, phase, passes, apple, effects, toast = line.split()
            key = (mode, phase)
            assert key not in config, key
            config[key] = tuple(map(int, (passes, apple, effects, toast)))
        elif line.startswith("C62_ROOT_WIRE "):
            _, mode, samples, rasters, digest = line.split()
            assert mode not in wires, mode
            assert (int(samples), int(rasters)) == (65, 17)
            assert re.fullmatch(r"[0-9a-f]{64}", digest), digest
            wires[mode] = (samples, rasters, digest)

    keys = {(mode, phase) for mode in MODES for phase in PHASES}
    assert set(actual) == set(config) == keys, (actual, config)
    assert set(wires) == set(MODES), wires
    variant = "stock" if stock else "candidate"
    for mode in MODES:
        for phase in PHASES:
            key = (mode, phase)
            entries, reads = actual[key]
            passes, apple, effects, toast = config[key]
            assert passes == 30, config[key]
            if stock or mode == "tv":
                assert entries >= passes and reads == entries, actual[key]
                assert (apple, effects, toast) == (passes,) * 3, config[key]
            else:
                # Never-TV roots avoid this full inherited dependency.
                # A small unrelated rebuild is allowed, but the measured
                # reduction must still remove at least 56 of 60 rebuilds.
                assert reads == 0 and entries <= 2, actual[key]
                assert apple == effects == toast <= entries, config[key]
            print(f"C62_ROOT_COUNTS {variant} {mode} {phase} "
                  f"{passes} {entries} {reads} {apple} {effects} {toast}")
            if mode == "tv":
                print(f"C62_ROOT_PAIRED_TV_WORK {phase} "
                      f"{passes} {entries} {reads} {apple} {effects} {toast}")
        print(f"C62_ROOT_PAIRED_WIRE {mode} {' '.join(wires[mode])}")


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
                "--reporter", "expanded", "--name", "C62 actual MyApp",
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
