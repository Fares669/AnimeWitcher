import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('visible tab projection preserves explicit and default order and fixed length', () {
    final tabs = visibleTaskbarDestinations(
      ['settings', 'library', 'library', 'bad', 'manga', 'home'],
      ['downloads', 'invalid', 'manga', 'manga'],
    );
    expect(tabs, [
      TaskbarDestination.library,
      TaskbarDestination.home,
      TaskbarDestination.search,
    ]);
    expect(
      resolveInitialTaskbarRoute('/manga', ['search', 'home'], ['manga']),
      '/search',
    );
    tabs[0] = TaskbarDestination.home;
    expect(() => tabs.add(TaskbarDestination.library), throwsUnsupportedError);
  });
}
