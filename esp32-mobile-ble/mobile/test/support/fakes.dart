import 'dart:async';
import 'dart:typed_data';

import 'package:esp32_ble_app/ble/ble_transport.dart';
import 'package:esp32_ble_app/protocol/protocol.dart';

const deviceIdHex = '000102030405060708090a0b0c0d0e0f';

Uint8List _u32(int v) => (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();
Uint8List _f32(double v) => (ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List();

Uint8List telemetryPacket(int seq, {int flags = 0, double s1 = 20, double s2 = 40}) =>
    Uint8List.fromList([1, flags, ..._u32(seq), ..._u32(seq * 100), ..._f32(s1), ..._f32(s2)]);

Uint8List statusPacket(int seq, {int flags = 0, double s1 = 20, double s2 = 40}) =>
    Uint8List.fromList([...telemetryPacket(seq, flags: flags, s1: s1, s2: s2), 1, 255]);

Uint8List infoPacket({String id = deviceIdHex, int version = 1}) =>
    Uint8List.fromList([...fromHex(id), version, 0, 1, 0]);

Uint8List eventPacket(int code, int seq, int req, List<int> payload) =>
    Uint8List.fromList([1, code, ..._u32(seq), ..._u32(req), ...payload]);

Uint8List resultEvent(int seq, int req, int command, int result) =>
    eventPacket(EventCode.commandResult, seq, req, [command, result]);

Uint8List outputChangedEvent(int seq, int req, bool on) =>
    eventPacket(EventCode.demoOutputChanged, seq, req, [on ? 1 : 0]);

int requestIdOf(Uint8List command) =>
    ByteData.sublistView(command).getUint32(2, Endian.little);

class FakeLink implements BleLink {
  FakeLink({Uint8List? info, Uint8List? status})
      : info = info ?? infoPacket(),
        status = status ?? statusPacket(100);

  Uint8List info;
  Uint8List status;

  /// Order of operations, to assert subscribe-before-read.
  final List<String> log = [];
  final List<Uint8List> writes = [];

  final telemetry = StreamController<Uint8List>.broadcast();
  final events = StreamController<Uint8List>.broadcast();
  final _disconnected = Completer<void>();

  /// Runs inside readStatus, before it returns: simulates traffic arriving
  /// during synchronization.
  void Function()? duringStatusRead;

  /// Runs on each command write. May throw, or emit events.
  void Function(Uint8List packet)? onWrite;

  @override
  Future<void> get disconnected => _disconnected.future;

  /// Simulates the device or radio dropping the link.
  void drop() {
    if (!_disconnected.isCompleted) _disconnected.complete();
  }

  bool get isDisconnected => _disconnected.isCompleted;

  @override
  Future<Uint8List> readDeviceInfo() async {
    log.add('readInfo');
    return info;
  }

  @override
  Future<Uint8List> readStatus() async {
    log.add('readStatus');
    duringStatusRead?.call();
    await Future<void>.delayed(Duration.zero);
    return status;
  }

  @override
  Future<Stream<Uint8List>> subscribeTelemetry() async {
    log.add('subTelemetry');
    return telemetry.stream;
  }

  @override
  Future<Stream<Uint8List>> subscribeEvents() async {
    log.add('subEvents');
    return events.stream;
  }

  @override
  Future<void> writeCommand(Uint8List packet) async {
    log.add('write');
    writes.add(packet);
    onWrite?.call(packet);
  }

  @override
  Future<void> disconnect() async {
    log.add('disconnect');
    drop();
  }
}

class FakeTransport implements BleTransport {
  /// Each connect pops the next behavior. Empty queue: connect fails.
  final List<FutureOr<BleLink> Function()> connects = [];
  final List<String> connectRefs = [];
  final scanController = StreamController<DiscoveredDevice>.broadcast();
  final List<String> removedBonds = [];
  bool removeBondFails = false;
  void Function()? _onPairing;

  int get connectCount => connectRefs.length;

  void willConnect(FakeLink link) => connects.add(() => link);
  void willFail([BleException e = const ConnectTimeoutException()]) =>
      connects.add(() => throw e);

  /// The phone is not paired yet: connecting reports pairing, waits for
  /// [gate] (the user typing the passkey), then succeeds.
  void willPair(FakeLink link, Completer<void> gate) => connects.add(() async {
        _onPairing?.call();
        await gate.future;
        return link;
      });

  @override
  Stream<DiscoveredDevice> scan() => scanController.stream;

  @override
  Future<void> removeBond(String ref) async {
    removedBonds.add(ref);
    if (removeBondFails) throw const UnknownBleException('cannot remove bond');
  }

  @override
  Future<BleLink> connect(
    String ref, {
    required Duration timeout,
    void Function()? onPairing,
  }) async {
    _onPairing = onPairing;
    connectRefs.add(ref);
    if (connects.isEmpty) throw const ConnectTimeoutException();
    return await connects.removeAt(0)();
  }
}

/// Backoff delays the test releases by hand, so retry loops never spin.
class ManualDelay {
  final List<Duration> requested = [];
  final List<Completer<void>> _open = [];

  Future<void> call(Duration d) {
    requested.add(d);
    final c = Completer<void>();
    _open.add(c);
    return c.future;
  }

  /// Completes the oldest outstanding delay.
  void release() {
    final c = _open.firstWhere((c) => !c.isCompleted);
    c.complete();
  }
}
