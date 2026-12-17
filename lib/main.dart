import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import 'dashboard.dart';
import 'ride.dart';
import 'trainer.dart';

const _windowWidth = 264.0;
final _desktop = Platform.isWindows || Platform.isMacOS;

class _PrefsStore implements Store {
  _PrefsStore(this._prefs);
  final SharedPreferences _prefs;

  @override
  Candidate? loadDevice() {
    final id = _prefs.getString('device.id');
    if (id == null || id.isEmpty) return null;
    return Candidate(id, _prefs.getString('device.name'), cycling: true);
  }

  @override
  void saveDevice(Candidate c) {
    _prefs.setString('device.id', c.id);
    _prefs.setString('device.name', c.name ?? '');
  }

  Object? _json(String key) {
    final raw = _prefs.getString(key);
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  @override
  List<RideRecord> loadRides() {
    final list = _json('rides');
    if (list is! List) return [];
    return list.map(RideRecord.fromJson).whereType<RideRecord>().toList();
  }

  @override
  void saveRides(List<RideRecord> rides) => _prefs.setString('rides', jsonEncode([for (final r in rides) r.toJson()]));

  @override
  RideRecord? loadCurrent() => RideRecord.fromJson(_json('ride.current'));

  @override
  void saveCurrent(RideRecord? ride) {
    if (ride == null) {
      _prefs.remove('ride.current');
    } else {
      _prefs.setString('ride.current', jsonEncode(ride.toJson()));
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  if (_desktop) {
    _setUpWindow();
  } else {
    WakelockPlus.enable();
  }
  final dashboard = Dashboard(BleRadio(), _PrefsStore(prefs))..start();
  AppLifecycleListener(onHide: dashboard.checkpoint, onPause: dashboard.checkpoint, onDetach: dashboard.checkpoint);
  runApp(TrainerApp(dashboard, onHeight: _desktop ? _fitWindow : null));
}

void _setUpWindow() {
  final window = WindowManager.instance.getCurrent();
  if (window == null) return;
  window.title = '骑行功率';
  window.setFrameless(true);
  window.isResizable = false;
  window.isMaximizable = false;
  window.isAlwaysOnTop = true;
  if (Platform.isMacOS) {
    window.hasShadow = false;
    window.backgroundColor = const Color(0x00000000).toNative();
  } else {
    window.backgroundColor = _C.surface.toNative();
    window.setCornerPreference(native.WindowCornerPreference.round);
  }
  window.setSize(const Size(_windowWidth, 196).toNative(), false);
  final area = native.DisplayManager.instance.getPrimary()?.workArea.toRect();
  if (area != null) {
    window.position = Offset((area.right - _windowWidth - 28).clamp(area.left, area.right), area.top + 32).toNative();
  }
  window.show();
}

void _fitWindow(double height) {
  final window = WindowManager.instance.getCurrent();
  if (window == null) return;
  final current = window.size.toSize();
  if ((current.height - height).abs() < 0.5 && (current.width - _windowWidth).abs() < 0.5) return;
  window.setSize(Size(_windowWidth, height).toNative(), false);
  final pos = window.position.toOffset();
  final area = _areaAt(pos);
  if (area != null && pos.dy + height > area.bottom) {
    window.position = Offset(pos.dx, (area.bottom - height - 4).clamp(area.top, area.bottom)).toNative();
  }
}

Rect? _areaAt(Offset point) {
  final manager = native.DisplayManager.instance;
  for (final d in manager.getAll()) {
    final bounds = d.position.toOffset() & d.size.toSize();
    if (bounds.contains(point)) return d.workArea.toRect();
  }
  return manager.getPrimary()?.workArea.toRect();
}

class _C {
  static const surface = Color(0xFF191F1D);
  static const border = Color(0xFF465046);
  static const divider = Color(0xFF354038);
  static const text = Color(0xFFF2F4EB);
  static const title = Color(0xFFE0E5DC);
  static const muted = Color(0xFFB7C0B7);
  static const accent = Color(0xFFC8F682);
  static const hover = Color(0xFF354238);
  static const icon = Color(0xFFA3AEA6);
  static const live = Color(0xFFC8F682);
  static const waiting = Color(0xFFE0BD75);
  static const inactive = Color(0xFF919F94);
}

class TrainerApp extends StatelessWidget {
  const TrainerApp(this.dashboard, {super.key, this.onHeight});
  final Dashboard dashboard;
  final void Function(double)? onHeight;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '骑行功率',
      debugShowCheckedModeBanner: false,
      color: _C.surface,
      theme: ThemeData(
        brightness: Brightness.dark,
        fontFamilyFallback: const ['Microsoft YaHei UI', 'PingFang SC', 'Noto Sans CJK SC'],
        tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 500)),
      ),
      home: _Shell(dashboard, onHeight),
    );
  }
}

