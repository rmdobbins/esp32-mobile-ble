/// Can this phone use BLE right now? Permissions, Bluetooth on, and (on old
/// Android) location services. Pure Dart: platform code lives in
/// android_readiness.dart behind [ReadinessProvider].
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

enum Readiness {
  /// First check not finished.
  checking,
  ready,

  /// No BLE hardware.
  unsupported,

  /// Permission not granted yet; asking can show the system prompt.
  permissionNeeded,

  /// Permission refused with "don't ask again"; only system settings can fix it.
  permissionBlocked,
  bluetoothOff,

  /// Android 11 and older need location services on to scan. Never on 12+.
  locationOff,
}

enum PermissionState { granted, denied, permanentlyDenied }

enum AdapterStatus { unknown, on, off, unauthorized, unavailable }

/// Worst state wins, so one blocked permission is never hidden by a granted one.
PermissionState worstPermission(Iterable<PermissionState> states) {
  var worst = PermissionState.granted;
  for (final s in states) {
    if (s == PermissionState.permanentlyDenied) return s;
    if (s == PermissionState.denied) worst = s;
  }
  return worst;
}

class ReadinessInputs {
  const ReadinessInputs({
    required this.bleSupported,
    required this.permissions,
    required this.adapter,
    this.locationServicesOff = false,
  });
  final bool bleSupported;
  final PermissionState permissions;
  final AdapterStatus adapter;

  /// Only meaningful where scanning needs location (Android 11 and older).
  final bool locationServicesOff;
}

/// Order matters: each step needs the previous one (Bluetooth can only be
/// switched on once the connect permission is held).
Readiness decideReadiness(ReadinessInputs i) {
  if (!i.bleSupported || i.adapter == AdapterStatus.unavailable) {
    return Readiness.unsupported;
  }
  switch (i.permissions) {
    case PermissionState.permanentlyDenied:
      return Readiness.permissionBlocked;
    case PermissionState.denied:
      return Readiness.permissionNeeded;
    case PermissionState.granted:
      break;
  }
  switch (i.adapter) {
    case AdapterStatus.unauthorized:
      return Readiness.permissionNeeded;
    case AdapterStatus.off:
      return Readiness.bluetoothOff;
    case AdapterStatus.unknown:
      return Readiness.checking;
    case AdapterStatus.on:
    case AdapterStatus.unavailable:
      break;
  }
  if (i.locationServicesOff) return Readiness.locationOff;
  return Readiness.ready;
}

abstract interface class ReadinessProvider {
  /// Reads the current state. Never shows a prompt.
  Future<Readiness> check();

  /// Shows the system permission prompt if allowed, then returns the new state.
  Future<Readiness> requestPermissions();

  /// Asks the system to switch Bluetooth on (Android shows a dialog). True if
  /// it is on afterwards.
  Future<bool> turnOnBluetooth();

  Future<void> openSettings();

  /// Fires when something that affects readiness changed (adapter on/off).
  Stream<void> get changes;
}

class ReadinessController extends ChangeNotifier {
  ReadinessController(this.provider, {this.onBecameReady});

  final ReadinessProvider provider;

  /// Called when state moves from anything else to [Readiness.ready]. Use it
  /// to resume a stalled connection without waiting for the retry timer.
  final void Function()? onBecameReady;

  Readiness _state = Readiness.checking;
  StreamSubscription<void>? _sub;
  bool _disposed = false;

  Readiness get state => _state;
  bool get isReady => _state == Readiness.ready;

  Future<void> start() async {
    _sub ??= provider.changes.listen((_) => refresh());
    await refresh();
  }

  /// Re-reads the state. Call when the app returns to the foreground: the
  /// user may have changed settings meanwhile.
  Future<void> refresh() async => _set(await provider.check());

  Future<void> requestPermissions() async =>
      _set(await provider.requestPermissions());

  Future<void> turnOnBluetooth() async {
    await provider.turnOnBluetooth();
    await refresh();
  }

  Future<void> openSettings() => provider.openSettings();

  void _set(Readiness next) {
    if (_disposed) return;
    final was = _state;
    if (next == was) return;
    _state = next;
    notifyListeners();
    if (next == Readiness.ready) onBecameReady?.call();
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    super.dispose();
  }
}
