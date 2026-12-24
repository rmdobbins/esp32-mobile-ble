/// Connection lifecycle and synchronized device view (plan sections 5.3, 5.4, 7).
///
/// Depends only on the [BleTransport] interface and a [DeviceStore], so it is
/// tested with fakes and has no knowledge of the BLE plugin.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../ble/ble_transport.dart';
import '../protocol/protocol.dart';
import 'device_store.dart';

enum ConnectionPhase {
  noDevice,
  scanning,
  connecting,

  /// Waiting for the user to enter the passkey the device shows.
  pairing,
  synchronizing,
  ready,
  reconnecting,

  /// App is in the background: no link, no retries. [ConnectionManager.resume]
  /// continues.
  paused,
}

enum ConnectionError {
  none,
  bluetoothOff,
  permissionDenied,
  timeout,
  incompatibleProtocol,
  wrongDevice,
  deviceNotFound,
  connectionLost,
  connectionFailed,

  /// The device refused this phone, or the user did not finish pairing.
  pairingFailed,
}

enum CommandStatus {
  /// The device ran the command.
  success,

  /// The device refused it; see [CommandOutcome.code] (a CommandResultCode).
  rejected,

  /// The write was refused before the device accepted it; the command did not
  /// run. See [CommandOutcome.code] (an AttError). Safe to retry.
  writeFailed,

  /// The write may or may not have been accepted and no result arrived. The
  /// command may have run. Do not retry blindly.
  unconfirmed,

  /// Not connected and synchronized; nothing was sent.
  notReady,
}

class CommandOutcome {
  const CommandOutcome(this.status, [this.code]);
  final CommandStatus status;
  final int? code;
  bool get ok => status == CommandStatus.success;
  @override
  String toString() => 'CommandOutcome($status, $code)';
}

typedef DelayFn = Future<void> Function(Duration d);

