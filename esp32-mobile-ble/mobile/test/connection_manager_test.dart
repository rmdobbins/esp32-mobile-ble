import 'dart:async';
import 'dart:typed_data';

import 'package:esp32_ble_app/ble/ble_transport.dart';
import 'package:esp32_ble_app/protocol/protocol.dart';
import 'package:esp32_ble_app/state/connection_manager.dart';
import 'package:esp32_ble_app/state/device_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const phone = DiscoveredDevice(ref: 'AA:BB', name: 'ESP32BLE-0001');
const saved = SavedDevice(ref: 'AA:BB', deviceId: deviceIdHex, name: 'ESP32BLE-0001');

late FakeTransport transport;
late MemoryDeviceStore store;
late ManualDelay delay;
late ConnectionManager m;

ConnectionManager build({
  SavedDevice? initial,
  Duration commandTimeout = const Duration(milliseconds: 50),
}) {
  transport = FakeTransport();
  store = MemoryDeviceStore(initial);
  delay = ManualDelay();
  m = ConnectionManager(
    transport: transport,
    store: store,
    delay: delay.call,
    commandTimeout: commandTimeout,
  );
  addTearDown(m.dispose);
  return m;
}

Future<void> settle() => pumpEventQueue(times: 50);

/// Connect a fresh device through scan + select.
Future<FakeLink> associate([FakeLink? link]) async {
  link ??= FakeLink();
  transport.willConnect(link);
  await m.start();
  m.startScan();
  transport.scanController.add(phone);
  await settle();
  await m.select(m.discovered.single);
  await settle();
  return link;
}

