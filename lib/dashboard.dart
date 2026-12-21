import 'dart:async';

import 'package:flutter/widgets.dart';

import 'grade_control.dart';
import 'protocol.dart';
import 'ride.dart';
import 'trainer.dart';

enum Tone { live, waiting, inactive }

abstract class Store {
  Candidate? loadDevice();
  void saveDevice(Candidate candidate);
  List<RideRecord> loadRides();
  void saveRides(List<RideRecord> rides);
  RideRecord? loadCurrent();
  void saveCurrent(RideRecord? ride);
}

class _Reading {
  double value = 0;
  int time = -1;
  bool fresh(int now) => time >= 0 && now - time < 5000;
  void set(double v, int now) {
    value = v;
    time = now;
  }
}

class Dashboard extends ChangeNotifier {
  Dashboard(this._radio, this._store, {int Function()? clock, DateTime Function()? wall})
    : _clock = clock ?? _stopwatch(),
      _wall = wall ?? DateTime.now;

  static const maxRides = 500;

  final TrainerRadio _radio;
  final Store _store;
  final int Function() _clock;
  final DateTime Function() _wall;
  final gradeInput = TextEditingController(text: '0');

  String status = '正在寻找智骑 X2…';
  Tone tone = Tone.waiting;
  String powerText = '—', speedText = '—', cadenceText = '—', loadText = '—';
  String rideTimeText = '0:00', distanceText = '0.00', climbText = '0';
  String loadLabel = '等效阻力', loadUnit = 'N', loadHint = '按功率和速度估算的力';
  bool picking = false, gradeOpen = false, historyOpen = false, showAll = false;
  List<RideRecord> rides = const [];
  RideRecord? detail;
  List<Candidate> devices = const [];
  Candidate? selected;
  String scanHint = '';
  bool gradeBusy = false;
  String? _gradeMessage;

  Timer? _timer;
  final _nearby = <String, Candidate>{};
  Candidate? _target;
  Scanner? _scanner;
  Link? _link;
  bool _ready = false, _closing = false, _paused = false;
  int _retryAt = 0, _scanStarted = 0, _lastCps = -10000;
  final _power = _Reading(), _speed = _Reading(), _cadence = _Reading(), _grade = _Reading(), _resistance = _Reading();
  final _crank = CrankCadence();
  double? _appliedGrade;
  Ride? _ride;
  int _lastCheckpoint = 0;

  RideState get rideState => _ride?.state ?? RideState.idle;

  int get _now => _clock();

