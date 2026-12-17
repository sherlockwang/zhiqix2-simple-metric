import 'dart:async';
import 'dart:typed_data';

import 'package:universal_ble/universal_ble.dart';

import 'grade_control.dart';
import 'protocol.dart';

class TrainerError implements Exception {
  TrainerError(this.message);
  final String message;
  @override
  String toString() => message;
}

class Cancelled implements Exception {}

class Candidate {
  Candidate(this.id, this.name, {this.cycling = false});
  final String id;
  String? name;
  bool cycling;

  String get displayName {
    final n = name?.trim() ?? '';
    if (n.isNotEmpty) return n;
    final hex = id.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
    return '蓝牙设备 · ${hex.length > 6 ? hex.substring(hex.length - 6) : hex}';
  }

  bool get isX2 => name != null && name!.toLowerCase().startsWith('think x2');
}

typedef OnSample = void Function(String characteristic, Sample sample);

abstract class Scanner {
  Future<void> start(void Function(Candidate) seen, void Function(String) failed);
  void dispose();
}

abstract class Link {
  Future<void> open(Candidate trainer, OnSample received, void Function() lost);
  GradeControl? get grade;
  void dispose();
}

abstract class TrainerRadio {
  Scanner scanner();
  Link link();
}

class BleRadio implements TrainerRadio {
  @override
  Scanner scanner() => _BleScanner();
  @override
  Link link() => _BleLink();
}

Future<void> _requireBluetooth() async {
  var state = await UniversalBle.getBluetoothAvailabilityState();
  if (state == AvailabilityState.unknown || state == AvailabilityState.resetting) {
    state = await UniversalBle.availabilityStream
        .firstWhere((s) => s != AvailabilityState.unknown && s != AvailabilityState.resetting)
        .timeout(const Duration(seconds: 3), onTimeout: () => state);
  }
  switch (state) {
    case AvailabilityState.unsupported:
      throw TrainerError('未找到低功耗蓝牙适配器');
    case AvailabilityState.unauthorized:
      throw TrainerError('请允许本应用使用蓝牙');
    case AvailabilityState.poweredOff:
      throw TrainerError('请打开蓝牙');
    default:
  }
}

class _BleScanner implements Scanner {
  StreamSubscription<BleDevice>? _results;
  StreamSubscription<AvailabilityState>? _availability;
  bool _disposed = false;

  @override
  Future<void> start(void Function(Candidate) seen, void Function(String) failed) async {
    await _requireBluetooth();
    if (_disposed) throw Cancelled();
    _results = UniversalBle.scanStream.listen((d) {
      seen(Candidate(d.deviceId, d.name, cycling: d.services.any((s) => Profile.services.contains(uuid(s)))));
    });
    _availability = UniversalBle.availabilityStream.listen((s) {
      if (s == AvailabilityState.poweredOff || s == AvailabilityState.unauthorized) {
        failed('蓝牙扫描中断 · 请检查蓝牙');
      }
    });
    try {
      await UniversalBle.startScan();
    } on UniversalBleException catch (e) {
      throw TrainerError('无法扫描蓝牙 · ${e.message}');
    }
    if (_disposed) unawaited(_stop());
  }

  Future<void> _stop() => UniversalBle.stopScan().catchError((_) {});

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _results?.cancel();
    _availability?.cancel();
    if (_results != null) unawaited(_stop());
  }
}

class _BleLink implements Link {
  static final _disconnecting = <String, Future<void>>{};

  String? _device;
  final _subscriptions = <StreamSubscription<dynamic>>[];
  GradeControl? _grade;
  bool _disposed = false;

  @override
  GradeControl? get grade => _grade;

  void _check() {
    if (_disposed) throw Cancelled();
  }

