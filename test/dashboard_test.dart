import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:trainer_power/dashboard.dart';
import 'package:trainer_power/grade_control.dart';
import 'package:trainer_power/protocol.dart';
import 'package:trainer_power/ride.dart';
import 'package:trainer_power/trainer.dart';

class FakeScanner implements Scanner {
  FakeScanner(this.radio);
  final FakeRadio radio;
  void Function(Candidate)? seen;
  void Function(String)? failed;
  bool disposed = false;
  Object? error;

  @override
  Future<void> start(void Function(Candidate) seen, void Function(String) failed) async {
    this.seen = seen;
    this.failed = failed;
    if (error != null) throw error!;
  }

  @override
  void dispose() => disposed = true;
}

class FakeLink implements Link {
  final opened = Completer<void>();
  OnSample? received;
  void Function()? lost;
  Candidate? trainer;
  bool disposed = false;
  @override
  GradeControl? grade;

  @override
  Future<void> open(Candidate trainer, OnSample received, void Function() lost) {
    this.trainer = trainer;
    this.received = received;
    this.lost = lost;
    return opened.future;
  }

  @override
  void dispose() => disposed = true;
}

class FakeRadio implements TrainerRadio {
  final scanners = <FakeScanner>[];
  final links = <FakeLink>[];
  Object? scanError;

  FakeScanner? get activeScanner => scanners.where((s) => !s.disposed).lastOrNull;

  @override
  Scanner scanner() {
    final s = FakeScanner(this)..error = scanError;
    scanners.add(s);
    return s;
  }

  @override
  Link link() {
    final l = FakeLink();
    links.add(l);
    return l;
  }
}

class MemoryStore implements Store {
  MemoryStore([this.saved]);
  Candidate? saved;
  List<RideRecord> rides = [];
  RideRecord? current;
  int currentSaves = 0;
  @override
  Candidate? loadDevice() => saved;
  @override
  void saveDevice(Candidate candidate) => saved = candidate;
  @override
  List<RideRecord> loadRides() => rides;
  @override
  void saveRides(List<RideRecord> r) => rides = r;
  @override
  RideRecord? loadCurrent() => current == null ? null : RideRecord.fromJson(current!.toJson());
  @override
  void saveCurrent(RideRecord? ride) {
    currentSaves++;
    current = ride == null ? null : RideRecord.fromJson(ride.toJson());
  }
}

Sample watts(int w) => Sample()..watts = w;
Sample kph(double v) => Sample()..speedKph = v;

