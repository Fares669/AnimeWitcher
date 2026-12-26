// Matches `lib/main.dart`, which uses window_manager's legacy bridge.
// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:io';

import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/legacy.dart';

import '../../platform/platform_capabilities.dart';

/// Manages the desktop system tray icon and close-to-tray behavior so
/// in-process `libgopeed` downloads continue while the main window is hidden.
///
/// Uses `tray_manager` 0.9.x's native API alongside `window_manager`'s legacy
/// bridge (matching `lib/main.dart`). Safe no-op off desktop / on Tizen & Web.
final class GopeedDesktopTray with WindowListener {
  GopeedDesktopTray({
    this._capabilities,
    this.baseTooltip = 'AnimeWitcher',
    this.hideWhenIdle = false,
  });

  final PlatformCapabilities? _capabilities;
  final String baseTooltip;

  /// When `true`, closing the window hides to the tray even when no downloads
  /// are active. Defaults to hiding only while active downloads > 0.
  final bool hideWhenIdle;

  bool _initialized = false;
  bool _exiting = false;
  bool _traySupported = false;
  int _activeDownloadCount = 0;

  Future<void> Function()? _onPauseAll;
  Future<void> Function()? _onResumeAll;
  Future<void> Function()? _onExit;

  TrayIcon? _trayIcon;
  Image? _icon;
  Menu? _menu;
  final List<MenuItem> _menuItems = <MenuItem>[];
  final List<(MenuItem, ListenerId)> _menuListeners =
      <(MenuItem, ListenerId)>[];
  ListenerId? _trayListenerId;

  bool get isInitialized => _initialized;

  int get activeDownloadCount => _activeDownloadCount;

  bool get _isDesktop {
    final caps = _capabilities ?? PlatformCapabilities.current;
    return caps.isDesktopOS;
  }

  /// Creates the tray icon, registers the context menu (`Show`, `Pause All`,
  /// `Resume All`, `Exit`), and hooks close-to-tray on desktop platforms.
  Future<void> initialize({
    required Future<void> Function() onPauseAll,
    required Future<void> Function() onResumeAll,
    required Future<void> Function() onExit,
    String? iconPath,
  }) async {
    if (!_isDesktop || _initialized) return;
    _onPauseAll = onPauseAll;
    _onResumeAll = onResumeAll;
    _onExit = onExit;

    if (Platform.isLinux) {
      final display = Platform.environment['DISPLAY']?.trim() ?? '';
      final wayland = Platform.environment['WAYLAND_DISPLAY']?.trim() ?? '';
      if (display.isEmpty && wayland.isEmpty) {
        _traySupported = false;
        return;
      }
    }

    try {
      _traySupported = TrayManager.instance.isSupported();
    } catch (_) {
      _traySupported = false;
    }
    if (!_traySupported) return;

    final trayIcon = TrayIcon.create();
    if (trayIcon == null) return;
    _trayIcon = trayIcon;

    if (iconPath != null && iconPath.isNotEmpty) {
      final loaded = iconPath.startsWith('data:image/')
          ? Image.fromBase64(iconPath)
          : ImageAsset.fromAsset(iconPath) ?? Image.fromFile(iconPath);
      if (loaded != null) {
        _icon = loaded;
        trayIcon.icon = loaded;
      }
    }

    trayIcon.setTooltip(baseTooltip);

    final menu = Menu.create();
    if (menu != null) {
      _menu = menu;
      _addMenuItem(menu, 'Show', () => unawaited(showWindow()));
      menu.addSeparator();
      _addMenuItem(menu, 'Pause All', () {
        final handler = _onPauseAll;
        if (handler != null) unawaited(handler());
      });
      _addMenuItem(menu, 'Resume All', () {
        final handler = _onResumeAll;
        if (handler != null) unawaited(handler());
      });
      menu.addSeparator();
      _addMenuItem(menu, 'Exit', () => unawaited(exitApp()));

      trayIcon.setContextMenu(menu);
      if (Platform.isLinux) {
        trayIcon.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
      }
    }

    _trayListenerId = trayIcon.addListener((event) {
      if (event is TrayIconClickedEvent) {
        unawaited(showWindow());
      }
    });

    trayIcon.setVisible(true);

    windowManager.addListener(this);
    await windowManager.setPreventClose(true);
    _initialized = true;
  }

  void _addMenuItem(Menu menu, String label, void Function() onClick) {
    final item = MenuItem.createWithLabelAndType(label, MenuItemType.normal);
    if (item == null) return;
    final listenerId = item.addListener((event) {
      if (event is MenuItemClickedEvent) {
        onClick();
      }
    });
    _menuItems.add(item);
    _menuListeners.add((item, listenerId));
    menu.addItem(item);
  }

  /// Updates the active download count and tray tooltip.
  void updateActiveDownloads(int count, {double bytesPerSec = 0}) {
    _activeDownloadCount = count < 0 ? 0 : count;
    if (!_isDesktop || !_initialized) return;
    final trayIcon = _trayIcon;
    if (trayIcon == null) return;
    if (_activeDownloadCount == 0) {
      trayIcon.setTooltip(baseTooltip);
      return;
    }
    final noun = _activeDownloadCount == 1 ? 'download' : 'downloads';
    final speed = bytesPerSec > 0 ? ' • ${_formatSpeed(bytesPerSec)}' : '';
    trayIcon.setTooltip(
      '$baseTooltip — $_activeDownloadCount $noun active$speed',
    );
  }

  Future<void> showWindow() async {
    if (!_isDesktop) return;
    await windowManager.show();
    await windowManager.focus();
  }

  /// Gracefully stops downloads via `onExit`, tears down the tray icon, and
  /// destroys the desktop window.
  Future<void> exitApp() async {
    if (!_isDesktop || _exiting) return;
    _exiting = true;
    try {
      await _onExit?.call();
    } finally {
      await windowManager.setPreventClose(false);
      await dispose();
      await windowManager.destroy();
    }
  }

  @override
  void onWindowClose() {
    if (!_isDesktop || !_initialized || _exiting) return;
    if (hideWhenIdle || _activeDownloadCount > 0) {
      unawaited(windowManager.hide());
      return;
    }
    unawaited(exitApp());
  }

  Future<void> dispose() async {
    if (!_isDesktop) return;
    windowManager.removeListener(this);

    final trayListenerId = _trayListenerId;
    _trayListenerId = null;
    if (trayListenerId != null) {
      _trayIcon?.removeListener(trayListenerId);
    }

    for (final (item, listenerId) in _menuListeners) {
      item.removeListener(listenerId);
    }
    _menuListeners.clear();

    for (final item in _menuItems) {
      item.dispose();
    }
    _menuItems.clear();

    _menu?.dispose();
    _menu = null;

    _icon?.dispose();
    _icon = null;

    _trayIcon?.dispose();
    _trayIcon = null;

    _initialized = false;
  }

  static String _formatSpeed(double bytesPerSec) {
    const kib = 1024.0;
    const mib = 1024.0 * 1024.0;
    if (bytesPerSec >= mib) {
      return '${(bytesPerSec / mib).toStringAsFixed(1)} MB/s';
    }
    if (bytesPerSec >= kib) {
      return '${(bytesPerSec / kib).toStringAsFixed(0)} KB/s';
    }
    return '${bytesPerSec.toStringAsFixed(0)} B/s';
  }
}
