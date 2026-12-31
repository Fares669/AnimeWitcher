from pathlib import Path
import sys
stock=sys.argv[1]=='stock'
assert sys.argv[1] in ('stock','candidate')
def once(s,a,b):
    assert s.count(a)==1, a[:200]
    return s.replace(a,b)
p=Path('lib/core/storage/witanime_library_service.dart')
s=p.read_text()
a="bool isWitanimeSyncedCategory("
s=once(s,a,"""int debugWitanimeOwnedEntryDecodes = 0;
int debugWitanimeOwnedItemCopies = 0;
int debugWitanimeOwnedCopiedFields = 0;
int debugWitanimeOwnedHydrates = 0;
Map<String, dynamic> debugWitanimeOwnedCopy(Map<dynamic, dynamic> raw) {
  final copy = Map<String, dynamic>.from(raw);
  debugWitanimeOwnedItemCopies++;
  debugWitanimeOwnedCopiedFields += copy.length;
  return copy;
}

"""+a)
start=s.index('class WitanimeStoredLibraryEntry')
end=s.index('class WitanimePendingMutation',start)
x=s[start:end]
if stock:
    x=once(x,'final item = MultimediaItem.fromJson(Map<String, dynamic>.from(itemRaw));','debugWitanimeOwnedHydrates++;\n    final item = MultimediaItem.fromJson(debugWitanimeOwnedCopy(itemRaw));')
else:
    x=once(x,': Map<String, dynamic>.from(itemRaw);',': debugWitanimeOwnedCopy(itemRaw);')
    x=once(x,'final item = MultimediaItem.fromJson(itemJson);','debugWitanimeOwnedHydrates++;\n    final item = MultimediaItem.fromJson(itemJson);')
s=s[:start]+x+s[end:]
s=once(s,'      final decoded = _entriesDecoder.convert(raw);','      debugWitanimeOwnedEntryDecodes++;\n      final decoded = _entriesDecoder.convert(raw);')
p.write_text(s)
p=Path('test/core/account/witanime_account_and_library_test.dart'); s=p.read_text()
for phase,decodes,hydr in [('READ',12,7200),('MUTATION',4,2400)]:
    tag='// WITANIME_OWNED_ROWS_'+phase+'_TRACE_BEGIN'
    s=once(s,tag,'''debugWitanimeOwnedEntryDecodes = 0;
    debugWitanimeOwnedItemCopies = 0;
    debugWitanimeOwnedCopiedFields = 0;
    debugWitanimeOwnedHydrates = 0;
    '''+tag)
    tag='// WITANIME_OWNED_ROWS_'+phase+'_TRACE_END'
    end=f'''{tag}
    expect(debugWitanimeOwnedEntryDecodes, {decodes});
    expect(debugWitanimeOwnedHydrates, {hydr});
    expect(debugWitanimeOwnedItemCopies,
        const bool.fromEnvironment('WITANIME_OWNED_ROWS_STOCK') ? {hydr} : 0);
    expect(debugWitanimeOwnedCopiedFields,
        const bool.fromEnvironment('WITANIME_OWNED_ROWS_STOCK') ? fieldsPerPass * {decodes} : 0);
    debugPrint('WITANIME_OWNED_ROWS_WORK phase={phase} decodes=$debugWitanimeOwnedEntryDecodes '
        'hydrates=$debugWitanimeOwnedHydrates copies=$debugWitanimeOwnedItemCopies '
        'fields=$debugWitanimeOwnedCopiedFields');'''
    s=once(s,tag,end)
