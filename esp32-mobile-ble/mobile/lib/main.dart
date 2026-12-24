import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'app_controller.dart';
import 'ble/android_readiness.dart';
import 'ble/fbp_transport.dart';
import 'state/connection_manager.dart';
import 'state/device_store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = AppController(
    manager: ConnectionManager(
      // Personal/hobby use: flutter_blue_plus's free tier. Any for-profit use
      // needs License.commercial and a purchased license. See fbp_transport.dart.
      transport: FbpTransport(license: License.nonprofit),
      store: PrefsDeviceStore(),
    ),
    readinessProvider: AndroidReadiness(),
  );
  runApp(App(controller: controller));
}
