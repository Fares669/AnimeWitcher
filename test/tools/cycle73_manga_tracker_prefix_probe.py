#!/usr/bin/env python3
"""Actual recovered manga tracker cleanup parser/ownership work.

Same real DownloadManager fixture on pinned stock and candidate. Count only
the existing _forgetHandle loop, not the unrelated startup index/parser.
Capture actual removed map/subscription entries and prove exact retained
ownership/order; all instrumentation is temporary and restored in finally.
"""
import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/services/download_v2/download_manager_v2.dart"
TEST = ROOT / "test/core/services/download_v2/download_startup_recovered_index_test.dart"
WITNESS = TEST.with_name("cycle73_manga_tracker_prefix_witness_test.dart")


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


def instrument(source: str, stock: bool) -> str:
    start = "  void _forgetHandle(String taskId) {\n"
    end = "\n  Future<DownloadTransportHandle?> _exactHandle(String taskId) async {"
    assert source.count(start) == source.count(end) == 1
    i, j = source.index(start), source.index(end)
    assert i < j
    method = source[i:j]
    method = exact(
        method, start,
        start + "    c73ForgetCalls++;\n",
    )
    visits = "      for (final id in _handlesByTaskId.keys) {\n"
    parse = "        final child = parseDownloadTaskIdentityV2(id);\n"
    guard = "        if (!id.startsWith(logicalPrefix)) continue;\n"
    method = exact(method, visits, visits + "        c73Visits++;\n")
    method = exact(method, parse, "        c73Parses++;\n" + parse)
    if stock:
        assert guard not in method and "logicalPrefix" not in method
    else:
        method = exact(method, guard, "        c73PrefixChecks++;\n" + guard)
    method = exact(
        method,
        """      _handlesByTaskId.remove(id);
      _lastParentSpeedAtMillis.remove(id);
      final subscription = _subscriptionsByTaskId.remove(id);
      if (subscription != null) unawaited(subscription.cancel());""",
        """      final removedHandle = _handlesByTaskId.remove(id);
      final removedSpeed = _lastParentSpeedAtMillis.remove(id);
      final subscription = _subscriptionsByTaskId.remove(id);
      if (subscription != null) unawaited(subscription.cancel());
      c73RetiredEntries.add([
        taskId, id, removedHandle != null, removedSpeed != null,
        subscription != null, _handlesByTaskId.containsKey(id),
        _lastParentSpeedAtMillis.containsKey(id),
        _subscriptionsByTaskId.containsKey(id),
      ]);""",
    )
    source = source[:i] + method + source[j:]
    anchor = "final class DownloadManagerV2 {"
    return exact(
        source, anchor,
        """// Temporary paired CI only; not shipped.
int c73ForgetCalls = 0;
int c73Visits = 0;
int c73Parses = 0;
int c73PrefixChecks = 0;
final c73RetiredEntries = <List<Object?>>[];
void c73Reset() {
  c73ForgetCalls = c73Visits = c73Parses = c73PrefixChecks = 0;
  c73RetiredEntries.clear();
}

""" + anchor,
    )


def instrument_test(source: str, stock: bool) -> str:
    old = """  print('C73_FIXTURE_EXPECTED $name ${expectedRetirements.length} '
      '$expectedCalls $expectedVisits $expectedPrefixParses '
      '$expectedSubscriptions $expectedSpeeds');"""
    expected_parses = "expectedVisits" if stock else "expectedPrefixParses"
    expected_checks = "0" if stock else "expectedVisits"
    new = f"""  expect(c73ForgetCalls, expectedCalls, reason: name);
  expect(c73Visits, expectedVisits, reason: name);
  expect(c73Parses, {expected_parses}, reason: name);
  expect(c73PrefixChecks, {expected_checks}, reason: name);
  expect(c73RetiredEntries.map((row) => row[1]),
      orderedEquals(expectedRetirements), reason: name);
  expect(c73RetiredEntries.every((row) => row[2] == true &&
      row[5] == false && row[6] == false && row[7] == false),
      isTrue, reason: 'actual selected map entries removed: $name');
  final subscriptions = c73RetiredEntries.where((row) => row[4] == true).length;
  final speeds = c73RetiredEntries.where((row) => row[3] == true).length;
  expect(subscriptions, expectedSubscriptions, reason: name);
  expect(speeds, expectedSpeeds, reason: name);
  final digest = sha256.convert(utf8.encode(jsonEncode(c73RetiredEntries)));
  // ignore: avoid_print
  print('C73_TRACKER_PHASE $name $c73ForgetCalls $c73Visits $c73Parses '
      '$c73PrefixChecks ${{c73RetiredEntries.length}} $subscriptions $speeds $digest');
  c73Reset();"""
    return exact(source, old, new)


