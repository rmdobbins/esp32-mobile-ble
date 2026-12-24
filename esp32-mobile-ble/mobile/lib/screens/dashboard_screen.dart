import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../protocol/protocol.dart';
import '../state/connection_manager.dart';
import 'describe.dart';

/// Live view of the device: sensors, demo output, commands, power, events.
/// Values from the last connection stay visible but dimmed while the link is
/// down, and every control is disabled (plan 5.3 step 10).
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, required this.manager, DateTime Function()? now})
      : now = now ?? DateTime.now;
  final ConnectionManager manager;
  final DateTime Function() now;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  Timer? _tick;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Keeps "updated N s ago" honest between telemetry packets.
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _run(Future<CommandOutcome> Function() command) async {
    if (_busy) return;
    setState(() => _busy = true);
    final outcome = await command();
    if (!mounted) return;
    setState(() => _busy = false);
    final message = describeOutcome(outcome);
    if (message != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _confirmForget() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Forget this device?'),
        content: const Text(
            'The app will disconnect and stop reconnecting. You can select a device again afterwards.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Forget')),
        ],
      ),
    );
    if (yes == true) await widget.manager.forget();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.manager,
      builder: (context, _) {
        final m = widget.manager;
        final t = m.telemetry;
        final live = m.commandsEnabled;
        return Scaffold(
          appBar: AppBar(
            title: Text(m.savedDevice?.name ?? 'Device'),
            actions: [
              PopupMenuButton<String>(
                onSelected: (_) => _confirmForget(),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'forget', child: Text('Forget device')),
                ],
              ),
            ],
          ),
          body: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _StatusBanner(manager: m),
                  if (t != null) ...[
                    _SensorsCard(
                        telemetry: t,
                        live: live,
                        updated: m.lastUpdate,
                        now: widget.now),
                    _OutputCard(
                      on: t.demoOutputOn,
                      enabled: live && !_busy,
                      onChanged: (v) => _run(() => m.setDemoOutput(v)),
                    ),
                    _CommandsCard(
                      telemetry: t,
                      enabled: live && !_busy,
                      onTest: () => _run(m.triggerTestEvent),
                      onSensor: (sensor, hold, value) => _run(() =>
                          m.setSimulatedSensor(sensor, hold: hold, value: value)),
                    ),
                    _PowerCard(status: m.status),
                  ],
                  _EventsCard(events: m.events),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({required this.manager});
  final ConnectionManager manager;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (text, color, onColor) = switch (manager.phase) {
      ConnectionPhase.ready => (null, null, null),
      ConnectionPhase.paused => (
          'Paused. Showing the last known values.',
          scheme.surfaceContainerHighest,
          scheme.onSurface
        ),
      ConnectionPhase.pairing => (
          'Pairing required. Enter the passkey the board shows when Android asks.',
          scheme.errorContainer,
          scheme.onErrorContainer
        ),
      _ => (
          'Not connected. Showing the last known values while reconnecting.',
          scheme.errorContainer,
          scheme.onErrorContainer
        ),
    };
    if (text == null) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(8)),
      child: Text(text, style: TextStyle(color: onColor)),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.dim = false});
  final String title;
  final Widget child;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            Opacity(opacity: dim ? 0.45 : 1, child: child),
          ],
        ),
      ),
    );
  }
}

class _SensorsCard extends StatelessWidget {
  const _SensorsCard({
    required this.telemetry,
    required this.live,
    required this.updated,
    required this.now,
  });
  final Telemetry telemetry;
  final bool live;
  final DateTime? updated;
  final DateTime Function() now;

  @override
  Widget build(BuildContext context) {
    final age = updated == null ? null : formatAge(now().difference(updated!));
    return _Section(
      title: 'Sensors',
      dim: !live,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _Reading(
                  label: 'Sensor 1',
                  value: telemetry.sensor1,
                  held: telemetry.sensor1Held,
                  alert: telemetry.sensor1AboveThreshold,
                ),
              ),
              Expanded(
                child: _Reading(
                  label: 'Sensor 2',
                  value: telemetry.sensor2,
                  held: telemetry.sensor2Held,
                ),
              ),
            ],
          ),
          if (age != null) ...[
            const SizedBox(height: 8),
            Text('Updated $age', style: Theme.of(context).textTheme.bodySmall),
          ],
        ],
      ),
    );
  }
}

