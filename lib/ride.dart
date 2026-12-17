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
  }) : end = end ?? start;

  final DateTime start;
  DateTime end;
  int elapsedMs;
  double distanceM, climbM, energyJ;
  int maxPower;
  double cadenceSum;
  int cadenceMs;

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
  };

  static RideRecord? fromJson(Object? json) {
    if (json is! Map) return null;
    num n(String k) => (json[k] as num?) ?? 0;
    final start = json['start'];
    if (start is! int) return null;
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
    );
  }
}

class Ride {
  Ride(this.record, this.state);

  factory Ride.start(DateTime wall) => Ride(RideRecord(start: wall), RideState.riding);

  final RideRecord record;
  RideState state;
  int? _last;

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
  }

  void pause() => state = RideState.paused;

  void resume() => state = RideState.riding;
}

String formatDuration(int ms) {
  final s = ms ~/ 1000;
  final h = s ~/ 3600, m = s % 3600 ~/ 60, sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '$m:${two(sec)}';
}
