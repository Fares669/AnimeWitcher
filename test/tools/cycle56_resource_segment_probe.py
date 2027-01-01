#!/usr/bin/env python3
"""Measure actual literal resource path splits and lookups on paired stock/candidate."""
from pathlib import Path
import argparse, subprocess
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/extensions/providers/animewitcher_native_provider.dart'
DIR=ROOT/'test/core/extensions/providers'
TEST=DIR/'animewitcher_resource_segment_work_test.dart'
REPLACEMENTS=[["  Map<String, dynamic> _firestoreDocumentHit(dynamic raw) {","  // Firestore resource identity uses the literal final segment. Unlike\n  // _lastPathSegment, a trailing separator denotes an empty segment.\n  String _literalDocumentId(String name) =>\n      name.substring(name.lastIndexOf('/') + 1);\n\n  Map<String, dynamic> _firestoreDocumentHit(dynamic raw) {"],["    final id = name.isEmpty ? '' : name.split('/').last;","    final id = name.isEmpty ? '' : _literalDocumentId(name);"],["    final documentId = documentName.isEmpty ? '' : documentName.split('/').last;","    final documentId =\n        documentName.isEmpty ? '' : _literalDocumentId(documentName);"],["        final documentId = _text(document['name']).split('/').last;","        final documentId = _literalDocumentId(_text(document['name']));"]]
WITNESSES=[["animewitcher_firestore_composite_work_test.dart","    debugPrintSynchronously(\n      'FIRESTORE_COMPOSITE_EPISODES","    const resourceStock = bool.fromEnvironment('AW_FIRESTORE_RESOURCE_LAST_SEGMENT_STOCK');\n    final resourceWork = [\n      provider.debugResourceSplitLists,\n      provider.debugResourceSplitSlots,\n      provider.debugResourceLastIndexLookups,\n    ];\n    expect(resourceWork, resourceStock ? [3000, 27000, 0] : [0, 0, 3000]);\n    debugPrintSynchronously(\n      'RESOURCE_SEGMENT_CANONICAL_EPISODES stock=$resourceStock '\n      'split_lists=${resourceWork[0]} split_slots=${resourceWork[1]} '\n      'last_index_lookups=${resourceWork[2]} '\n      'json_sha=${_digest([actual, intros])} request_sha=${_requestDigest(adapter)}',\n    );\n",False],["animewitcher_manga_chapter_prefix_work_test.dart","    debugPrintSynchronously(\n      'MANGA_CHAPTER_PREFIX_COLLECTION","    const resourceStock = bool.fromEnvironment('AW_FIRESTORE_RESOURCE_LAST_SEGMENT_STOCK');\n    final resourceWork = [\n      p.debugResourceSplitLists,\n      p.debugResourceSplitSlots,\n      p.debugResourceLastIndexLookups,\n    ];\n    expect(resourceWork, resourceStock ? [1006, 9054, 0] : [0, 0, 1006]);\n    debugPrintSynchronously(\n      'RESOURCE_SEGMENT_CANONICAL_MANGA stock=$resourceStock '\n      'split_lists=${resourceWork[0]} split_slots=${resourceWork[1]} '\n      'last_index_lookups=${resourceWork[2]} '\n      'json_sha=${_digest(actual)} request_sha=${f.requestDigest}',\n    );\n",False],["animewitcher_ranking_wire_projection_test.dart","    final query = selected.queries.single;\n","    const resourceStock = bool.fromEnvironment('AW_FIRESTORE_RESOURCE_LAST_SEGMENT_STOCK');\n    for (final fixture in [full, selected]) {\n      final p = fixture.provider;\n      final resourceWork = [\n        p.debugResourceSplitLists,\n        p.debugResourceSplitSlots,\n        p.debugResourceLastIndexLookups,\n      ];\n      expect(resourceWork, resourceStock ? [24, 168, 0] : [0, 0, 24]);\n    }\n    final resourceSha = sha256.convert(utf8.encode(jsonEncode([\n      cards(page.items).toList(),\n      seeds.map((seed) => seed?.toJson()).toList(),\n      selected.queries,\n      selected.responseBytes,\n    ]))).toString();\n    debugPrintSynchronously(\n      'RESOURCE_SEGMENT_CANONICAL_RANK stock=$resourceStock '\n      'split_lists=${selected.provider.debugResourceSplitLists} '\n      'split_slots=${selected.provider.debugResourceSplitSlots} '\n      'last_index_lookups=${selected.provider.debugResourceLastIndexLookups} '\n      'json_request_bytes_sha=$resourceSha',\n    );\n",True],["animewitcher_mal_batch_wire_projection_test.dart","    final cardHash = _sha(_json(candidate.rank));","    const resourceStock = bool.fromEnvironment('AW_FIRESTORE_RESOURCE_LAST_SEGMENT_STOCK');\n    for (final fixture in [full, selected]) {\n      final p = fixture.provider;\n      final resourceWork = [\n        p.debugResourceSplitLists,\n        p.debugResourceSplitSlots,\n        p.debugResourceLastIndexLookups,\n      ];\n      expect(resourceWork, resourceStock ? [10, 70, 0] : [0, 0, 10]);\n    }\n    debugPrintSynchronously(\n      'RESOURCE_SEGMENT_CANONICAL_MAL stock=$resourceStock '\n      'split_lists=${selected.provider.debugResourceSplitLists} '\n      'split_slots=${selected.provider.debugResourceSplitSlots} '\n      'last_index_lookups=${selected.provider.debugResourceLastIndexLookups} '\n      'json_seed_request_bytes_sha=${_sha([_json(candidate.rank), candidate.seeds, selected.strippedTrace, selected.responseBytes])}',\n    );\n",False]]
HELPER="  String _literalDocumentId(String name) =>\n      name.substring(name.lastIndexOf('/') + 1);"
FIELDS="""  int debugResourceSplitLists = 0;
  int debugResourceSplitSlots = 0;
  int debugResourceLastIndexLookups = 0;
"""
STOCK="""  String _literalDocumentId(String name) {
    final parts = name.split('/');
    debugResourceSplitLists++;
    debugResourceSplitSlots += parts.length;
    return parts.last;
  }"""
