/// [BleTransport] backed by flutter_blue_plus. The only file that imports it.
///
/// License: flutter_blue_plus 2.x requires every connect to declare a license.
/// This project is personal/hobby use, so the app passes [License.nonprofit].
/// For any for-profit use a commercial license is required; pass
/// [License.commercial] only after purchasing one.
library;

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../protocol/protocol.dart';
import 'ble_transport.dart';

/// ATT errors the firmware documents for a rejected command write. Android
/// reports other statuses (such as 133, a generic GATT failure) that say
/// nothing about whether the device accepted the write, so only these exact
/// codes are treated as "the command did not run".
const _documentedAttErrors = {
  AttError.badLength,
  AttError.unsupportedVersion,
  AttError.busy,
  AttError.eventsNotEnabled,
};

/// ATT errors the device returns when the link is not encrypted and
/// authenticated: insufficient authentication and insufficient encryption.
const _pairingAttErrors = {0x05, 0x0F};

/// Maps a plugin exception to a [BleException]. [duringWrite] additionally
/// recognizes the firmware's ATT write errors.
BleException mapFbpException(Object e, {bool duringWrite = false}) {
  if (e is BleException) return e;
  if (e is FlutterBluePlusException) {
    final text = (e.description ?? '').toLowerCase();
    if (e.platform == ErrorPlatform.fbp && e.code != null) {
      switch (e.code) {
        case final c when c == FbpErrorCode.adapterIsOff.index:
          return const BluetoothOffException();
        case final c when c == FbpErrorCode.timeout.index:
          return const ConnectTimeoutException();
        case final c
            when c == FbpErrorCode.deviceIsDisconnected.index ||
                c == FbpErrorCode.connectionCanceled.index:
          return const LinkLostException();
        case final c
            when c == FbpErrorCode.serviceNotFound.index ||
                c == FbpErrorCode.characteristicNotFound.index:
          return const ServiceNotFoundException();
      }
    }
    if (text.contains('permission')) return const PermissionDeniedException();
    if (e.platform == ErrorPlatform.android &&
        _pairingAttErrors.contains(e.code)) {
      return const PairingFailedException();
    }
    if (duringWrite &&
        e.platform == ErrorPlatform.android &&
        _documentedAttErrors.contains(e.code)) {
      return AttWriteException(e.code!);
    }
    return UnknownBleException(e.toString());
  }
  return UnknownBleException(e.toString());
}

class FbpTransport implements BleTransport {
  FbpTransport({required this.license});

  final License license;

  /// Waits briefly for the adapter state to be known, then maps a state that
  /// blocks BLE to an exception.
  Future<void> _ensureAdapterOn() async {
    final state = await FlutterBluePlus.adapterState
        .firstWhere((s) => s != BluetoothAdapterState.unknown)
        .timeout(const Duration(seconds: 3),
            onTimeout: () => BluetoothAdapterState.unknown);
    switch (state) {
      case BluetoothAdapterState.unauthorized:
        throw const PermissionDeniedException();
      case BluetoothAdapterState.off:
      case BluetoothAdapterState.turningOff:
      case BluetoothAdapterState.unavailable:
        throw const BluetoothOffException();
      default:
        break;
    }
  }

  @override
  Stream<DiscoveredDevice> scan() {
    StreamSubscription<List<ScanResult>>? sub;
    late final StreamController<DiscoveredDevice> ctrl;
    ctrl = StreamController<DiscoveredDevice>(
      onListen: () async {
        try {
          await _ensureAdapterOn();
          sub = FlutterBluePlus.onScanResults.listen((results) {
            for (final r in results) {
              final name = r.advertisementData.advName.isNotEmpty
                  ? r.advertisementData.advName
                  : r.device.platformName;
              ctrl.add(DiscoveredDevice(
                ref: r.device.remoteId.str,
                name: name,
                rssi: r.rssi,
              ));
            }
          });
          await FlutterBluePlus.startScan(
            withServices: [Guid(serviceUuid)],
            continuousUpdates: true,
          );
        } catch (e) {
          if (!ctrl.isClosed) ctrl.addError(mapFbpException(e));
        }
      },
      onCancel: () async {
        await sub?.cancel();
        try {
          await FlutterBluePlus.stopScan();
        } catch (_) {}
        await ctrl.close();
      },
    );
    return ctrl.stream;
  }

  @override
  Future<void> removeBond(String ref) async {
    if (!Platform.isAndroid) return;
    await BluetoothDevice.fromId(ref).removeBond();
  }

