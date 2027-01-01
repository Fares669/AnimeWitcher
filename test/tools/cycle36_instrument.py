"""Paired actual decoder and reader work, only on disposable CI sources."""
from pathlib import Path
import sys

stock = sys.argv[1] == "stock"

def exact(s, a, b):
    assert s.count(a) == 1, (a, s.count(a))
    return s.replace(a,b)

p = Path("lib/core/account/animewitcher_account_service.dart")
s = p.read_text()
s = exact(s, "      final decoded = decoder.convert(raw);", "      debugWatchingDeleteDecodes++;\n      final decoded = decoder.convert(raw);")
s += "\nint debugWatchingDeleteDecodes=0;\n"
p.write_text(s)

p = Path("test/core/account/animewitcher_watching_delete_batch_test.dart")
s = p.read_text()
for name, expected in [("BATCH", 30 if stock else 1), ("DYNAMIC", 30 if stock else 4)]:
    marker = f"    // WATCHING_DELETE_{name}_TRACE_BEGIN"
    s = exact(s, marker, marker + "\n    debugWatchingDeleteDecodes=0;")
    marker = f"    // WATCHING_DELETE_{name}_TRACE_END"
    s = exact(s, marker, marker + f"\n    expect(debugWatchingDeleteDecodes, {expected});\n    debugPrint('WATCHING_DELETE_DECODES {name} stock={str(stock).lower()} decodes=$debugWatchingDeleteDecodes');")
p.write_text(s)

p = Path("lib/features/manga/reader/widgets/manga_continuous_reader.dart")
s = p.read_text()
s = exact(s, "import 'dart:collection';", "import 'dart:collection';\nimport 'dart:convert';\nimport 'package:crypto/crypto.dart';")
s = exact(s, "    return _projectedEntries =", "    final projected =")
s = exact(s, "        : _buildEntries();", "        : _buildEntries();\n" + r'''    _projectedEntries = projected;
    if (const bool.fromEnvironment('C36_SPLIT_WORK')) {
      final eager = projected is _OnDemandContinuousEntries
          ? 0
          : projected.length;
      // Runtime-created eager rows are exactly the retained row count. Lazy
      // row creation is separately observed at each actual operator[] call.
      print('C36_PROJECT pages=${key.pageCount} kind=${projected.runtimeType} rows=${projected.length} eager=$eager wide=${_wideImageSizes.length} seams=${_entryDividers!.length}');
    }
    if (const bool.fromEnvironment('C36_SPLIT_FULL_ROWS')) {
      // SEPARATE parity-only run: visiting every lazy row here would pollute
      // the real measured lazy-allocation count. Compare complete actual
      // materialized semantics and first-row anchors, not the class name.
      final signatures = <String>[];
      for (var i = 0; i < projected.length; i++) {
        final entry = projected[i];
        signatures.add('${entry.primaryIndex}:${entry.isDivider}:${entry.first?.pageIndex}:${entry.first?.slice.name}:${entry.second?.pageIndex}:${entry.second?.slice.name}');
      }
      // Cached projection is already assigned, so no recursion/reprojection.
      final anchors = List<int>.generate(key.pageCount, _spreadIndexForPage);
      final digest = sha256.convert(utf8.encode(signatures.join('|')));
      final anchorDigest = sha256.convert(utf8.encode(anchors.join(',')));
      print('C36_ROWS pages=${key.pageCount} rows=${projected.length} digest=$digest anchors=$anchorDigest');
    }
    return projected;''')
anchor = "  _ContinuousEntry operator [](int index) {"
assert s.count(anchor) == (2 if stock else 3), s.count(anchor)
s = s.replace(anchor, anchor + "\n" + r'''    if (const bool.fromEnvironment('C36_SPLIT_WORK')) {
      print('C36_LAZY_CREATE kind=$runtimeType row=$index');
    }''')
anchor = "          if (index >= entries.length) return widget.trailingPage!;"
s = exact(s, anchor, anchor + "\n" + r'''          if (const bool.fromEnvironment('C36_SPLIT_WORK')) {
            print('C36_VISIBLE_ROW kind=${entries.runtimeType} row=$index');
          }''')
p.write_text(s)
