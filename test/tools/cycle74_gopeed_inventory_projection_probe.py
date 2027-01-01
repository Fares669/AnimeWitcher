#!/usr/bin/env python3
"""Paired actual GopeedTask decode/copy work on a real 16-page chapter.

Only the native transport is mocked. Both versions decode the identical
inventory and drive actual page starts, file validation, completion events
and manifest publication. Count actual completed task construction and
Map.unmodifiable calls; copied entries are the lengths of the fresh typed
maps fed to those copying factories, not a heap or device-memory estimate.
Nested Error/Progress counts are original factory entries (including errors).
"""

import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/services/gopeed/gopeed_models.dart"
TEST = ROOT / "test/core/services/gopeed/gopeed_download_gateway_test.dart"
WITNESS = TEST.with_name("cycle74_gopeed_inventory_witness_test.dart")

# Rows decoded, completed Task models, completed immutable map copies,
# copied key/value pairs, Error factory calls, Progress factory calls.
EXPECTED = {
    "chapter": ((9720, 9720, 19440, 39240, 960, 9720),
                (9720, 0, 0, 0, 960, 9720)),
    "targeted": ((24, 24, 48, 32, 4, 4),
                 (24, 2, 4, 6, 4, 4)),
    "public": ((6, 6, 12, 8, 1, 1),
               (6, 6, 12, 8, 1, 1)),
    "late-before": ((8, 4, 8, 4, 1, 0),
                    (8, 4, 8, 4, 1, 0)),
    "late-after": ((4, 2, 8, 4, 0, 0),
                   (4, 2, 4, 2, 0, 0)),
    "envelopes": ((0, 0, 0, 0, 0, 0),
                  (0, 0, 0, 0, 0, 0)),
    "custom": ((4, 4, 8, 12, 4, 4),
               (4, 2, 4, 6, 4, 4)),
    "custom-errors": ((4, 0, 4, 6, 4, 4),
                      (4, 0, 2, 3, 4, 4)),
    "owner": ((4, 3, 8, 4, 0, 3),
              (4, 2, 4, 2, 0, 3)),
}


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


def instrument(source: str, stock: bool) -> str:
    # Real Task and map construction callsites only. Count the old Task
    # after its full constructor arguments have succeeded, not at entry.
    start = source.index("final class GopeedTask {")
    end = source.index("final class GopeedFileRuntimeStatus {", start)
    section = source[start:end]
    if stock:
        section = exact(section,
            "  factory GopeedTask.fromJson(Map<String, dynamic> json) {\n",
            "  factory GopeedTask.fromJson(Map<String, dynamic> json) {\n"
            "    c74Rows++;\n")
        assert "fromJsonForAwId" not in section
    else:
        section = exact(section,
            "    bool keepMatch = true,\n  }) {\n",
            "    bool keepMatch = true,\n  }) {\n    c74Rows++;\n")
        assert "fromJsonForAwId" in section
    for name in ("headers", "labels"):
        section = exact(section,
            f"Map<String, String>.unmodifiable({name})",
            f"_c74CountedFreeze({name})")
    section = exact(section, "    return GopeedTask(\n",
                    "    final c74Task = GopeedTask(\n")
    assert section.endswith("    );\n  }\n}\n\n"), section[-100:]
    section = section[:-len("    );\n  }\n}\n\n")] + (
        "    );\n    c74Tasks++;\n    return c74Task;\n  }\n}\n\n"
    )
    source = source[:start] + section + source[end:]
    for factory, counter in (
        ("GopeedTaskError", "c74Errors"),
        ("GopeedTaskProgress", "c74Progress"),
    ):
        anchor = f"  factory {factory}.fromJson(Map<String, dynamic> json) {{\n"
        source = exact(source, anchor, anchor + f"    {counter}++;\n")
    return exact(source, "import 'dart:async';\n",
        "import 'dart:async';\n"
        """
int c74Rows = 0, c74Tasks = 0, c74Copies = 0, c74Entries = 0,
    c74Errors = 0, c74Progress = 0;

void c74Reset() {
  c74Rows = c74Tasks = c74Copies = c74Entries = c74Errors = c74Progress = 0;
}

String c74Work() => '$c74Rows $c74Tasks $c74Copies $c74Entries '
    '$c74Errors $c74Progress';

Map<String, String> _c74CountedFreeze(Map<String, String> values) {
  final copy = Map<String, String>.unmodifiable(values);
  c74Copies++;
  c74Entries += values.length;
  return copy;
}
""")


