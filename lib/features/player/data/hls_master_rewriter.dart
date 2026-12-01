final _hlsLanguage = RegExp(r'LANGUAGE="([^"]*)"', caseSensitive: false);
final _hlsMediaUri = RegExp(r'URI="([^"]+)"');
final _hlsDefault = RegExp(r'DEFAULT=\w+');

/// Rewrites audio-rendition and variant URLs in playlist order, while keeping
/// every rendition and making the best language match the default audio track.
({String playlist, int audioTracks}) rewriteHlsMasterPlaylist(
  String body,
  Uri baseUri,
  String Function(String resolvedUrl) proxyChild,
) {
  final lines = body.split('\n');
  final langHint = baseUri.queryParameters['lang']?.toLowerCase();
  final audio = <(String, int)>[];
  // Null variant URI means this slot holds an audio rendition. Keep the
  // original slots so the proxy callback fires in the same playlist order.
  final actions = <(int, String?)>[];
  for (var index = 0; index < lines.length; index++) {
    final text = lines[index].trim();
    if (text.startsWith('#EXT-X-MEDIA:') && text.contains('TYPE=AUDIO')) {
      var score = 0;
      if (text.contains('DEFAULT=YES')) score += 2;
      if (text.contains('AUTOSELECT=YES')) score++;
      if (langHint != null) {
        final match = _hlsLanguage.firstMatch(text);
        if (match != null) {
          final lang = match.group(1)!.toLowerCase();
          if (lang.startsWith(langHint) || langHint.startsWith(lang)) {
            score += 4;
          }
        }
      }
      audio.add((text, score));
      actions.add((index, null));
    } else if (text.isNotEmpty && !text.startsWith('#')) {
      actions.add((index, text));
    }
  }

  audio.sort((a, b) => b.$2.compareTo(a.$2));
  var nextAudio = 0;
  for (final (index, variant) in actions) {
    if (variant != null) {
      lines[index] = proxyChild(baseUri.resolve(variant).toString());
      continue;
    }
    var out = audio[nextAudio].$1.replaceAllMapped(_hlsMediaUri, (match) {
      final resolved = baseUri.resolve(match.group(1)!).toString();
      return 'URI="${proxyChild(resolved)}"';
    });
    if (nextAudio == 0) {
      out = out.contains('DEFAULT=')
          ? out.replaceFirst(_hlsDefault, 'DEFAULT=YES')
          : out.replaceFirst('#EXT-X-MEDIA:', '#EXT-X-MEDIA:DEFAULT=YES,');
    } else {
      out = out.replaceFirst('DEFAULT=YES', 'DEFAULT=NO');
    }
    lines[index] = out;
    nextAudio++;
  }

  return (playlist: lines.join('\n'), audioTracks: audio.length);
}

/// The local HLS proxy needs cookie names, not the values of auth tokens.
List<String> hlsProxyCookieNames(String cookieHeader) {
  final names = <String>[];
  for (final entry in cookieHeader.split(';')) {
    final equals = entry.indexOf('=');
    final name = (equals < 0 ? entry : entry.substring(0, equals)).trim();
    if (name.isNotEmpty) names.add(name);
  }
  return names;
}
