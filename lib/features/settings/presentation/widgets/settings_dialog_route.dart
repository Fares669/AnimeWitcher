import 'package:flutter/material.dart';

/// A saved draft belongs to this dialog, even if an app navigation event
/// has covered it during the write. Never dismiss the newer page.
void finishSettingsDialog(NavigatorState navigator, ModalRoute<dynamic> route) {
  if (!navigator.mounted || !route.isActive) return;
  if (route.isCurrent) {
    navigator.pop<void>();
  } else {
    navigator.removeRoute(route);
  }
}