class _Reading extends StatelessWidget {
  const _Reading({required this.label, required this.value, required this.held, this.alert = false});
  final String label;
  final double value;
  final bool held, alert;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.bodyMedium),
        Text(
          value.toStringAsFixed(1),
          style: theme.textTheme.headlineMedium?.copyWith(
            color: alert ? theme.colorScheme.error : null,
          ),
        ),
        Wrap(spacing: 6, children: [
          if (held) const Chip(label: Text('Held'), visualDensity: VisualDensity.compact),
          if (alert)
            const Chip(label: Text('Above threshold'), visualDensity: VisualDensity.compact),
        ]),
      ],
    );
  }
}

class _OutputCard extends StatelessWidget {
  const _OutputCard({required this.on, required this.enabled, required this.onChanged});
  final bool on, enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return _Section(
      title: 'Demo output',
      child: SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(on ? 'On' : 'Off'),
        subtitle: const Text('The LED on the board'),
        // Always shows what the device reports, never what we hoped for.
        value: on,
        onChanged: enabled ? onChanged : null,
      ),
    );
  }
}

class _CommandsCard extends StatefulWidget {
  const _CommandsCard({
    required this.telemetry,
    required this.enabled,
    required this.onTest,
    required this.onSensor,
  });
  final Telemetry telemetry;
  final bool enabled;
  final VoidCallback onTest;
  final void Function(int sensor, bool hold, double value) onSensor;

  @override
  State<_CommandsCard> createState() => _CommandsCardState();
}

class _CommandsCardState extends State<_CommandsCard> {
  final _fields = [TextEditingController(), TextEditingController()];
  final _errors = <int, String?>{};

  @override
  void dispose() {
    for (final f in _fields) {
      f.dispose();
    }
    super.dispose();
  }

  void _hold(int sensor) {
    final v = double.tryParse(_fields[sensor - 1].text.trim());
    if (v == null || !v.isFinite || v.abs() > Commands.maxHoldValue) {
      setState(() => _errors[sensor] =
          'Enter a number from -${Commands.maxHoldValue} to ${Commands.maxHoldValue}');
      return;
    }
    setState(() => _errors[sensor] = null);
    widget.onSensor(sensor, true, v);
  }

  @override
  Widget build(BuildContext context) {
    return _Section(
      title: 'Commands',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OutlinedButton(
            onPressed: widget.enabled ? widget.onTest : null,
            child: const Text('Send test event'),
          ),
          const SizedBox(height: 16),
          for (final sensor in [1, 2]) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    key: Key('hold-$sensor'),
                    controller: _fields[sensor - 1],
                    enabled: widget.enabled,
                    keyboardType: const TextInputType.numberWithOptions(
                        signed: true, decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Hold sensor $sensor at',
                      errorText: _errors[sensor],
                      isDense: true,
                    ),
                    onSubmitted: (_) => _hold(sensor),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: widget.enabled ? () => _hold(sensor) : null,
                  child: const Text('Hold'),
                ),
                TextButton(
                  onPressed: widget.enabled
                      ? () {
                          setState(() => _errors[sensor] = null);
                          widget.onSensor(sensor, false, 0);
                        }
                      : null,
                  child: const Text('Auto'),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

class _PowerCard extends StatelessWidget {
  const _PowerCard({required this.status});
  final DeviceStatus? status;

  @override
  Widget build(BuildContext context) {
    final s = status;
    return _Section(
      title: 'Power',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Source: ${s == null ? 'Unknown' : describePower(s.powerSource)}'),
          Text('Battery: ${describeBattery(s?.batteryPercent)}'),
        ],
      ),
    );
  }
}

class _EventsCard extends StatelessWidget {
  const _EventsCard({required this.events});
  final List<DeviceEvent> events;

  @override
  Widget build(BuildContext context) {
    return _Section(
      title: 'Events',
      child: events.isEmpty
          ? const Text('No events yet.')
          : Column(
              children: [
                for (final e in events.take(20))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Text('#${e.sequence}'),
                    title: Text(describeEvent(e)),
                    subtitle: e.isUnsolicited ? null : Text('Request ${e.requestId}'),
                  ),
              ],
            ),
    );
  }
}
