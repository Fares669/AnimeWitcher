import 'package:animewitcher/core/account/account_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Watch only while a destructive Home action is awaiting a decision or IO.
/// A profile edit isn't a history change. Once invalidated, a later edit must
/// not re-authorize the earlier operation against the new account.
final class ResumeHistoryOwner {
  ResumeHistoryOwner(WidgetRef ref) {
    _subscription = ref.listenManual<int>(accountDataRevisionProvider, (
      _,
      next,
    ) {
      if (!ref
          .read(accountDataRevisionProvider.notifier)
          .isProfileUpdate(next)) {
        _current = false;
      }
    });
  }

  late final ProviderSubscription<int> _subscription;
  bool _current = true;
  bool get current => _current;

  void close() => _subscription.close();
}
