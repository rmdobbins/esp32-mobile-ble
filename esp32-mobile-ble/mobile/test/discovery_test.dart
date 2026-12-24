import 'package:esp32_ble_app/ble/ble_transport.dart';
import 'package:esp32_ble_app/state/connection_manager.dart';
import 'package:esp32_ble_app/state/device_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const phone = DiscoveredDevice(ref: 'AA:BB', name: 'ESP32BLE-0001');

late FakeTransport transport;
late MemoryDeviceStore store;
late ConnectionManager m;

void build({SavedDevice? initial, Duration scan = const Duration(seconds: 30)}) {
  transport = FakeTransport();
  store = MemoryDeviceStore(initial);
  m = ConnectionManager(
    transport: transport,
    store: store,
    delay: ManualDelay().call,
    scanTimeout: scan,
    commandTimeout: const Duration(milliseconds: 50),
  );
  addTearDown(m.dispose);
}

Future<void> settle() => pumpEventQueue(times: 50);

void main() {
  test('scanning stops by itself after the timeout, keeping the results', () async {
    build(scan: const Duration(milliseconds: 40));
    await m.start();
    m.startScan();
    transport.scanController.add(phone);
    await settle();
    expect(m.phase, ConnectionPhase.scanning);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(m.phase, ConnectionPhase.noDevice);
    expect(m.discovered.single.ref, 'AA:BB');
    expect(transport.scanController.hasListener, isFalse);
  });

  test('scan again clears the old list', () async {
    build();
    await m.start();
    m.startScan();
    transport.scanController.add(phone);
    await settle();
    await m.stopScan();
    m.startScan();
    expect(m.discovered, isEmpty);
    expect(m.phase, ConnectionPhase.scanning);
  });

  test('an error survives the automatic scan, and a new selection clears it', () async {
    build(initial: const SavedDevice(ref: 'AA:BB', deviceId: deviceIdHex, name: 'x'));
    transport.willConnect(FakeLink(info: infoPacket(version: 2)));
    await m.start();
    await settle();
    expect(m.error, ConnectionError.incompatibleProtocol);
    await m.forget(); // clears the saved device and the error
    expect(m.error, ConnectionError.none);

    // First association with an incompatible device: the error must still be
    // visible when discovery restarts without clearing.
    transport.willConnect(FakeLink(info: infoPacket(version: 2)));
    m.startScan();
    transport.scanController.add(phone);
    await settle();
    await m.select(m.discovered.single);
    await settle();
    expect(m.phase, ConnectionPhase.noDevice);
    expect(m.error, ConnectionError.incompatibleProtocol);
    m.startScan(clearError: false);
    expect(m.error, ConnectionError.incompatibleProtocol);
    await m.stopScan();
    m.startScan();
    expect(m.error, ConnectionError.none);
  });

  group('cancel', () {
    test('abandons a first connection and closes the late link', () async {
      build();
      final late = FakeLink();
      transport.connects.add(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return late;
      });
      await m.start();
      m.startScan();
      transport.scanController.add(phone);
      await settle();
      await m.select(m.discovered.single);
      expect(m.phase, ConnectionPhase.connecting);
      await m.cancel();
      expect(m.phase, ConnectionPhase.noDevice);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(late.isDisconnected, isTrue);
      expect(store.device, isNull);
      expect(m.phase, ConnectionPhase.noDevice);
    });

    test('does nothing for a saved device', () async {
      build(initial: const SavedDevice(ref: 'AA:BB', deviceId: deviceIdHex, name: 'x'));
      transport.willConnect(FakeLink());
      await m.start();
      await settle();
      await m.cancel();
      expect(m.phase, ConnectionPhase.ready);
      expect(m.savedDevice, isNotNull);
    });
  });

  group('PrefsDeviceStore', () {
    test('round trips and clears', () async {
      SharedPreferences.setMockInitialValues({});
      final s = PrefsDeviceStore();
      expect(await s.load(), isNull);
      await s.save(SavedDevice(ref: 'AA:BB', deviceId: 'ab' * 16, name: 'ESP32BLE-abab'));
      final back = (await PrefsDeviceStore().load())!;
      expect((back.ref, back.deviceId, back.name), ('AA:BB', 'ab' * 16, 'ESP32BLE-abab'));
      await s.clear();
      expect(await s.load(), isNull);
    });

    test('a half-written record is treated as no device', () async {
      SharedPreferences.setMockInitialValues({'device.ref': 'AA:BB'});
      expect(await PrefsDeviceStore().load(), isNull);
    });
  });
}
