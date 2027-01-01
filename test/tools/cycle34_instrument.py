"""Paired source-only allocation witness; CI restores every modified source/test."""
from pathlib import Path
import sys

stock = sys.argv[1] == "stock"

def exact(s, a, b):
    assert s.count(a) == 1, (a, s.count(a))
    return s.replace(a,b)

p=Path("lib/core/account/firestore_rest_client.dart")
s=p.read_text()
a="  const FirestoreValueCodec._();"
if stock:
    s=exact(s,"    final value = Map<String, dynamic>.from(raw);","    final value = _copyValueWrapper(raw);")
else:
    s=exact(s,"        : Map<String, dynamic>.from(raw);","        : _copyValueWrapper(raw);")
s=exact(s,a,a+"""
  static int _debugValueWrapperCopies = 0;
  static int get debugValueWrapperCopies => _debugValueWrapperCopies;
  static Map<String,dynamic> _copyValueWrapper(Map<dynamic,dynamic> raw) {
    _debugValueWrapperCopies++;
    return Map<String,dynamic>.from(raw);
  }
""")
p.write_text(s)
p=Path("test/core/account/firestore_value_wrapper_copy_test.dart")
p.write_text(exact(p.read_text(),"int? _copyCount() => null;","int? _copyCount() => FirestoreValueCodec.debugValueWrapperCopies;"))

p=Path("lib/core/domain/entity/multimedia_item.dart")
s=p.read_text()
s=exact(s,"class MultimediaItem {","int debugCustomListHydrationModels = 0;\n\nclass MultimediaItem {")
s=exact(s,": _copyEpisodesInCatalogOrder(episodes);",": _copyEpisodesInCatalogOrder(episodes) { debugCustomListHydrationModels++; }")
p.write_text(s)

p=Path("lib/features/library/domain/custom_library_list.dart")
s=p.read_text()
if stock:
    s=exact(s,"final type = MultimediaContentType.values.asNameMap()[typeName];","final type = _debugCountedContentTypes()[typeName];")
else:
    s=exact(s,"final _storedContentTypes = MultimediaContentType.values.asNameMap();","final _storedContentTypes = _debugCountedContentTypes();")
s=exact(s,"MultimediaItem? _storedTitle(Object? row) {","""int debugCustomListHydrationEnumMaps = 0;
Map<String, MultimediaContentType> _debugCountedContentTypes() {
  debugCustomListHydrationEnumMaps++;
  return MultimediaContentType.values.asNameMap();
}

MultimediaItem? _storedTitle(Object? row) {""")
p.write_text(s)
p=Path("test/features/library/domain/custom_lists_storage_materialization_test.dart")
s=p.read_text()
s=exact(s,"    // CUSTOM_LIST_HYDRATION_TRACE_BEGIN","""    // CUSTOM_LIST_HYDRATION_TRACE_BEGIN
    debugCustomListHydrationModels = 0;
    debugCustomListHydrationEnumMaps = 0;""")
s=exact(s,"    // CUSTOM_LIST_HYDRATION_TRACE_END",f"""    // CUSTOM_LIST_HYDRATION_TRACE_END
    expect(debugCustomListHydrationModels, {28800 if stock else 14400});
    expect(debugCustomListHydrationEnumMaps, {14520 if stock else 1});
    debugPrint('CUSTOM_LIST_HYDRATION_MODELS stock={str(stock).lower()} models=$debugCustomListHydrationModels enumMaps=$debugCustomListHydrationEnumMaps');""")
p.write_text(s)