def parse(log: str) -> tuple[dict, str]:
    phases = {}
    wire = []
    for line in log.splitlines():
        if line.startswith("C73_TRACKER_PHASE "):
            _, name, *fields = line.split()
            assert name not in phases and len(fields) == 8, (name, fields)
            digest = fields[-1]
            assert re.fullmatch(r"[0-9a-f]{64}", digest), digest
            phases[name] = (tuple(map(int, fields[:-1])), digest)
        elif line.startswith("C73_CLEANUP_WIRE "):
            _, digest = line.split()
            assert re.fullmatch(r"[0-9a-f]{64}", digest), digest
            wire.append(digest)
    assert len(wire) == 1, wire
    return phases, wire[0]


def verify(log: str, stock: bool) -> tuple[dict, str]:
    phases, wire = parse(log)
    # Actual tracker-loop calls, raw key visits, full parse calls on
    # candidate, selected IDs, removed subscriptions, removed speed rows.
    # 763 initial recovered IDs; 12 groups of 5 retired before retry.
    expected = {
        "startup": (12, 8826, 144, 60, 0, 0),
        "stale-retry": (0, 0, 0, 0, 0, 0),
        "retry": (1, 703, 12, 5, 1, 1),
        "late-and-live": (0, 0, 0, 0, 0, 0),
        "cancel": (1, 699, 8, 2, 1, 1),
        "video": (1, 0, 0, 1, 1, 1),
        "legacy": (1, 0, 0, 1, 1, 1),
        "denied": (0, 0, 0, 0, 0, 0),
    }
    assert list(phases) == list(expected), phases
    for name, (calls, visits, candidate_parses, selected, subs, speeds) in expected.items():
        wanted = (
            calls, visits, visits if stock else candidate_parses,
            0 if stock else visits, selected, subs, speeds,
        )
        assert phases[name][0] == wanted, (name, phases[name], wanted)
    return phases, wire


def compare(stockpath: Path, candidatepath: Path) -> None:
    old, old_wire = verify(stockpath.read_text(), True)
    new, new_wire = verify(candidatepath.read_text(), False)
    assert old_wire == new_wire, (old_wire, new_wire)
    for name in old:
        assert old[name][1] == new[name][1], (name, old[name], new[name])
    print("C73 actual cleanup parser gate passed:",
          {name: (old[name][0][2], new[name][0][2]) for name in old})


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
    assert not WITNESS.exists(), WITNESS
    try:
        SOURCE.write_text(instrument(original, args.stock))
        WITNESS.write_text(witness)
        result = subprocess.run(
            [
                "flutter", "test", "--no-pub",
                "--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key",
                "--reporter", "expanded",
                "--plain-name",
                "C73 real chapter tracker cleanup preserves exact recovery and control ownership",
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
    phases, wire = verify(result.stdout, args.stock)
    variant = "stock" if args.stock else "candidate"
    for name in phases:
        counts, digest = phases[name]
        print(f"C73_TRACKER_COUNTS {variant} {name} " + " ".join(map(str, counts)))
        print(f"C73_TRACKER_PAIRED_WIRE {name} {digest}")
    print(f"C73_CLEANUP_PAIRED_WIRE {wire}")


if __name__ == "__main__":
    main()
