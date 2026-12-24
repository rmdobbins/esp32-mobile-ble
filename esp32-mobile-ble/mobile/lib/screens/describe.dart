/// Plain-language wording for protocol values. Pure functions, so the
/// phrasing is unit-tested without any UI.
library;

import '../protocol/protocol.dart';
import '../state/connection_manager.dart';

String _hex(int code) => '0x${code.toRadixString(16).padLeft(2, '0')}';

String commandName(int code) => switch (code) {
      CommandCode.setDemoOutput => 'set demo output',
      CommandCode.triggerTestEvent => 'test event',
      CommandCode.setSimulatedSensor => 'set simulated sensor',
      _ => 'code ${_hex(code)}',
    };

String resultName(int result) => switch (result) {
      CommandResultCode.success => 'succeeded',
      CommandResultCode.unknownCommand => 'unknown command',
      CommandResultCode.wrongPayloadLength => 'wrong payload length',
      CommandResultCode.invalidArgument => 'invalid argument',
      _ => 'result $result',
    };

String describeEvent(DeviceEvent e) => switch (e) {
      DemoOutputChanged(:final on) => 'Demo output turned ${on ? 'on' : 'off'}',
      ThresholdCrossed(:final sensor, :final rising, :final value) =>
        'Sensor $sensor ${rising ? 'rose above' : 'fell below'} its threshold '
            '(${value.toStringAsFixed(1)})',
      TestEvent(:final uptimeMs) =>
        'Test event (device uptime ${(uptimeMs / 1000).toStringAsFixed(1)} s)',
      CommandResultEvent(:final commandCode, :final result) =>
        'Command ${commandName(commandCode)}: ${resultName(result)}',
      UnknownEvent(:final code) => 'Unknown event ${_hex(code)}',
    };

/// A message for the user, or null when the command succeeded.
String? describeOutcome(CommandOutcome o) => switch (o.status) {
      CommandStatus.success => null,
      CommandStatus.notReady => 'Not connected to the device.',
      CommandStatus.rejected =>
        'The device rejected the command (${resultName(o.code ?? -1)}).',
      CommandStatus.writeFailed => switch (o.code) {
          AttError.busy => 'The device is busy. Try again in a moment.',
          AttError.eventsNotEnabled =>
            'The device cannot report results right now. Reconnect and try again.',
          final c => 'The device did not accept the command'
              '${c == null ? '' : ' (error ${_hex(c)})'}.',
        },
      CommandStatus.unconfirmed =>
        'No confirmation arrived, so the command may or may not have run. '
            'Check the current state before trying again.',
    };

String describePower(PowerSource p) => switch (p) {
      PowerSource.external => 'External power',
      PowerSource.battery => 'Battery',
      PowerSource.unknown => 'Unknown',
    };

/// Never invents a level: null means the device has no battery data.
String describeBattery(int? percent) =>
    percent == null ? 'Unavailable' : '$percent%';

String formatAge(Duration d) {
  if (d.inMilliseconds < 1500) return 'just now';
  if (d.inSeconds < 60) return '${d.inSeconds} s ago';
  return '${d.inMinutes} min ago';
}
