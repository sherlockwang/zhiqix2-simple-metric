import 'dart:async';
import 'dart:typed_data';

import 'protocol.dart';

typedef PacketWriter = Future<void> Function(Uint8List packet);

typedef GradeResult = ({bool accepted, String message});

class GradeControl {
  GradeControl(
    this._write, {
    this.firstWait = const Duration(milliseconds: 500),
    this.secondWait = const Duration(milliseconds: 2200),
  });

  final PacketWriter _write;
  final Duration firstWait, secondWait;
  int _capabilities = -1;
  Completer<int>? _reply;
  int _requestedGrade = 0, _lastSequence = -1, _previousSequence = 0;

  bool? get simulationSupported => _capabilities < 0 ? null : (_capabilities & 4) != 0;

  Future<void> queryCapabilities() => _write(Fec.requestPage(54));

  static bool handles(List<int> p) => p.length > 4 && (p[4] == 54 || p[4] == 71) && Profile.validFec(p);

  void observe(List<int> p) {
    if (p[4] == 54) {
      _capabilities = p[11];
      return;
    }
    if (p[4] != 71) return;
    final sequence = p[6], status = p[7];
    _lastSequence = sequence;
    final reply = _reply;
    if (reply == null || reply.isCompleted || p[5] != 51 || sequence == _previousSequence) return;
    if (status == 0 && (p[9] | (p[10] << 8)) != _requestedGrade) return;
    if (status >= 0 && status <= 3) reply.complete(status);
  }

  Future<GradeResult> apply(int hundredths) async {
    if (simulationSupported == false) throw StateError('设备上报不支持模拟坡度');
    if (_reply != null) throw StateError('上一条设置仍在发送');
    final packet = Fec.trackResistance(hundredths);
    final answer = Completer<int>();
    _requestedGrade = packet[9] | (packet[10] << 8);
    _previousSequence = _lastSequence;
    _reply = answer;
    try {
      await _write(packet);
      if (!await _within(answer, firstWait)) {
        try {
          await _write(Fec.requestPage(71));
        } catch (_) {}
        await _within(answer, secondWait);
      }
      final grade = Fec.formatGrade(hundredths);
      if (!answer.isCompleted) return (accepted: true, message: '已发送 $grade，设备未回报结果');
      return switch (await answer.future) {
        0 => (accepted: true, message: '骑行台已确认 $grade'),
        1 => (accepted: false, message: '骑行台报告设置失败'),
        2 => (accepted: false, message: '骑行台不支持这条坡度命令'),
        _ => (accepted: false, message: '骑行台拒绝了这次设置'),
      };
    } finally {
      _reply = null;
    }
  }

  static Future<bool> _within(Completer<int> c, Duration d) async {
    if (c.isCompleted) return true;
    return c.future.then((_) => true).timeout(d, onTimeout: () => false);
  }
}
