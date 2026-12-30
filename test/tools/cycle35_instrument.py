"""Actual paired counters, applied only to disposable/restored CI sources."""
from pathlib import Path
import re
import sys

stock = sys.argv[1] == "stock"

def exact(s,a,b):
    assert s.count(a) == 1, (a,s.count(a))
    return s.replace(a,b)

p=Path("lib/core/storage/storage_service.dart")
s=p.read_text()
a=s.index("  Future<void> saveContinueWatchingProgress(")
b=s.index("  static bool _sameContinueWatchingRow(",a)
part=exact(s[a:b],"Map<dynamic, dynamic>.from(existing)","_debugPreviousCheckpointCopy(existing)")
s=s[:a]+part+s[b:]
s+="""
int debugCheckpointPreviousCopies=0;
int debugCheckpointPreviousFields=0;
Map<dynamic,dynamic> _debugPreviousCheckpointCopy(Map raw) {
  final copy=Map<dynamic,dynamic>.from(raw);
  debugCheckpointPreviousCopies++;
  debugCheckpointPreviousFields+=copy.length;
  return copy;
}
"""
p.write_text(s)
p=Path("test/core/storage/continue_checkpoint_metadata_snapshot_test.dart")
s=p.read_text()
s=exact(s,"    // CONTINUE_CHECKPOINT_METADATA_TRACE_BEGIN","""    // CONTINUE_CHECKPOINT_METADATA_TRACE_BEGIN
    debugCheckpointPreviousCopies = 0;
    debugCheckpointPreviousFields = 0;""")
s=exact(s,"    // CONTINUE_CHECKPOINT_METADATA_TRACE_END",f"""    // CONTINUE_CHECKPOINT_METADATA_TRACE_END
    expect(debugCheckpointPreviousCopies, {240 if stock else 1});
    expect(debugCheckpointPreviousFields, {6240 if stock else 26});
    debugPrint('CONTINUE_CHECKPOINT_METADATA_COPIES stock={str(stock).lower()} copies=$debugCheckpointPreviousCopies fields=$debugCheckpointPreviousFields');""")
p.write_text(s)

p=Path("lib/core/extensions/providers/animewitcher_native_provider.dart")
s=p.read_text()
a="  bool _isEcchiTag(String value) {"
s=exact(s,a,"""  int _debugEcchiTagClassifications = 0;
  int get debugEcchiTagClassifications => _debugEcchiTagClassifications;

  bool _isEcchiTag(String value) {
    _debugEcchiTagClassifications++;""")
p.write_text(s)
p=Path("test/core/extensions/providers/animewitcher_ecchi_classification_work_test.dart")
p.write_text(exact(p.read_text(),"int? _count(AnimeWitcherNativeProvider provider) => null;","int? _count(AnimeWitcherNativeProvider provider) => provider.debugEcchiTagClassifications;"))

p=Path("lib/features/home/presentation/widgets/continue_watching_card.dart")
s=p.read_text()
s=exact(s,"show kIsWeb, defaultTargetPlatform, TargetPlatform;","show kIsWeb, defaultTargetPlatform, TargetPlatform, debugPrint;")
a=s.index("class _ContinueWatchingScrimPainter extends CustomPainter")
part=s[a:]
part=exact(part,"    if (size.isEmpty) return;","""    if (size.isEmpty) return;
    debugPrint('C35_PROBE_PAINT $fadeHeight ${size.width} ${size.height}');""")
if stock:
    part=exact(part,"    final paint = Paint()","""    debugPrint('C35_PROBE_SHADER $fadeHeight ${size.width} ${size.height}');
    final paint = Paint()""")
else:
    part=exact(part,"      (_paint ??= Paint()).shader = ui.Gradient.linear(","""      debugPrint('C35_PROBE_SHADER $fadeHeight ${size.width} ${size.height}');
      (_paint ??= Paint()).shader = ui.Gradient.linear(""")
p.write_text(s[:a]+part)

p=Path("lib/features/player/data/upscaling_preview_renderer.dart")
s=p.read_text()
s=exact(s,"  for (final pixel in enhanced) {","""  img.Pixel? observedReference;
  var referenceSamples = 0;
  var referenceViews = 0;
  try {
  for (final pixel in enhanced) {""")
pat=r'^    final before = original\.getPixel\(pixel\.x, pixel\.y(?:, referencePixel)?\);$'
m=re.search(pat,s,re.M)
assert m
s=s[:m.end()]+"""
    referenceSamples++;
    if (!identical(observedReference, before)) {
      observedReference = before;
      referenceViews++;
    }"""+s[m.end():]
a="  return anyChanged && max - min > 12 && originalMax - originalMin > 12;"
s=exact(s,a,a+"""
  } finally {
    // ignore: avoid_print
    print('C35_PREVIEW_REFERENCE size=${width}x$height samples=$referenceSamples views=$referenceViews');
  }""")
p.write_text(s)
