import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:trainer_power/grade_control.dart';
import 'package:trainer_power/protocol.dart';

List<int> fec(List<int> page, {int type = 0x4e}) {
  final p = [0xa4, 9, type, 5, ...page, 0];
  for (var i = 0; i < 12; i++) {
    p[12] ^= p[i];
  }
  return p;
}

void main() {
  group('uuid', () {
    test('expands short ids and lowercases', () {
      expect(uuid('2A63'), '00002a63-0000-1000-8000-00805f9b34fb');
      expect(uuid('6E40FEC2-B5A3-F393-E0A9-E50E24DCCA9E'), Profile.fecData);
    });
  });

  group('cycling power measurement', () {
    test('reads signed watts', () {
      expect(Profile.decode(Profile.measurement, [0, 0, 0xfa, 0x00])!.watts, 250);
      expect(Profile.decode(Profile.measurement, [0, 0, 0xff, 0xff])!.watts, -1);
    });
    test('rejects short packets', () {
      expect(Profile.decode(Profile.measurement, [0, 0, 1]), isNull);
    });
  });

  group('indoor bike data', () {
    test('speed only', () {
      final s = Profile.decode('2AD2', [0, 0, 0xc4, 0x09])!;
      expect(s.speedKph, closeTo(25.0, 1e-9));
      expect(s.watts, isNull);
    });
    test('speed, cadence, distance, resistance, power', () {
      final flags = 4 | 16 | 32 | 64;
      final s = Profile.decode(Profile.indoorBike, [flags, 0, 0xe8, 0x03, 0x50, 0, 1, 2, 3, 0x05, 0x00, 0x2c, 0x01])!;
      expect(s.speedKph, closeTo(10.0, 1e-9));
      expect(s.resistanceLevel, 5);
      expect(s.watts, 300);
    });
    test('more-data flag skips speed', () {
      final s = Profile.decode(Profile.indoorBike, [1 | 64, 0, 0x64, 0x00])!;
      expect(s.speedKph, isNull);
      expect(s.watts, 100);
    });
    test('truncated power returns null', () {
      expect(Profile.decode(Profile.indoorBike, [64, 0, 0, 0, 1]), isNull);
    });
  });

  group('FE-C', () {
    test('page 16 speed in mm/s', () {
      final s = Profile.decode(Profile.fecData, fec([16, 25, 0, 0, 0x10, 0x27, 0, 0]))!;
      expect(s.speedKph, closeTo(36.0, 1e-9));
    });
    test('page 16 invalid speed', () {
      expect(Profile.decode(Profile.fecData, fec([16, 25, 0, 0, 0xff, 0xff, 0, 0]))!.speedKph, isNull);
    });
    test('page 17 incline and resistance', () {
      final s = Profile.decode(Profile.fecData, fec([17, 0xff, 0xff, 0xff, 0x38, 0xff, 40, 0]))!;
      expect(s.gradePercent, closeTo(-2.0, 1e-9));
      expect(s.resistanceLevel, 40);
    });
    test('page 17 out-of-range incline ignored', () {
      final s = Profile.decode(Profile.fecData, fec([17, 0, 0, 0, 0x11, 0x27, 0xff, 0]))!;
      expect(s.gradePercent, isNull);
      expect(s.resistanceLevel, isNull);
    });
    test('page 25 12-bit power', () {
      final s = Profile.decode(Profile.fecData, fec([25, 0, 0, 0, 0, 0xc8, 0xf0, 0]))!;
      expect(s.watts, 200);
    });
    test('page 25 invalid power', () {
      expect(Profile.decode(Profile.fecData, fec([25, 0, 0, 0, 0, 0xff, 0x0f, 0]))!.watts, isNull);
    });
    test('bad checksum or unknown page', () {
      final bad = fec([25, 0, 0, 0, 0, 0xc8, 0, 0])..[12] ^= 1;
      expect(Profile.decode(Profile.fecData, bad), isNull);
      expect(Profile.decode(Profile.fecData, fec([80, 0, 0, 0, 0, 0, 0, 0])), isNull);
    });
  });

  group('grade frames', () {
    test('track resistance encoding matches original', () {
      expect(Fec.trackResistance(0), [0xa4, 9, 0x4f, 5, 51, 255, 255, 255, 255, 0x20, 0x4e, 255, 0x45]);
      final p = Fec.trackResistance(200);
      expect(p[9] | (p[10] << 8), 20200);
      expect(Profile.validFec(p), isTrue);
      expect(() => Fec.trackResistance(20001), throwsRangeError);
    });
    test('request page', () {
      final p = Fec.requestPage(54);
      expect(p.sublist(4, 12), [70, 255, 255, 255, 255, 1, 54, 1]);
      expect(Profile.validFec(p), isTrue);
    });
    test('parse grade text', () {
      expect(Fec.parseGrade('2'), 200);
      expect(Fec.parseGrade(' -1.5 '), -150);
      expect(Fec.parseGrade('−0.25'), -25);
      expect(Fec.parseGrade('.5'), 50);
      expect(Fec.parseGrade('+200'), 20000);
      expect(Fec.parseGrade('200.01'), isNull);
      expect(Fec.parseGrade('1.234'), isNull);
      expect(Fec.parseGrade('abc'), isNull);
      expect(Fec.parseGrade(''), isNull);
      expect(Fec.parseGrade('.'), isNull);
    });
    test('format grade', () {
      expect(Fec.formatGrade(200), '2%');
      expect(Fec.formatGrade(-150), '-1.5%');
      expect(Fec.formatGrade(5), '0.05%');
    });
  });

  group('GradeControl', () {
    test('capabilities from page 54', () {
      final g = GradeControl((_) async {});
      expect(g.simulationSupported, isNull);
      g.observe(fec([54, 0xff, 0xff, 0xff, 0xff, 0, 0, 4]));
      expect(g.simulationSupported, isTrue);
      g.observe(fec([54, 0xff, 0xff, 0xff, 0xff, 0, 0, 3]));
      expect(g.simulationSupported, isFalse);
    });

    test('confirmed by matching page 71', () async {
      late GradeControl g;
      g = GradeControl((p) async {
        if (p[4] == 51) {
          scheduleMicrotask(() => g.observe(fec([71, 51, 7, 0, 0xff, p[9], p[10], 0])));
        }
      });
      expect(await g.apply(200), (accepted: true, message: '骑行台已确认 2%'));
    });

    test('ignores stale sequence and mismatched echo, then asks for status', () async {
      final sent = <int>[];
      late GradeControl g;
      g = GradeControl(
        (p) async {
          sent.add(p[4]);
          if (p[4] == 70) {
            scheduleMicrotask(() => g.observe(fec([71, 51, 4, 3, 0xff, 0, 0, 0])));
          }
        },
        firstWait: const Duration(milliseconds: 10),
        secondWait: const Duration(milliseconds: 50),
      );
      g.observe(fec([71, 51, 3, 0, 0xff, 0, 0, 0]));
      final result = g.apply(100);
      g.observe(fec([71, 51, 3, 0, 0xff, 0, 0, 0]));
      g.observe(fec([71, 51, 4, 0, 0xff, 1, 2, 0]));
      expect(await result, (accepted: false, message: '骑行台拒绝了这次设置'));
      expect(sent, [51, 70]);
    });

    test('no reply never resends the grade command', () async {
      final sent = <int>[];
      final g = GradeControl(
        (p) async => sent.add(p[4]),
        firstWait: const Duration(milliseconds: 10),
        secondWait: const Duration(milliseconds: 10),
      );
      expect((await g.apply(-50)).message, '已发送 -0.5%，设备未回报结果');
      expect(sent, [51, 70]);
    });

    test('rejects concurrent and unsupported', () async {
      final g = GradeControl(
        (_) async {},
        firstWait: const Duration(milliseconds: 10),
        secondWait: const Duration(milliseconds: 10),
      );
      final first = g.apply(0);
      expect(() => g.apply(0), throwsStateError);
      await first;
      g.observe(fec([54, 0xff, 0xff, 0xff, 0xff, 0, 0, 0]));
      expect(() => g.apply(0), throwsStateError);
    });

    test('handles only valid pages 54 and 71', () {
      expect(GradeControl.handles(fec([71, 0, 0, 0, 0, 0, 0, 0])), isTrue);
      expect(GradeControl.handles(fec([25, 0, 0, 0, 0, 0, 0, 0])), isFalse);
      expect(GradeControl.handles(Uint8List(5)), isFalse);
    });
  });

  group('cadence', () {
    test('FTMS instantaneous cadence in 0.5 rpm', () {
      final s = Profile.decode(Profile.indoorBike, [4 | 64, 0, 0xc4, 0x09, 0xb4, 0x00, 0xc8, 0x00])!;
      expect(s.speedKph, closeTo(25, 1e-9));
      expect(s.cadenceRpm, 90);
      expect(s.watts, 200);
    });
    test('FE-C page 25 cadence byte', () {
      expect(Profile.decode(Profile.fecData, fec([25, 0, 88, 0, 0, 0xc8, 0, 0]))!.cadenceRpm, 88);
      expect(Profile.decode(Profile.fecData, fec([25, 0, 0xff, 0, 0, 0xc8, 0, 0]))!.cadenceRpm, isNull);
    });
    test('CPS crank revolution data after optional fields', () {
      final s = Profile.decode(Profile.measurement, [
        1 | 4 | 16 | 32,
        0,
        0xc8,
        0,
        50,
        1,
        2,
        1,
        2,
        3,
        4,
        5,
        6,
        0x10,
        0x00,
        0x00,
        0x04,
      ])!;
      expect(s.watts, 200);
      expect(s.crankRevolutions, 16);
      expect(s.crankEventTime, 1024);
      expect(Profile.decode(Profile.measurement, [32, 0, 0xc8, 0, 1])!.crankRevolutions, isNull);
    });
    test('crank cadence handles wraparound and idle', () {
      final c = CrankCadence();
      expect(c.update(0xffff, 0xfc00, 0), isNull);
      expect(c.update(0, 0x0000, 1000), closeTo(60, 1e-9));
      expect(c.update(0, 0, 2000), isNull);
      expect(c.update(0, 0, 4001), 0);
    });
    test('grade accepts full-width minus', () {
      expect(Fec.parseGrade('－2'), -200);
      expect(Fec.parseGrade('-0.5'), -50);
    });
  });
}
