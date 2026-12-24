/// Codec for BLE protocol version 1. See docs/ble_protocol.md.
///
/// Pure Dart: no Flutter or BLE dependencies, so it is testable without
/// hardware. All multibyte values are little-endian.
library;

import 'dart:typed_data';

const int protocolVersion = 1;
const int _supportedVersion = protocolVersion;

/// Service UUID template is `3f62XXXX-6b49-4ef2-9367-6e3afd325c10`.
String _uuid(String suffix) => '3f62$suffix-6b49-4ef2-9367-6e3afd325c10';

final String serviceUuid = _uuid('0000');
final String deviceInfoUuid = _uuid('0001');
final String deviceStatusUuid = _uuid('0002');
final String telemetryUuid = _uuid('0003');
final String eventsUuid = _uuid('0004');
final String commandsUuid = _uuid('0005');

/// ATT error codes the firmware returns for a rejected command write.
abstract final class AttError {
  static const int badLength = 0x0D;
  static const int unsupportedVersion = 0x80;
  static const int busy = 0x81;
  static const int eventsNotEnabled = 0xFD;
}

/// A packet that is too short, has an unknown shape, or carries an argument
/// the protocol forbids.
class ProtocolException implements Exception {
  ProtocolException(this.message);
  final String message;
  @override
  String toString() => 'ProtocolException: $message';
}

/// The packet is well formed but declares a protocol version we do not speak.
class UnsupportedVersionException extends ProtocolException {
  UnsupportedVersionException(this.version)
      : super('unsupported protocol version $version');
  final int version;
}

ByteData _view(Uint8List b) => ByteData.sublistView(b);

void _need(Uint8List b, int length, String what) {
  if (b.length < length) {
    throw ProtocolException('$what needs $length bytes, got ${b.length}');
  }
}

void _checkVersion(Uint8List b, int offset) {
  if (b[offset] != protocolVersion) {
    throw UnsupportedVersionException(b[offset]);
  }
}