class ConnectionManager extends ChangeNotifier {
  ConnectionManager({
    required this.transport,
    required this.store,
    DelayFn? delay,
    DateTime Function()? now,
    this.connectTimeout = const Duration(seconds: 10),
    this.commandTimeout = const Duration(seconds: 5),
    this.backoff = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 10),
    ],
    this.maxEvents = 100,
    this.scanTimeout = const Duration(seconds: 30),
  })  : _delay = delay ?? Future<void>.delayed,
        _now = now ?? DateTime.now;

  final BleTransport transport;
  final DeviceStore store;
  final Duration connectTimeout;
  final Duration commandTimeout;

  /// Delays before successive retries. The last value repeats.
  final List<Duration> backoff;
  final int maxEvents;

  /// Scanning stops by itself after this long, to spare the battery.
  final Duration scanTimeout;
  final DelayFn _delay;
  final DateTime Function() _now;

  // ---- observable state

  ConnectionPhase _phase = ConnectionPhase.noDevice;
  ConnectionError _error = ConnectionError.none;
  SavedDevice? _saved;
  String? _targetName;
  DeviceInfo? _info;
  DeviceStatus? _status;
  Telemetry? _telemetry;
  DateTime? _lastUpdate;
  final List<DiscoveredDevice> _discovered = [];
  final List<DeviceEvent> _events = [];
  int _telemetryGaps = 0;
  int _eventGaps = 0;
  int _malformedPackets = 0;

  ConnectionPhase get phase => _phase;
  ConnectionError get error => _error;
  SavedDevice? get savedDevice => _saved;

  /// Name of the device being connected to. Set before anything is saved, so
  /// the first connection can show who it is talking to.
  String? get targetName => _targetName;
  DeviceInfo? get deviceInfo => _info;

  /// Power source and battery, from the last status read.
  DeviceStatus? get status => _status;

  /// Latest sensor sample. Show as stale unless [commandsEnabled].
  Telemetry? get telemetry => _telemetry;
  DateTime? get lastUpdate => _lastUpdate;
  List<DiscoveredDevice> get discovered => List.unmodifiable(_discovered);

  /// Newest first.
  List<DeviceEvent> get events => List.unmodifiable(_events);
  int get telemetryGaps => _telemetryGaps;
  int get eventGaps => _eventGaps;
  int get malformedPackets => _malformedPackets;

  bool get commandsEnabled => _phase == ConnectionPhase.ready;
  bool get isStale => _phase != ConnectionPhase.ready;

  // ---- private session state

  /// Incremented to cancel the running session; every await re-checks it.
  int _gen = 0;
  BleLink? _link;
  StreamSubscription<Uint8List>? _telemetrySub;
  StreamSubscription<Uint8List>? _eventsSub;
  StreamSubscription<DiscoveredDevice>? _scanSub;
  Timer? _scanTimer;
  Completer<void>? _wake;
  bool _paused = false;
  bool _disposed = false;
  int _nextRequestId = 1;
  final Map<int, Completer<CommandResultEvent>> _pending = {};

  // Per-connection counters. Sequences restart on reboot, so never compare
  // them across connections.
  int _appliedSeq = -1;
  int? _lastNotifySeq;
  int _lastEventSeq = 0;

  // ================================================================ public

  /// Loads the saved device and, if there is one, connects to it.
  Future<void> start() async {
    _saved = await store.load();
    if (_disposed) return;
    final saved = _saved;
    if (saved != null) {
      _beginSession(saved.ref, saved.name);
    } else {
      _setPhase(ConnectionPhase.noDevice);
    }
  }

  /// Starts scanning for devices. Pass [clearError] false to keep showing the
  /// error that sent the user back to discovery.
  void startScan({bool clearError = true}) {
    if (_phase != ConnectionPhase.noDevice) return;
    _discovered.clear();
    if (clearError) _error = ConnectionError.none;
    _setPhase(ConnectionPhase.scanning);
    _scanTimer = Timer(scanTimeout, stopScan);
    _scanSub = transport.scan().listen((d) {
      final i = _discovered.indexWhere((x) => x.ref == d.ref);
      if (i >= 0) {
        _discovered[i] = d;
      } else {
        _discovered.add(d);
      }
      _notify();
    }, onError: (Object e) {
      _scanSub?.cancel();
      _scanSub = null;
      _scanTimer?.cancel();
      _error = _map(e);
      _setPhase(ConnectionPhase.noDevice);
    });
  }

  Future<void> stopScan() async {
    _scanTimer?.cancel();
    _scanTimer = null;
    final sub = _scanSub;
    _scanSub = null;
    // Events stop at once; nothing needs to wait for the cancel to finish.
    sub?.cancel().ignore();
    if (_phase == ConnectionPhase.scanning) {
      _setPhase(ConnectionPhase.noDevice);
    }
  }

  /// Connects to a scanned device. The association is saved only once its
  /// identity and protocol have been validated. Forget the current device
  /// first; this never silently replaces one.
  Future<void> select(DiscoveredDevice device) async {
    if (_saved != null) {
      throw StateError('forget the saved device before selecting another');
    }
    await stopScan();
    _beginSession(device.ref, device.name);
  }

  /// Abandons a first connection attempt (nothing saved yet) and returns to
  /// discovery. A saved device is left alone; use [forget] for that.
  Future<void> cancel() async {
    if (_saved != null) return;
    if (_phase != ConnectionPhase.connecting &&
        _phase != ConnectionPhase.pairing &&
        _phase != ConnectionPhase.synchronizing) {
      return;
    }
    _gen++;
    await _teardownLink(disconnect: true);
    _error = ConnectionError.none;
    _setPhase(ConnectionPhase.noDevice);
  }

  /// Disconnects, cancels reconnection, clears the saved association.
  Future<void> forget() async {
    final ref = _saved?.ref;
    _gen++;
    _paused = false;
    _wakeNow();
    await stopScan();
    await _teardownLink(disconnect: true);
    await store.clear();
    if (ref != null) _removeBond(ref);
    _saved = null;
    _info = null;
    _status = null;
    _telemetry = null;
    _lastUpdate = null;
    _events.clear();
    _error = ConnectionError.none;
    _setPhase(ConnectionPhase.noDevice);
  }

  /// App moved to the background. Drops the link and stops retrying; nothing
  /// depends on background execution.
  Future<void> pause() async {
    if (_saved == null || _paused) return;
    _paused = true;
    _gen++;
    _wakeNow();
    await _teardownLink(disconnect: true);
    _setPhase(ConnectionPhase.paused);
  }

  /// App returned to the foreground. Reconnects if needed, and in every case
  /// refreshes the status snapshot.
  Future<void> resume() async {
    final saved = _saved;
    if (saved == null) return;
    if (_paused) {
      _paused = false;
      _beginSession(saved.ref, saved.name);
      return;
    }
    switch (_phase) {
      case ConnectionPhase.reconnecting:
        _wakeNow(); // skip the rest of the backoff
      case ConnectionPhase.ready:
        final link = _link;
        if (link == null) return;
        try {
          final s = DeviceStatus.decode(await link.readStatus());
          if (link == _link) _applyStatus(s);
        } catch (_) {
          // A dead link surfaces through link.disconnected.
        }
      default:
        break;
    }
  }

  Future<CommandOutcome> setDemoOutput(bool on) =>
      _send((id) => Commands.setDemoOutput(id, on: on));

  Future<CommandOutcome> triggerTestEvent() => _send(Commands.triggerTestEvent);

  Future<CommandOutcome> setSimulatedSensor(
    int sensor, {
    required bool hold,
    double value = 0,
  }) =>
      _send((id) => Commands.setSimulatedSensor(id,
          sensor: sensor, hold: hold, value: value));

  @override
  void dispose() {
    _disposed = true;
    _gen++;
    _wakeNow();
    _scanTimer?.cancel();
    _scanSub?.cancel();
    unawaited(_teardownLink(disconnect: true));
    super.dispose();
  }

  // ============================================================== session

  void _beginSession(String ref, String name) {
    final gen = ++_gen;
    _paused = false;
    _error = ConnectionError.none;
    _targetName = name;
    unawaited(_runSession(gen, ref, name));
  }

  Future<void> _runSession(int gen, String ref, String name) async {
    var attempt = 0;
    while (gen == _gen) {
      _setPhase(ConnectionPhase.connecting);
      BleLink? link;
      try {
        link = await transport.connect(
          ref,
          timeout: connectTimeout,
          onPairing: () {
            if (gen == _gen) _setPhase(ConnectionPhase.pairing);
          },
        );
        if (gen != _gen) {
          await _safeDisconnect(link);
          return;
        }
        _link = link;
        _setPhase(ConnectionPhase.synchronizing);
        await _synchronize(link, gen, ref, name);
        if (gen != _gen) return;
        attempt = 0;
        _error = ConnectionError.none;
        _setPhase(ConnectionPhase.ready);

        await link.disconnected;
        if (gen != _gen) return;
        await _teardownLink(disconnect: false);
        _error = ConnectionError.connectionLost;
      } on PairingFailedException {
        // Do not retry: every attempt makes the user enter a passkey, and the
        // device closes pairing after a few failures. A saved pairing that no
        // longer matches the device is removed so the next try starts fresh.
        await _safeDisconnect(link);
        if (gen != _gen) return;
        await _teardownLink(disconnect: false);
        _removeBond(ref);
        _error = ConnectionError.pairingFailed;
        _setPhase(ConnectionPhase.noDevice);
        return;
      } on _Terminal catch (e) {
        await _safeDisconnect(link);
        if (gen != _gen) return;
        await _teardownLink(disconnect: false);
        _error = e.error;
        _setPhase(ConnectionPhase.noDevice);
        return;
      } catch (e) {
        await _safeDisconnect(link);
        if (gen != _gen) return;
        await _teardownLink(disconnect: false);
        _error = _map(e);
      }

      if (_saved == null) {
        // First association failed: back to discovery, nothing to retry.
        _setPhase(ConnectionPhase.noDevice);
        return;
      }
      _setPhase(ConnectionPhase.reconnecting);
      final wait = backoff[attempt < backoff.length ? attempt : backoff.length - 1];
      attempt++;
      _wake = Completer<void>();
      await Future.any([_delay(wait), _wake!.future]);
    }
  }

  Future<void> _synchronize(
      BleLink link, int gen, String ref, String name) async {
    final info = DeviceInfo.decode(await link.readDeviceInfo());
    if (!info.isCompatible) throw _Terminal(ConnectionError.incompatibleProtocol);
    final saved = _saved;
    if (saved != null && saved.deviceId != info.deviceIdHex) {
      throw _Terminal(ConnectionError.wrongDevice);
    }
    if (gen != _gen) return;

    _appliedSeq = -1;
    _lastNotifySeq = null;
    _lastEventSeq = 0;

    // Subscribe before reading status, and hold telemetry until the snapshot
    // is applied so nothing older overwrites it.
    var synced = false;
    final buffered = <Telemetry>[];
    final telemetry = await link.subscribeTelemetry();
    _telemetrySub = telemetry.listen((p) {
      final t = _tryDecode(() => Telemetry.decode(p));
      if (t == null) return;
      if (synced) {
        _onTelemetry(t);
      } else {
        buffered.add(t);
      }
    });
    final events = await link.subscribeEvents();
    _eventsSub = events.listen(_onEvent);

    final status = DeviceStatus.decode(await link.readStatus());
    if (gen != _gen) return;

    _info = info;
    _applyStatus(status);
    for (final t in buffered) {
      _onTelemetry(t);
    }
    synced = true;

    if (_saved == null) {
      final d = SavedDevice(ref: ref, deviceId: info.deviceIdHex, name: name);
      await store.save(d);
      if (gen != _gen) return;
      _saved = d;
    }
  }

  void _applyStatus(DeviceStatus s) {
    _status = s;
    if (s.sequence >= _appliedSeq) {
      _appliedSeq = s.sequence;
      _telemetry = s.asTelemetry;
      _lastUpdate = _now();
    }
    _notify();
  }

  void _onTelemetry(Telemetry t) {
    final last = _lastNotifySeq;
    if (last != null && t.sequence > last + 1) {
      _telemetryGaps += t.sequence - last - 1;
    }
    if (last == null || t.sequence > last) _lastNotifySeq = t.sequence;
    if (t.sequence <= _appliedSeq) return; // older than what we show
    _appliedSeq = t.sequence;
    _telemetry = t;
    _lastUpdate = _now();
    _notify();
  }

  void _onEvent(Uint8List p) {
    final e = _tryDecode(() => DeviceEvent.decode(p));
    if (e == null) return;
    // An event may be repeated if its confirmation was lost.
    if (e.sequence <= _lastEventSeq) return;
    if (_lastEventSeq != 0 && e.sequence > _lastEventSeq + 1) {
      _eventGaps += e.sequence - _lastEventSeq - 1;
    }
    _lastEventSeq = e.sequence;
    _events.insert(0, e);
    if (_events.length > maxEvents) _events.removeLast();
    if (e is CommandResultEvent) {
      _pending.remove(e.requestId)?.complete(e);
    }
    _notify();
  }

  T? _tryDecode<T>(T Function() f) {
    try {
      return f();
    } on ProtocolException {
      _malformedPackets++;
      _notify();
      return null;
    }
  }

  Future<void> _teardownLink({required bool disconnect}) async {
    final link = _link;
    _link = null;
    final t = _telemetrySub, e = _eventsSub;
    _telemetrySub = null;
    _eventsSub = null;
    t?.cancel().ignore();
    e?.cancel().ignore();
    for (final c in _pending.values) {
      c.completeError(const LinkLostException());
    }
    _pending.clear();
    if (disconnect) await _safeDisconnect(link);
  }

  /// Forgets this phone's pairing without waiting for it or failing on it.
  void _removeBond(String ref) {
    unawaited(transport.removeBond(ref).then((_) {}, onError: (_) {}));
  }

  Future<void> _safeDisconnect(BleLink? link) async {
    try {
      await link?.disconnect();
    } catch (_) {}
  }

  void _wakeNow() {
    final w = _wake;
    _wake = null;
    if (w != null && !w.isCompleted) w.complete();
  }

  // ============================================================== commands

  Future<CommandOutcome> _send(Uint8List Function(int id) build) async {
    final link = _link;
    if (_phase != ConnectionPhase.ready || link == null) {
      return const CommandOutcome(CommandStatus.notReady);
    }
    final id = _nextRequestId;
    _nextRequestId = _nextRequestId >= 0xFFFFFFFF ? 1 : _nextRequestId + 1;
    final packet = build(id); // throws ArgumentError on invalid arguments

    // Register first: the result can arrive before the write returns.
    final result = Completer<CommandResultEvent>();
    _pending[id] = result;
    try {
      await link.writeCommand(packet);
    } on AttWriteException catch (e) {
      _pending.remove(id);
      return CommandOutcome(CommandStatus.writeFailed, e.attCode);
    } catch (_) {
      _pending.remove(id);
      return const CommandOutcome(CommandStatus.unconfirmed);
    }
    try {
      final r = await result.future.timeout(commandTimeout);
      return r.success
          ? const CommandOutcome(CommandStatus.success)
          : CommandOutcome(CommandStatus.rejected, r.result);
    } catch (_) {
      return const CommandOutcome(CommandStatus.unconfirmed);
    } finally {
      _pending.remove(id);
    }
  }

  // ================================================================ misc

  ConnectionError _map(Object e) => switch (e) {
        BluetoothOffException() => ConnectionError.bluetoothOff,
        PermissionDeniedException() => ConnectionError.permissionDenied,
        ConnectTimeoutException() || TimeoutException() => ConnectionError.timeout,
        ServiceNotFoundException() => ConnectionError.incompatibleProtocol,
        UnsupportedVersionException() => ConnectionError.incompatibleProtocol,
        LinkLostException() => ConnectionError.connectionLost,
        PairingFailedException() => ConnectionError.pairingFailed,
        _ => ConnectionError.connectionFailed,
      };

  void _setPhase(ConnectionPhase p) {
    _phase = p;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }
}

class _Terminal implements Exception {
  _Terminal(this.error);
  final ConnectionError error;
}
