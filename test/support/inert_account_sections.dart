import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/witanime_account_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

/// Pair these with an in-memory account controller. Showing the signed-out
/// provider tiles must not start a real session restore or contact a service.
List<Override> inertAccountSections({bool includeNative = true}) => [
  if (includeNative)
    animeWitcherAccountServiceProvider.overrideWith(
      (ref) => throw StateError('No account backend in this UI fixture'),
    ),
  anime3rbAccountServiceProvider.overrideWith((ref) {
    final stub = _NoAnime3rb();
    ref.onDispose(stub.dispose);
    return stub;
  }),
  witanimeAccountServiceProvider.overrideWith((ref) {
    final stub = _NoWitanime();
    ref.onDispose(stub.dispose);
    return stub;
  }),
];

class _NoAnime3rb extends ChangeNotifier implements Anime3rbAccountService {
  @override
  Null get profile => null;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected external operation');
}

class _NoWitanime extends ChangeNotifier implements WitanimeAccountService {
  @override
  Null get profile => null;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected external operation');
}
