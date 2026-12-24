/// Android [ReadinessProvider]: permission_handler for permissions,
/// flutter_blue_plus for the adapter. iOS is a later step.
library;

import 'dart:async';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart' as ph;

import 'readiness.dart';

class AndroidReadiness implements ReadinessProvider {
  AndroidReadiness({Future<int> Function()? sdkInt})
      : _sdkInt = sdkInt ?? _deviceSdk;

  final Future<int> Function() _sdkInt;

  static Future<int> _deviceSdk() async =>
      (await DeviceInfoPlugin().androidInfo).version.sdkInt;

  /// Android 12 (API 31) replaced location with nearby-devices permissions.
  static const _firstNearbyDevicesSdk = 31;

  Future<List<ph.Permission>> _required() async =>
      (await _sdkInt()) >= _firstNearbyDevicesSdk
          ? [ph.Permission.bluetoothScan, ph.Permission.bluetoothConnect]
          : [ph.Permission.locationWhenInUse];

  PermissionState _convert(ph.PermissionStatus s) {
    if (s.isGranted || s.isLimited) return PermissionState.granted;
    if (s.isPermanentlyDenied) return PermissionState.permanentlyDenied;
    return PermissionState.denied;
  }

  Future<PermissionState> _permissions() async => worstPermission(
        [for (final p in await _required()) _convert(await p.status)],
      );

  AdapterStatus _convertAdapter(BluetoothAdapterState s) => switch (s) {
        BluetoothAdapterState.on => AdapterStatus.on,
        BluetoothAdapterState.off ||
        BluetoothAdapterState.turningOff ||
        BluetoothAdapterState.turningOn =>
          AdapterStatus.off,
        BluetoothAdapterState.unauthorized => AdapterStatus.unauthorized,
        BluetoothAdapterState.unavailable => AdapterStatus.unavailable,
        BluetoothAdapterState.unknown => AdapterStatus.unknown,
      };

  @override
  Future<Readiness> check() async {
    final supported = await FlutterBluePlus.isSupported;
    final permissions = await _permissions();
    final adapter = await FlutterBluePlus.adapterState
        .firstWhere((s) => s != BluetoothAdapterState.unknown)
        .timeout(const Duration(seconds: 3),
            onTimeout: () => BluetoothAdapterState.unknown);
    var locationOff = false;
    if ((await _sdkInt()) < _firstNearbyDevicesSdk &&
        permissions == PermissionState.granted) {
      locationOff = !(await ph.Permission.location.serviceStatus.isEnabled);
    }
    return decideReadiness(ReadinessInputs(
      bleSupported: supported,
      permissions: permissions,
      adapter: _convertAdapter(adapter),
      locationServicesOff: locationOff,
    ));
  }

  @override
  Future<Readiness> requestPermissions() async {
    await (await _required()).request();
    return check();
  }

  @override
  Future<bool> turnOnBluetooth() async {
    try {
      await FlutterBluePlus.turnOn();
    } catch (_) {
      // The user declined the system dialog, or it could not be shown.
    }
    return FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on;
  }

  @override
  Future<void> openSettings() async {
    await ph.openAppSettings();
  }

  @override
  Stream<void> get changes => FlutterBluePlus.adapterState.map((_) {});
}
