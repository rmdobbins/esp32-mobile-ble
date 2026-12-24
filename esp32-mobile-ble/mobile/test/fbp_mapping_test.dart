import 'package:esp32_ble_app/ble/ble_transport.dart';
import 'package:esp32_ble_app/ble/fbp_transport.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';

FlutterBluePlusException fbp(FbpErrorCode c) =>
    FlutterBluePlusException(ErrorPlatform.fbp, 'fn', c.index, 'desc');
FlutterBluePlusException android(int code, [String d = 'status']) =>
    FlutterBluePlusException(ErrorPlatform.android, 'fn', code, d);

void main() {
  test('plugin error codes map to transport errors', () {
    expect(mapFbpException(fbp(FbpErrorCode.adapterIsOff)), isA<BluetoothOffException>());
    expect(mapFbpException(fbp(FbpErrorCode.timeout)), isA<ConnectTimeoutException>());
    expect(mapFbpException(fbp(FbpErrorCode.deviceIsDisconnected)), isA<LinkLostException>());
    expect(mapFbpException(fbp(FbpErrorCode.connectionCanceled)), isA<LinkLostException>());
    expect(mapFbpException(fbp(FbpErrorCode.serviceNotFound)), isA<ServiceNotFoundException>());
    expect(mapFbpException(fbp(FbpErrorCode.characteristicNotFound)),
        isA<ServiceNotFoundException>());
  });

  test('permission failures are recognised from the description', () {
    expect(mapFbpException(android(0, 'Missing BLUETOOTH_SCAN permission')),
        isA<PermissionDeniedException>());
  });

  test('documented ATT errors on a write mean the command did not run', () {
    for (final code in [0x0D, 0x80, 0x81, 0xFD]) {
      final e = mapFbpException(android(code), duringWrite: true);
      expect(e, isA<AttWriteException>());
      expect((e as AttWriteException).attCode, code);
    }
  });

  test('other write failures stay ambiguous, including Android status 133', () {
    expect(mapFbpException(android(133), duringWrite: true), isA<UnknownBleException>());
    expect(mapFbpException(android(0x81)), isA<UnknownBleException>()); // not a write
  });

  test('insufficient authentication or encryption means pairing is needed', () {
    expect(mapFbpException(android(0x05)), isA<PairingFailedException>());
    expect(mapFbpException(android(0x0F)), isA<PairingFailedException>());
    // On a write the same codes are not ones the firmware documents, but they
    // still mean the phone is not paired.
    expect(mapFbpException(android(0x05), duringWrite: true), isA<PairingFailedException>());
  });

  test('unknown exceptions and existing BleExceptions are handled', () {
    expect(mapFbpException(StateError('x')), isA<UnknownBleException>());
    const e = LinkLostException();
    expect(identical(mapFbpException(e), e), isTrue);
  });
}
