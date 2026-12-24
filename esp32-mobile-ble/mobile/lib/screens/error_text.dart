import '../state/connection_manager.dart';

/// User-facing wording for a connection error, or null for none.
String? describeError(ConnectionError e) => switch (e) {
      ConnectionError.none => null,
      ConnectionError.bluetoothOff => 'Bluetooth is off.',
      ConnectionError.permissionDenied => 'Bluetooth permission was denied.',
      ConnectionError.timeout =>
        'Could not reach the device. Check that it is powered and in range.',
      ConnectionError.incompatibleProtocol =>
        'This device uses a different protocol version and cannot be used with this app.',
      ConnectionError.wrongDevice =>
        'A different device answered at the saved address. Forget the saved device and select it again.',
      ConnectionError.deviceNotFound => 'The device was not found.',
      ConnectionError.connectionLost => 'Connection lost.',
      ConnectionError.connectionFailed => 'Could not connect to the device.',
      ConnectionError.pairingFailed =>
        'Pairing failed. On the board, hold the BOOT button for 3 seconds until the light '
            'pulses blue, then select the device again and enter the passkey it prints.',
    };
