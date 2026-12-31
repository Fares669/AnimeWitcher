#!/usr/bin/env python3
"""Measure actual hot-path calls only in temporary paired CI checkouts."""
from pathlib import Path
import sys


def replace(text, old, new):
    assert text.count(old) == 1, (old, text.count(old))
    return text.replace(old, new)


def edit(path, transform):
    p = Path(path)
    p.write_text(transform(p.read_text()))


mode = sys.argv[1]
assert mode in ("stock", "candidate")
stock = mode == "stock"


def canonical(text):
    text = replace(text, "part 'storage_service.g.dart';", """part 'storage_service.g.dart';

int debugCanonicalUrlCalls = 0;
int debugCanonicalUrlParseCalls = 0;
int debugCanonicalUrlRebuilds = 0;""")
    start = text.index("  String _canonicalMediaUrl(String rawUrl) {")
    end = text.index("  int _historyTimestamp(", start)
    body = text[start:end]
    body = replace(body, "  String _canonicalMediaUrl(String rawUrl) {",
                   "  String _canonicalMediaUrl(String rawUrl) {\n    debugCanonicalUrlCalls++;")
    body = replace(body, "    final uri = safeTryParseUri(value);",
                   "    debugCanonicalUrlParseCalls++;\n    final uri = safeTryParseUri(value);")
    body = replace(body, "      return Uri(",
                   "      debugCanonicalUrlRebuilds++;\n      return Uri(")
    return text[:start] + body + text[end:]


edit("lib/core/storage/storage_service.dart", canonical)


def canonical_test(s):
    s = replace(s, "    // CANONICAL_NATIVE_URL_TRACE_BEGIN", """    // CANONICAL_NATIVE_URL_TRACE_BEGIN
    debugCanonicalUrlCalls = 0;
    debugCanonicalUrlParseCalls = 0;
    debugCanonicalUrlRebuilds = 0;""")
    return replace(s, "    // CANONICAL_NATIVE_URL_TRACE_END", """    // CANONICAL_NATIVE_URL_TRACE_END
    const stock = bool.fromEnvironment('CANONICAL_NATIVE_URL_STOCK');
    expect(debugCanonicalUrlCalls, (_ordinaryRows + _legacyRows) * _passes);
    expect(debugCanonicalUrlParseCalls,
        (stock ? _ordinaryRows + _legacyRows : _legacyRows) * _passes);
    expect(debugCanonicalUrlRebuilds,
        referenceRebuilds - (stock ? 0 : _ordinaryRows * _passes));
    debugPrint('CANONICAL_NATIVE_URL_COUNTS stock=$stock calls=$debugCanonicalUrlCalls '
        'parses=$debugCanonicalUrlParseCalls rebuilds=$debugCanonicalUrlRebuilds');""")


edit("test/core/storage/canonical_native_watch_url_test.dart", canonical_test)


def cast(text):
    text = replace(text, "  final _summaryReads = <String, Future<_CastSummary?>>{};",
                   "  final _summaryReads = <String, Future<_CastSummary?>>{};\n"
                   "  int _debugHydrateCompletedFutures = 0;\n  int _debugHydrateWaitInputs = 0;")
    start = text.index("  Future<Map<String, _CastSummary?>> _hydrate(")
    end = text.index("  static List<Actor> _project(", start)
    body = text[start:end]
    if stock:
        body = replace(body, "        reads[id] = Future.value(cached.value);",
                       "        _debugHydrateCompletedFutures++;\n        reads[id] = Future.value(cached.value);")
    else:
        assert "reads[id] = Future.value(cached.value);" not in body
    body = replace(body, "    final values = await Future.wait(reads.values);",
                   "    _debugHydrateWaitInputs += reads.length;\n    final values = await Future.wait(reads.values);")
    return text[:start] + body + text[end:]


edit("lib/core/extensions/providers/animewitcher_native_cast.dart", cast)
edit("lib/core/extensions/providers/animewitcher_native_provider.dart", lambda s: replace(
    s, "  final _castCache = _AnimeWitcherCastCache();",
    """  final _castCache = _AnimeWitcherCastCache();
  int get debugCastHydrateCompletedFutures =>
      _castCache._debugHydrateCompletedFutures;
  int get debugCastHydrateWaitInputs => _castCache._debugHydrateWaitInputs;"""))
edit("test/core/extensions/providers/animewitcher_cast_hydrate_work_test.dart", lambda s: replace(
    s, "({int completed, int waits})? _counts(AnimeWitcherNativeProvider provider) =>\n    null;",
    """({int completed, int waits})? _counts(AnimeWitcherNativeProvider provider) => (
  completed: provider.debugCastHydrateCompletedFutures,
  waits: provider.debugCastHydrateWaitInputs,
);"""))
edit("lib/features/home/presentation/view_all_screen.dart", lambda s: replace(
    s, "  void _onScroll() {\n",
    "  void _onScroll() {\n    debugPrint('VIEW_ALL_SCROLL_DISPATCH_TRACE');\n"))
print(f"Cycle 37 {mode}: instrumented actual source call points")
