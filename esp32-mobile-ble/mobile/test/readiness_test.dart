import 'dart:async';

import 'package:esp32_ble_app/ble/readiness.dart';
import 'package:esp32_ble_app/screens/readiness_gate.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeReadiness implements ReadinessProvider {
  Readiness current = Readiness.permissionNeeded;

  /// What each action leads to.
  Readiness afterRequest = Readiness.bluetoothOff;
  Readiness afterTurnOn = Readiness.ready;

  final changesController = StreamController<void>.broadcast();
  int checks = 0, requests = 0, turnOns = 0, settingsOpened = 0;

  @override
  Future<Readiness> check() async {
    checks++;
    return current;
  }

  @override
  Future<Readiness> requestPermissions() async {
    requests++;
    return current = afterRequest;
  }

  @override
  Future<bool> turnOnBluetooth() async {
    turnOns++;
    current = afterTurnOn;
    return current == Readiness.ready;
  }

  @override
  Future<void> openSettings() async => settingsOpened++;

  @override
  Stream<void> get changes => changesController.stream;
}

ReadinessInputs inputs({
  bool supported = true,
  PermissionState perms = PermissionState.granted,
  AdapterStatus adapter = AdapterStatus.on,
  bool locationOff = false,
}) =>
    ReadinessInputs(
      bleSupported: supported,
      permissions: perms,
      adapter: adapter,
      locationServicesOff: locationOff,
    );

