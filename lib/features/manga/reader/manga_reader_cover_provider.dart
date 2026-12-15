import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/settings_repository.dart';

final mangaReaderCustomCoversProvider =
    NotifierProvider<MangaReaderCustomCoversNotifier, Map<String, String>>(
      MangaReaderCustomCoversNotifier.new,
    );

class MangaReaderCustomCoversNotifier extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() =>
      ref.watch(settingsRepositoryProvider).getMangaReaderCustomCovers();

  Future<void> _pending = Future<void>.value();

  Future<void> setCover(String mangaUrl, String fileUri) {
    final key = mangaUrl.trim();
    final value = fileUri.trim();
    if (key.isEmpty || value.isEmpty) return Future<void>.value();

    final repository = ref.read(settingsRepositoryProvider);
    bool writable() =>
        ref.mounted &&
        identical(ref.read(settingsRepositoryProvider), repository);
    final publication = _pending.then((_) async {
      if (!writable()) return;
      final next = <String, String>{...state, key: value};
      await repository.saveMangaReaderCustomCovers(next);
      if (writable()) state = next;
    });
    // The caller sees its own error. A failed write must not block later
    // settings or publish the failed cover as if the user could reopen it.
    _pending = publication.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return publication;
  }
}
