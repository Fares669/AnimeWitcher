#!/usr/bin/env python3
"""Actual Gopeed gateway file-model and list work on pinned stock/candidate.

Run the same isolated fake-native transport and real Dart gateway at its
normal callback cadence. Counters wrap actual model/list construction
sites and successful field validation only. No persistent instrumentation.
"""

import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/services/gopeed/gopeed_models.dart"
TEST = ROOT / "test/core/services/gopeed/gopeed_download_gateway_test.dart"
WITNESS = TEST.with_name("cycle57_gopeed_status_projection_witness_test.dart")

COUNTERS = """
// Temporary paired CI-only actual per-file decode/construction counters.
int _c57Validated = 0;
int _c57FileModels = 0;
int _c57GrowingLists = 0;
int _c57FrozenLists = 0;

String c57StatusWork() =>
    '$_c57Validated $_c57FileModels $_c57GrowingLists $_c57FrozenLists';

GopeedFileRuntimeStatus _c57File({
  required int index,
  required int size,
  required int downloaded,
}) {
  VALIDATION_MARKER
  final result = GopeedFileRuntimeStatus(
    index: index,
    size: size,
    downloaded: downloaded,
  );
  _c57FileModels++;
  return result;
}

List<GopeedFileRuntimeStatus> _c57Growing(
  List<GopeedFileRuntimeStatus> rows,
) {
  _c57GrowingLists++;
  return rows;
}

List<GopeedFileRuntimeStatus> _c57Frozen(
  List<GopeedFileRuntimeStatus> rows,
) {
  final result = List<GopeedFileRuntimeStatus>.unmodifiable(rows);
  _c57FrozenLists++;
  return result;
}

"""


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


def instrument(source: str, stock: bool) -> str:
    # Invoke the actual constructors only after all existing argument
    # evaluation. A failed field conversion cannot count as a new model.
    source = exact(
        source,
        "    return GopeedFileRuntimeStatus(\n",
        "    return _c57File(\n",
    )
    source = exact(
        source,
        "List<GopeedFileRuntimeStatus>.unmodifiable(files)",
        "_c57Frozen(files)",
    )
    if stock:
        source = exact(
            source,
            """    final files = <GopeedFileRuntimeStatus>[
      if (rawFiles is List)
        for (final item in rawFiles)
          if (item is Map)
            GopeedFileRuntimeStatus.fromJson(item.cast<String, dynamic>()),
    ];""",
            """    final files = _c57Growing(<GopeedFileRuntimeStatus>[
      if (rawFiles is List)
        for (final item in rawFiles)
          if (item is Map)
            GopeedFileRuntimeStatus.fromJson(item.cast<String, dynamic>()),
    ]);""",
        )
    else:
        source = exact(
            source,
            "    final downloaded = _asInt(json['downloaded']) ?? 0;\n"
            "    if (!materialize) return null;\n",
            "    final downloaded = _asInt(json['downloaded']) ?? 0;\n"
            "    _c57Validated++;\n"
            "    if (!materialize) return null;\n",
        )
        source = exact(
            source,
            "        ? <GopeedFileRuntimeStatus>[\n",
            "        ? _c57Growing(<GopeedFileRuntimeStatus>[\n",
        )
        source = exact(
            source,
            "          ]\n        : const <GopeedFileRuntimeStatus>[];\n",
            "          ])\n        : const <GopeedFileRuntimeStatus>[];\n",
        )
    # Insert helpers after replacing original callsites to keep exact
    # anchors unique; only stock's constructor marks validation here.
    counters = COUNTERS.replace(
        "  VALIDATION_MARKER\n", "  _c57Validated++;\n" if stock else ""
    )
    return exact(
        source,
        "final class GopeedFileRuntimeStatus {\n",
        counters + "final class GopeedFileRuntimeStatus {\n",
    )


def instrument_test(source: str) -> str:
    return exact(
        source,
        "  print('C57_GOPEED_STATUS_PHASE $name $polls');",
        "  print('C57_GOPEED_STATUS_PHASE $name $polls ${c57StatusWork()}');",
    )


def verify(output: str, stock: bool) -> None:
    phases = {}
    wires = []
    for line in output.splitlines():
        if line.startswith("C57_GOPEED_STATUS_PHASE "):
            _, name, polls, validated, models, growing, frozen = line.split()
            assert name not in phases, name
            phases[name] = tuple(map(int, (polls, validated, models, growing, frozen)))
        elif line.startswith("C57_GOPEED_STATUS_WIRE "):
            _, polls, events, requests, summaries, digest = line.split()
            assert (int(polls), int(events), int(requests)) == (248, 245, 251)
            assert int(summaries) > 0
            assert re.fullmatch(r"[0-9a-f]{64}", digest), digest
            wires.append((polls, events, requests, summaries, digest))

    expected = {
        "recovered": (1, 1, 1, 1, 1) if stock else (1, 1, 0, 0, 0),
        "progress": (241, 241, 241, 241, 241) if stock else (241, 241, 0, 0, 0),
        # A valid file row precedes the malformed top-level status. On
        # stock its temporary growable list and row exist; no freeze yet.
        "malformed": (242, 242, 242, 242, 241) if stock else (242, 242, 0, 0, 0),
        "renewed": (243, 243, 243, 243, 242) if stock else (243, 243, 0, 0, 0),
        "completed": (244, 244, 244, 244, 243) if stock else (244, 244, 0, 0, 0),
        # Public full default on both revisions retains actual file models,
        # separate growable/frozen lists, and unmodified malformed errors.
        "public": (246, 246, 246, 246, 245) if stock else (246, 246, 2, 2, 2),
        "public-error": (248, 247, 247, 247, 245) if stock else (248, 247, 3, 3, 2),
    }
    assert list(phases) == list(expected), phases
    assert phases == expected, (phases, expected)
    assert len(wires) == 1, wires
    variant = "stock" if stock else "candidate"
    steady = tuple(a - b for a, b in zip(phases["progress"], phases["recovered"]))
    print(f"C57_GOPEED_STATUS_STEADY {variant} {' '.join(map(str, steady))}")
    print(f"C57_GOPEED_STATUS_WORK {variant} {' '.join(map(str, phases['completed']))}")
    print(f"C57_GOPEED_STATUS_PUBLIC {variant} {' '.join(map(str, phases['public-error']))}")
    print(f"C57_GOPEED_STATUS_PAIRED_WIRE {' '.join(wires[0])}")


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
                "--plain-name", "C57 actual Gopeed aggregate status preserves the native progress wire",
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