class _Shell extends StatelessWidget {
  const _Shell(this.dashboard, this.onHeight);
  final Dashboard dashboard;
  final void Function(double)? onHeight;

  @override
  Widget build(BuildContext context) {
    final card = Material(
      type: MaterialType.transparency,
      child: ListenableBuilder(listenable: dashboard, builder: (context, _) => _Card(dashboard)),
    );
    final onHeight = this.onHeight;
    if (onHeight != null) {
      return ColoredBox(
        color: Platform.isMacOS ? const Color(0x00000000) : _C.surface,
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: 0,
          maxHeight: double.infinity,
          child: _SizeReporter(onHeight: onHeight, child: card),
        ),
      );
    }
    return ColoredBox(
      color: const Color(0xFF0E1211),
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: FittedBox(
                fit: BoxFit.contain,
                child: SizedBox(width: _windowWidth, child: card),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SizeReporter extends StatelessWidget {
  const _SizeReporter({required this.onHeight, required this.child});
  final void Function(double) onHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _report(context);
        return true;
      },
      child: SizeChangedLayoutNotifier(
        child: _Initial(onBuilt: () => _report(context), child: child),
      ),
    );
  }

  void _report(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final size = context.size;
      if (size != null && size.height > 0) onHeight(size.height);
    });
  }
}

class _Initial extends StatefulWidget {
  const _Initial({required this.onBuilt, required this.child});
  final VoidCallback onBuilt;
  final Widget child;
  @override
  State<_Initial> createState() => _InitialState();
}

class _InitialState extends State<_Initial> {
  @override
  void initState() {
    super.initState();
    widget.onBuilt();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _Card extends StatefulWidget {
  const _Card(this.d);
  final Dashboard d;
  @override
  State<_Card> createState() => _CardState();
}

class _CardState extends State<_Card> {
  final _gradeFocus = FocusNode();
  final _listFocus = FocusNode();

  Dashboard get d => widget.d;

  @override
  void dispose() {
    _gradeFocus.dispose();
    _listFocus.dispose();
    super.dispose();
  }

  void _toggleGrade() {
    d.toggleGrade();
    if (d.gradeOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _gradeFocus.requestFocus();
        d.gradeInput.selection = TextSelection(baseOffset: 0, extentOffset: d.gradeInput.text.length);
      });
    }
  }

  void _togglePicker() {
    d.togglePicker();
    if (d.picking) WidgetsBinding.instance.addPostFrameCallback((_) => _listFocus.requestFocus());
  }

