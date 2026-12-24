import 'package:material_ui/material_ui.dart';

import '../state/connection_manager.dart';
import 'connection_screen.dart';
import 'dashboard_screen.dart';
import 'device_selection_screen.dart';

/// Chooses the screen from the connection phase (plan 7, application states).
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.manager});
  final ConnectionManager manager;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) {
        switch (manager.phase) {
          case ConnectionPhase.noDevice || ConnectionPhase.scanning:
            return DeviceSelectionScreen(manager: manager);
          case ConnectionPhase.pairing:
            return ConnectionScreen(manager: manager);
          default:
            // Once a saved device has produced data, keep showing it (dimmed)
            // through reconnects instead of dropping back to a spinner.
            final hasData =
                manager.savedDevice != null && manager.telemetry != null;
            return hasData
                ? DashboardScreen(manager: manager)
                : ConnectionScreen(manager: manager);
        }
      },
    );
  }
}
