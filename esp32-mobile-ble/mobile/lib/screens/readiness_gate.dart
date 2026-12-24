import 'package:material_ui/material_ui.dart';

import '../ble/readiness.dart';

/// Shows [child] once BLE is usable; otherwise explains what is missing and
/// offers the one action that fixes it. Re-checks when the app returns to the
/// foreground, since the user may have used system settings.
class ReadinessGate extends StatefulWidget {
  const ReadinessGate({super.key, required this.controller, required this.child});

  final ReadinessController controller;
  final Widget child;

  @override
  State<ReadinessGate> createState() => _ReadinessGateState();
}

class _ReadinessGateState extends State<ReadinessGate>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) widget.controller.refresh();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        if (c.isReady) return widget.child;
        return _Blocked(controller: c);
      },
    );
  }
}

class _Blocked extends StatelessWidget {
  const _Blocked({required this.controller});
  final ReadinessController controller;

  @override
  Widget build(BuildContext context) {
    final (icon, title, body, label, action) = switch (controller.state) {
      Readiness.checking || Readiness.ready => (
          Icons.bluetooth_searching,
          'Checking Bluetooth',
          '',
          null,
          null,
        ),
      Readiness.unsupported => (
          Icons.bluetooth_disabled,
          'Bluetooth LE not available',
          'This phone does not support Bluetooth Low Energy, which the device needs.',
          null,
          null,
        ),
      Readiness.permissionNeeded => (
          Icons.bluetooth,
          'Allow Bluetooth access',
          'The app needs permission to find and connect to your ESP32.',
          'Allow',
          controller.requestPermissions,
        ),
      Readiness.permissionBlocked => (
          Icons.lock_outline,
          'Bluetooth permission is blocked',
          'Android will not ask again. Open the app settings and allow the Nearby devices permission.',
          'Open settings',
          controller.openSettings,
        ),
      Readiness.bluetoothOff => (
          Icons.bluetooth_disabled,
          'Bluetooth is off',
          'Turn Bluetooth on to connect to your device.',
          'Turn on Bluetooth',
          controller.turnOnBluetooth,
        ),
      Readiness.locationOff => (
          Icons.location_off,
          'Location is off',
          'Android 11 and older need Location switched on to scan for Bluetooth devices. The app does not use your location.',
          'Check again',
          controller.refresh,
        ),
    };

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 64),
                const SizedBox(height: 16),
                Text(title,
                    style: Theme.of(context).textTheme.titleLarge,
                    textAlign: TextAlign.center),
                if (body.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(body, textAlign: TextAlign.center),
                ],
                const SizedBox(height: 24),
                if (controller.state == Readiness.checking)
                  const CircularProgressIndicator()
                else if (label != null)
                  FilledButton(onPressed: action, child: Text(label)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
