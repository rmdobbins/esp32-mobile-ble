import 'package:material_ui/material_ui.dart';

import '../ble/ble_transport.dart';
import '../state/connection_manager.dart';
import 'error_text.dart';

/// Discover and pick the one device this app talks to (plan 5.4).
class DeviceSelectionScreen extends StatefulWidget {
  const DeviceSelectionScreen({super.key, required this.manager});
  final ConnectionManager manager;

  @override
  State<DeviceSelectionScreen> createState() => _DeviceSelectionScreenState();
}

class _DeviceSelectionScreenState extends State<DeviceSelectionScreen> {
  @override
  void initState() {
    super.initState();
    // Keep any error that sent us back here (for example an incompatible
    // device) visible until the user acts.
    // After the first frame: starting a scan notifies listeners, which is not
    // allowed while the tree is building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.manager.startScan(clearError: false);
    });
  }

  @override
  void dispose() {
    // Stop radio scanning when leaving the screen.
    widget.manager.stopScan();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.manager,
      builder: (context, _) {
        final m = widget.manager;
        final scanning = m.phase == ConnectionPhase.scanning;
        final error = describeError(m.error);
        // Strongest signal first.
        final devices = [...m.discovered]
          ..sort((a, b) => (b.rssi ?? -999).compareTo(a.rssi ?? -999));
        return Scaffold(
          appBar: AppBar(
            title: const Text('Choose a device'),
            actions: [
              if (scanning)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                IconButton(
                  tooltip: 'Scan again',
                  icon: const Icon(Icons.refresh),
                  onPressed: m.startScan,
                ),
            ],
          ),
          body: Column(
            children: [
              if (error != null) _ErrorBanner(error),
              Expanded(
                child: devices.isEmpty
                    ? _Empty(scanning: scanning)
                    : ListView(
                        children: [
                          for (final d in devices)
                            _DeviceTile(device: d, onTap: () => m.select(d)),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({required this.device, required this.onTap});
  final DiscoveredDevice device;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.bluetooth),
      title: Text(device.name.isEmpty ? 'Unnamed device' : device.name),
      subtitle: Text(device.ref),
      trailing: device.rssi == null ? null : Text('${device.rssi} dBm'),
      onTap: onTap,
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.scanning});
  final bool scanning;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Text(
          scanning
              ? 'Looking for devices…'
              : 'No devices found.\n\nThe device accepts one connection at a time and stops advertising while connected, so disconnect any other phone first. Then scan again.',
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.errorContainer,
      padding: const EdgeInsets.all(12),
      child: Text(text, style: TextStyle(color: scheme.onErrorContainer)),
    );
  }
}
