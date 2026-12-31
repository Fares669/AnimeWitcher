"""Temporary source witnesses for actual C43 local URI and chapter prefix work."""
import sys
from pathlib import Path

mode = sys.argv[1]
assert mode in ('stock','candidate')
stock = mode == 'stock'

def once(s,old,new):
    assert s.count(old)==1,(old,s.count(old))
    return s.replace(old,new,1)

p=Path('lib/core/account/animewitcher_account_service.dart')
s=p.read_text()
s=once(s,'class AnimeWitcherAccountService {','''int c43MangaCalls=0;
int c43MangaLists=0;
int c43MangaCopied=0;

class AnimeWitcherAccountService {''')
anchor='  String? _mangaIdFromUrl(String url) {'
s=once(s,anchor,anchor+'\n    c43MangaCalls++;')
if stock:
    start=s.index(anchor)
    piece=s[start:]
    old='    final segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();'
    piece=once(piece,old,old+'\n    c43MangaLists++;\n    c43MangaCopied += segments.length;')
    s=s[:start]+piece
p.write_text(s)
p=Path('test/core/account/animewitcher_manga_library_sync_test.dart')
s=p.read_text()
s=once(s,'    // MANGA_FALLBACK_SEGMENTS_TRACE_BEGIN','''    // MANGA_FALLBACK_SEGMENTS_TRACE_BEGIN
    c43MangaCalls=0;
    c43MangaLists=0;
    c43MangaCopied=0;''')
s=once(s,'    // MANGA_FALLBACK_SEGMENTS_TRACE_END','''    // MANGA_FALLBACK_SEGMENTS_TRACE_END
    const stock = bool.fromEnvironment('MANGA_FALLBACK_SEGMENTS_STOCK');
    expect(c43MangaCalls,12000);
    expect(c43MangaLists,stock ? 12000 : 0);
    expect(c43MangaCopied,stock ? 33850 : 0);
    debugPrint('MANGA_FALLBACK_SEGMENTS_TRACE calls=$c43MangaCalls lists=$c43MangaLists copied=$c43MangaCopied');''')
p.write_text(s)
p=Path('lib/core/extensions/providers/animewitcher_native_provider.dart')
s=p.read_text()
helper="""  int _debugMangaChapterPrefixEncodes = 0;

  int get debugMangaChapterPrefixEncodes => _debugMangaChapterPrefixEncodes;

  String _mangaChapterRoutePrefix(String mangaId) {
    _debugMangaChapterPrefixEncodes++;
    return 'https://animewitcher.com/manga/${Uri.encodeComponent(mangaId)}/chapters/';
  }

"""
if stock:
    s=once(s,'  MangaChapter? _mangaChapterFromFields(',helper+'  MangaChapter? _mangaChapterFromFields(')
    s=once(s,"'https://animewitcher.com/manga/${Uri.encodeComponent(mangaId)}/chapters/${Uri.encodeComponent(chapterId)}'","'${_mangaChapterRoutePrefix(mangaId)}${Uri.encodeComponent(chapterId)}'")
else:
    s=once(s,"  String _mangaChapterRoutePrefix(String mangaId) =>\n      'https://animewitcher.com/manga/${Uri.encodeComponent(mangaId)}/chapters/';\n\n",helper)
p.write_text(s)
p=Path('test/core/extensions/providers/animewitcher_manga_chapter_prefix_work_test.dart')
s=p.read_text()
s=once(s,'int? _encodes(AnimeWitcherNativeProvider provider) => null;','int? _encodes(AnimeWitcherNativeProvider provider) =>\n    provider.debugMangaChapterPrefixEncodes;')
p.write_text(s)