def instrument_test(source: str, stock: bool) -> str:
    if stock:
        source = exact(source,
            """Future<GopeedTask?> _c74Find(GopeedClient client, String taskId) =>
    client.findTaskByAwId(taskId);""",
            """Future<GopeedTask?> _c74Find(GopeedClient client, String taskId) async {
  final tasks = await client.listTasks();
  for (final task in tasks) {
    final awId = task.awTaskId;
    if (awId == null) continue;
    if (awId == taskId) return task;
  }
  return null;
}""")
        source = exact(source,
            """}) => GopeedTask.fromJsonForAwId(row, taskId, keepMatch: keepMatch);""",
            """}) {
  final task = GopeedTask.fromJson(row);
  final awId = task.awTaskId;
  return keepMatch && awId != null && awId == taskId ? task : null;
}""")
    for name in EXPECTED:
        marker = name.upper().replace("-", "_")
        begin = f"// C74_{marker}_BEGIN"
        end = f"// C74_{marker}_END"
        source = exact(source, begin, begin + "\n    c74Reset();")
        source = exact(source, end,
            end + f"\n    print('C74_PHASE {name} ${{c74Work()}}');")
    return source


def verify(log: str, stock: bool) -> tuple[dict, dict]:
    phases = {}
    wires = {}
    for line in log.splitlines():
        if line.startswith("C74_PHASE "):
            _, name, *values = line.split()
            assert name not in phases, name
            phases[name] = tuple(map(int, values))
        elif line.startswith("C74_WIRE "):
            _, name, digest = line.split()
            assert name not in wires and re.fullmatch(r"[0-9a-f]{64}", digest)
            wires[name] = digest
    # Flutter can schedule files independently, but these four tests are
    # from one actual file; check complete exact phase set.
    assert list(phases) == list(EXPECTED), phases
    for name, (old, new) in EXPECTED.items():
        wanted = old if stock else new
        assert phases[name] == wanted, (name, phases[name], wanted)
    assert list(wires) == ["chapter", "targeted", "custom", "owner"], wires
    return phases, wires


def compare(stockpath: Path, candidatepath: Path) -> None:
    old, old_wires = verify(stockpath.read_text(), True)
    new, new_wires = verify(candidatepath.read_text(), False)
    assert old_wires == new_wires, (old_wires, new_wires)
    print("C74 actual paired inventory gate passed:",
          {name: (old[name][1:4], new[name][1:4]) for name in old})


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    parser.add_argument("--compare", type=Path, nargs=2,
                        metavar=("STOCK_LOG", "CANDIDATE_LOG"))
    args = parser.parse_args()
    if args.compare:
        assert not args.stock
        compare(*args.compare)
        return

    original = SOURCE.read_text()
    witness = instrument_test(TEST.read_text(), args.stock)
    instrumented = instrument(original, args.stock)
    assert not WITNESS.exists(), WITNESS
    try:
        SOURCE.write_text(instrumented)
        WITNESS.write_text(witness)
        result = subprocess.run(
            ["flutter", "test", "--no-pub",
             "--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key",
             "--reporter", "expanded", "--name", "^C74 ",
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
    phases, wires = verify(result.stdout, args.stock)
    variant = "stock" if args.stock else "candidate"
    for name, values in phases.items():
        print(f"C74_INVENTORY_COUNTS {variant} {name} "
              + " ".join(map(str, values)))
    for name, digest in wires.items():
        print(f"C74_INVENTORY_PAIRED_WIRE {name} {digest}")


if __name__ == "__main__":
    main()
