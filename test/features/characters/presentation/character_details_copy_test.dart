import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('character details uses the shared centered progressive header', () {
    final source = File(
      'lib/features/characters/presentation/character_details_screen.dart',
    ).readAsStringSync();

    expect(source, contains('AppPageAppBar('));
    expect(source, contains('extendBodyBehindAppBar: true'));
    expect(source, contains('appPageHeaderContentTopInset(context)'));
  });

  test('comments preserve the persistent-header morph behavior', () {
    final commentsSource = File(
      'lib/features/comments/presentation/animewitcher_comments_screen.dart',
    ).readAsStringSync();
    final glassSource = File('lib/shared/widgets/apple_liquid_glass.dart')
        .readAsStringSync();

    expect(commentsSource, contains('allowInstantBoundaryMorph: true'));
    expect(glassSource, contains('hardCutInstantBoundary'));
    expect(glassSource, contains('!allowInstantBoundaryMorph'));
  });

  test('details screen hides the empty characters copy', () {
    final source = File('lib/features/details/presentation/details_screen.dart')
        .readAsStringSync();
    expect(source.contains('لم يتم اضافة الشخصيات حتي الان'), isFalse);
    expect(source.contains('No characters have been added yet'), isFalse);
  });
}
