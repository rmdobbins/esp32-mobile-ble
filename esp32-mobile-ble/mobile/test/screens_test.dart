import 'package:esp32_ble_app/app.dart';
import 'package:esp32_ble_app/app_controller.dart';
import 'package:esp32_ble_app/ble/ble_transport.dart';
import 'package:esp32_ble_app/ble/readiness.dart';
import 'package:esp32_ble_app/state/connection_manager.dart';
import 'package:esp32_ble_app/state/device_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_readiness.dart';
import 'support/fakes.dart';

const saved = SavedDevice(ref: 'AA:BB', deviceId: deviceIdHex, name: 'ESP32BLE-0001');

late FakeTransport transport;
late MemoryDeviceStore store;
late ManualDelay delay;
late FakeReadiness readiness;
late AppController app;

Future<void> launch(WidgetTester t, {SavedDevice? initial, Readiness ready = Readiness.ready}) async {
  transport = FakeTransport();
  store = MemoryDeviceStore(initial);
  delay = ManualDelay();
  readiness = FakeReadiness()..current = ready;
  app = AppController(
    manager: ConnectionManager(
      transport: transport,
      store: store,
      delay: delay.call,
      commandTimeout: const Duration(milliseconds: 50),
    ),
    readinessProvider: readiness,
  );
  await t.pumpWidget(App(controller: app));
  await settle(t);
}

/// pumpAndSettle never returns while the scan spinner animates, so pump a
/// bounded number of frames instead.
Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

/// Follows the real lifecycle order, which newer Flutter asserts.
void background(WidgetTester t) {
  for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
    t.binding.handleAppLifecycleStateChanged(s);
  }
}

void foreground(WidgetTester t) {
  for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
    t.binding.handleAppLifecycleStateChanged(s);
  }
}

/// Unmount first so screens cancel their scan timers, then dispose.
Future<void> finish(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  app.dispose();
}

