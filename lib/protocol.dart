import 'dart:typed_data';

class Sample {
  int? watts;
  double? speedKph;
  double? gradePercent;
  int? resistanceLevel;
  double? cadenceRpm;
  int? crankRevolutions;
  int? crankEventTime;
}

class CrankCadence {
  int? _revs, _time;
  int _lastEvent = -1;

  double? update(int revs, int time, int now) {
    final prevRevs = _revs, prevTime = _time;
    _revs = revs;
    _time = time;
    if (prevRevs == null || prevTime == null) {
      _lastEvent = now;
      return null;
    }
    final dRevs = (revs - prevRevs) & 0xffff;
    final dTime = (time - prevTime) & 0xffff;
    if (dRevs > 0 && dTime > 0) {
      _lastEvent = now;
      return dRevs * 60 * 1024 / dTime;
    }
    return now - _lastEvent > 3000 ? 0 : null;
  }

  void reset() {
    _revs = _time = null;
    _lastEvent = -1;
  }
}

String uuid(String id) {
  final s = id.toLowerCase();
  if (s.length == 4) return '0000$s-0000-1000-8000-00805f9b34fb';
  if (s.length == 8) return '$s-0000-1000-8000-00805f9b34fb';
  return s;
}

class Profile {
  static const cyclingPower = '00001818-0000-1000-8000-00805f9b34fb';
  static const fitnessMachine = '00001826-0000-1000-8000-00805f9b34fb';
  static const measurement = '00002a63-0000-1000-8000-00805f9b34fb';
  static const indoorBike = '00002ad2-0000-1000-8000-00805f9b34fb';
  static const fecService = '6e40fec1-b5a3-f393-e0a9-e50e24dcca9e';
  static const fecData = '6e40fec2-b5a3-f393-e0a9-e50e24dcca9e';
  static const fecWrite = '6e40fec3-b5a3-f393-e0a9-e50e24dcca9e';

  static const services = {cyclingPower, fitnessMachine, fecService};

  static int _u16(List<int> p, int o) => p[o] | (p[o + 1] << 8);
  static int _s16(List<int> p, int o) => _u16(p, o).toSigned(16);

  static Sample? decode(String characteristic, List<int> packet) {
    final id = uuid(characteristic);
    if (id == fecData) return _decodeFec(packet);
    if (packet.length < 2) return null;
    final sample = Sample();
    if (id == measurement) {
      if (packet.length < 4) return null;
      final flags = _u16(packet, 0);
      sample.watts = _s16(packet, 2);
      var offset = 4;
      if (flags & 1 != 0) offset += 1;
      if (flags & 4 != 0) offset += 2;
      if (flags & 16 != 0) offset += 6;
      if (flags & 32 != 0 && packet.length >= offset + 4) {
        sample.crankRevolutions = _u16(packet, offset);
        sample.crankEventTime = _u16(packet, offset + 2);
      }
      return sample;
    }
    if (id != indoorBike) return null;
    final flags = _u16(packet, 0);
    var offset = 2;
    if (flags & 1 == 0) {
      if (packet.length < offset + 2) return null;
      sample.speedKph = _u16(packet, offset) / 100.0;
      offset += 2;
    }
    if (flags & 2 != 0) offset += 2;
    if (flags & 4 != 0) {
      if (packet.length < offset + 2) return null;
      sample.cadenceRpm = _u16(packet, offset) / 2.0;
      offset += 2;
    }
    if (flags & 8 != 0) offset += 2;
    if (flags & 16 != 0) offset += 3;
    if (flags & 32 != 0) {
      if (packet.length < offset + 2) return null;
      sample.resistanceLevel = _s16(packet, offset);
      offset += 2;
    }
    if (flags & 64 != 0) {
      if (packet.length < offset + 2) return null;
      sample.watts = _s16(packet, offset);
    }
    return packet.length >= offset ? sample : null;
  }

  static bool validFec(List<int> p) {
    if (p.length != 13 || p[0] != 0xa4 || p[1] != 9 || (p[2] != 0x4e && p[2] != 0x4f)) {
      return false;
    }
    var checksum = 0;
    for (final b in p) {
      checksum ^= b;
    }
    return checksum == 0;
  }

  static Sample? _decodeFec(List<int> p) {
    if (!validFec(p)) return null;
    final sample = Sample();
    switch (p[4]) {
      case 16:
        final speed = _u16(p, 8);
        if (speed != 0xffff) sample.speedKph = speed * 0.0036;
      case 17:
        final incline = _s16(p, 8);
        if (incline >= -10000 && incline <= 10000) sample.gradePercent = incline / 100.0;
        if (p[10] != 0xff) sample.resistanceLevel = p[10];
      case 25:
        final power = _u16(p, 9) & 0xfff;
        if (power != 0xfff) sample.watts = power;
        if (p[6] != 0xff) sample.cadenceRpm = p[6].toDouble();
      default:
        return null;
    }
    return sample;
  }
}

class Fec {
  static Uint8List frame(List<int> page) {
    final p = Uint8List.fromList([0xa4, 9, 0x4f, 5, ...page, 0]);
    for (var i = 0; i < 12; i++) {
      p[12] ^= p[i];
    }
    return p;
  }

  static Uint8List requestPage(int page) => frame([70, 255, 255, 255, 255, 1, page, 1]);

  static Uint8List trackResistance(int hundredths) {
    if (hundredths < -20000 || hundredths > 20000) {
      throw RangeError.range(hundredths, -20000, 20000, 'hundredths');
    }
    final encoded = hundredths + 20000;
    return frame([51, 255, 255, 255, 255, encoded & 255, encoded >> 8, 255]);
  }

  static int? parseGrade(String text) {
    final m = RegExp(r'^\s*([+-]?)(\d*)(?:\.(\d{0,2}))?\s*$').firstMatch(text.replaceAll(RegExp('[−－﹣]'), '-'));
    if (m == null || (m[2]!.isEmpty && (m[3] ?? '').isEmpty)) return null;
    final whole = m[2]!.isEmpty ? 0 : int.parse(m[2]!);
    final frac = int.parse((m[3] ?? '').padRight(2, '0'));
    final value = (whole * 100 + frac) * (m[1] == '-' ? -1 : 1);
    return value >= -20000 && value <= 20000 ? value : null;
  }

  static String formatGrade(int hundredths) {
    final sign = hundredths < 0 ? '-' : '';
    final abs = hundredths.abs();
    final frac = abs % 100;
    if (frac == 0) return '$sign${abs ~/ 100}%';
    final f = frac % 10 == 0 ? '${frac ~/ 10}' : frac.toString().padLeft(2, '0');
    return '$sign${abs ~/ 100}.$f%';
  }
}
