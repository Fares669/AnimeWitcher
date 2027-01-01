"""Inject temporary counters into the actual watched-state storage path."""
from pathlib import Path
import sys

mode = sys.argv[1]
assert mode in ('stock', 'candidate')
source = Path('lib/core/storage/episode_watch_repository.dart')
test = Path('test/core/storage/episode_watch_persistence_projection_test.dart')
s = source.read_text()
t = test.read_text()

def replace_once(text, old, new):
    assert text.count(old) == 1, old
    return text.replace(old, new)

s = replace_once(s, 'bool? episodeExplicitStateFor(', '''int debugEpisodeWatchProjectionEntries = 0;
int debugEpisodeWatchRowMaps = 0;

bool? episodeExplicitStateFor(''')
old = '(key, value) => MapEntry(key, value.toJson()),'
if mode == 'stock':
    s = replace_once(s, old, '''(key, value) {
            debugEpisodeWatchProjectionEntries++;
            return MapEntry(key, value.toJson());
          },''')
else:
    assert old not in s and s.count('jsonEncode(states),') == 1
s = replace_once(s, """  Map<String, dynamic> toJson() => <String, dynamic>{
    'watched': watched,
    if (ownerUid != null) 'owner_uid': ownerUid,
  };""", """  Map<String, dynamic> toJson() {
    debugEpisodeWatchRowMaps++;
    return <String, dynamic>{
      'watched': watched,
      if (ownerUid != null) 'owner_uid': ownerUid,
    };
  }""")
t = replace_once(t, '// EPISODE_WATCH_PERSIST_TRACE_BEGIN', '''debugEpisodeWatchProjectionEntries = 0;
    debugEpisodeWatchRowMaps = 0;
    // EPISODE_WATCH_PERSIST_TRACE_BEGIN''')
t = replace_once(t, '// EPISODE_WATCH_PERSIST_TRACE_END', '''// EPISODE_WATCH_PERSIST_TRACE_END
    expect(debugEpisodeWatchProjectionEntries,
        const bool.fromEnvironment('EPISODE_WATCH_PERSIST_STOCK') ? 48000 : 0);
    expect(debugEpisodeWatchRowMaps, 48000);
    debugPrint('EPISODE_WATCH_PERSIST_WORK '
        'projectionEntries=$debugEpisodeWatchProjectionEntries '
        'rowMaps=$debugEpisodeWatchRowMaps');''')
source.write_text(s)
test.write_text(t)