  /// Pairs with the device if this phone has not yet. The device shows a
  /// passkey and Android asks the user for it.
  Future<void> _ensureBonded(
      BluetoothDevice device, void Function()? onPairing) async {
    if (!Platform.isAndroid) return;
    final state = await device.bondState.first;
    if (state == BluetoothBondState.bonded) return;
    onPairing?.call();
    try {
      await device.createBond();
    } catch (_) {
      throw const PairingFailedException();
    }
  }

  @override
  Future<BleLink> connect(
    String ref, {
    required Duration timeout,
    void Function()? onPairing,
  }) async {
    await _ensureAdapterOn();
    final device = BluetoothDevice.fromId(ref);
    try {
      // mtu: null keeps the default 23. Every packet fits in 20 bytes, so no
      // MTU negotiation is needed (or trusted).
      await device.connect(license: license, timeout: timeout, mtu: null);
    } catch (e) {
      throw mapFbpException(e);
    }
    try {
      await _ensureBonded(device, onPairing);
      final services = await device.discoverServices();
      final service = services
          .where((s) => s.uuid == Guid(serviceUuid))
          .firstOrNull;
      if (service == null) throw const ServiceNotFoundException();
      BluetoothCharacteristic chr(String uuid) {
        final c = service.characteristics
            .where((c) => c.uuid == Guid(uuid))
            .firstOrNull;
        if (c == null) throw const ServiceNotFoundException();
        return c;
      }

      return FbpLink(
        device: device,
        info: chr(deviceInfoUuid),
        status: chr(deviceStatusUuid),
        telemetry: chr(telemetryUuid),
        events: chr(eventsUuid),
        commands: chr(commandsUuid),
      );
    } catch (e) {
      try {
        await device.disconnect();
      } catch (_) {}
      throw mapFbpException(e);
    }
  }
}

class FbpLink implements BleLink {
  FbpLink({
    required this.device,
    required this.info,
    required this.status,
    required this.telemetry,
    required this.events,
    required this.commands,
  }) {
    _stateSub = device.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected) _onDisconnected();
    });
  }

  final BluetoothDevice device;
  final BluetoothCharacteristic info, status, telemetry, events, commands;

  final _disconnected = Completer<void>();
  final _streams = <StreamController<Uint8List>>[];
  final _subs = <StreamSubscription<List<int>>>[];
  StreamSubscription<BluetoothConnectionState>? _stateSub;

  @override
  Future<void> get disconnected => _disconnected.future;

  void _onDisconnected() {
    if (!_disconnected.isCompleted) _disconnected.complete();
    for (final s in _subs) {
      s.cancel();
    }
    for (final c in _streams) {
      if (!c.isClosed) c.close();
    }
    _stateSub?.cancel();
  }

  Future<Uint8List> _read(BluetoothCharacteristic c) async {
    try {
      return Uint8List.fromList(await c.read());
    } catch (e) {
      throw mapFbpException(e);
    }
  }

  @override
  Future<Uint8List> readDeviceInfo() => _read(info);

  @override
  Future<Uint8List> readStatus() => _read(status);

  /// Listens before enabling, into a buffering controller, so a packet that
  /// arrives right after the CCCD write is not lost.
  Future<Stream<Uint8List>> _subscribe(BluetoothCharacteristic c,
      {bool indications = false}) async {
    final ctrl = StreamController<Uint8List>();
    final sub =
        c.onValueReceived.listen((v) => ctrl.add(Uint8List.fromList(v)));
    _streams.add(ctrl);
    _subs.add(sub);
    try {
      await c.setNotifyValue(true, forceIndications: indications);
    } catch (e) {
      await sub.cancel();
      await ctrl.close();
      throw mapFbpException(e);
    }
    ctrl.onCancel = sub.cancel;
    return ctrl.stream;
  }

  @override
  Future<Stream<Uint8List>> subscribeTelemetry() => _subscribe(telemetry);

  @override
  Future<Stream<Uint8List>> subscribeEvents() =>
      _subscribe(events, indications: true);

  @override
  Future<void> writeCommand(Uint8List packet) async {
    try {
      await commands.write(packet, withoutResponse: false);
    } catch (e) {
      throw mapFbpException(e, duringWrite: true);
    }
  }

  @override
  Future<void> disconnect() async {
    try {
      await device.disconnect();
    } finally {
      _onDisconnected();
    }
  }
}
