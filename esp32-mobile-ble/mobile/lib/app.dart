import 'package:material_ui/material_ui.dart';

import 'app_controller.dart';
import 'screens/home_screen.dart';
import 'screens/readiness_gate.dart';

class App extends StatefulWidget {
  const App({super.key, required this.controller});
  final AppController controller;

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
        widget.controller.onBackground();
      case AppLifecycleState.resumed:
        widget.controller.onForeground();
      default:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ESP32 BLE',
      theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
      home: ReadinessGate(
        controller: widget.controller.readiness,
        child: HomeScreen(manager: widget.controller.manager),
      ),
    );
  }
}