  @override
  Widget build(BuildContext context) {
    final radius = Platform.isWindows ? 0.0 : 13.0;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): d.closePanels},
      child: Focus(
        autofocus: true,
        child: DefaultTextStyle.merge(
          style: const TextStyle(color: _C.text, fontSize: 12),
          child: Container(
            decoration: BoxDecoration(
              color: _C.surface,
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: _C.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _drag(_header()),
                _drag(_readout()),
                _drag(_metrics()),
                _rideBar(),
                if (d.gradeOpen) _gradePanel(),
                const _Line(margin: EdgeInsets.symmetric(horizontal: 13)),
                _deviceButton(),
                if (d.picking) _picker(),
                if (d.historyOpen) _history(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _drag(Widget child) => _desktop ? DragToMoveArea(child: child) : child;

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(13, 3, 7, 0),
      child: SizedBox(
        height: 40,
        child: Row(
          children: [
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(color: _C.accent, borderRadius: BorderRadius.circular(6)),
              alignment: Alignment.center,
              child: const CustomPaint(size: Size(11, 14), painter: _BoltPainter()),
            ),
            const SizedBox(width: 8),
            const Text(
              '骑行功率',
              style: TextStyle(color: _C.title, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            Tooltip(
              message: '设置骑行台的模拟坡度',
              child: _Tap(
                onTap: _toggleGrade,
                color: const Color(0xFF293529),
                height: 26,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: const Text('调坡度', style: TextStyle(color: Color(0xFFD7EAC5), fontSize: 12)),
              ),
            ),
            const SizedBox(width: 4),
            Tooltip(
              message: '查看历次骑行',
              child: _Tap(
                onTap: d.toggleHistory,
                color: const Color(0xFF293529),
                height: 26,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: const Text('记录', style: TextStyle(color: Color(0xFFD7EAC5), fontSize: 12)),
              ),
            ),
            if (_desktop) ...[
              const SizedBox(width: 4),
              Tooltip(
                message: '关闭小窗',
                child: _Tap(
                  onTap: () {
                    d.checkpoint();
                    WindowManager.instance.getCurrent()?.close();
                  },
                  width: 29,
                  height: 27,
                  child: const CustomPaint(size: Size(8, 8), painter: _CrossPainter()),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _readout() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(17, 0, 12, 2),
      child: SizedBox(
        height: 77,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 194),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.bottomLeft,
                child: Text(d.powerText, style: _numbers(70, FontWeight.w600, const Color(0xFFF4F7EF), height: 1.1)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 7, bottom: 13),
              child: Text('W', style: _numbers(21, FontWeight.w500, _C.accent)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metrics() {
    final paused = d.rideState == RideState.paused;
    return Padding(
      padding: const EdgeInsets.fromLTRB(17, 0, 15, 4),
      child: Column(
        children: [
          _metricRow([
            Tooltip(message: '骑行台上报的实时速度', child: _metric('速度', d.speedText, 'km/h')),
            Tooltip(message: '骑行台上报的实时踏频', child: _metric('踏频', d.cadenceText, 'rpm')),
            Tooltip(message: d.loadHint, child: _metric(d.loadLabel, d.loadText, d.loadUnit)),
          ]),
          const SizedBox(height: 6),
          _metricRow([
            Tooltip(
              message: '本次骑行时长，暂停期间不计时',
              child: _metric(paused ? '时间 · 暂停' : '时间', d.rideTimeText, '', labelColor: paused ? _C.waiting : null),
            ),
            Tooltip(message: '按速度累计的距离', child: _metric('距离', d.distanceText, 'km')),
            Tooltip(message: '按距离和坡度累计的上坡高度，下坡不计', child: _metric('爬升', d.climbText, 'm')),
          ]),
        ],
      ),
    );
  }

  Widget _metricRow(List<Widget> cells) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < cells.length; i++) ...[
            if (i > 0) Container(width: 1, margin: const EdgeInsets.symmetric(vertical: 4), color: _C.divider),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(left: i == 0 ? 0 : 9),
                child: cells[i],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _metric(String label, String value, String unit, {Color? labelColor}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, maxLines: 1, style: TextStyle(color: labelColor ?? _C.muted, fontSize: 11)),
        SizedBox(
          height: 27,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.bottomLeft,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(value, style: _numbers(21, FontWeight.w400, _C.text)),
                if (unit.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 3, bottom: 3),
                    child: Text(unit, style: _numbers(11, FontWeight.w400, _C.muted)),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  bool _confirmStop = false;

  void _stop() {
    if (_confirmStop) {
      setState(() => _confirmStop = false);
      d.stopRide();
      return;
    }
    setState(() => _confirmStop = true);
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted && _confirmStop) setState(() => _confirmStop = false);
    });
  }

  Widget _rideBar() {
    Widget button(String text, VoidCallback onTap, {bool stop = false, bool primary = false}) => _Tap(
      onTap: onTap,
      color: stop
          ? const Color(0xFF4A302C)
          : primary
          ? const Color(0xFF3F5A33)
          : const Color(0xFF293529),
      height: 30,
      child: Text(
        text,
        style: TextStyle(color: stop ? const Color(0xFFF2CDC6) : const Color(0xFFD6F1BC), fontSize: 13),
      ),
    );
    final row = switch (d.rideState) {
      RideState.idle => [Expanded(child: button('开始骑行', d.startRide, primary: true))],
      RideState.riding => [
        Expanded(child: button('暂停', d.pauseRide)),
        const SizedBox(width: 6),
        Expanded(child: button(_confirmStop ? '确认结束' : '结束', _stop, stop: true)),
      ],
      RideState.paused => [
        Expanded(child: button('继续', d.resumeRide, primary: true)),
        const SizedBox(width: 6),
        Expanded(child: button(_confirmStop ? '确认结束' : '结束', _stop, stop: true)),
      ],
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(9, 2, 9, 9),
      child: Row(children: row),
    );
  }

  Widget _gradePanel() {
    return Container(
      margin: const EdgeInsets.fromLTRB(9, 0, 9, 7),
      padding: const EdgeInsets.fromLTRB(9, 8, 9, 8),
      decoration: BoxDecoration(color: const Color(0xFF202A22), borderRadius: BorderRadius.circular(6)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(child: Text('坡度', style: TextStyle(fontSize: 13))),
              _Tap(
                onTap: d.gradeBusy ? null : () => d.stepGrade(-50),
                color: const Color(0xFF293529),
                width: 26,
                height: 28,
                padding: EdgeInsets.zero,
                child: const Text('−', style: TextStyle(fontSize: 16, color: Color(0xFFD7EAC5))),
              ),
              const SizedBox(width: 4),
              SizedBox(
                width: 52,
                height: 28,
                child: TextField(
                  controller: d.gradeInput,
                  focusNode: _gradeFocus,
                  enabled: !d.gradeBusy,
                  maxLength: 8,
                  textAlign: TextAlign.center,
                  textAlignVertical: TextAlignVertical.center,
                  keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                  cursorColor: _C.text,
                  style: const TextStyle(fontSize: 15, color: _C.text),
                  onSubmitted: (_) {
                    if (d.canApply) d.applyGrade();
                    _gradeFocus.requestFocus();
                  },
                  decoration: const InputDecoration(
                    counterText: '',
                    isDense: true,
                    filled: true,
                    fillColor: Color(0xFF18201A),
                    contentPadding: EdgeInsets.symmetric(horizontal: 3, vertical: 6),
                    enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFF687663))),
                    focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: _C.accent)),
                    disabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFF3A4339))),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              _Tap(
                onTap: d.gradeBusy ? null : () => d.stepGrade(50),
                color: const Color(0xFF293529),
                width: 26,
                height: 28,
                padding: EdgeInsets.zero,
                child: const Text('+', style: TextStyle(fontSize: 16, color: Color(0xFFD7EAC5))),
              ),
              const SizedBox(
                width: 18,
                child: Center(
                  child: Text('%', style: TextStyle(color: Color(0xFFBBC5B9))),
                ),
              ),
              _Tap(
                onTap: d.canApply ? d.applyGrade : null,
                color: const Color(0xFF34482F),
                width: 44,
                height: 28,
                child: const Text('应用', style: TextStyle(color: Color(0xFFD6F1BC))),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 7),
            child: Text(d.gradeHint, style: const TextStyle(color: Color(0xFFC5D3C1), fontSize: 11)),
          ),
        ],
      ),
    );
  }

  Widget _deviceButton() {
    final dot = switch (d.tone) {
      Tone.live => _C.live,
      Tone.waiting => _C.waiting,
      Tone.inactive => _C.inactive,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      child: Tooltip(
        message: '${d.status}\n点击选择或重新连接设备',
        child: _Tap(
          onTap: _togglePicker,
          height: 29,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          alignment: Alignment.centerLeft,
          child: Row(
            children: [
              SizedBox(
                width: 15,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                  ),
                ),
              ),
              Expanded(child: Text(d.status, maxLines: 1, overflow: TextOverflow.ellipsis)),
              const CustomPaint(size: Size(8, 4), painter: _ChevronPainter()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _picker() {
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: _C.divider)),
      ),
      padding: const EdgeInsets.fromLTRB(13, 8, 13, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('选择骑行台', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              ),
              _Tap(
                onTap: d.rescan,
                padding: const EdgeInsets.all(5),
                child: const Text('重新扫描', style: TextStyle(color: _C.accent, fontSize: 12)),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 3, bottom: 7),
            child: Text(d.scanHint, style: const TextStyle(color: _C.muted, fontSize: 11)),
          ),
          Focus(
            focusNode: _listFocus,
            onKeyEvent: _listKey,
            child: Container(
              height: 96,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: const Color(0xFF141A17),
                border: Border.all(color: const Color(0xFF384139)),
              ),
              child: ListView(
                children: [
                  for (final c in d.devices)
                    _Tap(
                      onTap: () => d.select(c),
                      onDoubleTap: () => d.choose(c),
                      color: identical(c, d.selected) ? const Color(0xFF405138) : null,
                      hoverColor: const Color(0xFF2A342C),
                      radius: 4,
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                      alignment: Alignment.centerLeft,
                      child: Text(c.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: GestureDetector(
              onTap: () => d.setShowAll(!d.showAll),
              behavior: HitTestBehavior.opaque,
              child: Row(
                children: [
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: Checkbox(
                      value: d.showAll,
                      onChanged: (v) => d.setShowAll(v ?? false),
                      side: const BorderSide(color: Color(0xFF687663)),
                      activeColor: _C.accent,
                      checkColor: _C.surface,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  const SizedBox(width: 6),
                  const Text('显示其他蓝牙设备', style: TextStyle(color: Color(0xFFC7CDC6), fontSize: 12)),
                ],
              ),
            ),
          ),
          _Tap(
            onTap: d.selected != null ? () => d.choose() : null,
            color: const Color(0xFF34482F),
            height: 30,
            child: const Text('连接设备', style: TextStyle(color: Color(0xFFD6F1BC))),
          ),
        ],
      ),
    );
  }

  Widget _history() {
    final rides = d.rides;
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: _C.divider)),
      ),
      padding: const EdgeInsets.fromLTRB(13, 8, 13, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('骑行记录', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              ),
              Text('${rides.length} 次', style: const TextStyle(color: _C.muted, fontSize: 11)),
            ],
          ),
          const SizedBox(height: 7),
          if (rides.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('还没有骑行记录，点「开始骑行」开始一次', style: TextStyle(color: _C.muted, fontSize: 11)),
            )
          else
            Container(
              constraints: const BoxConstraints(maxHeight: 210),
              decoration: BoxDecoration(
                color: const Color(0xFF141A17),
                border: Border.all(color: const Color(0xFF384139)),
              ),
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 2),
                itemCount: rides.length,
                separatorBuilder: (_, _) => const _Line(margin: EdgeInsets.symmetric(horizontal: 7)),
                itemBuilder: (_, i) => _rideItem(rides[i]),
              ),
            ),
        ],
      ),
    );
  }

  RideRecord? _confirmDelete;

  Widget _rideItem(RideRecord r) {
    String two(int v) => v.toString().padLeft(2, '0');
    final t = r.start;
    final cadence = r.avgCadence;
    final confirming = identical(_confirmDelete, r);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${t.month}月${t.day}日 ${two(t.hour)}:${two(t.minute)}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text(formatDuration(r.elapsedMs), style: _numbers(12, FontWeight.w500, _C.accent)),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${(r.distanceM / 1000).toStringAsFixed(2)} km · ${r.avgSpeedKph.toStringAsFixed(1)} km/h · ↑${r.climbM.toStringAsFixed(0)} m',
                  style: const TextStyle(color: Color(0xFFC7CDC6), fontSize: 11),
                ),
                Text(
                  '平均 ${r.avgPower.toStringAsFixed(0)} W · 最高 ${r.maxPower} W'
                  '${cadence == null ? '' : ' · ${cadence.toStringAsFixed(0)} rpm'}',
                  style: const TextStyle(color: _C.muted, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: confirming ? '再点一次删除' : '删除这条记录',
            child: _Tap(
              onTap: () => setState(() {
                if (confirming) {
                  _confirmDelete = null;
                  d.deleteRide(r);
                } else {
                  _confirmDelete = r;
                }
              }),
              color: confirming ? const Color(0xFF4A302C) : null,
              height: 26,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: confirming
                  ? const Text('删除', style: TextStyle(color: Color(0xFFF2CDC6), fontSize: 11))
                  : const CustomPaint(size: Size(8, 8), painter: _CrossPainter()),
            ),
          ),
        ],
      ),
    );
  }

  KeyEventResult _listKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final list = d.devices;
    final i = d.selected == null ? -1 : list.indexOf(d.selected!);
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      d.choose();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown && i + 1 < list.length) {
      d.select(list[i + 1]);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp && i > 0) {
      d.select(list[i - 1]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
}

TextStyle _numbers(double size, FontWeight weight, Color color, {double? height}) => TextStyle(
  fontFamily: Platform.isWindows ? 'Bahnschrift' : null,
  fontSize: size,
  fontWeight: weight,
  color: color,
  height: height,
  fontFeatures: const [FontFeature.tabularFigures()],
);

class _Line extends StatelessWidget {
  const _Line({this.margin = EdgeInsets.zero});
  final EdgeInsets margin;
  @override
  Widget build(BuildContext context) => Container(height: 1, margin: margin, color: _C.divider);
}

class _Tap extends StatefulWidget {
  const _Tap({
    required this.child,
    this.onTap,
    this.onDoubleTap,
    this.color,
    this.hoverColor = _C.hover,
    this.width,
    this.height,
    this.padding = const EdgeInsets.all(5),
    this.radius = 5,
    this.alignment = Alignment.center,
  });
  final Widget child;
  final VoidCallback? onTap, onDoubleTap;
  final Color? color, hoverColor;
  final double? width, height;
  final EdgeInsets padding;
  final double radius;
  final Alignment alignment;

  @override
  State<_Tap> createState() => _TapState();
}

class _TapState extends State<_Tap> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        onDoubleTap: widget.onDoubleTap,
        behavior: HitTestBehavior.opaque,
        child: Opacity(
          opacity: enabled ? 1 : 0.4,
          child: Container(
            width: widget.width,
            height: widget.height,
            padding: widget.padding,
            alignment: widget.alignment,
            decoration: BoxDecoration(
              color: _hover && enabled && widget.color == null
                  ? widget.hoverColor
                  : widget.color ?? const Color(0x00000000),
              borderRadius: BorderRadius.circular(widget.radius),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _BoltPainter extends CustomPainter {
  const _BoltPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(7, 0)
      ..lineTo(1, 8)
      ..lineTo(5, 8)
      ..lineTo(4, 14)
      ..lineTo(11, 5)
      ..lineTo(7, 5)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xFF23311E));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _CrossPainter extends CustomPainter {
  const _CrossPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = _C.icon
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset.zero, const Offset(8, 8), p);
    canvas.drawLine(const Offset(8, 0), const Offset(0, 8), p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _ChevronPainter extends CustomPainter {
  const _ChevronPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = _C.icon
      ..strokeWidth = 1.3
      ..style = PaintingStyle.stroke;
    canvas.drawPath(
      Path()
        ..moveTo(0, 0)
        ..lineTo(4, 4)
        ..lineTo(8, 0),
      p,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