  @override
  Future<void> open(Candidate trainer, OnSample received, void Function() lost) async {
    await _requireBluetooth();
    _check();
    final id = _device = trainer.id;
    await _disconnecting[id];
    _check();
    try {
      await UniversalBle.connect(id, timeout: const Duration(seconds: 15));
    } catch (_) {
      _check();
      throw TrainerError('找不到设备 · 请踩动唤醒');
    }
    _check();
    _subscriptions.add(
      UniversalBle.connectionStream(id).listen((connected) {
        if (!connected) lost();
      }),
    );

    List<BleService> services;
    try {
      services = await UniversalBle.discoverServices(id);
    } catch (_) {
      _check();
      throw TrainerError('连接失败 · 请断开 Zwift 后重试');
    }
    _check();
    final supported = services.where((s) => Profile.services.contains(uuid(s.uuid))).toList()
      ..sort((a, b) => (uuid(b.uuid) == Profile.cyclingPower ? 1 : 0) - (uuid(a.uuid) == Profile.cyclingPower ? 1 : 0));
    if (supported.isEmpty) throw TrainerError('设备没有标准骑行功率服务');

    var subscribed = 0;
    for (final service in supported) {
      final serviceId = uuid(service.uuid);
      final dataId = switch (serviceId) {
        Profile.cyclingPower => Profile.measurement,
        Profile.fecService => Profile.fecData,
        _ => Profile.indoorBike,
      };
      try {
        final c = service.characteristics.where((c) => uuid(c.uuid) == dataId).firstOrNull;
        if (c == null) continue;
        final props = c.properties;
        final notify = props.contains(CharacteristicProperty.notify);
        if (!notify && !props.contains(CharacteristicProperty.indicate)) continue;
        final values = UniversalBle.characteristicValueStream(
          id,
          c.uuid,
          serviceId: service.uuid,
        ).listen((value) => _onValue(dataId, value, received));
        _subscriptions.add(values);
        try {
          if (notify) {
            await UniversalBle.subscribeNotifications(id, service.uuid, c.uuid);
          } else {
            await UniversalBle.subscribeIndications(id, service.uuid, c.uuid);
          }
        } catch (_) {
          values.cancel();
          _subscriptions.remove(values);
          rethrow;
        }
        _check();
        subscribed++;
        if (dataId == Profile.fecData) await _openGrade(id, service);
      } on Cancelled {
        rethrow;
      } catch (_) {
        _check();
      }
    }
    if (subscribed == 0) throw TrainerError('未订阅到功率 · 请检查设备连接');
  }

  Future<void> _openGrade(String id, BleService service) async {
    final writer = service.characteristics
        .where(
          (c) =>
              uuid(c.uuid) == Profile.fecWrite &&
              (c.properties.contains(CharacteristicProperty.write) ||
                  c.properties.contains(CharacteristicProperty.writeWithoutResponse)),
        )
        .firstOrNull;
    if (writer == null) return;
    final withoutResponse = !writer.properties.contains(CharacteristicProperty.write);
    final control = GradeControl((Uint8List packet) async {
      if (_disposed) throw Cancelled();
      try {
        await UniversalBle.write(id, service.uuid, writer.uuid, packet, withoutResponse: withoutResponse);
      } on UniversalBleException catch (e) {
        throw TrainerError('蓝牙写入失败（${e.message}）');
      }
    });
    _grade = control;
    await control.queryCapabilities();
  }

  void _onValue(String dataId, List<int> packet, OnSample received) {
    if (_disposed) return;
    final control = _grade;
    if (dataId == Profile.fecData && control != null && GradeControl.handles(packet)) {
      control.observe(packet);
      return;
    }
    final sample = Profile.decode(dataId, packet);
    if (sample != null) received(dataId, sample);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _grade = null;
    for (final s in _subscriptions) {
      s.cancel();
    }
    _subscriptions.clear();
    final id = _device;
    if (id == null) return;
    final done = UniversalBle.disconnect(id).catchError((_) {});
    _disconnecting[id] = done;
    unawaited(
      done.whenComplete(() {
        if (identical(_disconnecting[id], done)) _disconnecting.remove(id);
      }),
    );
  }
}
