import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:social_save/core/engine/local_engine.dart';
import 'package:social_save/core/platform/plat.dart';
import 'package:social_save/features/library/hotspot_share.dart';
import 'package:social_save/features/library/session_ui.dart';
import 'package:social_save/features/library/share_session.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';
import 'package:social_save/core/diagnostics/quiet_log.dart';

/// Windows tray while a share session, hotspot, or signed-in chat is active.
///
/// The tray is only a status shortcut while the window is open. Closing the
/// window quits SocialSave and stops the download engine. It does not hide
/// the app in the tray.
class DesktopTray with TrayListener, WindowListener {
  DesktopTray._();
  static final DesktopTray instance = DesktopTray._();

  static bool _installed = false;
  bool _shown = false;
  bool _messages = false;
  bool _quitting = false;
  String _tip = '';
  Timer? _tipTimer;

  /// Brings the window back after a toast click or a tray Open.
  static Future<void> show() async {
    try {
      await instance._showWindow();
    } catch (e) { logQuiet('desktop_tray', e); }
  }

  /// Signed-in chat can show the tray while the window is open.
  static void messages(bool on) {
    final changed = instance._messages != on;
    instance._messages = on;
    if (changed || (on && !instance._shown)) instance._sync();
  }

  static Future<void> install() async {
    if (_installed || kIsWeb || !Plat.isWindows) return;
    _installed = true;
    try {
      await windowManager.ensureInitialized();
      windowManager.addListener(instance);
      trayManager.addListener(instance);
      // Closing the window must quit, even if a session or chat is active.
      await windowManager.setPreventClose(false);
    } catch (e) {
      debugPrint('[tray] init failed: $e');
      return;
    }
    for (final l in [ShareSession.peer, ShareSession.state, ShareSession.revision, HotspotShare.hostRunning]) {
      l.addListener(instance._sync);
    }
  }

  bool get _sharing => ShareSession.active || HotspotShare.hostRunning.value;

  bool get _active => _sharing || _messages;

  void _sync() {
    unawaited(_apply());
  }

  Future<void> _apply() async {
    try {
      if (_active && !_shown) {
        await trayManager.setIcon('assets/tray/app_icon.ico');
        await _menu();
        _shown = true;
      }
      if (_active) {
        final tip = ShareSession.active
            ? '${ShareSession.statusTitle} · ${ShareSession.statusText}'
            : HotspotShare.hostRunning.value
            ? 'SocialSave · PC hotspot on, waiting for a phone'
            : 'SocialSave · messages on';
        final t = tip.length > 120 ? '${tip.substring(0, 119)}…' : tip;
        if (t != _tip) {
          _tip = t;
          _tipTimer ??= Timer(const Duration(milliseconds: 800), () async {
            _tipTimer = null;
            try {
              await trayManager.setToolTip(_tip);
              await _menu();
            } catch (e) { logQuiet('desktop_tray', e); }
          });
        }
      } else if (_shown) {
        _shown = false;
        _tipTimer?.cancel();
        _tipTimer = null;
        _tip = '';
        await trayManager.destroy();
      }
    } catch (e) {
      debugPrint('[tray] $e');
    }
  }

  Future<void> _menu() async {
    final p = ShareSession.peer.value;
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'status', label: p == null ? 'SocialSave' : ShareSession.statusTitle, disabled: true),
      MenuItem.separator(),
      MenuItem(key: 'open', label: 'Open SocialSave'),
      if (p != null || HotspotShare.hostRunning.value)
        MenuItem(key: 'disconnect', label: p == null ? 'Stop hotspot' : 'Disconnect from ${p.name}'),
      MenuItem(key: 'quit', label: 'Quit'),
    ]));
  }

  Future<void> quit() => _quit();

  Future<void> _quit() async {
    if (_quitting) return;
    _quitting = true;
    _messages = false;
    _shown = false;
    _tipTimer?.cancel();
    _tipTimer = null;
    _tip = '';
    try {
      if (ShareSession.active) await ShareSession.disconnect();
    } catch (e) { logQuiet('desktop_tray', e); }
    try {
      if (HotspotShare.hostRunning.value) await HotspotShare.stop();
    } catch (e) { logQuiet('desktop_tray', e); }
    try {
      await LocalEngine.shutdown();
    } catch (e) { logQuiet('desktop_tray', e); }
    try {
      await trayManager.destroy();
    } catch (e) { logQuiet('desktop_tray', e); }
    try {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (e) { logQuiet('desktop_tray', e); }
  }

  Future<void> _showWindow({bool session = false}) async {
    await windowManager.show();
    await windowManager.restore();
    await windowManager.focus();
    if (session && ShareSession.active) unawaited(openSessionScreen());
  }

  @override
  void onWindowClose() {
    unawaited(_quit());
  }

  @override
  void onTrayIconMouseDown() => unawaited(_showWindow(session: true));

  @override
  void onTrayIconRightMouseDown() => unawaited(trayManager.popUpContextMenu());

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'open':
        unawaited(_showWindow(session: true));
      case 'disconnect':
        unawaited(() async {
          if (ShareSession.active) {
            await ShareSession.disconnect();
          } else {
            await HotspotShare.stop();
          }
        }());
      case 'quit':
        unawaited(_quit());
    }
  }
}
