import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'notification_service.g.dart';

@Riverpod(keepAlive: true)
NotificationService notificationService(Ref ref) {
  final service = NotificationService();
  ref.onDispose(service.dispose);
  return service;
}

enum ToastType { info, success, error, warning, progress }

class ToastItem {
  final String id;
  final String? title;
  final String message;
  final ToastType type;
  final IconData? icon;
  final Widget? leading;
  final Duration duration;
  final VoidCallback? onAction;
  final String? actionLabel;
  final DateTime createdAt;

  ToastItem({
    required this.id,
    this.title,
    required this.message,
    this.type = ToastType.info,
    this.icon,
    this.leading,
    this.duration = NotificationService.defaultDuration,
    this.onAction,
    this.actionLabel,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();
}

/// Global toast notifications without needing a [BuildContext] at call sites.
class NotificationService extends ChangeNotifier {
  /// Brief confirmations such as copying the title.
  static const Duration defaultDuration = Duration(seconds: 1);

  static const Duration errorDuration = Duration(seconds: 4);

  final GlobalKey<ScaffoldMessengerState> messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  final List<ToastItem> _toasts = [];
  List<ToastItem> get toasts => List.unmodifiable(_toasts);

  static const int maxToasts = 4;
  final Map<String, Timer> _dismissTimers = {};
  bool _disposed = false;

  void showToast({
    String? title,
    required String message,
    ToastType type = ToastType.info,
    IconData? icon,
    Widget? leading,
    Duration duration = defaultDuration,
    VoidCallback? onAction,
    String? actionLabel,
  }) {
    final id = UniqueKey().toString();
    final item = ToastItem(
      id: id,
      title: title,
      message: message,
      type: type,
      icon: icon,
      leading: leading,
      duration: duration,
      onAction: onAction,
      actionLabel: actionLabel,
    );

    _append(item);
  }

  /// Keep an operation's pill visible until its owner dismisses this ID.
  String showProgress(String message, {String? title}) {
    final id = UniqueKey().toString();
    _append(
      ToastItem(
        id: id,
        title: title,
        message: message,
        type: ToastType.progress,
      ),
    );
    return id;
  }

  /// Change progress in place without replaying the entrance or disturbing
  /// another task's message. An evicted or finished ID cannot reappear.
  void updateProgress(String id, {required String message}) {
    final index = _toasts.indexWhere(
      (item) => item.id == id && item.type == ToastType.progress,
    );
    if (index == -1 || _toasts[index].message == message) return;
    final item = _toasts[index];
    _toasts[index] = ToastItem(
      id: id,
      title: item.title,
      message: message,
      type: item.type,
      icon: item.icon,
      leading: item.leading,
      duration: item.duration,
      onAction: item.onAction,
      actionLabel: item.actionLabel,
      createdAt: item.createdAt,
    );
    notifyListeners();
  }

  void _append(ToastItem item) {
    if (_disposed) return;
    if (_toasts.length >= maxToasts) {
      // Avoid replacing active progress with an unrelated short notice.
      final index = _toasts.indexWhere((t) => t.type != ToastType.progress);
      if (index == -1 && item.type != ToastType.progress) return;
      final removed = _toasts.removeAt(index == -1 ? 0 : index);
      _dismissTimers.remove(removed.id)?.cancel();
    }

    _toasts.add(item);
    if (item.type != ToastType.progress) {
      _dismissTimers[item.id] = Timer(
        item.duration,
        () => dismissToast(item.id),
      );
    }
    notifyListeners();
  }

  void dismissToast(String id) {
    _dismissTimers[id]?.cancel();
    _dismissTimers.remove(id);
    final index = _toasts.indexWhere((t) => t.id == id);
    if (index != -1) {
      _toasts.removeAt(index);
      notifyListeners();
    }
  }

  void pauseTimer(String id) {
    _dismissTimers[id]?.cancel();
  }

  void resumeTimer(String id, {Duration? remaining}) {
    final index = _toasts.indexWhere((item) => item.id == id);
    if (index == -1 || _toasts[index].type == ToastType.progress) return;
    _dismissTimers[id]?.cancel();
    _dismissTimers[id] = Timer(remaining ?? _toasts[index].duration, () {
      dismissToast(id);
    });
  }

  void showSuccess(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) {
    showToast(
      title: title,
      message: message,
      type: ToastType.success,
      icon: icon ?? Icons.check_rounded,
      duration: duration,
    );
  }

  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = errorDuration,
  }) {
    showToast(
      title: title,
      message: message,
      type: ToastType.error,
      icon: icon ?? Icons.close_rounded,
      duration: duration,
    );
  }

  void showWarning(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = errorDuration,
  }) {
    showToast(
      title: title,
      message: message,
      type: ToastType.warning,
      icon: icon,
      duration: duration,
    );
  }

  void showInfo(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) {
    showToast(
      title: title,
      message: message,
      type: ToastType.info,
      icon: icon ?? Icons.info_rounded,
      duration: duration,
    );
  }

  void clearToasts() {
    if (_disposed || _toasts.isEmpty) return;
    _clear();
    notifyListeners();
  }

  void _clear() {
    for (final timer in _dismissTimers.values) {
      timer.cancel();
    }
    _dismissTimers.clear();
    _toasts.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    _clear();
    super.dispose();
  }
}

/// Shows the unified pill toast from any [BuildContext] under [ProviderScope].
NotificationService notificationServiceOf(BuildContext context) {
  return ProviderScope.containerOf(
    context,
    listen: false,
  ).read(notificationServiceProvider);
}