p.write_text(s)
p=Path('lib/core/extensions/providers/witanime_provider.dart'); s=p.read_text()
a='  int _debugCatalogMaterializations = 0;'
s=once(s,a,'''  static int _debugDetailsStatusScans = 0;
  static int _debugDetailsStatusTextReads = 0;
  int _debugDetailsSiblingReads = 0;
  int _debugDetailsFieldEntries = 0;
  int get debugDetailsStatusScans => _debugDetailsStatusScans;
  int get debugDetailsStatusTextReads => _debugDetailsStatusTextReads;
  int get debugDetailsSiblingReads => _debugDetailsSiblingReads;
  int get debugDetailsFieldEntries => _debugDetailsFieldEntries;

'''+a)
a="  static bool _hasLabel(Element root, Set<String> labels) =>\n      root.querySelectorAll('span').any((span) => labels.contains(_text(span)));"
if stock:
    s=once(s,a,"""  static bool _hasLabel(Element root, Set<String> labels) {
    _debugDetailsStatusScans++;
    return root.querySelectorAll('span').any((span) {
      _debugDetailsStatusTextReads++;
      return labels.contains(_text(span));
    });
  }""")
else:
    assert a not in s
s=once(s,"      final value = _text(label.nextElementSibling);","      _debugDetailsSiblingReads++;\n      final value = _text(label.nextElementSibling);")
s=once(s,"    final duration = RegExp(r'[0-9]+')","    _debugDetailsFieldEntries += fields.length;\n    final duration = RegExp(r'[0-9]+')")
p.write_text(s)
p=Path('test/core/extensions/providers/witanime_details_metadata_work_test.dart');s=p.read_text()
a="""({int scans, int statusReads, int siblings, int entries})? _counts(
  WitanimeProvider provider,
) => null;"""
s=once(s,a,"""({int scans, int statusReads, int siblings, int entries})? _counts(
  WitanimeProvider provider,
) => (
  scans: provider.debugDetailsStatusScans,
  statusReads: provider.debugDetailsStatusTextReads,
  siblings: provider.debugDetailsSiblingReads,
  entries: provider.debugDetailsFieldEntries,
);""")
p.write_text(s)
p=Path('lib/core/services/local_proxy_service.dart');s=p.read_text()
a='bool _matchesMirrorHost'
s=once(s,a,"int debugC39HeaderEncodes = 0;\nint debugC39OptionEncodes = 0;\nint debugC39HeaderBytes = 0;\nint debugC39OptionBytes = 0;\n\n"+a)
for a,b in [('      final headerB64 = base64Url.encode(utf8.encode(headerJson));',"      debugC39HeaderEncodes++;\n      debugC39HeaderBytes += headerB64.length;"),('      final optB64 = base64Url.encode(utf8.encode(optJson));',"      debugC39OptionEncodes++;\n      debugC39OptionBytes += optB64.length;")]:
    s=once(s,a,a+'\n'+b)
p.write_text(s)
p=Path('test/core/services/local_proxy_security_test.dart');s=p.read_text()
a='        // C39_SUFFIX_MEASURE_BEGIN'
s=once(s,a,'''        debugC39HeaderEncodes = 0;
        debugC39OptionEncodes = 0;
        debugC39HeaderBytes = 0;
        debugC39OptionBytes = 0;
'''+a)
a='        // C39_SUFFIX_MEASURE_END'
s=once(s,a,a+'\n'+"        const stock = bool.fromEnvironment('C39_PROXY_SUFFIX_STOCK');\n        final sameCopies = stock ? 1 + fixture.sameCount : 2;\n        final crossCopies = stock ? fixture.crossCount : 1;\n        final optionCopies = fixture.options == null ? 0 : sameCopies;\n        expect(debugC39HeaderEncodes, sameCopies + crossCopies);\n        expect(debugC39OptionEncodes, optionCopies);\n        expect(debugC39HeaderBytes,\n          sameCopies * fixture.sameHeader64.length +\n          crossCopies * fixture.crossHeader64.length);\n        expect(debugC39OptionBytes,\n          optionCopies * (fixture.option64?.length ?? 0));\n        // ignore: avoid_print\n        print('C39_PROXY_SUFFIX_WORK ${fixture.phase} '\n          'headers=$debugC39HeaderEncodes options=$debugC39OptionEncodes '\n          'headerBytes=$debugC39HeaderBytes optionBytes=$debugC39OptionBytes');")
p.write_text(s)
