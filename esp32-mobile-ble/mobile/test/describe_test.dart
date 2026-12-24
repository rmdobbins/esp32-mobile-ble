import 'dart:typed_data';

import 'package:esp32_ble_app/protocol/protocol.dart';
import 'package:esp32_ble_app/screens/describe.dart';
import 'package:esp32_ble_app/state/connection_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

DeviceEvent ev(Uint8List b) => DeviceEvent.decode(b);

void main() {
  group('describeEvent', () {
    test('output changed', () {
      expect(describeEvent(ev(outputChangedEvent(1, 0, true))), 'Demo output turned on');
      expect(describeEvent(ev(outputChangedEvent(1, 0, false))), 'Demo output turned off');
    });
    test('threshold, both directions', () {
      Uint8List thr(int dir) {
        final b = ByteData(4)..setFloat32(0, 28.0, Endian.little);
        return eventPacket(EventCode.thresholdCrossed, 2, 0,
            [1, dir, ...b.buffer.asUint8List()]);
      }

      expect(describeEvent(ev(thr(1))), 'Sensor 1 rose above its threshold (28.0)');
      expect(describeEvent(ev(thr(0))), 'Sensor 1 fell below its threshold (28.0)');
    });
    test('test event shows uptime in seconds', () {
      expect(describeEvent(ev(eventPacket(EventCode.testEvent, 3, 0, [0x40, 0xe2, 1, 0]))),
          'Test event (device uptime 123.5 s)');
    });
    test('command results', () {
      expect(describeEvent(ev(resultEvent(4, 7, 1, 0))), 'Command set demo output: succeeded');
      expect(describeEvent(ev(resultEvent(4, 7, 3, 3))),
          'Command set simulated sensor: invalid argument');
      expect(describeEvent(ev(resultEvent(4, 7, 0x55, 9))), 'Command code 0x55: result 9');
    });
    test('unknown event', () {
      expect(describeEvent(ev(eventPacket(0x7f, 5, 0, []))), 'Unknown event 0x7f');
    });
  });

  group('describeOutcome', () {
    String? d(CommandStatus s, [int? c]) => describeOutcome(CommandOutcome(s, c));
    test('success needs no message', () => expect(d(CommandStatus.success), isNull));
    test('busy and events-disabled get specific advice', () {
      expect(d(CommandStatus.writeFailed, AttError.busy), contains('busy'));
      expect(d(CommandStatus.writeFailed, AttError.eventsNotEnabled), contains('Reconnect'));
    });
    test('other write failure shows the code', () {
      expect(d(CommandStatus.writeFailed, 0x0D), contains('0x0d'));
      expect(d(CommandStatus.writeFailed), isNot(contains('error')));
    });
    test('rejection names the reason', () {
      expect(d(CommandStatus.rejected, CommandResultCode.invalidArgument),
          contains('invalid argument'));
    });
    test('unconfirmed warns the command may have run', () {
      expect(d(CommandStatus.unconfirmed), contains('may or may not have run'));
    });
    test('not ready', () => expect(d(CommandStatus.notReady), contains('Not connected')));
  });

  test('power and battery wording never invents a level', () {
    expect(describePower(PowerSource.external), 'External power');
    expect(describePower(PowerSource.battery), 'Battery');
    expect(describePower(PowerSource.unknown), 'Unknown');
    expect(describeBattery(null), 'Unavailable');
    expect(describeBattery(0), '0%');
    expect(describeBattery(87), '87%');
  });

  test('formatAge', () {
    expect(formatAge(const Duration(milliseconds: 200)), 'just now');
    expect(formatAge(const Duration(milliseconds: 1499)), 'just now');
    expect(formatAge(const Duration(seconds: 3)), '3 s ago');
    expect(formatAge(const Duration(seconds: 59)), '59 s ago');
    expect(formatAge(const Duration(seconds: 125)), '2 min ago');
  });
}
