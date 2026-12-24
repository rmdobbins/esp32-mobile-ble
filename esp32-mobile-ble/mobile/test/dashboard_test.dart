import 'package:esp32_ble_app/ble/ble_transport.dart';

import 'package:esp32_ble_app/protocol/protocol.dart';
import 'package:esp32_ble_app/screens/dashboard_screen.dart';
import 'package:esp32_ble_app/state/connection_manager.dart';
import 'package:esp32_ble_app/state/device_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';

const saved = SavedDevice(ref: 'AA:BB', deviceId: deviceIdHex, name: 'ESP32BLE-0001');

late FakeTransport transport;
late ConnectionManager m;
late FakeLink link;

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

/// Connects a saved device, then shows the dashboard for it.
Future<void> show(WidgetTester t, {FakeLink? l, bool respond = true}) async {
  // Tall surface so the lazily built list renders every card.
  t.view.physicalSize = const Size(800, 3000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  transport = FakeTransport();
  link = l ?? FakeLink(status: statusPacket(100, s1: 25.5, s2: 50.25));
  if (respond) {
    link.onWrite = (p) {
      final id = requestIdOf(p);
      link.events.add(resultEvent(1, id, p[1], CommandResultCode.success));
    };
  }
  transport.willConnect(link);
  m = ConnectionManager(
    transport: transport,
    store: MemoryDeviceStore(saved),
    delay: ManualDelay().call,
    commandTimeout: const Duration(milliseconds: 100),
  );
  await t.pumpWidget(MaterialApp(home: DashboardScreen(manager: m)));
  await m.start();
  await settle(t);
}

Future<void> finish(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  m.dispose();
}

void main() {
  testWidgets('shows sensors, power and an honest battery', (t) async {
    await show(t);
    expect(find.text('25.5'), findsOneWidget);
    expect(find.text('50.3'), findsOneWidget); // 50.25 to one decimal
    expect(find.text('Source: External power'), findsOneWidget);
    expect(find.text('Battery: Unavailable'), findsOneWidget);
    expect(find.text('Not connected. Showing the last known values while reconnecting.'),
        findsNothing);
    await finish(t);
  });

  testWidgets('held and above-threshold flags are shown', (t) async {
    await show(t, l: FakeLink(status: statusPacket(100, flags: 0x06)));
    expect(find.text('Held'), findsOneWidget);
    expect(find.text('Above threshold'), findsOneWidget);
    await finish(t);
  });

  testWidgets('live telemetry updates the numbers', (t) async {
    await show(t);
    link.telemetry.add(telemetryPacket(101, s1: 31.4, s2: 1));
    await settle(t);
    expect(find.text('31.4'), findsOneWidget);
    await finish(t);
  });

  testWidgets('the switch sends set-output and follows the device, not the tap', (t) async {
    await show(t);
    final sw = find.byType(Switch);
    expect(t.widget<Switch>(sw).value, isFalse);
    await t.tap(sw);
    await settle(t);
    expect(toHex(link.writes.single).substring(0, 4), '0101'); // version, command
    expect(link.writes.single.last, 1); // on
    // The device has not reported the change yet, so the switch stays off.
    expect(t.widget<Switch>(sw).value, isFalse);
    link.telemetry.add(telemetryPacket(101, flags: 1));
    await settle(t);
    expect(t.widget<Switch>(sw).value, isTrue);
    await finish(t);
  });

  testWidgets('a busy device shows a snackbar', (t) async {
    await show(t, respond: false);
    link.onWrite = (_) => throw const AttWriteException(AttError.busy);
    await t.tap(find.byType(Switch));
    await settle(t);
    expect(find.textContaining('busy'), findsOneWidget);
    await finish(t);
  });

  testWidgets('no confirmation warns the command may have run', (t) async {
    await show(t, respond: false);
    await t.tap(find.text('Send test event'));
    await t.pump(const Duration(milliseconds: 200));
    await settle(t);
    expect(find.textContaining('may or may not have run'), findsOneWidget);
    expect(link.writes.length, 1); // never resent
    await finish(t);
  });

  testWidgets('test event button writes command 0x02', (t) async {
    await show(t);
    await t.tap(find.text('Send test event'));
    await settle(t);
    expect(link.writes.single[1], CommandCode.triggerTestEvent);
    await finish(t);
  });

  group('hold a sensor', () {
    testWidgets('out-of-range values are refused on screen', (t) async {
      await show(t);
      await t.enterText(find.byKey(const Key('hold-1')), '5000');
      await t.tap(find.text('Hold').first);
      await settle(t);
      expect(find.textContaining('from -1000 to 1000'), findsOneWidget);
      expect(link.writes, isEmpty);
      await finish(t);
    });

    testWidgets('text that is not a number is refused', (t) async {
      await show(t);
      await t.enterText(find.byKey(const Key('hold-2')), 'abc');
      await t.tap(find.text('Hold').last);
      await settle(t);
      expect(link.writes, isEmpty);
      expect(find.textContaining('Enter a number'), findsOneWidget);
      await finish(t);
    });

    testWidgets('a valid value sends the documented packet', (t) async {
      await show(t);
      await t.enterText(find.byKey(const Key('hold-1')), '29.5');
      await t.tap(find.text('Hold').first);
      await settle(t);
      expect(toHex(link.writes.single).substring(0, 4), '0103');
      expect(toHex(link.writes.single.sublist(6)), '01010000ec41');
      await finish(t);
    });

    testWidgets('Auto resumes the simulation', (t) async {
      await show(t);
      await t.tap(find.text('Auto').first);
      await settle(t);
      expect(link.writes.single.sublist(6), [1, 0, 0, 0, 0, 0]);
      await finish(t);
    });
  });

  testWidgets('events are listed in plain language', (t) async {
    await show(t);
    expect(find.text('No events yet.'), findsOneWidget);
    link.events.add(outputChangedEvent(3, 0, true));
    await settle(t);
    expect(find.text('Demo output turned on'), findsOneWidget);
    expect(find.text('#3'), findsOneWidget);
    await finish(t);
  });

  testWidgets('losing the link dims the data and disables every control', (t) async {
    await show(t);
    link.drop();
    await settle(t);
    expect(m.phase, ConnectionPhase.reconnecting);
    expect(find.textContaining('Showing the last known values'), findsOneWidget);
    expect(find.text('25.5'), findsOneWidget); // still visible
    expect(t.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    final test = t.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Send test event'));
    expect(test.onPressed, isNull);
    expect(t.widget<TextField>(find.byKey(const Key('hold-1'))).enabled, isFalse);
    await finish(t);
  });

  testWidgets('Forget device asks first, then forgets', (t) async {
    await show(t);
    await t.tap(find.byType(PopupMenuButton<String>));
    await settle(t);
    await t.tap(find.text('Forget device'));
    await settle(t);
    expect(find.text('Forget this device?'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await settle(t);
    expect(m.savedDevice, isNotNull);

    await t.tap(find.byType(PopupMenuButton<String>));
    await settle(t);
    await t.tap(find.text('Forget device'));
    await settle(t);
    await t.tap(find.text('Forget'));
    await settle(t);
    expect(m.savedDevice, isNull);
    await finish(t);
  });
}
