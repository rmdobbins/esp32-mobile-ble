import 'package:material_ui/material_ui.dart';

import '../state/connection_manager.dart';
import 'error_text.dart';

/// Shown while connecting to, or holding a connection with, the selected
/// device. The live dashboard replaces the ready state in a later step.
class ConnectionScreen extends StatelessWidget {
  const ConnectionScreen({super.key, required this.manager});
  final ConnectionManager manager;

  @override
  Widget build(BuildContext context) {
    final saved = manager.savedDevice;
    final name = saved?.name ?? manager.targetName ?? 'device';
    final phase = manager.phase;
    final error = describeError(manager.error);
    final firstConnection = saved == null;

    final status = switch (phase) {
      ConnectionPhase.connecting => 'Connecting to $name…',
      ConnectionPhase.synchronizing => 'Reading $name…',
      ConnectionPhase.reconnecting => 'Reconnecting to $name…',
      ConnectionPhase.paused => 'Paused',
      ConnectionPhase.ready => 'Connected to $name',
      _ => '',
    };
    final busy = phase == ConnectionPhase.connecting ||
        phase == ConnectionPhase.synchronizing ||
        phase == ConnectionPhase.reconnecting;

    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy) const CircularProgressIndicator(),
              if (phase == ConnectionPhase.ready)
                const Icon(Icons.check_circle_outline, size: 64),
              const SizedBox(height: 16),
              Text(status, style: Theme.of(context).textTheme.titleLarge),
              if (error != null && phase != ConnectionPhase.ready) ...[
                const SizedBox(height: 8),
                Text(error, textAlign: TextAlign.center),
              ],
              const SizedBox(height: 24),
              if (phase == ConnectionPhase.reconnecting)
                OutlinedButton(
                  onPressed: manager.resume,
                  child: const Text('Try now'),
                ),
              if (firstConnection)
                TextButton(
                  onPressed: manager.cancel,
                  child: const Text('Cancel'),
                )
              else
                TextButton(
                  onPressed: manager.forget,
                  child: const Text('Forget device'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
