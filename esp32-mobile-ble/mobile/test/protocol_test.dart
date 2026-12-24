import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:esp32_ble_app/protocol/protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final vectors = (jsonDecode(
          File('../test_vectors/protocol_v1.json').readAsStringSync())
      as Map<String, dynamic>)
      .map((k, v) => MapEntry(k, fromHex(v as String)));

  group('UUIDs', () {
    test('follow the template', () {
      expect(serviceUuid, '3f620000-6b49-4ef2-9367-6e3afd325c10');
      expect(commandsUuid, '3f620005-6b49-4ef2-9367-6e3afd325c10');
    });
  });

  group('golden vectors: decode', () {
    test('telemetry', () {
      final t = Telemetry.decode(vectors['telemetry']!);
      expect(t.flags, 0x01);
      expect(t.demoOutputOn, isTrue);
      expect(t.sequence, 1000);
      expect(t.uptimeMs, 123456);
      expect(t.sensor1, 25.5);
      expect(t.sensor2, 50.25);
    });

    test('status', () {
      final s = DeviceStatus.decode(vectors['status']!);
      expect(s.sequence, 1000);
      expect(s.sensor2, 50.25);
      expect(s.powerSource, PowerSource.external);
      expect(s.batteryPercent, isNull); // 255 means unavailable
    });

    test('device info', () {
      final i = DeviceInfo.decode(vectors['device_info']!);
      expect(i.deviceId, List.generate(16, (n) => n));
      expect(i.deviceIdHex, '000102030405060708090a0b0c0d0e0f');
      expect(i.protocolVersion, 1);
      expect(i.firmwareVersion, '0.1.0');
      expect(i.isCompatible, isTrue);
    });

    test('output changed event', () {
      final e = DeviceEvent.decode(vectors['evt_output_changed']!)
          as DemoOutputChanged;
      expect((e.sequence, e.requestId, e.on), (5, 7, true));
    });

    test('threshold event', () {
      final e =
          DeviceEvent.decode(vectors['evt_threshold']!) as ThresholdCrossed;
      expect(e.sequence, 6);
      expect(e.isUnsolicited, isTrue);
      expect((e.sensor, e.rising, e.value), (1, true, 29.5));
    });

    test('test event', () {
      final e = DeviceEvent.decode(vectors['evt_test']!) as TestEvent;
      expect((e.sequence, e.requestId, e.uptimeMs), (7, 0x01020304, 123456));
    });

    test('command result event', () {
      final e = DeviceEvent.decode(vectors['evt_command_result']!)
          as CommandResultEvent;
      expect((e.sequence, e.requestId), (8, 7));
      expect(e.commandCode, CommandCode.setDemoOutput);
      expect(e.success, isTrue);
    });
  });

  group('golden vectors: encode', () {
    test('set output on', () {
      expect(Commands.setDemoOutput(7, on: true), vectors['cmd_set_output_on']);
    });
    test('test event', () {
      expect(Commands.triggerTestEvent(0x01020304), vectors['cmd_test_event']);
    });
    test('hold sensor 1', () {
      expect(
        Commands.setSimulatedSensor(8, sensor: 1, hold: true, value: 29.5),
        vectors['cmd_hold_sensor1'],
      );
    });
  });

  group('encoding rules', () {
    test('output off sends 0', () {
      expect(Commands.setDemoOutput(1, on: false).last, 0);
    });
    test('automatic mode ignores the value', () {
      final p = Commands.setSimulatedSensor(1, sensor: 2, hold: false, value: 99);
      expect(p.sublist(6), [2, 0, 0, 0, 0, 0]);
      expect(p.length, 12);
    });
    test('request ID must be nonzero and fit u32', () {
      expect(() => Commands.triggerTestEvent(0), throwsArgumentError);
      expect(() => Commands.triggerTestEvent(0x100000000), throwsArgumentError);
      expect(Commands.triggerTestEvent(0xFFFFFFFF).sublist(2, 6),
          [255, 255, 255, 255]);
    });
    test('rejects invalid sensor and hold values', () {
      expect(() => Commands.setSimulatedSensor(1, sensor: 3, hold: false),
          throwsArgumentError);
      expect(
          () => Commands.setSimulatedSensor(1,
              sensor: 1, hold: true, value: 1000.5),
          throwsArgumentError);
      expect(
          () => Commands.setSimulatedSensor(1,
              sensor: 1, hold: true, value: double.nan),
          throwsArgumentError);
      expect(
          () => Commands.setSimulatedSensor(1,
              sensor: 1, hold: true, value: double.infinity),
          throwsArgumentError);
      // Boundary values are valid.
      Commands.setSimulatedSensor(1, sensor: 1, hold: true, value: 1000);
      Commands.setSimulatedSensor(1, sensor: 1, hold: true, value: -1000);
    });
    test('every command fits in 20 bytes', () {
      expect(
          Commands.setSimulatedSensor(1, sensor: 1, hold: true, value: 1).length,
          lessThanOrEqualTo(20));
    });
  });

  group('malformed packets', () {
    test('truncated packets are rejected, not read past the end', () {
      for (final name in ['telemetry', 'status', 'device_info']) {
        final full = vectors[name]!;
        for (var n = 0; n < full.length; n++) {
          final cut = Uint8List.sublistView(full, 0, n);
          final decode = switch (name) {
            'telemetry' => () => Telemetry.decode(cut),
            'status' => () => DeviceStatus.decode(cut),
            _ => () => DeviceInfo.decode(cut),
          };
          expect(decode, throwsA(isA<ProtocolException>()),
              reason: '$name truncated to $n');
        }
      }
      for (final name in vectors.keys.where((k) => k.startsWith('evt_'))) {
        final full = vectors[name]!;
        for (var n = 0; n < full.length; n++) {
          expect(() => DeviceEvent.decode(Uint8List.sublistView(full, 0, n)),
              throwsA(isA<ProtocolException>()),
              reason: '$name truncated to $n');
        }
      }
    });

    test('empty packet', () {
      expect(() => Telemetry.decode(Uint8List(0)),
          throwsA(isA<ProtocolException>()));
      expect(() => DeviceEvent.decode(Uint8List(0)),
          throwsA(isA<ProtocolException>()));
    });

    test('wrong version is reported distinctly', () {
      final t = Uint8List.fromList(vectors['telemetry']!)..[0] = 2;
      expect(() => Telemetry.decode(t),
          throwsA(isA<UnsupportedVersionException>()));
      final e = Uint8List.fromList(vectors['evt_test']!)..[0] = 9;
      expect(() => DeviceEvent.decode(e),
          throwsA(isA<UnsupportedVersionException>()));
    });

    test('device info with another protocol version is incompatible', () {
      final b = Uint8List.fromList(vectors['device_info']!)..[16] = 2;
      expect(DeviceInfo.decode(b).isCompatible, isFalse);
    });

    test('unknown event codes keep their sequence', () {
      final b = Uint8List.fromList(vectors['evt_test']!)..[1] = 0x7F;
      final e = DeviceEvent.decode(b) as UnknownEvent;
      expect((e.code, e.sequence), (0x7F, 7));
    });

    test('reserved flag bits and unknown power source are tolerated', () {
      final b = Uint8List.fromList(vectors['status']!)
        ..[1] = 0xF1
        ..[18] = 9;
      final s = DeviceStatus.decode(b);
      expect(s.demoOutputOn, isTrue);
      expect(s.powerSource, PowerSource.unknown);
    });

    test('battery 0 to 100 is kept, above 100 is unavailable', () {
      for (final (raw, want) in [(0, 0), (100, 100), (101, null), (255, null)]) {
        final b = Uint8List.fromList(vectors['status']!)..[19] = raw;
        expect(DeviceStatus.decode(b).batteryPercent, want);
      }
    });
  });

  test('hex round trip', () {
    expect(toHex(fromHex('00ff10')), '00ff10');
    expect(() => fromHex('abc'), throwsArgumentError);
  });
}
