import 'package:material_ui/material_ui.dart';

import '../state/connection_manager.dart';
import 'connection_screen.dart';
import 'device_selection_screen.dart';

/// Chooses the screen from the connection phase (plan 7, application states).
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.manager});
  final ConnectionManager manager;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) => switch (manager.phase) {
        ConnectionPhase.noDevice || ConnectionPhase.scanning =>
          DeviceSelectionScreen(manager: manager),
        _ => ConnectionScreen(manager: manager),
      },
    );
  }
}
