import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/storage_service.dart';

const upcomingEpisodesHomeSectionId = 'upcoming_episodes';

/// Stable [id] keys preferences and rendered sections; translations are only
/// labels. A section remains customizable even when it has no items today.
@immutable
class HomeSectionDescriptor {
  const HomeSectionDescriptor({
    required this.id,
    required this.title,
    this.englishTitle,
  });

  final String id;
  final String title;
  final String? englishTitle;

  String titleFor(Locale locale) =>
      locale.languageCode == 'en' ? englishTitle ?? title : title;
}

@immutable
class HomeSectionPreferences {
  const HomeSectionPreferences.defaults() : order = const [], hidden = const {};

  const HomeSectionPreferences._(this.order, this.hidden);

  final List<String> order;
  final Set<String> hidden;

  bool isHidden(String id) => hidden.contains(id);

  /// Both Home and its editor use the same ordering. New sections follow in
  /// their catalog order. Old preferences never create missing UI sections.
  List<T> arrange<T>(
    Iterable<T> available,
    String Function(T) idOf, {
    bool includeHidden = false,
  }) {
    final byId = <String, T>{};
    for (final section in available) {
      final id = idOf(section);
      if (includeHidden || !isHidden(id)) {
        byId.putIfAbsent(id, () => section);
      }
    }
    // Existing installs may have saved every old rail in an explicit order.
    // Place the newly enabled personalized shelf beside Continue Watching,
    // not at the far bottom, while preserving any explicit new order/visibility.
    final arrangedOrder = [...order];
    if (byId.containsKey(upcomingEpisodesHomeSectionId) &&
        !arrangedOrder.contains(upcomingEpisodesHomeSectionId)) {
      final anchor = arrangedOrder.lastIndexWhere(
        (id) => id == 'continue_watching' || id == 'featured',
      );
      if (anchor >= 0) {
        arrangedOrder.insert(anchor + 1, upcomingEpisodesHomeSectionId);
      }
    }
    return [
      for (final id in arrangedOrder)
        if (byId.containsKey(id)) byId.remove(id) as T,
      ...byId.values,
    ];
  }
}

final homeSectionPreferencesProvider =
    NotifierProvider<HomeSectionPreferencesNotifier, HomeSectionPreferences>(
      HomeSectionPreferencesNotifier.new,
    );

class HomeSectionPreferencesNotifier extends Notifier<HomeSectionPreferences> {
  static const _key = 'home_section_preferences';
  Future<void> _writes = Future<void>.value();

  @override
  HomeSectionPreferences build() {
    try {
      final saved = ref.watch(storageServiceProvider).getString(_key);
      if (saved != null) {
        final decoded = jsonDecode(saved);
        if (decoded is Map) {
          return HomeSectionPreferences._(
            List.unmodifiable(_ids(decoded['order'])),
            Set.unmodifiable(_ids(decoded['hidden'])),
          );
        }
      }
    } catch (_) {
      // A stale type or interrupted prior preferences write must not block Home.
    }
    return const HomeSectionPreferences.defaults();
  }

  /// Replace only sections offered in this editor. An unavailable section
  /// keeps its old slot and visibility for when the catalog offers it again.
  Future<void> save({
    required List<String> order,
    required Set<String> hidden,
    bool restoreDefaults = false,
  }) {
    final edited = _ids(order);
    final editedHidden = _ids(hidden).intersection(edited);
    return _write((current) {
      final before = restoreDefaults
          ? const HomeSectionPreferences.defaults()
          : current;
      final pending = edited.iterator;
      final merged = <String>[];
      for (final id in before.order) {
        if (!edited.contains(id)) {
          merged.add(id);
        } else if (pending.moveNext()) {
          merged.add(pending.current);
        }
      }
      while (pending.moveNext()) {
        merged.add(pending.current);
      }
      return HomeSectionPreferences._(
        List.unmodifiable(merged),
        Set.unmodifiable({
          ...before.hidden.difference(edited),
          ...editedHidden,
        }),
      );
    });
  }

  Future<void> reset() =>
      _write((_) => const HomeSectionPreferences.defaults());

  Future<void> _write(
    HomeSectionPreferences Function(HomeSectionPreferences) edit,
  ) {
    final storage = ref.read(storageServiceProvider);
    bool ownsStorage() =>
        ref.mounted && identical(storage, ref.read(storageServiceProvider));

    final write = _writes.then((_) async {
      if (!ownsStorage()) return;
      final current = state;
      final updated = edit(current);
      if (listEquals(current.order, updated.order) &&
          setEquals(current.hidden, updated.hidden)) {
        return;
      }
      // A single Hive value commits visibility and order together.
      await storage.setString(
        _key,
        updated.order.isEmpty && updated.hidden.isEmpty
            ? null
            : jsonEncode({
                'order': updated.order,
                'hidden': updated.hidden.toList(),
              }),
      );
      if (ownsStorage()) state = updated;
    });
    // The failed caller reports the error, not the next valid edit.
    _writes = write.catchError((Object _) {});
    return write;
  }

  static Set<String> _ids(Object? entries) => {
    if (entries is Iterable)
      for (final entry in entries)
        if (entry is String && entry.trim().isNotEmpty) entry.trim(),
  };
}
