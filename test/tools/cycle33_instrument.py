"""Temporary, paired instrumentation for Cycle 33 CI only.

The workflow restores these source files before the uninstrumented suite.
"""
from pathlib import Path
import sys

stock = sys.argv[1] == "stock"
network = Path("lib/core/storage/witanime_library_service.dart")
source = network.read_text()
a = "  final Uri _origin;"
assert source.count(a) == 1
assert source.count("html.parse(") == (5 if stock else 4)
source = source.replace("html.parse(", "_parseLibraryDocument(")
source = source.replace(a, a + """
  int _debugLibraryDocumentParses = 0;
  int get debugLibraryDocumentParses => _debugLibraryDocumentParses;
  dom.Document _parseLibraryDocument(String body) {
    _debugLibraryDocumentParses++;
    return html.parse(body);
  }
""")
network.write_text(source)

p=Path('lib/features/manga/reader/subsampling/ffi_image_decoder.dart')
s=p.read_text()
s=s.replace("import 'dart:async';", "import 'dart:async';\nimport 'dart:collection';", 1)
a=s.index('  static Future<void> _cIsolateEntryPoint(')
b=s.index('  Future<DecodeResult?> decodeRegionAsync(',a)
part=s[a:b]
def repl(old,new,n=1):
    global part
    assert part.count(old)==n,(old,part.count(old),n)
    part=part.replace(old,new)
if stock:
    repl('final Map<String, Pointer<Opaque>> cachedContexts = {};','final cachedContexts = _C33Map<String, Pointer<Opaque>>(() => keyedOps++);')
    repl('final Map<String, List<int>> cachedDimensions = {};','final cachedDimensions = _C33Map<String, List<int>>(() => keyedOps++);')
    repl('final Map<String, bool> lruOrder = {};','final lruOrder = _C33Map<String, bool>(() => keyedOps++);')
    repl('final residentSizes = <String, int>{};','final residentSizes = _C33Map<String, int>(() => keyedOps++);')
    repl('final measuredAfterTile = <String>{};','final measuredAfterTile = _C33Set<String>(() => keyedOps++);')
else:
    repl('final cachedContexts = <(String, bool), _NativeContext>{};','final cachedContexts = _C33Map<(String, bool), _NativeContext>(() => keyedOps++);')
repl('mainSendPort.send(receivePort.sendPort);','''mainSendPort.send(receivePort.sendPort);
    var keyedOps = 0;
    var initCalls = 0;
    var sizeCalls = 0;
    var allocatedSerial = 0;
    final nativeOwners = <int,int>{};
    final freedOrder = <int>[];''')
repl('final Pointer<Opaque> newCtx = _initDecoder(', 'initCalls++;\n            final Pointer<Opaque> newCtx = _initDecoder(')
repl('if (newCtx.address == 0) {','''if (newCtx.address != 0) {
              if (nativeOwners.containsKey(newCtx.address)) throw StateError('reused live native pointer');
              nativeOwners[newCtx.address] = allocatedSerial++;
            }
            if (newCtx.address == 0) {''')
repl('final size = _retainedBufferBytes?.call(', 'sizeCalls++;\n      final size = _retainedBufferBytes?.call(')
repl('_freeDecoder(', 'tracedFree(',2)
repl('    void evictOldest() {','''    void tracedFree(Pointer<Opaque> ptr) {
      final serial = nativeOwners.remove(ptr.address);
      if (serial == null) throw StateError('duplicate/unowned native free');
      freedOrder.add(serial);
      _freeDecoder(ptr);
    }
    void traceContext() {
      if (nativeOwners.length != cachedContexts.length) throw StateError('native ownership mismatch');
      print('C33_CONTEXT_TRACE entries=${cachedContexts.length} bytes=$residentBytes ops=$keyedOps init=$initCalls measure=$sizeCalls freed=${freedOrder.join(",")}');
    }
    void evictOldest() {''')
repl("        clearCache();\n        if (message == 'dispose') {", "        clearCache();\n        traceContext();\n        if (message == 'dispose') {")
repl('message.send(cachedContexts.length);','traceContext();\n        message.send(cachedContexts.length);')
s=s[:a]+part+s[b:]
s+='''
final class _C33Map<K,V> extends MapBase<K,V> {
  _C33Map(this.tick);
  final void Function() tick;
  final _data = <K,V>{};
  @override V? operator [](Object? key) { tick(); return _data[key]; }
  @override void operator []=(K key,V value) { tick(); _data[key]=value; }
  @override V? remove(Object? key) { tick(); return _data.remove(key); }
  @override void clear() => _data.clear();
  @override Iterable<K> get keys => _data.keys;
  @override Iterable<V> get values => _data.values;
  @override int get length => _data.length;
}
'''
if stock:
    s+='''
final class _C33Set<E> extends SetBase<E> {
  _C33Set(this.tick);
  final void Function() tick;
  final _data=<E>{};
  @override bool add(E value) { tick(); return _data.add(value); }
  @override bool contains(Object? value) { tick(); return _data.contains(value); }
  @override E? lookup(Object? value) { tick(); return _data.lookup(value); }
  @override bool remove(Object? value) { tick(); return _data.remove(value); }
  @override void clear() => _data.clear();
  @override Iterator<E> get iterator => _data.iterator;
  @override int get length => _data.length;
  @override Set<E> toSet() => _data.toSet();
}
'''
p.write_text(s)