void main() {
  late FakeRadio radio;
  late int now;
  late Dashboard d;

  Dashboard make([Candidate? saved]) {
    final dash = Dashboard(radio, MemoryStore(saved), clock: () => now);
    addTearDown(dash.dispose);
    return dash;
  }

  setUp(() {
    radio = FakeRadio();
    now = 0;
  });

  group('saved trainer', () {
    final x2 = Candidate('AA:BB:CC:DD:EE:FF', 'Think X2-1234', cycling: true);

    test('connects at start and renders readings', () async {
      d = make(x2)..start();
      expect(radio.links, hasLength(1));
      expect(d.status, '正在连接 Think X2-1234');
      radio.links[0].opened.complete();
      await pumpEventQueue();
      expect(d.status, '已连接 · 等待骑行数据');

      radio.links[0].received!(Profile.indoorBike, kph(36));
      radio.links[0].received!(Profile.indoorBike, watts(200));
      expect(d.powerText, '200');
      expect(d.speedText, '36.0');
      expect(d.loadLabel, '等效阻力');
      expect(d.loadText, '20.0');
      expect(d.status, 'Think X2-1234');
      expect(d.tone, Tone.live);
    });

    test('power from CPS wins over FTMS for 2.5 s', () async {
      d = make(x2)..start();
      radio.links[0].opened.complete();
      await pumpEventQueue();
      final rx = radio.links[0].received!;
      rx(Profile.measurement, watts(180));
      now = 1000;
      rx(Profile.indoorBike, watts(150));
      expect(d.powerText, '180');
      now = 2600;
      rx(Profile.indoorBike, watts(150));
      expect(d.powerText, '150');
    });

    test('readings go stale after 5 s', () async {
      d = make(x2)..start();
      radio.links[0].opened.complete();
      await pumpEventQueue();
      radio.links[0].received!(Profile.indoorBike, watts(100));
      now = 4999;
      d.tick();
      expect(d.powerText, '100');
      now = 5000;
      d.tick();
      expect(d.powerText, '—');
      expect(d.status, '已连接 · 等待骑行数据');
    });

    test('reported grade beats resistance beats estimate', () async {
      d = make(x2)..start();
      radio.links[0].opened.complete();
      await pumpEventQueue();
      final rx = radio.links[0].received!;
      rx(Profile.fecData, Sample()..resistanceLevel = 12);
      expect((d.loadLabel, d.loadText, d.loadUnit), ('阻力等级', '12', ''));
      rx(Profile.fecData, Sample()..gradePercent = 2.5);
      expect((d.loadLabel, d.loadText, d.loadUnit), ('坡度', '2.5', '%'));
    });

    test('estimate needs speed >= 1 and samples within 2 s', () async {
      d = make(x2)..start();
      radio.links[0].opened.complete();
      await pumpEventQueue();
      final rx = radio.links[0].received!;
      rx(Profile.indoorBike, kph(0.5));
      rx(Profile.indoorBike, watts(100));
      expect(d.loadText, '—');
      rx(Profile.indoorBike, kph(20));
      now = 2100;
      rx(Profile.indoorBike, watts(100));
      expect(d.loadText, '—');
    });

    test('failed open retries via scan after 8 s, or directly after 12 s', () async {
      d = make(x2)..start();
      radio.links[0].opened.completeError(TrainerError('找不到设备 · 请踩动唤醒'));
      await pumpEventQueue();
      expect(d.status, '找不到设备 · 请踩动唤醒');
      expect(radio.links[0].disposed, isTrue);
      final scan = radio.activeScanner!;

      now = 7999;
      scan.seen!(Candidate(x2.id, x2.name, cycling: true));
      expect(radio.links, hasLength(1));

      now = 8000;
      scan.seen!(Candidate(x2.id, x2.name, cycling: true));
      expect(radio.links, hasLength(2));
      expect(scan.disposed, isTrue);

      radio.links[1].opened.completeError(TrainerError('x'));
      await pumpEventQueue();
      now = 8000 + 8000 + 3999;
      d.tick();
      expect(radio.links, hasLength(2));
      now = 8000 + 8000 + 4000;
      d.tick();
      expect(radio.links, hasLength(3));
    });

    test('matches the saved trainer by name when the id changed', () async {
      d = make(x2)..start();
      radio.links[0].opened.completeError(TrainerError('x'));
      await pumpEventQueue();
      now = 9000;
      radio.activeScanner!.seen!(Candidate('other-id', 'Think X2-1234'));
      expect(radio.links, hasLength(2));
      expect(radio.links[1].trainer!.id, 'other-id');
    });

    test('lost connection resets readings and reconnects', () async {
      d = make(x2)..start();
      radio.links[0].opened.complete();
      await pumpEventQueue();
      radio.links[0].received!(Profile.indoorBike, watts(222));
      radio.links[0].lost!();
      expect(d.status, '已断开 · 正在重连');
      expect(d.powerText, '—');
      expect(radio.links[0].disposed, isTrue);
      expect(radio.activeScanner, isNotNull);
    });

    test('samples from a dropped link are ignored', () async {
      d = make(x2)..start();
      final old = radio.links[0];
      old.opened.completeError(TrainerError('x'));
      await pumpEventQueue();
      old.received!(Profile.indoorBike, watts(300));
      expect(d.powerText, '—');
    });
  });

  group('picker', () {
    test('opens at first run, filters and orders devices', () async {
      d = make()..start();
      expect(d.picking, isTrue);
      final scan = radio.activeScanner!;
      scan.seen!(Candidate('1', 'Headphones'));
      scan.seen!(Candidate('2', 'KICKR', cycling: true));
      scan.seen!(Candidate('3', 'Think X2-9'));
      expect(d.devices.map((c) => c.name), ['Think X2-9', 'KICKR']);
      expect(d.selected!.name, 'KICKR');
      d.setShowAll(true);
      expect(d.devices.map((c) => c.name), ['Think X2-9', 'KICKR', 'Headphones']);

      scan.seen!(Candidate('1', null, cycling: true));
      expect(d.devices.map((c) => c.name), ['Think X2-9', 'Headphones', 'KICKR']);
      expect(d.devices[1].cycling, isTrue);
    });

    test('choosing connects and saves on success', () async {
      final store = MemoryStore();
      d = Dashboard(radio, store, clock: () => now)..start();
      addTearDown(d.dispose);
      radio.activeScanner!.seen!(Candidate('2', 'KICKR', cycling: true));
      d.choose();
      expect(d.picking, isFalse);
      expect(store.saved, isNull);
      radio.links[0].opened.complete();
      await pumpEventQueue();
      expect(store.saved!.id, '2');
    });

    test('scan error pauses auto reconnect until the next retry slot', () async {
      d = make(Candidate('id', 'Think X2', cycling: true))..start();
      radio.scanError = TrainerError('请打开蓝牙');
      radio.links[0].opened.completeError(TrainerError('x'));
      await pumpEventQueue();
      expect(d.scanHint, '请打开蓝牙 · 可重新扫描');
      expect(d.status, '请打开蓝牙');
      final scans = radio.scanners.length;
      now = 11999;
      d.tick();
      expect(radio.scanners.length, scans);
      expect(radio.links, hasLength(1));

      radio.scanError = null;
      now = 12000;
      d.tick();
      expect(radio.links, hasLength(2));
    });

    test('idle without a saved trainer asks to pick one', () async {
      d = make()..start();
      d.showPicker(false);
      now = 12001;
      d.tick();
      expect(d.status, '点击选择骑行台');
      expect(d.tone, Tone.inactive);
    });

    test('device name fallback uses last 6 hex digits', () {
      expect(Candidate('AA:BB:CC:DD:EE:FF', null).displayName, '蓝牙设备 · DDEEFF');
      expect(Candidate('AA:BB:CC:DD:EE:FF', '  ').displayName, '蓝牙设备 · DDEEFF');
    });
  });

  group('grade panel', () {
    test('hints follow connection and input state', () async {
      final x2 = Candidate('id', 'Think X2', cycling: true);
      d = make(x2)..start();
      d.toggleGrade();
      expect(d.gradeHint, '等待骑行台连接');
      final link = radio.links[0];
      link.grade = GradeControl(
        (_) async {},
        firstWait: const Duration(milliseconds: 1),
        secondWait: const Duration(milliseconds: 1),
      );
      link.opened.complete();
      await pumpEventQueue();
      expect(d.gradeHint, '已连接控制通道，尚未收到能力回报');
      expect(d.canApply, isTrue);
      d.gradeInput.text = 'abc';
      expect(d.canApply, isFalse);
      expect(d.gradeHint, '请输入 −200 到 200 之间的数，最多两位小数');
      d.gradeInput.text = '3';
      await d.applyGrade();
      expect(d.gradeHint, '已发送 3%，设备未回报结果');
      expect(d.gradeBusy, isFalse);
    });

    test('no FE-C control channel', () async {
      d = make(Candidate('id', 'Think X2', cycling: true))..start();
      radio.links[0].opened.complete();
      await pumpEventQueue();
      expect(d.gradeHint, '设备没有可用的 FE-C 坡度控制通道');
      expect(d.canApply, isFalse);
    });
  });

  group('ride', () {
    final x2 = Candidate('id', 'Think X2', cycling: true);

    Future<FakeLink> connected(MemoryStore store) async {
      d = Dashboard(radio, store, clock: () => now, wall: () => DateTime(2026, 12, 17, 19, 30))..start();
      addTearDown(d.dispose);
      radio.links[0].opened.complete();
      await pumpEventQueue();
      return radio.links[0];
    }

    void rideFor(FakeLink link, int ms, {double kph = 36, int w = 200, double? rpm}) {
      for (var t = 0; t < ms; t += 500) {
        now += 500;
        link.received!(
          Profile.indoorBike,
          Sample()
            ..speedKph = kph
            ..watts = w
            ..cadenceRpm = rpm,
        );
        d.tick();
      }
    }

    test('start, pause, resume, stop records the ride', () async {
      final store = MemoryStore(x2);
      final link = await connected(store);
      expect(d.rideState, RideState.idle);
      d.startRide();
      rideFor(link, 10000, rpm: 90);
      expect(d.rideTimeText, '0:10');
      expect(d.distanceText, '0.10');
      expect(d.cadenceText, '90');

      d.pauseRide();
      expect(d.rideState, RideState.paused);
      rideFor(link, 5000);
      expect(d.rideTimeText, '0:10');

      d.resumeRide();
      rideFor(link, 10000, rpm: 80);
      d.stopRide();
      expect(d.rideState, RideState.idle);
      expect(d.rideTimeText, '0:00');
      expect(store.current, isNull);
      final r = store.rides.single;
      expect(r.elapsedMs, 20000);
      expect(r.distanceM, closeTo(200, 1e-6));
      expect(r.avgSpeedKph, closeTo(36, 1e-6));
      expect(r.avgPower, closeTo(200, 1e-6));
      expect(r.maxPower, 200);
      expect(r.avgCadence, closeTo(85, 1e-6));
      expect(r.climbM, 0);
    });

    test('climb uses reported grade, else the applied target', () async {
      final store = MemoryStore(x2);
      final link = await connected(store);
      link.grade = GradeControl(
        (_) async {},
        firstWait: const Duration(milliseconds: 1),
        secondWait: const Duration(milliseconds: 1),
      );
      d.startRide();
      d.gradeInput.text = '5';
      await d.applyGrade();
      rideFor(link, 10000);
      expect(d.climbText, '5');

      d.gradeInput.text = '-3';
      await d.applyGrade();
      rideFor(link, 10000);
      expect(d.climbText, '5');

      link.received!(Profile.fecData, Sample()..gradePercent = 10);
      rideFor(link, 1000);
      d.stopRide();
      expect(store.rides.single.climbM, closeTo(100 * 0.05 / 1.00125 + 10 * 0.1 / 1.00499, 0.01));
    });

    test('rides shorter than a second are discarded', () async {
      final store = MemoryStore(x2);
      await connected(store);
      d.startRide();
      d.stopRide();
      expect(store.rides, isEmpty);
    });

    test('checkpoint survives a restart as a paused ride', () async {
      final store = MemoryStore(x2);
      final link = await connected(store);
      d.startRide();
      rideFor(link, 6000);
      expect(store.current, isNotNull);
      expect(store.current!.elapsedMs, greaterThanOrEqualTo(5000));
      d.checkpoint();

      final again = Dashboard(radio, store, clock: () => now)..start();
      addTearDown(again.dispose);
      expect(again.rideState, RideState.paused);
      expect(again.rideTimeText, '0:06');
      again.stopRide();
      expect(store.rides.single.elapsedMs, 6000);
    });

    test('no distance while the trainer is silent', () async {
      final store = MemoryStore(x2);
      final link = await connected(store);
      d.startRide();
      rideFor(link, 1000);
      now += 10000;
      d.tick();
      d.stopRide();
      expect(store.rides.single.distanceM, closeTo(10, 1e-6));
      expect(store.rides.single.elapsedMs, 11000);
    });

    test('cadence from CPS crank revolutions', () async {
      final link = await connected(MemoryStore(x2));
      Sample crank(int revs, int time) => Sample()
        ..watts = 150
        ..crankRevolutions = revs
        ..crankEventTime = time;
      link.received!(Profile.measurement, crank(10, 1024));
      expect(d.cadenceText, '—');
      now += 1000;
      link.received!(Profile.measurement, crank(11, 1024 + 683));
      expect(d.cadenceText, '90');
      now += 4000;
      link.received!(Profile.measurement, crank(11, 1024 + 683));
      expect(d.cadenceText, '0');
    });

    test('grade stepper goes negative', () async {
      await connected(MemoryStore(x2));
      d.toggleGrade();
      d.stepGrade(-50);
      expect(d.gradeInput.text, '-0.5');
      d.stepGrade(-50);
      d.stepGrade(-50);
      expect(d.gradeInput.text, '-1.5');
      d.gradeInput.text = '1';
      d.stepGrade(50);
      expect(d.gradeInput.text, '1.5');
    });

    test('history panel and deletion', () async {
      final store = MemoryStore(x2);
      store.rides = [RideRecord(start: DateTime(2026, 1, 1), elapsedMs: 60000)];
      await connected(store);
      d.toggleHistory();
      expect(d.historyOpen, isTrue);
      d.toggleGrade();
      expect(d.historyOpen, isFalse);
      d.deleteRide(d.rides.single);
      expect(store.rides, isEmpty);
    });
  });

  group('ride series', () {
    final x2 = Candidate('id', 'Think X2', cycling: true);

    test('samples 5 s means while riding, skips pauses, flushes the tail', () async {
      final store = MemoryStore(x2);
      d = Dashboard(radio, store, clock: () => now)..start();
      addTearDown(d.dispose);
      final link = radio.links[0];
      link.opened.complete();
      await pumpEventQueue();
      void ride(int ms, int w, double kph, double? rpm) {
        for (var t = 0; t < ms; t += 500) {
          now += 500;
          link.received!(
            Profile.indoorBike,
            Sample()
              ..watts = w
              ..speedKph = kph
              ..cadenceRpm = rpm,
          );
          d.tick();
        }
      }

      d.startRide();
      ride(5000, 100, 20, 80);
      ride(5000, 300, 30, 0);
      d.pauseRide();
      ride(20000, 999, 99, 99);
      d.resumeRide();
      ride(2000, 200, 25, 90);
      d.stopRide();
      final r = store.rides.single;
      expect(r.samples, 3);
      expect(r.power, [closeTo(100, 1e-6), closeTo(300, 1e-6), closeTo(200, 1e-6)]);
      expect(r.speed, [closeTo(20, 1e-6), closeTo(30, 1e-6), closeTo(25, 1e-6)]);
      expect(r.cadence, [closeTo(80, 1e-6), closeTo(0, 1e-6), closeTo(90, 1e-6)]);
    });

    test('silent gaps become empty samples', () async {
      final store = MemoryStore(x2);
      d = Dashboard(radio, store, clock: () => now)..start();
      addTearDown(d.dispose);
      d.startRide();
      for (var i = 0; i < 30; i++) {
        now += 500;
        d.tick();
      }
      d.stopRide();
      expect(store.rides.single.samples, 3);
      expect(store.rides.single.power, [null, null, null]);
    });

    test('json round trip and old records', () {
      final r = RideRecord(start: DateTime(2026, 12, 1), elapsedMs: 10000)
        ..addSample(212.4, 88.6, 31.27)
        ..addSample(null, null, 0);
      final back = RideRecord.fromJson(r.toJson())!;
      expect(back.power, [212, null]);
      expect(back.cadence, [89, null]);
      expect(back.speed, [closeTo(31.3, 1e-9), 0]);

      final old = RideRecord.fromJson({
        'start': 1,
        'elapsedMs': 1000,
        'power': [100, 'x'],
      })!;
      expect(old.power, [100, null]);
      expect(old.cadence, [null, null]);
      expect(old.speed, [null, null]);
      expect(RideRecord.fromJson({'start': 1})!.samples, 0);
    });

    test('detail opens from history and closes on delete, Esc or reopening', () async {
      final store = MemoryStore(x2);
      store.rides = [RideRecord(start: DateTime(2026, 1, 1), elapsedMs: 60000)];
      d = Dashboard(radio, store, clock: () => now)..start();
      addTearDown(d.dispose);
      d.toggleHistory();
      d.openRide(d.rides.single);
      expect(d.detail, same(d.rides.single));
      d.closePanels();
      expect(d.detail, isNull);
      expect(d.historyOpen, isTrue);
      d.openRide(d.rides.single);
      d.toggleHistory();
      d.toggleHistory();
      expect(d.detail, isNull);
      d.openRide(d.rides.single);
      d.deleteRide(d.rides.single);
      expect(d.detail, isNull);
    });
  });

  group('review fixes', () {
    final x2 = Candidate('id', 'Think X2', cycling: true);

    test('resume does not count paused time', () async {
      final store = MemoryStore(x2);
      d = Dashboard(radio, store, clock: () => now)..start();
      addTearDown(d.dispose);
      radio.links[0].opened.complete();
      await pumpEventQueue();
      d.startRide();
      now = 1000;
      d.tick();
      d.pauseRide();
      now = 1500;
      d.tick();
      now = 1900;
      d.resumeRide();
      now = 2900;
      d.tick();
      d.stopRide();
      expect(store.rides.single.elapsedMs, 2000);
    });

    test('applied grade and input survive a reconnect to the same trainer', () async {
      d = Dashboard(radio, MemoryStore(x2), clock: () => now)..start();
      addTearDown(d.dispose);
      final link = radio.links[0];
      link.grade = GradeControl(
        (_) async {},
        firstWait: const Duration(milliseconds: 1),
        secondWait: const Duration(milliseconds: 1),
      );
      link.opened.complete();
      await pumpEventQueue();
      d.gradeInput.text = '5';
      await d.applyGrade();
      link.lost!();
      expect(d.gradeInput.text, '5');
      now = 20000;
      d.tick();
      radio.links[1].opened.complete();
      await pumpEventQueue();
      d.startRide();
      for (var i = 0; i < 20; i++) {
        now += 500;
        radio.links[1].received!(Profile.indoorBike, Sample()..speedKph = 36);
        d.tick();
      }
      expect(d.climbText, '5');

      d.choose(Candidate('other', 'KICKR', cycling: true));
      expect(d.gradeInput.text, '0');
    });
  });
}
