import 'ble/readiness.dart';
import 'state/connection_manager.dart';

/// Ties readiness, the connection manager and the app lifecycle together.
///
/// The manager starts only once BLE is usable, and is told to resume (skipping
/// any backoff) whenever readiness comes back.
class AppController {
  AppController({
    required this.manager,
    required ReadinessProvider readinessProvider,
  }) {
    readiness = ReadinessController(readinessProvider, onBecameReady: _onReady);
  }

  final ConnectionManager manager;
  late final ReadinessController readiness;
  bool _started = false;

  Future<void> _onReady() async {
    if (!_started) {
      _started = true;
      await manager.start();
    } else {
      await manager.resume();
    }
  }

  /// App moved to the background: nothing depends on background execution.
  Future<void> onBackground() => manager.pause();

  /// App returned to the foreground.
  Future<void> onForeground() async {
    final wasReady = readiness.isReady;
    await readiness.refresh();
    // A newly ready state already resumed the manager through the callback.
    if (wasReady && readiness.isReady) await manager.resume();
  }

  void dispose() {
    readiness.dispose();
    manager.dispose();
  }
}
