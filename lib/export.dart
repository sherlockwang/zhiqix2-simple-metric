import 'ride.dart';

String _two(int v) => v.toString().padLeft(2, '0');

String _stamp(DateTime t) => '${t.year}${_two(t.month)}${_two(t.day)}-${_two(t.hour)}${_two(t.minute)}';

String _time(DateTime t) =>
    '${t.year}-${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

String _num(double? v, int digits) => v == null ? '' : v.toStringAsFixed(digits);

String _csv(List<List<String>> rows) => '\uFEFF${rows.map((r) => r.join(',')).join('\r\n')}\r\n';

String rideFileName(RideRecord r) => 'ride-${_stamp(r.start)}.csv';

String ridesFileName(DateTime now) => 'rides-${_stamp(now)}.csv';

String rideCsv(RideRecord r) {
  final rows = [
    ['时间(秒)', '时间', '功率(W)', '踏频(rpm)', '速度(km/h)'],
  ];
  for (var i = 0; i < r.samples; i++) {
    final at = i * RideRecord.sampleMs;
    rows.add([
      (at ~/ 1000).toString(),
      formatDuration(at),
      _num(r.power[i], 0),
      _num(r.cadence[i], 0),
      _num(r.speed[i], 1),
    ]);
  }
  return _csv(rows);
}

String ridesCsv(List<RideRecord> rides) {
  final rows = [
    ['开始时间', '结束时间', '时长(秒)', '距离(km)', '平均速度(km/h)', '平均功率(W)', '最高功率(W)', '平均踏频(rpm)', '爬升(m)', '做功(kJ)'],
  ];
  for (final r in rides) {
    rows.add([
      _time(r.start),
      _time(r.end),
      (r.elapsedMs ~/ 1000).toString(),
      _num(r.distanceM / 1000, 2),
      _num(r.avgSpeedKph, 1),
      _num(r.avgPower, 0),
      r.maxPower.toString(),
      _num(r.avgCadence, 0),
      _num(r.climbM, 0),
      _num(r.energyJ / 1000, 0),
    ]);
  }
  return _csv(rows);
}
