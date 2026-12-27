import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../utils/app_platform.dart';

/// Tailscale VPN control from inside Absorb (Android).
///
/// The server lives on a Tailscale address and the owner keeps Tailscale off by
/// default to save battery. Turning it off runs [beforeDisconnect] first so
/// local listening progress uploads while the tunnel is still up; turning it on
/// (or detecting it turned on externally) fires [onConnected] so Absorb
/// reconnects and syncs progress.
class TailscaleService extends ChangeNotifier {
  static final TailscaleService _instance = TailscaleService._();
  factory TailscaleService() => _instance;
  TailscaleService._();

  static const _channel = MethodChannel('com.barnabas.absorb/tailscale');

  bool _installed = false;
  bool _connected = false;
  bool _busy = false;
  bool _toggling = false;
  Timer? _pollTimer;

  /// Hook run before turning Tailscale off (e.g. flush pending progress syncs).
  Future<void> Function()? beforeDisconnect;

  /// Hook run whenever Tailscale finishes connecting (in-app or external).
  Future<void> Function()? onConnected;

  bool get installed => _installed;
  bool get connected => _connected;
  bool get busy => _busy;

  void startPolling() {
    if (!AppPlatform.isAndroid || AppPlatform.isTv) return;
    unawaited(refresh());
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_busy) unawaited(refresh());
    });
  }

  void stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<({bool installed, bool connected})> refresh() async {
    if (!AppPlatform.isAndroid || AppPlatform.isTv) {
      return (installed: false, connected: false);
    }
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('status');
      final nextInstalled = res?['installed'] == true;
      final nextConnected = res?['connected'] == true;
      final becameConnected = nextConnected && !_connected && !_toggling;
      final changed = nextInstalled != _installed || nextConnected != _connected;
      _installed = nextInstalled;
      _connected = nextConnected;
      if (changed) notifyListeners();
      if (becameConnected) {
        unawaited(_fireOnConnected());
      }
      return (installed: _installed, connected: _connected);
    } catch (e) {
      debugPrint('[Tailscale] status failed: $e');
      return (installed: _installed, connected: _connected);
    }
  }

  Future<bool> waitFor(bool target, {int seconds = 15}) async {
    for (var i = 0; i < seconds * 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final s = await refresh();
      if (s.connected == target) return true;
    }
    return false;
  }

  Future<bool> setConnected(bool on) async {
    if (!AppPlatform.isAndroid || AppPlatform.isTv) return false;
    if (_busy) return false;
    _busy = true;
    _toggling = true;
    notifyListeners();
    try {
      // Upload this phone's listening progress while the server is still reachable.
      if (!on && beforeDisconnect != null) {
        try {
          await beforeDisconnect!().timeout(const Duration(seconds: 8));
        } catch (e) {
          debugPrint('[Tailscale] beforeDisconnect timed out or failed: $e');
        }
      }
      await _channel.invokeMethod<bool>(on ? 'connect' : 'disconnect');
      final ok = await waitFor(on);
      if (ok && on) {
        // Give the fresh tunnel a moment to carry traffic before pinging ABS.
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        unawaited(_fireOnConnected());
      }
      return ok;
    } catch (e) {
      debugPrint('[Tailscale] setConnected($on) failed: $e');
      return false;
    } finally {
      _busy = false;
      _toggling = false;
      notifyListeners();
    }
  }

  Future<void> _fireOnConnected() async {
    final cb = onConnected;
    if (cb == null) return;
    try {
      await cb();
    } catch (e) {
      debugPrint('[Tailscale] onConnected failed: $e');
    }
  }

  Future<bool> turnOn() => setConnected(true);
  Future<bool> turnOff() => setConnected(false);
  Future<bool> toggle() => setConnected(!_connected);
}