void main() {
  group('association', () {
    test('starts with no device', () async {
      build();
      await m.start();
      expect(m.phase, ConnectionPhase.noDevice);
      expect(m.commandsEnabled, isFalse);
    });

    test('scan lists devices once and updates repeats', () async {
      build();
      await m.start();
      m.startScan();
      expect(m.phase, ConnectionPhase.scanning);
      transport.scanController.add(phone);
      transport.scanController.add(
          const DiscoveredDevice(ref: 'AA:BB', name: 'ESP32BLE-0001', rssi: -50));
      transport.scanController
          .add(const DiscoveredDevice(ref: 'CC:DD', name: 'ESP32BLE-0002'));
      await settle();
      expect(m.discovered.map((d) => d.ref), ['AA:BB', 'CC:DD']);
      expect(m.discovered.first.rssi, -50);
    });

    test('select connects, validates, saves, and becomes ready', () async {
      build();
      await associate();
      expect(m.phase, ConnectionPhase.ready);
      expect(m.error, ConnectionError.none);
      expect(m.deviceInfo!.deviceIdHex, deviceIdHex);
      expect(store.device!.deviceId, deviceIdHex);
      expect(store.device!.ref, 'AA:BB');
      expect(m.telemetry!.sequence, 100);
      expect(m.commandsEnabled, isTrue);
      expect(m.isStale, isFalse);
    });

    test('association is not saved before validation succeeds', () async {
      build();
      final link = FakeLink(info: infoPacket(version: 2));
      await associate(link);
      expect(store.device, isNull);
      expect(m.savedDevice, isNull);
    });

    test('first association failure returns to discovery, saves nothing', () async {
      build();
      transport.willFail();
      await m.start();
      m.startScan();
      transport.scanController.add(phone);
      await settle();
      await m.select(m.discovered.single);
      await settle();
      expect(m.phase, ConnectionPhase.noDevice);
      expect(m.error, ConnectionError.timeout);
      expect(store.device, isNull);
      expect(delay.requested, isEmpty); // no retry loop without a saved device
    });

    test('selecting while a device is saved is refused', () async {
      build(initial: saved);
      await m.start();
      await settle();
      expect(() => m.select(phone), throwsStateError);
    });

    test('scan errors surface as readiness errors', () async {
      build();
      await m.start();
      m.startScan();
      transport.scanController.addError(const BluetoothOffException());
      await settle();
      expect(m.phase, ConnectionPhase.noDevice);
      expect(m.error, ConnectionError.bluetoothOff);
    });
  });

  group('synchronization', () {
    test('subscribes to telemetry and events before reading status', () async {
      build();
      final link = await associate();
      expect(link.log.indexOf('subTelemetry'), lessThan(link.log.indexOf('readStatus')));
      expect(link.log.indexOf('subEvents'), lessThan(link.log.indexOf('readStatus')));
    });

    test('buffered telemetry older than the status is discarded, newer applied',
        () async {
      build();
      final link = FakeLink(status: statusPacket(100, s1: 1));
      link.duringStatusRead = () {
        link.telemetry.add(telemetryPacket(99, s1: 9)); // older: drop
        link.telemetry.add(telemetryPacket(100, s1: 9)); // same: drop
        link.telemetry.add(telemetryPacket(101, s1: 2));
        link.telemetry.add(telemetryPacket(102, s1: 3));
      };
      await associate(link);
      expect(m.telemetry!.sequence, 102);
      expect(m.telemetry!.sensor1, 3);
    });

    test('live telemetry after sync is applied and gaps are counted', () async {
      build();
      final link = await associate(FakeLink(status: statusPacket(100)));
      link.telemetry.add(telemetryPacket(101));
      link.telemetry.add(telemetryPacket(105)); // 102..104 dropped
      link.telemetry.add(telemetryPacket(104)); // stale arrival: ignored
      await settle();
      expect(m.telemetry!.sequence, 105);
      expect(m.telemetryGaps, 3);
    });

    test('malformed packets are counted and never crash the stream', () async {
      build();
      final link = await associate();
      link.telemetry.add(Uint8List.fromList([1, 0, 0]));
      link.events.add(Uint8List.fromList([1, 4]));
      link.telemetry.add(Uint8List.fromList([9, ...List.filled(17, 0)])); // bad version
      await settle();
      expect(m.malformedPackets, 3);
      link.telemetry.add(telemetryPacket(200));
      await settle();
      expect(m.telemetry!.sequence, 200);
    });

    test('incompatible protocol is terminal: no retry, saved device kept', () async {
      build(initial: saved);
      transport.willConnect(FakeLink(info: infoPacket(version: 2)));
      await m.start();
      await settle();
      expect(m.phase, ConnectionPhase.noDevice);
      expect(m.error, ConnectionError.incompatibleProtocol);
      expect(delay.requested, isEmpty);
      expect(transport.connectCount, 1);
      expect(m.savedDevice, isNotNull);
    });

    test('a different device at the saved address is rejected', () async {
      build(initial: saved);
      final other = FakeLink(info: infoPacket(id: 'ff' * 16));
      transport.willConnect(other);
      await m.start();
      await settle();
      expect(m.phase, ConnectionPhase.noDevice);
      expect(m.error, ConnectionError.wrongDevice);
      expect(other.isDisconnected, isTrue);
      expect(delay.requested, isEmpty);
    });

    test('missing service maps to incompatible', () async {
      build();
      transport.willFail(const ServiceNotFoundException());
      await m.start();
      m.startScan();
      transport.scanController.add(phone);
      await settle();
      await m.select(m.discovered.single);
      await settle();
      expect(m.error, ConnectionError.incompatibleProtocol);
    });
  });

  group('events', () {
    test('are listed newest first, repeats ignored, gaps counted', () async {
      build();
      final link = await associate();
      link.events.add(eventPacket(EventCode.testEvent, 3, 0, [1, 0, 0, 0]));
      link.events.add(eventPacket(EventCode.testEvent, 3, 0, [1, 0, 0, 0])); // repeat
      link.events.add(eventPacket(EventCode.testEvent, 6, 0, [2, 0, 0, 0])); // 4,5 lost
      await settle();
      expect(m.events.map((e) => e.sequence), [6, 3]);
      expect(m.eventGaps, 2);
    });

    test('first event may start above 1 without counting a gap', () async {
      build();
      final link = await associate();
      link.events.add(eventPacket(EventCode.testEvent, 40, 0, [1, 0, 0, 0]));
      await settle();
      expect(m.eventGaps, 0);
    });

    test('the list is capped', () async {
      build();
      final link = await associate();
      for (var i = 1; i <= 120; i++) {
        link.events.add(eventPacket(EventCode.testEvent, i, 0, [0, 0, 0, 0]));
      }
      await settle();
      expect(m.events.length, 100);
      expect(m.events.first.sequence, 120);
    });
  });

  group('commands', () {
    test('success waits for the result event, not the write', () async {
      build();
      final link = await associate();
      link.onWrite = (p) {
        final id = requestIdOf(p);
        link.events.add(outputChangedEvent(1, id, true));
        link.events.add(resultEvent(2, id, p[1], CommandResultCode.success));
      };
      final r = await m.setDemoOutput(true);
      expect(r.status, CommandStatus.success);
      expect(link.writes.single, [1, 1, 1, 0, 0, 0, 1]);
      expect(m.events.first, isA<CommandResultEvent>());
      expect(m.events[1], isA<DemoOutputChanged>());
    });

    test('a result delivered after the write returns is matched', () async {
      build();
      final link = await associate();
      link.onWrite = (p) => Future<void>.delayed(const Duration(milliseconds: 10),
          () => link.events.add(resultEvent(1, requestIdOf(p), p[1], 0)));
      expect((await m.triggerTestEvent()).ok, isTrue);
    });

    test('device rejection is reported with its code', () async {
      build();
      final link = await associate();
      link.onWrite = (p) => link.events
          .add(resultEvent(1, requestIdOf(p), p[1], CommandResultCode.invalidArgument));
      final r = await m.triggerTestEvent();
      expect(r.status, CommandStatus.rejected);
      expect(r.code, CommandResultCode.invalidArgument);
    });

    test('ATT write errors mean the command did not run', () async {
      build();
      final link = await associate();
      link.onWrite = (_) => throw const AttWriteException(AttError.busy);
      final r = await m.triggerTestEvent();
      expect(r.status, CommandStatus.writeFailed);
      expect(r.code, AttError.busy);
    });

    test('no result in time is unconfirmed, and nothing is resent', () async {
      build();
      final link = await associate();
      final r = await m.setDemoOutput(true);
      expect(r.status, CommandStatus.unconfirmed);
      expect(link.writes.length, 1);
    });

    test('a late result after a timeout is harmless', () async {
      build();
      final link = await associate();
      await m.setDemoOutput(true);
      link.events.add(resultEvent(1, requestIdOf(link.writes.single), 1, 0));
      await settle();
      expect(m.events.length, 1);
    });

    test('a non-ATT write failure is unconfirmed', () async {
      build();
      final link = await associate();
      link.onWrite = (_) => throw const LinkLostException();
      expect((await m.triggerTestEvent()).status, CommandStatus.unconfirmed);
    });

    test('request IDs are unique and nonzero', () async {
      build();
      final link = await associate();
      link.onWrite = (p) => link.events.add(resultEvent(
          link.writes.length, requestIdOf(p), p[1], 0));
      await m.triggerTestEvent();
      await m.triggerTestEvent();
      final ids = link.writes.map(requestIdOf).toList();
      expect(ids[0], isNot(ids[1]));
      expect(ids, everyElement(greaterThan(0)));
    });

    test('invalid arguments throw before anything is written', () async {
      build();
      final link = await associate();
      expect(() => m.setSimulatedSensor(1, hold: true, value: 5000),
          throwsArgumentError);
      expect(link.writes, isEmpty);
    });

    test('sensor hold encodes the documented packet', () async {
      build();
      final link = await associate();
      link.onWrite = (p) => link.events.add(resultEvent(1, requestIdOf(p), p[1], 0));
      await m.setSimulatedSensor(1, hold: true, value: 29.5);
      expect(toHex(link.writes.single), '01030100000001' '01' '0000ec41');
    });

    test('commands are refused unless ready', () async {
      build();
      await m.start();
      expect((await m.triggerTestEvent()).status, CommandStatus.notReady);
    });

    test('a pending command ends as unconfirmed when the link drops', () async {
      build(commandTimeout: const Duration(seconds: 30));
      final link = await associate();
      link.onWrite = (_) => Future<void>.microtask(link.drop);
      final r = await m.triggerTestEvent();
      expect(r.status, CommandStatus.unconfirmed);
    });
  });

  group('reconnection', () {
    test('link loss marks data stale, disables commands, then retries', () async {
      build();
      final link = await associate();
      transport.willConnect(FakeLink(status: statusPacket(5)));
      link.drop();
      await settle();
      expect(m.phase, ConnectionPhase.reconnecting);
      expect(m.error, ConnectionError.connectionLost);
      expect(m.isStale, isTrue);
      expect(m.commandsEnabled, isFalse);
      expect(m.telemetry, isNotNull); // last values stay visible, flagged stale
      expect((await m.triggerTestEvent()).status, CommandStatus.notReady);

      delay.release();
      await settle();
      expect(m.phase, ConnectionPhase.ready);
      expect(m.error, ConnectionError.none);
      // Sequences restart with the device: lower numbers must be accepted.
      expect(m.telemetry!.sequence, 5);
    });

    test('backoff is 1, 2, 4, 8, then 10 seconds, and resets after success', () async {
      build(initial: saved);
      await m.start();
      await settle(); // attempt 1 fails (no behaviors queued)
      for (var i = 0; i < 5; i++) {
        delay.release();
        await settle();
      }
      expect(delay.requested.map((d) => d.inSeconds), [1, 2, 4, 8, 10, 10]);

      transport.willConnect(FakeLink());
      delay.release();
      await settle();
      expect(m.phase, ConnectionPhase.ready);
    });

    test('schedule restarts at 1 second after a successful connection', () async {
      build(initial: saved);
      final link = FakeLink();
      await m.start();
      await settle(); // fails, waits 1 s
      transport.willConnect(link);
      delay.release();
      await settle();
      expect(m.phase, ConnectionPhase.ready);
      link.drop();
      await settle();
      expect(delay.requested.map((d) => d.inSeconds), [1, 1]);
    });

    test('app start with a saved device connects without scanning', () async {
      build(initial: saved);
      transport.willConnect(FakeLink());
      await m.start();
      await settle();
      expect(m.phase, ConnectionPhase.ready);
      expect(transport.connectRefs, ['AA:BB']);
    });

    test('resume during backoff retries immediately', () async {
      build(initial: saved);
      await m.start();
      await settle();
      expect(m.phase, ConnectionPhase.reconnecting);
      transport.willConnect(FakeLink());
      await m.resume();
      await settle();
      expect(m.phase, ConnectionPhase.ready);
    });

    test('resume while ready refreshes the status snapshot', () async {
      build();
      final link = await associate(FakeLink(status: statusPacket(100)));
      link.status = statusPacket(180, flags: 1);
      await m.resume();
      expect(m.telemetry!.sequence, 180);
      expect(m.telemetry!.demoOutputOn, isTrue);
    });
  });

  group('pairing', () {
    test('a new phone shows the pairing phase while the passkey is entered', () async {
      build();
      final gate = Completer<void>();
      transport.willPair(FakeLink(), gate);
      await m.start();
      m.startScan();
      transport.scanController.add(phone);
      await settle();
      await m.select(m.discovered.single);
      await settle();
      expect(m.phase, ConnectionPhase.pairing);
      expect(m.commandsEnabled, isFalse);

      gate.complete();
      await settle();
      expect(m.phase, ConnectionPhase.ready);
      expect(m.savedDevice?.ref, 'AA:BB');
    });

    test('cancel during pairing returns to discovery', () async {
      build();
      transport.willPair(FakeLink(), Completer<void>());
      await m.start();
      m.startScan();
      transport.scanController.add(phone);
      await settle();
      await m.select(m.discovered.single);
      await settle();
      expect(m.phase, ConnectionPhase.pairing);

      await m.cancel();
      expect(m.phase, ConnectionPhase.noDevice);
      expect(m.savedDevice, isNull);
    });

    test('refused pairing is reported, not retried, and clears a stale bond', () async {
      build();
      transport.willFail(const PairingFailedException());
      await m.start();
      m.startScan();
      transport.scanController.add(phone);
      await settle();
      await m.select(m.discovered.single);
      await settle();

      expect(m.phase, ConnectionPhase.noDevice);
      expect(m.error, ConnectionError.pairingFailed);
      expect(m.savedDevice, isNull);
      expect(transport.connectCount, 1);
      expect(delay.requested, isEmpty);
      expect(transport.removedBonds, ['AA:BB']);
    });

    test('a saved device the board no longer accepts stops reconnecting', () async {
      build(initial: saved);
      transport.willFail(const PairingFailedException());
      await m.start();
      await settle();

      expect(m.phase, ConnectionPhase.noDevice);
      expect(m.error, ConnectionError.pairingFailed);
      expect(transport.connectCount, 1);
      expect(delay.requested, isEmpty);
      expect(transport.removedBonds, ['AA:BB']);
    });

    test('forget removes the pairing, even if removing it fails', () async {
      build();
      await associate();
      transport.removeBondFails = true;
      await m.forget();
      await settle();
      expect(transport.removedBonds, ['AA:BB']);
      expect(m.phase, ConnectionPhase.noDevice);
      expect(m.savedDevice, isNull);
    });
  });

  group('pause and forget', () {
    test('pause drops the link and stops retrying; resume reconnects', () async {
      build();
      final link = await associate();
      await m.pause();
      expect(m.phase, ConnectionPhase.paused);
      expect(link.isDisconnected, isTrue);
      await settle();
      expect(delay.requested, isEmpty);
      expect(transport.connectCount, 1);

      transport.willConnect(FakeLink());
      await m.resume();
      await settle();
      expect(m.phase, ConnectionPhase.ready);
      expect(transport.connectCount, 2);
    });

    test('forget disconnects, clears the association, cancels reconnection', () async {
      build();
      final link = await associate();
      await m.forget();
      await settle();
      expect(link.isDisconnected, isTrue);
      expect(m.phase, ConnectionPhase.noDevice);
      expect(store.device, isNull);
      expect(m.savedDevice, isNull);
      expect(m.telemetry, isNull);
      expect(m.events, isEmpty);
      expect(transport.connectCount, 1);
    });

    test('forget during backoff never reconnects to the old device', () async {
      build(initial: saved);
      await m.start();
      await settle();
      expect(m.phase, ConnectionPhase.reconnecting);
      await m.forget();
      transport.willConnect(FakeLink());
      delay.release(); // the stale timer fires
      await settle();
      expect(m.phase, ConnectionPhase.noDevice);
      expect(transport.connectCount, 1);
    });

    test('after forget a different device can be selected', () async {
      build();
      await associate();
      await m.forget();
      final second = FakeLink(info: infoPacket(id: 'aa' * 16));
      transport.willConnect(second);
      m.startScan();
      transport.scanController
          .add(const DiscoveredDevice(ref: 'CC:DD', name: 'ESP32BLE-aaaa'));
      await settle();
      await m.select(m.discovered.single);
      await settle();
      expect(m.phase, ConnectionPhase.ready);
      expect(store.device!.deviceId, 'aa' * 16);
      expect(transport.connectRefs, ['AA:BB', 'CC:DD']);
    });

    test('a connect that finishes after forget is closed, not used', () async {
      build(initial: saved);
      final late = FakeLink();
      transport.connects.add(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return late;
      });
      await m.start();
      await m.forget();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await settle();
      expect(late.isDisconnected, isTrue);
      expect(m.phase, ConnectionPhase.noDevice);
    });
  });

  test('saved device persists across manager instances', () async {
    build();
    await associate();
    final persisted = store.device;
    build(initial: persisted);
    transport.willConnect(FakeLink());
    await m.start();
    await settle();
    expect(m.phase, ConnectionPhase.ready);
    expect(m.savedDevice!.deviceId, deviceIdHex);
  });
}