  void start() {
    gradeInput.addListener(_changed);
    _target = _store.loadDevice();
    rides = _store.loadRides();
    final unfinished = _store.loadCurrent();
    if (unfinished != null) _ride = Ride(unfinished, RideState.paused);
    _renderRide();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => tick());
    final target = _target;
    if (target != null) {
      _connectTo(target);
    } else {
      showPicker(true);
    }
  }

  @override
  void dispose() {
    checkpoint();
    _closing = true;
    _timer?.cancel();
    _stopScan();
    _dropLink();
    gradeInput.dispose();
    super.dispose();
  }

  void _changed() {
    if (!_closing) notifyListeners();
  }

  void _state(String text, Tone t) {
    status = text;
    tone = t;
  }

  // ---- 设备选择 ----

  void togglePicker() => showPicker(!picking);

  void showPicker(bool open) {
    picking = open;
    if (open) {
      gradeOpen = false;
      historyOpen = false;
      _startScan();
    } else if (_link != null) {
      _stopScan();
    } else {
      _paused = false;
      tick();
    }
    _changed();
  }

  void rescan() {
    _stopScan();
    _startScan();
    _changed();
  }

  void setShowAll(bool value) {
    showAll = value;
    _refreshList();
    _changed();
  }

  void select(Candidate c) {
    selected = c;
    _changed();
  }

  void choose([Candidate? c]) {
    final pick = c ?? selected;
    if (pick == null) return;
    picking = false;
    _connectTo(pick);
  }

  Future<void> _startScan() async {
    if (_closing || _scanner != null) return;
    _nearby.clear();
    _refreshList();
    _paused = false;
    _scanStarted = _now;
    final scan = _scanner = _radio.scanner();
    try {
      await scan.start(
        (c) {
          if (_scanner == scan) _seen(c);
        },
        (message) {
          if (_scanner == scan) _scanError(message);
        },
      );
    } on Cancelled {
      return;
    } catch (e) {
      if (scan == _scanner) _scanError(e is TrainerError ? e.message : '蓝牙扫描失败');
    }
  }

  void _scanError(String message) {
    _stopScan();
    _paused = true;
    scanHint = '$message · 可重新扫描';
    if (_link == null) _state(message, Tone.waiting);
    _changed();
  }

  void _stopScan() {
    final old = _scanner;
    _scanner = null;
    old?.dispose();
  }

  void _seen(Candidate candidate) {
    var old = _nearby[candidate.id];
    final hasName = candidate.name?.trim().isNotEmpty ?? false;
    if (old == null) {
      old = candidate;
      _nearby[old.id] = old;
      _refreshList();
      _changed();
    } else if ((hasName && old.name != candidate.name) || (candidate.cycling && !old.cycling)) {
      if (hasName) old.name = candidate.name;
      old.cycling |= candidate.cycling;
      _refreshList();
      _changed();
    }
    final target = _target;
    if (!picking &&
        _link == null &&
        target != null &&
        _now >= _retryAt &&
        (old.id == target.id || ((target.name?.isNotEmpty ?? false) && old.name == target.name))) {
      _connectTo(old);
    }
  }

  void _refreshList() {
    int rank(bool b) => b ? 0 : 1;
    final list = _nearby.values.where((x) => x.cycling || x.isX2 || showAll).toList()
      ..sort((a, b) {
        var c = rank(a.isX2) - rank(b.isX2);
        if (c == 0) c = rank(a.cycling) - rank(b.cycling);
        return c != 0 ? c : a.displayName.compareTo(b.displayName);
      });
    final target = _target;
    if (_link != null && target != null && !list.any((x) => x.id == target.id)) list.insert(0, target);
    devices = list;
    selected = selected != null && list.contains(selected) ? selected : list.firstOrNull;
    scanHint = list.isNotEmpty ? '选择你的设备后连接' : '正在扫描… 踩几圈唤醒骑行台';
  }

  // ---- 坡度 ----

  void toggleGrade() {
    if (gradeOpen) {
      gradeOpen = false;
    } else {
      if (picking) showPicker(false);
      historyOpen = false;
      gradeOpen = true;
    }
    _changed();
  }

  void toggleHistory() {
    detail = null;
    if (historyOpen) {
      historyOpen = false;
    } else {
      if (picking) showPicker(false);
      gradeOpen = false;
      historyOpen = true;
    }
    _changed();
  }

  void closePanels() {
    if (picking) {
      showPicker(false);
    } else if (gradeOpen) {
      toggleGrade();
    } else if (detail != null) {
      closeRide();
    } else if (historyOpen) {
      toggleHistory();
    }
  }

  void openRide(RideRecord record) {
    detail = record;
    _changed();
  }

  void closeRide() {
    detail = null;
    _changed();
  }

  void stepGrade(int hundredths) {
    final next = ((_percent ?? 0) + hundredths).clamp(-20000, 20000);
    final text = Fec.formatGrade(next);
    gradeInput.text = text.substring(0, text.length - 1);
  }

  GradeControl? get _control => _link?.grade;
  int? get _percent => Fec.parseGrade(gradeInput.text);

  bool get canApply {
    final control = _control;
    return _ready && control != null && control.simulationSupported != false && _percent != null && !gradeBusy;
  }

  String get gradeHint {
    final control = _control;
    if (!_ready) return '等待骑行台连接';
    if (control == null) return '设备没有可用的 FE-C 坡度控制通道';
    if (control.simulationSupported == false) return '设备上报不支持模拟坡度';
    if (_percent == null) return '请输入 −200 到 200 之间的数，最多两位小数';
    if (_gradeMessage != null) return _gradeMessage!;
    return control.simulationSupported == true ? '骑行台支持模拟坡度' : '已连接控制通道，尚未收到能力回报';
  }

  Future<void> applyGrade() async {
    final current = _link;
    final percent = _percent;
    final control = current?.grade;
    if (!_ready || current == null || control == null || gradeBusy || percent == null) return;
    gradeBusy = true;
    _gradeMessage = '正在发送 ${Fec.formatGrade(percent)}…';
    _changed();
    try {
      final result = await control.apply(percent);
      if (current == _link) {
        _gradeMessage = result.message;
        if (result.accepted) _appliedGrade = percent / 100;
      }
    } on Cancelled {
      return;
    } catch (e) {
      if (current == _link) _gradeMessage = e is TrainerError ? e.message : (e is StateError ? e.message : '$e');
    } finally {
      if (current == _link) gradeBusy = false;
      _changed();
    }
  }

  // ---- 骑行记录 ----

  void startRide() {
    if (_ride != null) return;
    _ride = Ride.start(_wall());
    _advanceRide(_now);
    _rideChanged();
  }

  void pauseRide() {
    final ride = _ride;
    if (ride == null || ride.state != RideState.riding) return;
    _advanceRide(_now);
    ride.pause();
    _rideChanged();
  }

  void resumeRide() {
    final ride = _ride;
    if (ride == null || ride.state != RideState.paused) return;
    _advanceRide(_now);
    ride.resume();
    _rideChanged();
  }

  void stopRide() {
    final ride = _ride;
    if (ride == null) return;
    _advanceRide(_now);
    ride.finish();
    _ride = null;
    if (ride.record.elapsedMs >= 1000) {
      rides = [ride.record, ...rides].take(maxRides).toList();
      _store.saveRides(rides);
    }
    _store.saveCurrent(null);
    _rideChanged();
  }

  void deleteRide(RideRecord record) {
    rides = rides.where((r) => !identical(r, record)).toList();
    if (identical(detail, record)) detail = null;
    _store.saveRides(rides);
    _changed();
  }

  void checkpoint() {
    if (_closing) return;
    _lastCheckpoint = _now;
    final ride = _ride;
    if (ride == null) return;
    _advanceRide(_lastCheckpoint);
    _store.saveCurrent(ride.record);
  }

  void _rideChanged() {
    checkpoint();
    _renderRide();
    _changed();
  }

  void _renderRide() {
    final r = _ride?.record;
    rideTimeText = formatDuration(r?.elapsedMs ?? 0);
    distanceText = ((r?.distanceM ?? 0) / 1000).toStringAsFixed(2);
    climbText = (r?.climbM ?? 0).toStringAsFixed(0);
  }

  void _advanceRide(int now) {
    final ride = _ride;
    if (ride == null) return;
    ride.advance(
      now,
      _wall(),
      power: _power.fresh(now) ? _power.value : null,
      speedKph: _speed.fresh(now) ? _speed.value : null,
      cadence: _cadence.fresh(now) ? _cadence.value : null,
      gradePercent: _grade.fresh(now) ? _grade.value : _appliedGrade,
    );
  }

  // ---- 连接 ----

  void _dropLink() {
    final old = _link;
    _link = null;
    _ready = false;
    gradeBusy = false;
    _gradeMessage = null;
    old?.dispose();
    _lastCps = -10000;
    _crank.reset();
    _power.time = _speed.time = _cadence.time = _grade.time = _resistance.time = -1;
    _render(_now);
  }

  void _render(int now) {
    final hasPower = _power.fresh(now), hasSpeed = _speed.fresh(now);
    powerText = hasPower ? _power.value.toStringAsFixed(0) : '—';
    speedText = hasSpeed ? _speed.value.toStringAsFixed(1) : '—';
    cadenceText = _cadence.fresh(now) ? _cadence.value.toStringAsFixed(0) : '—';
    double? load;
    if (_grade.fresh(now)) {
      loadLabel = '坡度';
      loadUnit = '%';
      loadHint = '骑行台上报的坡度';
      load = _grade.value;
    } else if (_resistance.fresh(now)) {
      loadLabel = '阻力等级';
      loadUnit = '';
      loadHint = '骑行台上报的阻力等级';
      load = _resistance.value;
    } else {
      loadLabel = '等效阻力';
      loadUnit = 'N';
      loadHint = '按功率 ÷ 速度估算的力。速度低于 1 km/h 或数据不同步时显示 —。';
      if (hasPower && hasSpeed && _power.value >= 0 && _speed.value >= 1 && (_power.time - _speed.time).abs() <= 2000) {
        load = _power.value * 3.6 / _speed.value;
      }
    }
    loadText = load == null ? '—' : load.toStringAsFixed(loadUnit == '' ? 0 : 1);
    final target = _target;
    if (_link != null && target != null && (hasSpeed || hasPower)) {
      _state(target.displayName, Tone.live);
    } else if (_ready) {
      _state('已连接 · 等待骑行数据', Tone.waiting);
    }
  }

  void _update(String id, Sample sample, int now) {
    final watts = sample.watts;
    if (watts != null && (id == Profile.measurement || now - _lastCps >= 2500)) {
      if (id == Profile.measurement) _lastCps = now;
      _power.set(watts.toDouble(), now);
    }
    if (sample.speedKph != null) _speed.set(sample.speedKph!, now);
    final revs = sample.crankRevolutions, time = sample.crankEventTime;
    final cadence = revs != null && time != null ? _crank.update(revs, time, now) : sample.cadenceRpm;
    if (cadence != null) _cadence.set(cadence, now);
    if (sample.gradePercent != null) _grade.set(sample.gradePercent!, now);
    if (sample.resistanceLevel != null) _resistance.set(sample.resistanceLevel!.toDouble(), now);
    _render(now);
    _changed();
  }

  Future<void> _connectTo(Candidate candidate) async {
    _stopScan();
    _dropLink();
    if (candidate.id != _target?.id) {
      _appliedGrade = null;
      gradeInput.text = '0';
    }
    _target = candidate;
    _paused = false;
    _state('正在连接 ${candidate.displayName}', Tone.waiting);
    _changed();
    final current = _link = _radio.link();
    try {
      await current.open(
        candidate,
        (id, sample) {
          if (current == _link) _update(id, sample, _now);
        },
        () {
          if (current == _link) _retry('已断开 · 正在重连');
        },
      );
      if (current != _link) return;
      _ready = true;
      _store.saveDevice(candidate);
      _render(_now);
      _changed();
    } on Cancelled {
      if (current == _link) _retry('连接中断 · 正在重试');
    } catch (e) {
      if (current == _link) _retry(e is TrainerError ? e.message : '连接失败 · 请踩动唤醒后重试');
    }
  }

  void _retry(String reason) {
    _dropLink();
    _state(reason, Tone.waiting);
    _retryAt = _now + 8000;
    _startScan();
    _changed();
  }

  @visibleForTesting
  void tick() {
    if (_closing) return;
    final now = _now;
    if (_link != null) _render(now);
    _advanceRide(now);
    _renderRide();
    if (_ride != null && now - _lastCheckpoint >= 5000) checkpoint();
    if (_paused && _target != null && now >= _retryAt + 4000) _paused = false;
    if (_link == null && !picking && !_paused) {
      final target = _target;
      if (target != null && now >= _retryAt + 4000) {
        _connectTo(target);
      } else if (_scanner == null) {
        _startScan();
      } else if (target == null && now - _scanStarted > 12000) {
        _state('点击选择骑行台', Tone.inactive);
      }
    }
    _changed();
  }
}

int Function() _stopwatch() {
  final watch = Stopwatch()..start();
  return () => watch.elapsedMilliseconds;
}