/// Hex helpers, used by the golden vectors and the UI.
String toHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List fromHex(String hex) {
  if (hex.length.isOdd) throw ArgumentError('odd-length hex string');
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

// ---------------------------------------------------------------- device info

class DeviceInfo {
  const DeviceInfo({
    required this.deviceId,
    required this.protocolVersion,
    required this.firmwareMajor,
    required this.firmwareMinor,
    required this.firmwarePatch,
  });

  /// 16 random bytes created on first boot. The app's stable identity for the
  /// device; the Bluetooth address is not.
  final Uint8List deviceId;
  final int protocolVersion;
  final int firmwareMajor;
  final int firmwareMinor;
  final int firmwarePatch;

  String get deviceIdHex => toHex(deviceId);
  String get firmwareVersion => '$firmwareMajor.$firmwareMinor.$firmwarePatch';

  static const int length = 20;

  /// Unlike other packets, the version sits at offset 16.
  static DeviceInfo decode(Uint8List b) {
    _need(b, length, 'device info');
    return DeviceInfo(
      deviceId: Uint8List.fromList(b.sublist(0, 16)),
      protocolVersion: b[16],
      firmwareMajor: b[17],
      firmwareMinor: b[18],
      firmwarePatch: b[19],
    );
  }

  bool get isCompatible => protocolVersion == _supportedVersion;
}

// ------------------------------------------------------------ telemetry/status

/// State flag bits.
abstract final class StateFlag {
  static const int demoOutputOn = 1 << 0;
  static const int sensor1AboveThreshold = 1 << 1;
  static const int sensor1Held = 1 << 2;
  static const int sensor2Held = 1 << 3;
}

class Telemetry {
  const Telemetry({
    required this.flags,
    required this.sequence,
    required this.uptimeMs,
    required this.sensor1,
    required this.sensor2,
  });

  final int flags;
  final int sequence;
  final int uptimeMs;
  final double sensor1;
  final double sensor2;

  bool get demoOutputOn => flags & StateFlag.demoOutputOn != 0;
  bool get sensor1AboveThreshold => flags & StateFlag.sensor1AboveThreshold != 0;
  bool get sensor1Held => flags & StateFlag.sensor1Held != 0;
  bool get sensor2Held => flags & StateFlag.sensor2Held != 0;

  static const int length = 18;

  static Telemetry decode(Uint8List b) {
    _need(b, length, 'telemetry');
    _checkVersion(b, 0);
    final v = _view(b);
    return Telemetry(
      flags: b[1],
      sequence: v.getUint32(2, Endian.little),
      uptimeMs: v.getUint32(6, Endian.little),
      sensor1: v.getFloat32(10, Endian.little),
      sensor2: v.getFloat32(14, Endian.little),
    );
  }
}

enum PowerSource { unknown, external, battery }

class DeviceStatus extends Telemetry {
  const DeviceStatus({
    required super.flags,
    required super.sequence,
    required super.uptimeMs,
    required super.sensor1,
    required super.sensor2,
    required this.powerSource,
    required this.batteryPercent,
  });

  final PowerSource powerSource;

  /// 0 to 100, or null when the device reports 255 (no battery hardware).
  /// Never substitute a made-up value for null.
  final int? batteryPercent;

  static const int statusLength = 20;

  static DeviceStatus decode(Uint8List b) {
    _need(b, statusLength, 'status');
    final t = Telemetry.decode(b);
    final power = b[18] <= 2 ? PowerSource.values[b[18]] : PowerSource.unknown;
    final pct = b[19];
    return DeviceStatus(
      flags: t.flags,
      sequence: t.sequence,
      uptimeMs: t.uptimeMs,
      sensor1: t.sensor1,
      sensor2: t.sensor2,
      powerSource: power,
      batteryPercent: pct <= 100 ? pct : null,
    );
  }

  /// The status as a telemetry sample, for the dashboard.
  Telemetry get asTelemetry => Telemetry(
        flags: flags,
        sequence: sequence,
        uptimeMs: uptimeMs,
        sensor1: sensor1,
        sensor2: sensor2,
      );
}

// ------------------------------------------------------------------- commands

abstract final class CommandCode {
  static const int setDemoOutput = 0x01;
  static const int triggerTestEvent = 0x02;
  static const int setSimulatedSensor = 0x03;
}

abstract final class Commands {
  static const int maxHoldValue = 1000;

  static Uint8List _build(int code, int requestId, [List<int> payload = const []]) {
    if (requestId <= 0 || requestId > 0xFFFFFFFF) {
      throw ArgumentError.value(requestId, 'requestId', 'must be 1..2^32-1');
    }
    final out = Uint8List(6 + payload.length);
    final v = _view(out);
    out[0] = protocolVersion;
    out[1] = code;
    v.setUint32(2, requestId, Endian.little);
    out.setRange(6, out.length, payload);
    return out;
  }

  static Uint8List setDemoOutput(int requestId, {required bool on}) =>
      _build(CommandCode.setDemoOutput, requestId, [on ? 1 : 0]);

  static Uint8List triggerTestEvent(int requestId) =>
      _build(CommandCode.triggerTestEvent, requestId);

  /// [sensor] is 1 or 2. In hold mode [value] must be finite and within
  /// -1000..1000; in automatic mode it is ignored and sent as 0.
  static Uint8List setSimulatedSensor(
    int requestId, {
    required int sensor,
    required bool hold,
    double value = 0,
  }) {
    if (sensor != 1 && sensor != 2) {
      throw ArgumentError.value(sensor, 'sensor', 'must be 1 or 2');
    }
    if (hold && (!value.isFinite || value.abs() > maxHoldValue)) {
      throw ArgumentError.value(value, 'value', 'must be finite, within ±1000');
    }
    final payload = Uint8List(6);
    payload[0] = sensor;
    payload[1] = hold ? 1 : 0;
    _view(payload).setFloat32(2, hold ? value : 0, Endian.little);
    return _build(CommandCode.setSimulatedSensor, requestId, payload);
  }
}

// --------------------------------------------------------------------- events

abstract final class EventCode {
  static const int demoOutputChanged = 0x01;
  static const int thresholdCrossed = 0x02;
  static const int testEvent = 0x03;
  static const int commandResult = 0x04;
}

/// Result byte of a command result event.
abstract final class CommandResultCode {
  static const int success = 0;
  static const int unknownCommand = 1;
  static const int wrongPayloadLength = 2;
  static const int invalidArgument = 3;
}

sealed class DeviceEvent {
  const DeviceEvent({required this.sequence, required this.requestId});

  /// From 1 at boot. Scoped to one connection and one device boot.
  final int sequence;

  /// The command that caused this event, or 0 if unsolicited.
  final int requestId;

  bool get isUnsolicited => requestId == 0;

  static const int headerLength = 10;

  static DeviceEvent decode(Uint8List b) {
    _need(b, headerLength, 'event');
    _checkVersion(b, 0);
    final v = _view(b);
    final code = b[1];
    final seq = v.getUint32(2, Endian.little);
    final req = v.getUint32(6, Endian.little);
    final payload = b.length - headerLength;
    void need(int n) {
      if (payload < n) {
        throw ProtocolException(
            'event 0x${code.toRadixString(16)} payload needs $n bytes, got $payload');
      }
    }

    switch (code) {
      case EventCode.demoOutputChanged:
        need(1);
        return DemoOutputChanged(
            sequence: seq, requestId: req, on: b[10] != 0);
      case EventCode.thresholdCrossed:
        need(6);
        return ThresholdCrossed(
          sequence: seq,
          requestId: req,
          sensor: b[10],
          rising: b[11] == 1,
          value: v.getFloat32(12, Endian.little),
        );
      case EventCode.testEvent:
        need(4);
        return TestEvent(
            sequence: seq,
            requestId: req,
            uptimeMs: v.getUint32(10, Endian.little));
      case EventCode.commandResult:
        need(2);
        return CommandResultEvent(
            sequence: seq,
            requestId: req,
            commandCode: b[10],
            result: b[11]);
      default:
        // Newer firmware may add events. Keep the sequence accounting intact.
        return UnknownEvent(
            sequence: seq,
            requestId: req,
            code: code,
            payload: Uint8List.fromList(b.sublist(headerLength)));
    }
  }
}

class DemoOutputChanged extends DeviceEvent {
  const DemoOutputChanged(
      {required super.sequence, required super.requestId, required this.on});
  final bool on;
}

class ThresholdCrossed extends DeviceEvent {
  const ThresholdCrossed({
    required super.sequence,
    required super.requestId,
    required this.sensor,
    required this.rising,
    required this.value,
  });
  final int sensor;
  final bool rising;
  final double value;
}

class TestEvent extends DeviceEvent {
  const TestEvent(
      {required super.sequence,
      required super.requestId,
      required this.uptimeMs});
  final int uptimeMs;
}

class CommandResultEvent extends DeviceEvent {
  const CommandResultEvent({
    required super.sequence,
    required super.requestId,
    required this.commandCode,
    required this.result,
  });
  final int commandCode;
  final int result;
  bool get success => result == CommandResultCode.success;
}

class UnknownEvent extends DeviceEvent {
  const UnknownEvent({
    required super.sequence,
    required super.requestId,
    required this.code,
    required this.payload,
  });
  final int code;
  final Uint8List payload;
}
