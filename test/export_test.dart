import 'package:flutter_test/flutter_test.dart';
import 'package:trainer_power/export.dart';
import 'package:trainer_power/ride.dart';

void main() {
  final ride =
      RideRecord(
          start: DateTime(2026, 12, 20, 19, 5, 9),
          end: DateTime(2026, 12, 20, 19, 6, 0),
          elapsedMs: 12000,
          distanceM: 100,
          climbM: 2.4,
          energyJ: 2400,
          maxPower: 250,
          cadenceSum: 85 * 12000,
          cadenceMs: 12000,
        )
        ..addSample(212.4, 88.6, 31.27)
        ..addSample(null, null, 0)
        ..addSample(180, 80, 30);

  test('ride csv has one row per 5 s sample, blanks for gaps', () {
    final csv = rideCsv(ride);
    expect(csv.startsWith('\uFEFF'), isTrue);
    expect(csv.substring(1).split('\r\n'), [
      '时间(秒),时间,功率(W),踏频(rpm),速度(km/h)',
      '0,0:00,212,89,31.3',
      '5,0:05,,,0.0',
      '10,0:10,180,80,30.0',
      '',
    ]);
    expect(rideFileName(ride), 'ride-20261220-1905.csv');
  });

  test('rides csv summarises every ride', () {
    final lines = ridesCsv([ride, RideRecord(start: DateTime(2026, 1, 2, 3, 4))]).substring(1).split('\r\n');
    expect(lines, hasLength(4));
    expect(lines[0], startsWith('开始时间,结束时间,时长(秒),距离(km)'));
    expect(lines[1], '2026-12-20 19:05:09,2026-12-20 19:06:00,12,0.10,30.0,200,250,85,2,2');
    expect(lines[2], '2026-01-02 03:04:00,2026-01-02 03:04:00,0,0.00,0.0,0,0,,0,0');
    expect(ridesFileName(DateTime(2026, 12, 21, 9, 30)), 'rides-20261221-0930.csv');
  });
}
