/// The one remembered device (plan section 5.4). This is an app-level
/// association, not Bluetooth bonding.
library;

import 'package:shared_preferences/shared_preferences.dart';

class SavedDevice {
  const SavedDevice({required this.ref, required this.deviceId, required this.name});

  /// Platform reference used to connect (Bluetooth address on Android).
  final String ref;

  /// Hex of the firmware's 16-byte device ID: the stable identity.
  final String deviceId;
  final String name;
}

abstract interface class DeviceStore {
  Future<SavedDevice?> load();
  Future<void> save(SavedDevice device);
  Future<void> clear();
}

class MemoryDeviceStore implements DeviceStore {
  MemoryDeviceStore([this.device]);
  SavedDevice? device;
  @override
  Future<SavedDevice?> load() async => device;
  @override
  Future<void> save(SavedDevice d) async => device = d;
  @override
  Future<void> clear() async => device = null;
}

class PrefsDeviceStore implements DeviceStore {
  static const _ref = 'device.ref';
  static const _id = 'device.id';
  static const _name = 'device.name';

  @override
  Future<SavedDevice?> load() async {
    final p = await SharedPreferences.getInstance();
    final ref = p.getString(_ref), id = p.getString(_id);
    if (ref == null || id == null) return null;
    return SavedDevice(ref: ref, deviceId: id, name: p.getString(_name) ?? '');
  }

  @override
  Future<void> save(SavedDevice d) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_ref, d.ref);
    await p.setString(_id, d.deviceId);
    await p.setString(_name, d.name);
  }

  @override
  Future<void> clear() async {
    final p = await SharedPreferences.getInstance();
    await p.remove(_ref);
    await p.remove(_id);
    await p.remove(_name);
  }
}
