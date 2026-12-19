import 'player_nonblocking_start_test.dart' as fixture;

void main() {
  fixture.registerMigratedSavedEpisodeRouteTest(
    archiveSelection: fixture.ArchiveSelectionDuringLookup.clearWithKeyboard,
  );
}