CANDIDATE="""  String _literalDocumentId(String name) {
    final index = name.lastIndexOf('/');
    debugResourceLastIndexLookups++;
    return name.substring(index + 1);
  }"""
def exact(s,old,new):
    assert s.count(old)==1,(old,s.count(old))
    return s.replace(old,new)
def instrument(s,stock):
    if stock:
        for old,new in REPLACEMENTS: s=exact(s,old,new)
    return exact(s,HELPER,FIELDS+(STOCK if stock else CANDIDATE))
def instrument_fixture(s):
    return exact(s,'List<int>? _resourceWork(AnimeWitcherNativeProvider provider) => null;',"""List<int>? _resourceWork(AnimeWitcherNativeProvider provider) => [
  provider.debugResourceSplitLists,
  provider.debugResourceSplitSlots,
  provider.debugResourceLastIndexLookups,
];""")
def instrument_witness(s, name, anchor, code, after):
    if 'ranking_wire' in name:
        s=exact(s,"import 'dart:convert';\n","import 'dart:convert';\nimport 'package:crypto/crypto.dart';\n")
    return exact(s,anchor,anchor+code if after else code+anchor)
def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    originals={SOURCE:SOURCE.read_text(),TEST:TEST.read_text(),**{DIR/name:(DIR/name).read_text() for name,_,_,_ in WITNESSES}}
    try:
        SOURCE.write_text(instrument(originals[SOURCE],a.stock))
        TEST.write_text(instrument_fixture(originals[TEST]))
        for name,anchor,code,after in WITNESSES:
            path=DIR/name;path.write_text(instrument_witness(originals[path],name,anchor,code,after))
        flags=['--dart-define=AW_FIRESTORE_RESOURCE_LAST_SEGMENT_STOCK=true'] if a.stock else []
        result=subprocess.run(['flutter','test','--no-pub',*flags,str(TEST.relative_to(ROOT)),*[str((DIR/w[0]).relative_to(ROOT)) for w in WITNESSES],'--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=420)
    finally:
        for path,original in originals.items():path.write_text(original)
    print(result.stdout,end='');print(result.stderr,end='');result.check_returncode()
    for marker in ['RESOURCE_SEGMENT_CANONICAL_EPISODES','RESOURCE_SEGMENT_CANONICAL_MANGA','RESOURCE_SEGMENT_CANONICAL_RANK','RESOURCE_SEGMENT_CANONICAL_MAL','RESOURCE_SEGMENT_RANK','RESOURCE_SEGMENT_EPISODE','RESOURCE_SEGMENT_MANGA']:
        assert marker in result.stdout, marker
if __name__=='__main__':main()
