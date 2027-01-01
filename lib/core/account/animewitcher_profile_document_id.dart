import 'dart:convert';

final _invalidProfileIdChars = RegExp(r'[/\\%?#@\s\x00-\x1f\x7f]');

/// The native account document ID must be one Firestore path segment. Never
/// turn a URL, document reference, or email into a profile lookup.
bool isAnimeWitcherProfileDocumentId(String id) =>
    id.isNotEmpty &&
    id != '.' &&
    id != '..' &&
    id.length <= 1500 &&
    !_invalidProfileIdChars.hasMatch(id) &&
    (id.length <= 500 || utf8.encode(id).length <= 1500);
