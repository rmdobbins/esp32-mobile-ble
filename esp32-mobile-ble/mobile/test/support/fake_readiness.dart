import 'dart:async';

import 'package:esp32_ble_app/ble/readiness.dart';

class FakeReadiness implements ReadinessProvider {
  Readiness current = Readiness.permissionNeeded;

  /// What each action leads to.
  Readiness afterRequest = Readiness.bluetoothOff;
  Readiness afterTurnOn = Readiness.ready;

  final changesController = StreamController<void>.broadcast();
  int checks = 0, requests = 0, turnOns = 0, settingsOpened = 0;

  @override
  Future<Readiness> check() async {
    checks++;
    return current;
  }

  @override
  Future<Readiness> requestPermissions() async {
    requests++;
    return current = afterRequest;
  }

  @override
  Future<bool> turnOnBluetooth() async {
    turnOns++;
    current = afterTurnOn;
    return current == Readiness.ready;
  }

  @override
  Future<void> openSettings() async => settingsOpened++;

  @override
  Stream<void> get changes => changesController.stream;
}