void main() {
  group('decideReadiness', () {
    test('everything in order is ready', () {
      expect(decideReadiness(inputs()), Readiness.ready);
    });
    test('no BLE hardware or an unavailable adapter is unsupported', () {
      expect(decideReadiness(inputs(supported: false)), Readiness.unsupported);
      expect(decideReadiness(inputs(adapter: AdapterStatus.unavailable)),
          Readiness.unsupported);
    });
    test('permissions come before Bluetooth being off', () {
      expect(
          decideReadiness(
              inputs(perms: PermissionState.denied, adapter: AdapterStatus.off)),
          Readiness.permissionNeeded);
      expect(
          decideReadiness(inputs(
              perms: PermissionState.permanentlyDenied,
              adapter: AdapterStatus.off)),
          Readiness.permissionBlocked);
    });
    test('Bluetooth off', () {
      expect(decideReadiness(inputs(adapter: AdapterStatus.off)),
          Readiness.bluetoothOff);
    });
    test('location off only matters once everything else is satisfied', () {
      expect(decideReadiness(inputs(locationOff: true)), Readiness.locationOff);
      expect(
          decideReadiness(inputs(locationOff: true, adapter: AdapterStatus.off)),
          Readiness.bluetoothOff);
    });
    test('unknown adapter is still checking; unauthorized needs permission', () {
      expect(decideReadiness(inputs(adapter: AdapterStatus.unknown)),
          Readiness.checking);
      expect(decideReadiness(inputs(adapter: AdapterStatus.unauthorized)),
          Readiness.permissionNeeded);
    });
  });

  test('worstPermission: one blocked permission is never hidden', () {
    const g = PermissionState.granted,
        d = PermissionState.denied,
        p = PermissionState.permanentlyDenied;
    expect(worstPermission([]), g);
    expect(worstPermission([g, g]), g);
    expect(worstPermission([g, d]), d);
    expect(worstPermission([d, g, p]), p);
    expect(worstPermission([p, d]), p);
  });

  group('ReadinessController', () {
    late FakeReadiness fake;
    late int readyCalls;
    late ReadinessController c;
    setUp(() {
      fake = FakeReadiness();
      readyCalls = 0;
      c = ReadinessController(fake, onBecameReady: () => readyCalls++);
      addTearDown(c.dispose);
    });

    test('starts as checking, then reports the first check', () async {
      expect(c.state, Readiness.checking);
      await c.start();
      expect(c.state, Readiness.permissionNeeded);
      expect(c.isReady, isFalse);
    });

    test('permission, then Bluetooth, then ready: each step advances', () async {
      await c.start();
      await c.requestPermissions();
      expect(c.state, Readiness.bluetoothOff);
      await c.turnOnBluetooth();
      expect(c.state, Readiness.ready);
      expect(c.isReady, isTrue);
      expect(readyCalls, 1);
    });

    test('a declined Bluetooth dialog leaves it off', () async {
      fake.current = Readiness.bluetoothOff;
      fake.afterTurnOn = Readiness.bluetoothOff;
      await c.start();
      await c.turnOnBluetooth();
      expect(c.state, Readiness.bluetoothOff);
      expect(readyCalls, 0);
    });

    test('adapter changes trigger a re-check', () async {
      fake.current = Readiness.ready;
      await c.start();
      expect(readyCalls, 1);
      fake.current = Readiness.bluetoothOff; // user pulls down the shade
      fake.changesController.add(null);
      await pumpEventQueue();
      expect(c.state, Readiness.bluetoothOff);
      fake.current = Readiness.ready;
      fake.changesController.add(null);
      await pumpEventQueue();
      expect(c.state, Readiness.ready);
      expect(readyCalls, 2); // fires on each return to ready
    });

    test('refresh notifies only when the state changes', () async {
      await c.start();
      var notified = 0;
      c.addListener(() => notified++);
      await c.refresh();
      await c.refresh();
      expect(notified, 0);
      fake.current = Readiness.ready;
      await c.refresh();
      expect(notified, 1);
    });

    test('does not call back after dispose', () async {
      final own = ReadinessController(fake, onBecameReady: () => readyCalls++);
      await own.start();
      own.dispose();
      fake.current = Readiness.ready;
      fake.changesController.add(null);
      await pumpEventQueue();
      expect(readyCalls, 0);
    });
  });

  group('ReadinessGate', () {
    late FakeReadiness fake;
    late ReadinessController c;
    setUp(() {
      fake = FakeReadiness();
      c = ReadinessController(fake);
      addTearDown(c.dispose);
    });

    Future<void> show(WidgetTester t) async {
      await t.pumpWidget(MaterialApp(
          home: ReadinessGate(controller: c, child: const Text('APP'))));
      await t.pumpAndSettle();
    }

    testWidgets('shows the app once ready', (t) async {
      fake.current = Readiness.ready;
      await show(t);
      expect(find.text('APP'), findsOneWidget);
    });

    testWidgets('permission prompt button calls through', (t) async {
      await show(t);
      expect(find.text('Allow Bluetooth access'), findsOneWidget);
      expect(find.text('APP'), findsNothing);
      await t.tap(find.text('Allow'));
      await t.pumpAndSettle();
      expect(fake.requests, 1);
      expect(find.text('Bluetooth is off'), findsOneWidget);
    });

    testWidgets('turning Bluetooth on reveals the app', (t) async {
      fake.current = Readiness.bluetoothOff;
      await show(t);
      await t.tap(find.text('Turn on Bluetooth'));
      await t.pumpAndSettle();
      expect(fake.turnOns, 1);
      expect(find.text('APP'), findsOneWidget);
    });

    testWidgets('blocked permission offers system settings', (t) async {
      fake.current = Readiness.permissionBlocked;
      await show(t);
      await t.tap(find.text('Open settings'));
      expect(fake.settingsOpened, 1);
    });

    testWidgets('location off explains it is not tracking', (t) async {
      fake.current = Readiness.locationOff;
      await show(t);
      expect(find.textContaining('does not use your location'), findsOneWidget);
      await t.tap(find.text('Check again'));
      await t.pumpAndSettle();
      expect(fake.checks, greaterThanOrEqualTo(2));
    });

    testWidgets('unsupported phone has no action button', (t) async {
      fake.current = Readiness.unsupported;
      await show(t);
      expect(find.text('Bluetooth LE not available'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('returning to the foreground re-checks', (t) async {
      fake.current = Readiness.permissionBlocked;
      await show(t);
      final before = fake.checks;
      fake.current = Readiness.ready; // user fixed it in settings
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(fake.checks, greaterThan(before));
      expect(find.text('APP'), findsOneWidget);
    });
  });
}
