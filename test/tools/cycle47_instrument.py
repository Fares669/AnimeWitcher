"""Temporary real paired watch restore and generic AniZip cache counters."""
from pathlib import Path
import sys

mode = sys.argv[1]
assert mode in ('stock', 'candidate')


def exact(source, old, new):
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


p = Path('lib/core/storage/episode_watch_repository.dart')
s = p.read_text()
s = exact(s, 'Map<String, dynamic>.from(value)', 'c47CopyWatchRow(value)')
s = exact(s, 'class EpisodeWatchRepository {', '''int c47Hydrates = 0;
int c47Copies = 0;
int c47CopiedFields = 0;
Map<String, dynamic> c47CopyWatchRow(Map<dynamic, dynamic> value) {
  final copy = Map<String, dynamic>.from(value);
  c47Copies++;
  c47CopiedFields += copy.length;
  return copy;
}

class EpisodeWatchRepository {''')
a = '  factory _EpisodeWatchState.fromJson(Map<String, dynamic> json) {'
s = exact(s, a, a + '\n    c47Hydrates++;')
p.write_text(s)

p = Path('test/core/storage/episode_watch_persistence_projection_test.dart')
s = p.read_text()
a = '    // WATCH_RESTORE_OWNED_ROWS_TRACE_BEGIN'
s = exact(s, a, a + '''
    c47Hydrates = 0;
    c47Copies = 0;
    c47CopiedFields = 0;''')
a = '    // WATCH_RESTORE_OWNED_ROWS_TRACE_END'
s = exact(s, a, a + '''
    const stock = bool.fromEnvironment('WATCH_RESTORE_OWNED_ROWS_STOCK');
    expect(c47Hydrates, 2000);
    expect(c47Copies, stock ? 2000 : 0);
    expect(c47CopiedFields, stock ? 4000 : 0);
    debugPrint('WATCH_RESTORE_OWNED_ROWS_TRACE hydrates=$c47Hydrates copies=$c47Copies fields=$c47CopiedFields');''')
p.write_text(s)

p = Path('lib/core/services/anizip_service.dart')
s = p.read_text()
a = '  final Dio _dio;'
s = exact(s, a, a + '''

  int debugC47AniZipEpisodeObjects = 0;
  final debugC47AniZipPayloadLengths = <(int, int, int)>[];''')
if mode == 'stock':
    a = '        final episode = _AniZipEpisode.fromJson(map);'
    s = exact(s, a, a + '\n        debugC47AniZipEpisodeObjects++;')
else:
    assert 'class _AniZipEpisode {' not in s
a = '      return _AniZipPayload('
s = exact(s, a, '      debugC47AniZipPayloadLengths.add((byKey.length, byEpisode.length, byAbsolute.length));\n'+a)
p.write_text(s)
