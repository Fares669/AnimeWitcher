import 'dart:collection';

import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountedHidden extends SetBase<String> {
  _CountedHidden(this._entries);
  final Set<String> _entries;
  int reads = 0;

  @override
  bool contains(Object? element) {
    reads++;
    return _entries.contains(element);
  }

  @override
  bool add(String value) => throw UnsupportedError('read-only set');

  @override
  bool remove(Object? value) => throw UnsupportedError('read-only set');

  @override
  Set<String> toSet() => _entries.toSet();

  @override
  String? lookup(Object? element) => _entries.lookup(element);

  @override
  Iterator<String> get iterator => _entries.iterator;

  @override
  int get length => _entries.length;
}

class _Settings extends GeneralSettingsNotifier {
  _Settings(this.hidden);
  final Set<String> hidden;

  @override
  GeneralSettings build() => GeneralSettings(hiddenTaskbarItems: hidden);

  void updateUnrelatedSetting(bool value) =>
      state = state.copyWith(alwaysOnTop: value);

  void hideTabs(Set<String> tabs) =>
      state = state.copyWith(hiddenTaskbarItems: tabs);
}

void main() {
  test('unrelated settings do not reproject Manga tab visibility', () async {
    final hidden = _CountedHidden({'manga'});
    final container = ProviderContainer(
      overrides: [
        generalSettingsProvider.overrideWith(() => _Settings(hidden)),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(mangaHasOwnTabProvider, (_, _) {});
    expect(sub.read(), isFalse);
    final settings =
        container.read(generalSettingsProvider.notifier) as _Settings;
    for (var tick = 0; tick < 20; tick++) {
      settings.updateUnrelatedSetting(tick.isEven);
      expect(sub.read(), isFalse);
    }
    expect(hidden.reads, 1);
    settings.hideTabs({});
    expect(sub.read(), isTrue);
    expect(hidden.reads, 1);
  });
}
