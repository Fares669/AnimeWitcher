import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/localized_text.dart';
import '../../../home/presentation/home_section_preferences.dart';
import 'reorder_settings_dialog.dart';

Future<void> showHomeSectionCustomizationDialog(
  BuildContext context,
  List<HomeSectionDescriptor> sections,
) {
  final container = ProviderScope.containerOf(context, listen: false);
  final current = container.read(homeSectionPreferencesProvider);
  final defaults = const HomeSectionPreferences.defaults().arrange(
    sections,
    (section) => section.id,
  );
  final locale = Localizations.localeOf(context);
  final hidden = current.hidden.intersection(
    defaults.map((section) => section.id).toSet(),
  );
  final originalHidden = Set<String>.of(hidden);
  final defaultIds = [for (final section in defaults) section.id];
  var restoringDefaults = false;

  return showReorderSettingsDialog<HomeSectionDescriptor>(
    context: context,
    title: appText(
      context,
      english: 'Customize Home',
      arabic: 'تخصيص الصفحة الرئيسية',
    ),
    scrollHeadingInCompactLayout: true,
    instructions: appText(
      context,
      english: 'Drag or tap a handle to move a section. Use its switch to show or hide it.',
      arabic: 'اسحب المقبض أو اضغط عليه لترتيب القسم. استخدم المفتاح لإظهاره أو إخفائه.',
    ),
    initialOrder: current.arrange(
      defaults,
      (section) => section.id,
      includeHidden: true,
    ),
    restoreDefaultOrder: () {
      hidden.clear();
      restoringDefaults = current.order.isNotEmpty || current.hidden.isNotEmpty;
      return defaults;
    },
    label: (section) => section.titleFor(locale),
    itemKey: (section) => ValueKey('home-section-${section.id}'),
    onSave: (order) {
      final notifier = container.read(homeSectionPreferencesProvider.notifier);
      final orderIds = [for (final section in order) section.id];
      if (restoringDefaults &&
          hidden.isEmpty &&
          listEquals(orderIds, defaultIds)) {
        return notifier.reset();
      }
      return notifier.save(
        order: orderIds,
        hidden: hidden,
        restoreDefaults: restoringDefaults,
      );
    },
    hasExtraChanges: () =>
        restoringDefaults || !setEquals(originalHidden, hidden),
    rowBuilder: (context, section, move, saving, edit) => Row(
      children: [
        Expanded(
          child: SwitchListTile(
            contentPadding: const EdgeInsetsDirectional.fromSTEB(10, 0, 4, 0),
            title: Text(section.titleFor(locale)),
            value: !hidden.contains(section.id),
            onChanged: saving
                ? null
                : (visible) => edit(() {
                    if (visible) {
                      hidden.remove(section.id);
                    } else {
                      hidden.add(section.id);
                    }
                  }),
          ),
        ),
        move,
      ],
    ),
  );
}