void main() {
  testWidgets('nothing connects until Bluetooth is ready', (t) async {
    await launch(t, initial: saved, ready: Readiness.bluetoothOff);
    expect(find.text('Bluetooth is off'), findsOneWidget);
    expect(transport.connectCount, 0);

    transport.willConnect(FakeLink());
    readiness.current = Readiness.ready;
    readiness.changesController.add(null);
    await settle(t);
    expect(transport.connectCount, 1);
    expect(find.text('Sensors'), findsOneWidget);
    await finish(t);
  });

  testWidgets('with no saved device the app starts on the scan screen', (t) async {
    await launch(t);
    expect(find.text('Choose a device'), findsOneWidget);
    expect(find.text('Looking for devices…'), findsOneWidget);
    await finish(t);
  });

  testWidgets('devices are listed strongest signal first', (t) async {
    await launch(t);
    transport.scanController
      ..add(const DiscoveredDevice(ref: 'C1', name: 'ESP32BLE-aaaa', rssi: -80))
      ..add(const DiscoveredDevice(ref: 'C2', name: 'ESP32BLE-bbbb', rssi: -40));
    await settle(t);
    final first = t.getTopLeft(find.text('ESP32BLE-bbbb')).dy;
    final second = t.getTopLeft(find.text('ESP32BLE-aaaa')).dy;
    expect(first, lessThan(second));
    expect(find.text('-40 dBm'), findsOneWidget);
    await finish(t);
  });

  testWidgets('tapping a device connects, saves it, and shows it connected', (t) async {
    await launch(t);
    transport.willConnect(FakeLink());
    transport.scanController
        .add(const DiscoveredDevice(ref: 'AA:BB', name: 'ESP32BLE-0001', rssi: -50));
    await settle(t);
    await t.tap(find.text('ESP32BLE-0001'));
    await settle(t);
    expect(find.text('Sensors'), findsOneWidget);
    expect(store.device!.deviceId, deviceIdHex);
    await finish(t);
  });

  testWidgets('an incompatible device shows a clear error back on the list', (t) async {
    await launch(t);
    transport.willConnect(FakeLink(info: infoPacket(version: 2)));
    transport.scanController
        .add(const DiscoveredDevice(ref: 'AA:BB', name: 'ESP32BLE-0001'));
    await settle(t);
    await t.tap(find.text('ESP32BLE-0001'));
    await settle(t);
    expect(find.text('Choose a device'), findsOneWidget);
    expect(find.textContaining('different protocol version'), findsOneWidget);
    expect(store.device, isNull);
    await finish(t);
  });

  testWidgets('an unreachable device shows a timeout error', (t) async {
    await launch(t);
    transport.willFail();
    transport.scanController
        .add(const DiscoveredDevice(ref: 'AA:BB', name: 'ESP32BLE-0001'));
    await settle(t);
    await t.tap(find.text('ESP32BLE-0001'));
    await settle(t);
    expect(find.textContaining('Could not reach the device'), findsOneWidget);
    await finish(t);
  });

  testWidgets('empty result explains the one-connection limit; rescan works', (t) async {
    await launch(t);
    await app.manager.stopScan();
    await settle(t);
    expect(find.textContaining('No devices found'), findsOneWidget);
    expect(find.textContaining('one connection at a time'), findsOneWidget);
    await t.tap(find.byTooltip('Scan again'));
    await settle(t);
    expect(app.manager.phase, ConnectionPhase.scanning);
    expect(find.text('Looking for devices…'), findsOneWidget);
    await finish(t);
  });

  testWidgets('Cancel during the first connection returns to the list', (t) async {
    await launch(t);
    transport.connects.add(() async {
      await Future<void>.delayed(const Duration(seconds: 5));
      return FakeLink();
    });
    transport.scanController
        .add(const DiscoveredDevice(ref: 'AA:BB', name: 'ESP32BLE-0001'));
    await settle(t);
    await t.tap(find.text('ESP32BLE-0001'));
    await settle(t);
    expect(find.text('Connecting to ESP32BLE-0001…'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pump();
    expect(find.text('Choose a device'), findsOneWidget);
    await t.pump(const Duration(seconds: 6)); // let the late connect finish
    await finish(t);
  });

  testWidgets('a saved device reconnects on launch; Forget returns to discovery', (t) async {
    await launch(t, initial: saved);
    expect(find.textContaining('Reconnecting'), findsOneWidget);
    expect(find.text('Try now'), findsOneWidget);
    await t.tap(find.text('Forget device'));
    await settle(t);
    expect(find.text('Choose a device'), findsOneWidget);
    expect(store.device, isNull);
    await finish(t);
  });

  testWidgets('Try now retries without waiting for the backoff', (t) async {
    await launch(t, initial: saved);
    transport.willConnect(FakeLink());
    await t.tap(find.text('Try now'));
    await settle(t);
    expect(find.text('Sensors'), findsOneWidget);
    await finish(t);
  });

  group('AppController lifecycle', () {
    testWidgets('background pauses, foreground resumes', (t) async {
      await launch(t, initial: saved);
      transport.willConnect(FakeLink());
      await t.tap(find.text('Try now'));
      await settle(t);
      expect(app.manager.phase, ConnectionPhase.ready);

      background(t);
      await settle(t);
      expect(app.manager.phase, ConnectionPhase.paused);

      transport.willConnect(FakeLink());
      foreground(t);
      await settle(t);
      expect(app.manager.phase, ConnectionPhase.ready);
      // Launch attempt, Try now, then the resume after backgrounding.
      expect(transport.connectCount, 3);
      await finish(t);
    });

    testWidgets('foreground while Bluetooth is off does not start a connection', (t) async {
      await launch(t, initial: saved, ready: Readiness.bluetoothOff);
      background(t);
      foreground(t);
      await settle(t);
      expect(transport.connectCount, 0);
      await finish(t);
    });
  });
}
