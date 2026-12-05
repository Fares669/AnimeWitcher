// Resolve the baseline using the app's production chain builder, not a copied
// list of filename guesses. This helper needs no Flutter window or credentials.
import 'dart:io';

import '../../lib/features/player/data/anime4k.dart';

void main(List<String> args) {
  if (args.length != 3) throw ArgumentError('DIRECTORY MODE QUALITY');
  final available = Directory(args[0])
      .listSync()
      .whereType<File>()
      .map((f) => f.uri.pathSegments.last);
  final chain = resolveAnime4kChain(
    mode: Anime4kMode.values.byName(args[1]),
    quality: Anime4kQuality.values.byName(args[2]),
    available: available,
  );
  if (chain.missing.isNotEmpty || chain.files.isEmpty) {
    throw StateError('Incomplete Anime4K corpus: ${chain.missing}');
  }
  for (final name in chain.files) {
    stdout.writeln(name);
  }
}
