import 'dart:math' as math;

enum RideState { idle, riding, paused }

class RideRecord {
  RideRecord({
    required this.start,
    DateTime? end,
    this.elapsedMs = 0,
    this.distanceM = 0,
    this.climbM = 0,
    this.energyJ = 0,
    this.maxPower = 0,
    this.cadenceSum = 0,
    this.cadenceMs = 0,
    List<double?>? power,
    List<double?>? cadence,
    List<double?>? speed,
  }) : end = end ?? start,
       power = power ?? [],
       cadence = cadence ?? [],
       speed = speed ?? [];

  static const sampleMs = 5000;

  final DateTime start;
  DateTime end;
  int elapsedMs;
  double distanceM, climbM, energyJ;
  int maxPower;
  double cadenceSum;
  int cadenceMs;
  final List<double?> power, cadence, speed;

  int get samples => power.length;

  void addSample(double? watts, double? rpm, double? kph) {
    power.add(watts);
    cadence.add(rpm);
    speed.add(kph);
  }

  double get avgSpeedKph => elapsedMs <= 0 ? 0 : distanceM / elapsedMs * 3600;
  double get avgPower => elapsedMs <= 0 ? 0 : energyJ * 1000 / elapsedMs;
  double? get avgCadence => cadenceMs <= 0 ? null : cadenceSum / cadenceMs;

  Map<String, Object?> toJson() => {
    'start': start.millisecondsSinceEpoch,
    'end': end.millisecondsSinceEpoch,
    'elapsedMs': elapsedMs,
    'distanceM': distanceM,
    'climbM': climbM,
    'energyJ': energyJ,
    'maxPower': maxPower,
    'cadenceSum': cadenceSum,
    'cadenceMs': cadenceMs,
    'power': _encode(power, 1),
    'cadence': _encode(cadence, 1),
    'speed': _encode(speed, 10),
  };

  static List<int?> _encode(List<double?> values, int scale) => [
    for (final v in values) v == null ? null : (v * scale).round(),
  ];

  static List<double?> _decode(Object? json, int scale) =>
      json is List ? [for (final v in json) v is num ? v / scale : null] : [];

  static RideRecord? fromJson(Object? json) {
    if (json is! Map) return null;
    num n(String k) => (json[k] as num?) ?? 0;
    final start = json['start'];
    if (start is! int) return null;
    final power = _decode(json['power'], 1), cadence = _decode(json['cadence'], 1), speed = _decode(json['speed'], 10);
    final length = math.max(power.length, math.max(cadence.length, speed.length));
    for (final list in [power, cadence, speed]) {
      list.addAll(List.filled(length - list.length, null));
    }
    return RideRecord(
      start: DateTime.fromMillisecondsSinceEpoch(start),
      end: DateTime.fromMillisecondsSinceEpoch(n('end').toInt() == 0 ? start : n('end').toInt()),
      elapsedMs: n('elapsedMs').toInt(),
      distanceM: n('distanceM').toDouble(),
      climbM: n('climbM').toDouble(),
      energyJ: n('energyJ').toDouble(),
      maxPower: n('maxPower').toInt(),
      cadenceSum: n('cadenceSum').toDouble(),
      cadenceMs: n('cadenceMs').toInt(),
      power: power,
      cadence: cadence,
      speed: speed,
    );
  }
}

class Ride {
  Ride(this.record, this.state);

  factory Ride.start(DateTime wall) => Ride(RideRecord(start: wall), RideState.riding);

  final RideRecord record;
  RideState state;
  int? _last;
  final _power = _Mean(), _cadence = _Mean(), _speed = _Mean();

  static const maxStepMs = 2000;

  void advance(int now, DateTime wall, {double? power, double? speedKph, double? cadence, double? gradePercent}) {
    final last = _last;
    _last = now;
    if (state != RideState.riding || last == null) return;
    final elapsed = now - last;
    if (elapsed <= 0) return;
    record.elapsedMs += elapsed;
    final dt = math.min(elapsed, maxStepMs);
    record.end = wall;
    if (speedKph != null && speedKph > 0) {
      final d = speedKph / 3.6 * dt / 1000;
      record.distanceM += d;
      if (gradePercent != null && gradePercent > 0) {
        final g = gradePercent / 100;
        record.climbM += d * g / math.sqrt(1 + g * g);
      }
    }
    if (power != null && power > 0) {
      record.energyJ += power * dt / 1000;
      if (power > record.maxPower) record.maxPower = power.round();
    }
    if (cadence != null && cadence > 0) {
      record.cadenceSum += cadence * dt;
      record.cadenceMs += dt;
    }
    _power.add(power, dt);
    _cadence.add(cadence, dt);
    _speed.add(speedKph, dt);
    while (record.elapsedMs >= (record.samples + 1) * RideRecord.sampleMs) {
      _flush();
    }
  }

  void finish() {
    if (_power.ms > 0 || _cadence.ms > 0 || _speed.ms > 0) _flush();
  }

  void _flush() => record.addSample(_power.take(), _cadence.take(), _speed.take());

  void pause() => state = RideState.paused;

  void resume() => state = RideState.riding;
}

class _Mean {
  double _sum = 0;
  int ms = 0;

  void add(double? value, int dt) {
    if (value == null) return;
    _sum += value * dt;
    ms += dt;
  }

  double? take() {
    final mean = ms > 0 ? _sum / ms : null;
    _sum = 0;
    ms = 0;
    return mean;
  }
}

String formatDuration(int ms) {
  final s = ms ~/ 1000;
  final h = s ~/ 3600, m = s % 3600 ~/ 60, sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '$m:${two(sec)}';
}
