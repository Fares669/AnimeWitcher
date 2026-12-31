#!/usr/bin/env python3
"""Paired real profile Favorites scrolling, cursor and owner/visibility wire."""

import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/features/settings/presentation/widgets/animewitcher_profile_favorites.dart"
TEST = ROOT / "test/features/settings/presentation/animewitcher_profile_screen_test.dart"
WITNESS = TEST.with_name("cycle61_profile_favorites_scroll_witness_test.dart")
PHASES = ("held", "sparse", "exhausted")


def exact(source: str, old: str, new: str, count: int = 1) -> str:
    assert source.count(old) == count, (old, source.count(old), count)
    return source.replace(old, new)


COUNTERS = """
// Temporary paired CI-only actual paging and registration work.
int _c61FavoritesCallbacks = 0;
int _c61FavoritesExtents = 0;
int _c61FavoritesLoads = 0;
int _c61FavoritesAdds = 0;
int _c61FavoritesRemoves = 0;

void c61FavoritesResetScrollWork() {
  _c61FavoritesCallbacks = 0;
  _c61FavoritesExtents = 0;
  _c61FavoritesLoads = 0;
}

String c61FavoritesScrollWork() =>
    '$_c61FavoritesCallbacks $_c61FavoritesExtents $_c61FavoritesLoads';

double _c61FavoritesExtent(ScrollPosition position) {
  _c61FavoritesExtents++;
  return position.extentAfter;
}

void c61FavoritesResetListeners() {
  _c61FavoritesAdds = 0;
  _c61FavoritesRemoves = 0;
}

String c61FavoritesListenerWork() =>
    '$_c61FavoritesAdds $_c61FavoritesRemoves';

void _c61FavoritesAdd(ScrollController controller, VoidCallback listener) {
  controller.addListener(listener);
  _c61FavoritesAdds++;
}

void _c61FavoritesRemove(ScrollController controller, VoidCallback listener) {
  controller.removeListener(listener);
  _c61FavoritesRemoves++;
}

"""


def instrument(source: str, stock: bool) -> str:
    assert ("bool _observingScroll = false;" not in source) == stock
    source = exact(
        source,
        "  void _onScroll() {\n"
        "    if (_scroll.hasClients && _scroll.position.extentAfter <= 500) {\n",
        "  void _onScroll() {\n"
        "    _c61FavoritesCallbacks++;\n"
        "    if (_scroll.hasClients && _c61FavoritesExtent(_scroll.position) <= 500) {\n",
    )
    source = exact(
        source,
        "  Future<void> _load({bool reset = false}) async {\n",
        "  Future<void> _load({bool reset = false}) async {\n"
        "    _c61FavoritesLoads++;\n",
    )
    source = exact(
        source,
        "_scroll.addListener(_onScroll);",
        "_c61FavoritesAdd(_scroll, _onScroll);",
    )
    if stock:
        source = exact(
            source,
            """    _scroll
      ..removeListener(_onScroll)
      ..dispose();""",
            """    _c61FavoritesRemove(_scroll, _onScroll);
    _scroll.dispose();""",
        )
    else:
        source = exact(
            source,
            "_scroll.removeListener(_onScroll);",
            "_c61FavoritesRemove(_scroll, _onScroll);",
            2,
        )
    return exact(
        source,
        "class _ProfileFavoritesCatalogState extends State<_ProfileFavoritesCatalog> {\n",
        COUNTERS + "class _ProfileFavoritesCatalogState extends State<_ProfileFavoritesCatalog> {\n",
    )


def instrument_test(source: str) -> str:
    source = exact(
        source,
        "        var dispatches = 0;\n"
        "        void dispatched() => dispatches++;\n",
        "        c61FavoritesResetScrollWork();\n"
        "        var dispatches = 0;\n"
        "        void dispatched() => dispatches++;\n",
    )
    source = exact(
        source,
        "        print('C61_FAVORITES_OFFSETS $phase $dispatches');",
        "        print('C61_FAVORITES_OFFSETS $phase $dispatches "
        "${c61FavoritesScrollWork()}');",
    )
    for phase in ("main", "owner"):
        source = exact(
            source,
            f"      // C61_LISTENER_SCOPE_BEGIN {phase}\n",
            f"      // C61_LISTENER_SCOPE_BEGIN {phase}\n"
            "      c61FavoritesResetListeners();\n",
        )
        source = exact(
            source,
            f"      // C61_LISTENER_SCOPE_END {phase}\n",
            f"      // C61_LISTENER_SCOPE_END {phase}\n"
            "      // ignore: avoid_print\n"
            f"      print('C61_FAVORITES_LISTENERS {phase} "
            "${c61FavoritesListenerWork()}');\n",
        )
    return source


def verify(output: str, stock: bool) -> None:
    phases = {}
    listeners = {}
    wires = []
    owners = []
    for line in output.splitlines():
        if line.startswith("C61_FAVORITES_OFFSETS "):
            _, name, dispatches, callbacks, extents, loads = line.split()
            assert name not in phases, name
            phases[name] = tuple(map(int, (dispatches, callbacks, extents, loads)))
        elif line.startswith("C61_FAVORITES_LISTENERS "):
            _, name, add, remove = line.split()
            assert name not in listeners, name
            listeners[name] = (int(add), int(remove))
        elif line.startswith("C61_FAVORITES_WIRE "):
            _, frames, digest = line.split()
            assert int(frames) == 10
            assert re.fullmatch(r"[0-9a-f]{64}", digest), digest
            wires.append((frames, digest))
        elif line.startswith("C61_FAVORITES_OWNER "):
            _, requests, digest = line.split()
            assert int(requests) >= 4
            assert re.fullmatch(r"[0-9a-f]{64}", digest), digest
            owners.append((requests, digest))

    assert list(phases) == list(PHASES), phases
    variant = "stock" if stock else "candidate"
    for name, values in phases.items():
        dispatches, callbacks, extents, loads = values
        assert dispatches >= 64, values
        assert callbacks == extents == (dispatches if stock else 0), values
        assert loads == 0, values
        print(f"C61_FAVORITES_COUNTS {variant} {name} {' '.join(map(str, values))}")
    # Five successful rearm gates: initial, two advancing empty pages,
    # explicit refresh, explicit retry. Old owner held one active subscription
    # before retirement; the replacement disposes while its cursor is open.
    assert listeners == (
        {"main": (1, 1), "owner": (2, 2)} if stock
        else {"main": (5, 5), "owner": (2, 2)}
    ), listeners
    assert len(wires) == len(owners) == 1
    print(f"C61_FAVORITES_REGISTRATION {variant} main "
          + " ".join(map(str, listeners["main"])) + " owner "
          + " ".join(map(str, listeners["owner"])))
    print(f"C61_FAVORITES_PAIRED_WIRE {' '.join(wires[0])}")
    print(f"C61_FAVORITES_PAIRED_OWNER {' '.join(owners[0])}")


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
                "--reporter", "expanded", "--name", "C61 actual public favorites",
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
