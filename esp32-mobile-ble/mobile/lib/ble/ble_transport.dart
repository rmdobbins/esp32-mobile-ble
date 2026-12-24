/// The seam between the app and a BLE plugin.
///
/// Nothing outside the adapter that implements these interfaces may import a
/// BLE plugin. The connection logic and the tests depend only on this file,
/// so the plugin (flutter_blue_plus today) can be swapped.
library;

import 'dart:typed_data';

/// A peripheral seen while scanning.
class DiscoveredDevice {
  const DiscoveredDevice({required this.ref, required this.name, this.rssi});

  /// Opaque platform reference (the Bluetooth address on Android). Pass it to
  /// [BleTransport.connect]. Not a stable identity: use the device ID.
  final String ref;
  final String name;
  final int? rssi;
}

abstract interface class BleTransport {
  /// Scans for peripherals advertising the service. Scanning stops when the
  /// subscription is cancelled. Errors are [BleException]s.
  Stream<DiscoveredDevice> scan();

  /// Connects and discovers the service and its five characteristics. Throws
  /// a [BleException] on failure, including [ServiceNotFoundException] if the
  /// peripheral lacks the service.
  ///
  /// The device only serves a phone that has paired with it. If this phone is
  /// not yet paired, [onPairing] is called and the connect waits while the
  /// user enters the passkey. A refused or abandoned pairing throws
  /// [PairingFailedException].
  Future<BleLink> connect(
    String ref, {
    required Duration timeout,
    void Function()? onPairing,
  });

  /// Removes this phone's saved pairing with the device (best effort; only
  /// Android can do it from an app). Throws on failure.
  Future<void> removeBond(String ref);
}

abstract interface class BleLink {
  /// Completes when the connection ends for any reason, including a local
  /// [disconnect]. Never completes with an error.
  Future<void> get disconnected;

  Future<Uint8List> readDeviceInfo();
  Future<Uint8List> readStatus();

  /// Enables notifications and returns the packets. The caller must listen
  /// immediately: packets are not buffered by the link. The stream closes on
  /// disconnect.
  Future<Stream<Uint8List>> subscribeTelemetry();

  /// Enables indications. Required before any command write succeeds.
  Future<Stream<Uint8List>> subscribeEvents();

  /// Write with response. Throws [AttWriteException] if the device rejects it.
  Future<void> writeCommand(Uint8List packet);

  Future<void> disconnect();
}

sealed class BleException implements Exception {
  const BleException(this.message);
  final String message;
  @override
  String toString() => '$runtimeType: $message';
}

class BluetoothOffException extends BleException {
  const BluetoothOffException() : super('Bluetooth is off');
}

class PermissionDeniedException extends BleException {
  const PermissionDeniedException() : super('Bluetooth permission denied');
}

class ConnectTimeoutException extends BleException {
  const ConnectTimeoutException() : super('connection timed out');
}

class ServiceNotFoundException extends BleException {
  const ServiceNotFoundException() : super('device lacks the expected service');
}

/// The device did not accept this phone: pairing was refused, abandoned or
/// failed, or the saved pairing no longer matches the device.
class PairingFailedException extends BleException {
  const PairingFailedException() : super('pairing failed');
}

class LinkLostException extends BleException {
  const LinkLostException() : super('connection lost');
}

class AttWriteException extends BleException {
  const AttWriteException(this.attCode) : super('ATT write error');
  final int attCode;
  @override
  String toString() => 'AttWriteException: 0x${attCode.toRadixString(16)}';
}

/// Any failure with no more specific meaning. After a command write this
/// means the outcome is unknown.
class UnknownBleException extends BleException {
  const UnknownBleException(super.message);
}
