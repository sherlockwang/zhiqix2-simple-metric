import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart' as share;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import 'dashboard.dart';
import 'export.dart';
import 'ride.dart';
import 'trainer.dart';

const _windowWidth = 264.0;
final _desktop = Platform.isWindows || Platform.isMacOS;

class _PrefsStore implements Store {
  _PrefsStore(this._prefs, this._ridesFile);
  final SharedPreferences _prefs;
  final File _ridesFile;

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
    if (!_ridesFile.existsSync()) {
      final legacy = _json('rides');
      final rides = legacy is List ? legacy.map(RideRecord.fromJson).whereType<RideRecord>().toList() : <RideRecord>[];
      if (_prefs.containsKey('rides')) {
        saveRides(rides);
        _prefs.remove('rides');
      }
      return rides;
    }
    final rides = _readRides();
    if (rides != null) return rides;
    _ridesFile.renameSync('${_ridesFile.path}.bad-${DateTime.now().millisecondsSinceEpoch}');
    return [];
  }

  List<RideRecord>? _readRides() {
    try {
      final list = jsonDecode(_ridesFile.readAsStringSync());
      return list is List ? list.map(RideRecord.fromJson).whereType<RideRecord>().toList() : null;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  @override
  void saveRides(List<RideRecord> rides) {
    final temp = File('${_ridesFile.path}.tmp');
    temp.writeAsStringSync(jsonEncode([for (final r in rides) r.toJson()]), flush: true);
    temp.renameSync(_ridesFile.path);
  }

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
  final scale = (prefs.getDouble('ui.scale') ?? 1).clamp(_minScale, _maxScale).toDouble();
  if (_desktop) {
    _setUpWindow(scale);
  } else {
    WakelockPlus.enable();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }
  final data = await getApplicationSupportDirectory();
  data.createSync(recursive: true);
  final dashboard = Dashboard(BleRadio(), _PrefsStore(prefs, File('${data.path}${Platform.pathSeparator}rides.json')))
    ..start();
  AppLifecycleListener(onHide: dashboard.checkpoint, onPause: dashboard.checkpoint, onDetach: dashboard.checkpoint);
  runApp(
    TrainerApp(
      dashboard,
      onSize: _desktop ? (size, settle) => Timer.run(() => _fitWindow(size, settle)) : null,
      workArea: _desktop ? _workArea : null,
      scale: scale,
      onScale: (s) => prefs.setDouble('ui.scale', s),
    ),
  );
}

const _minScale = 0.8, _maxScale = 3.0;

void _setUpWindow(double scale) {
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
  final width = _windowWidth * scale;
  window.setSize(Size(width, 196 * scale).toNative(), false);
  final area = native.DisplayManager.instance.getPrimary()?.workArea.toRect();
  if (area != null) {
    window.position = Offset((area.right - width - 28).clamp(area.left, area.right), area.top + 32).toNative();
  }
  window.show();
}

void _fitWindow(Size size, bool settle) {
  final window = WindowManager.instance.getCurrent();
  if (window == null) return;
  final current = window.size.toSize();
  if ((current.height - size.height).abs() >= 0.5 || (current.width - size.width).abs() >= 0.5) {
    window.setSize(size.toNative(), false);
  }
  if (!settle) return;
  final pos = window.position.toOffset();
  final area = _areaAt(pos);
  if (area == null) return;
  var x = pos.dx, y = pos.dy;
  if (x + size.width > area.right) x = math.max(area.left, area.right - size.width - 4);
  if (y + size.height > area.bottom) y = math.max(area.top, area.bottom - size.height - 4);
  if (x != pos.dx || y != pos.dy) window.position = Offset(x, y).toNative();
}

Size? _workArea() {
  final window = WindowManager.instance.getCurrent();
  if (window == null) return null;
  return _areaAt(window.position.toOffset())?.size;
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
  const TrainerApp(this.dashboard, {super.key, this.onSize, this.workArea, this.scale = 1, this.onScale});
  final Dashboard dashboard;
  final void Function(Size size, bool settle)? onSize;
  final Size? Function()? workArea;
  final double scale;
  final void Function(double)? onScale;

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
      home: _Shell(dashboard, onSize, workArea, scale, onScale),
    );
  }
}

class _Shell extends StatefulWidget {
  const _Shell(this.dashboard, this.onSize, this.workArea, this.scale, this.onScale);
  final Dashboard dashboard;
  final void Function(Size size, bool settle)? onSize;
  final Size? Function()? workArea;
  final double scale;
  final void Function(double)? onScale;

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> {
  late double _scale = widget.scale;
  double _limit = _maxScale;
  Size _size = Size.zero;
  Offset? _grab;

  double get _shown => math.min(_scale, _limit);

  void _sized(Size size) {
    _size = size;
    final area = widget.workArea?.call();
    if (area != null && size.height > 0) {
      final base = size.height / _shown;
      final limit = math.max(_minScale, math.min(area.width / _windowWidth, (area.height - 8) / base));
      if ((limit - _limit).abs() > 0.001) {
        setState(() => _limit = limit);
        if ((_shown * base - size.height).abs() > 0.5) return;
      }
    }
    widget.onSize?.call(size, _grab == null);
  }

  void _resizeStart(DragStartDetails e) => _grab = Offset(_size.width, _size.height) - e.globalPosition;

  void _resizeUpdate(DragUpdateDetails e) {
    final grab = _grab;
    if (grab == null || _size.isEmpty) return;
    final corner = e.globalPosition + grab;
    final w = _windowWidth, h = _size.height / _shown;
    final next = ((corner.dx * w + corner.dy * h) / (w * w + h * h))
        .clamp(_minScale, math.max(_minScale, math.min(_maxScale, _limit)))
        .toDouble();
    if ((next - _scale).abs() > 0.001) setState(() => _scale = next);
  }

  void _resizeEnd() {
    if (_grab == null) return;
    _grab = null;
    widget.onScale?.call(_scale);
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onSize?.call(_size, true));
  }

  void _resetScale() {
    setState(() => _scale = 1);
    widget.onScale?.call(1);
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onSize?.call(_size, true));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onSize != null) {
      final card = Material(
        type: MaterialType.transparency,
        child: ListenableBuilder(listenable: widget.dashboard, builder: (context, _) => _Card(widget.dashboard)),
      );
      final width = _windowWidth * _shown;
      return ColoredBox(
        color: Platform.isMacOS ? const Color(0x00000000) : _C.surface,
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: width,
          maxWidth: width,
          minHeight: 0,
          maxHeight: double.infinity,
          child: _SizeReporter(
            onSize: _sized,
            child: Stack(
              children: [
                SizedBox(
                  width: width,
                  child: FittedBox(
                    fit: BoxFit.contain,
                    alignment: Alignment.topLeft,
                    child: SizedBox(width: _windowWidth, child: card),
                  ),
                ),
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: Tooltip(
                    message: '拖动等比例缩放 · 双击恢复原大小',
                    child: MouseRegion(
                      cursor: SystemMouseCursors.resizeUpLeftDownRight,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: _resizeStart,
                        onPanUpdate: _resizeUpdate,
                        onPanEnd: (_) => _resizeEnd(),
                        onPanCancel: _resizeEnd,
                        onDoubleTap: _resetScale,
                        child: const SizedBox(width: 16, height: 16, child: CustomPaint(painter: _GripPainter())),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    // 横竖屏按屏幕尺寸判断，不受键盘弹出影响，否则输入框会被重建而失焦。
    final screen = MediaQuery.sizeOf(context);
    final wide = screen.width > screen.height * 1.2;
    final width = wide ? _windowWidth * 2 : _windowWidth;
    return ColoredBox(
      color: _C.surface,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: LayoutBuilder(
            builder: (context, box) {
              if (box.biggest.isEmpty) return const SizedBox.shrink();
              return SizedBox.expand(
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: SizedBox(
                    width: width,
                    child: Material(
                      type: MaterialType.transparency,
                      child: ListenableBuilder(
                        listenable: widget.dashboard,
                        builder: (context, _) =>
                            _Card(widget.dashboard, fillHeight: box.maxHeight * width / box.maxWidth, wide: wide),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SizeReporter extends StatelessWidget {
  const _SizeReporter({required this.onSize, required this.child});
  final void Function(Size) onSize;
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
      if (size != null && size.height > 0) onSize(size);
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
  const _Card(this.d, {this.fillHeight, this.wide = false});
  final Dashboard d;

  /// 全屏时至少要撑到的高度；为 null 时是桌面小窗。
  final double? fillHeight;
  final bool wide;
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
    final fill = widget.fillHeight;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): d.closePanels},
      child: Focus(
        autofocus: true,
        child: DefaultTextStyle.merge(
          style: const TextStyle(color: _C.text, fontSize: 12),
          child: fill == null ? _window() : _fullscreen(fill),
        ),
      ),
    );
  }

  Widget _window() {
    return Container(
      decoration: BoxDecoration(
        color: _C.surface,
        borderRadius: BorderRadius.circular(Platform.isWindows ? 0 : 13),
        border: Border.all(color: _C.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [_drag(_header()), _drag(_readout()), _drag(_metrics()), ..._controls(), ..._device()],
      ),
    );
  }

  Widget _fullscreen(double height) {
    Widget column(List<List<Widget>> groups) => ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final g in groups)
            Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: g),
        ],
      ),
    );
    if (widget.wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: column([
              [_header()],
              [_readout()],
              _controls(),
            ]),
          ),
          Expanded(
            child: column([
              [const SizedBox(height: 13), _metrics()],
              _device(),
            ]),
          ),
        ],
      );
    }
    final panelOpen = d.gradeOpen || d.picking || d.historyOpen;
    return column([
      [_header()],
      [_readout(panelOpen ? 1 : 1.5)],
      [_metrics()],
      [..._controls(), ..._device()],
    ]);
  }

  List<Widget> _controls() => [_rideBar(), if (d.gradeOpen) _gradePanel()];

  List<Widget> _device() => [
    const _Line(margin: EdgeInsets.symmetric(horizontal: 13)),
    _deviceButton(),
    if (d.picking) _picker(),
    if (d.historyOpen) _history(),
  ];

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

  Widget _readout([double scale = 1]) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(17, 0, 12, 2),
      child: SizedBox(
        height: 77 * scale,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 194),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.bottomLeft,
                child: Text(
                  d.powerText,
                  style: _numbers(70 * scale, FontWeight.w600, const Color(0xFFF4F7EF), height: 1.1),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.only(left: 7, bottom: 13 * scale),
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
    final detail = d.detail;
    if (detail != null) {
      return Container(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: _C.divider)),
        ),
        padding: const EdgeInsets.fromLTRB(9, 6, 13, 12),
        child: _RideDetail(detail, onBack: d.closeRide),
      );
    }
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
              if (rides.isNotEmpty) ...[
                const SizedBox(width: 6),
                _ExportButton(
                  tooltip: '把全部记录的汇总导出为 CSV',
                  name: () => ridesFileName(DateTime.now()),
                  content: () => ridesCsv(rides),
                ),
              ],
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
    final cadence = r.avgCadence;
    final confirming = identical(_confirmDelete, r);
    return _Tap(
      onTap: () => d.openRide(r),
      hoverColor: const Color(0xFF222B25),
      radius: 0,
      padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
      alignment: Alignment.centerLeft,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(_rideDate(r), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    ),
                    Text(formatDuration(r.elapsedMs), style: _numbers(12, FontWeight.w500, _C.accent)),
                  ],
                ),
                const SizedBox(height: 2),
                Text(_rideSummary(r), style: const TextStyle(color: Color(0xFFC7CDC6), fontSize: 11)),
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

String _rideDate(RideRecord r) {
  String two(int v) => v.toString().padLeft(2, '0');
  final t = r.start;
  return '${t.month}月${t.day}日 ${two(t.hour)}:${two(t.minute)}';
}

String _rideSummary(RideRecord r) =>
    '${(r.distanceM / 1000).toStringAsFixed(2)} km · ${r.avgSpeedKph.toStringAsFixed(1)} km/h · ↑${r.climbM.toStringAsFixed(0)} m';

// ---- 骑行详情 ----

class _RideDetail extends StatefulWidget {
  const _RideDetail(this.ride, {required this.onBack});
  final RideRecord ride;
  final VoidCallback onBack;

  @override
  State<_RideDetail> createState() => _RideDetailState();
}

class _RideDetailState extends State<_RideDetail> {
  double? _at;

  RideRecord get r => widget.ride;

  void _hover(double? at) {
    if (at != _at) setState(() => _at = at);
  }

  @override
  Widget build(BuildContext context) {
    final n = r.samples;
    final at = _at;
    final index = at == null || n == 0 ? null : (at * n).floor().clamp(0, n - 1);
    final cadence = r.avgCadence;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Tooltip(
              message: '返回记录列表',
              child: _Tap(
                onTap: widget.onBack,
                width: 24,
                height: 24,
                padding: EdgeInsets.zero,
                child: const CustomPaint(size: Size(5, 9), painter: _BackPainter()),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(_rideDate(r), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            ),
            Text(formatDuration(r.elapsedMs), style: _numbers(13, FontWeight.w500, _C.accent)),
            if (n > 0) ...[
              const SizedBox(width: 6),
              _ExportButton(
                tooltip: '把这次骑行每 5 秒的功率、踏频、速度导出为 CSV',
                name: () => rideFileName(r),
                content: () => rideCsv(r),
              ),
            ],
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 2, 0, 8),
          child: Text(
            '${_rideSummary(r)} · ${(r.energyJ / 1000).toStringAsFixed(0)} kJ',
            style: const TextStyle(color: Color(0xFFC7CDC6), fontSize: 11),
          ),
        ),
        if (n == 0)
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 4, 0, 4),
            child: Text('这条记录没有曲线数据', style: TextStyle(color: _C.muted, fontSize: 11)),
          )
        else ...[
          _series('功率', 'W', r.power, index, '平均 ${r.avgPower.toStringAsFixed(0)} · 最高 ${r.maxPower}', 0),
          _series(
            '踏频',
            'rpm',
            r.cadence,
            index,
            cadence == null ? '无数据' : '平均 ${cadence.toStringAsFixed(0)} · 最高 ${_peak(r.cadence, 0)}',
            0,
          ),
          _series('速度', 'km/h', r.speed, index, '平均 ${r.avgSpeedKph.toStringAsFixed(1)} · 最高 ${_peak(r.speed, 1)}', 1),
          Padding(padding: const EdgeInsets.only(left: 4, top: 1), child: _axis(at)),
        ],
      ],
    );
  }

  Widget _series(String label, String unit, List<double?> values, int? index, String summary, int digits) {
    final value = index == null ? null : values[index];
    final text = index == null ? summary : (value == null ? '—' : value.toStringAsFixed(digits));
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(label, style: const TextStyle(color: _C.muted, fontSize: 11)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: _numbers(11, FontWeight.w500, index == null ? const Color(0xFFC7CDC6) : _C.text),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 3),
                child: Text(unit, style: _numbers(10, FontWeight.w400, _C.muted)),
              ),
            ],
          ),
          const SizedBox(height: 2),
          _Chart(values, at: _at, onHover: _hover),
        ],
      ),
    );
  }

  Widget _axis(double? at) {
    const style = TextStyle(color: _C.muted, fontSize: 10);
    final middle = at == null
        ? Text(formatDuration(r.elapsedMs ~/ 2), style: style)
        : Text(formatDuration((at * r.elapsedMs).round()), style: _numbers(10, FontWeight.w600, _C.accent));
    return Row(
      children: [
        const Text('0:00', style: style),
        Expanded(child: Center(child: middle)),
        Text(formatDuration(r.elapsedMs), style: style),
      ],
    );
  }
}

class _Chart extends StatelessWidget {
  const _Chart(this.values, {required this.at, required this.onHover});
  final List<double?> values;
  final double? at;
  final void Function(double?) onHover;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        double frac(Offset p) => (p.dx / box.maxWidth).clamp(0, 1).toDouble();
        return MouseRegion(
          onHover: (e) => onHover(frac(e.localPosition)),
          onExit: (_) => onHover(null),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanDown: (e) => onHover(frac(e.localPosition)),
            onPanUpdate: (e) => onHover(frac(e.localPosition)),
            onPanEnd: (_) => onHover(null),
            onPanCancel: () => onHover(null),
            child: SizedBox(
              height: 30,
              width: box.maxWidth,
              child: CustomPaint(painter: _ChartPainter(values, values.length, at)),
            ),
          ),
        );
      },
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.values, this.length, this.at);
  final List<double?> values;
  final int length;
  final double? at;

  @override
  void paint(Canvas canvas, Size size) {
    final n = values.length;
    final grid = Paint()
      ..color = _C.divider
      ..strokeWidth = 1;
    final bottom = size.height - 0.5;
    canvas.drawLine(Offset(0, bottom), Offset(size.width, bottom), grid);
    var top = 0.0;
    for (final v in values) {
      if (v != null && v > top) top = v;
    }
    if (n == 0 || top <= 0) return;
    final ceiling = _niceCeiling(top);
    const plotTop = 2.0;
    final plotHeight = bottom - plotTop;

    double y(double v) => plotTop + plotHeight * (1 - v / ceiling);
    final columns = math.min(n, math.max(1, (size.width * 2).floor()));
    final line = Path(), area = Path();
    double? lastX;
    void close() {
      if (lastX != null) {
        area
          ..lineTo(lastX!, bottom)
          ..close();
      }
      lastX = null;
    }

    for (var c = 0; c < columns; c++) {
      final from = c * n ~/ columns, to = math.max(from + 1, (c + 1) * n ~/ columns);
      var sum = 0.0, count = 0;
      for (var i = from; i < to; i++) {
        final v = values[i];
        if (v != null) {
          sum += v;
          count++;
        }
      }
      if (count == 0) {
        close();
        continue;
      }
      final px = (c + 0.5) / columns * size.width, py = y(sum / count);
      if (lastX != null) {
        line.lineTo(px, py);
        area.lineTo(px, py);
      } else {
        line.moveTo(px, py);
        area
          ..moveTo(px, bottom)
          ..lineTo(px, py);
      }
      lastX = px;
    }
    close();
    canvas.drawPath(area, Paint()..color = _C.accent.withValues(alpha: 0.12));
    canvas.drawPath(
      line,
      Paint()
        ..color = _C.accent
        ..strokeWidth = 1.5
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );

    final at = this.at;
    if (at != null) {
      final hx = at * size.width;
      canvas.drawLine(Offset(hx, 0), Offset(hx, size.height), Paint()..color = _C.muted.withValues(alpha: 0.6));
      final v = values[(at * n).floor().clamp(0, n - 1)];
      if (v != null) {
        final point = Offset(hx, y(v));
        canvas.drawCircle(point, 4, Paint()..color = _C.surface);
        canvas.drawCircle(point, 3, Paint()..color = _C.accent);
      }
    }
  }

  @override
  bool shouldRepaint(_ChartPainter old) => !identical(old.values, values) || old.length != length || old.at != at;
}

double _niceCeiling(double v) {
  final magnitude = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
  for (final step in [1.0, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0, 6.0, 8.0]) {
    if (step * magnitude >= v) return step * magnitude;
  }
  return 10 * magnitude;
}

String _peak(List<double?> values, int digits) {
  var top = 0.0;
  for (final v in values) {
    if (v != null && v > top) top = v;
  }
  return top.toStringAsFixed(digits);
}

// ---- CSV 导出 ----

Future<bool> _saveCsv(String name, String content) async {
  final bytes = Uint8List.fromList(utf8.encode(content));
  if (_desktop) {
    final location = await getSaveLocation(
      suggestedName: name,
      acceptedTypeGroups: const [
        XTypeGroup(label: 'CSV', extensions: ['csv'], uniformTypeIdentifiers: ['public.comma-separated-values-text']),
      ],
    );
    if (location == null) return false;
    await File(location.path).writeAsBytes(bytes);
    return true;
  }
  final result = await share.SharePlus.instance.share(
    share.ShareParams(
      files: [share.XFile.fromData(bytes, mimeType: 'text/csv')],
      fileNameOverrides: [name],
    ),
  );
  return result.status != share.ShareResultStatus.dismissed;
}

class _ExportButton extends StatefulWidget {
  const _ExportButton({required this.tooltip, required this.name, required this.content});
  final String tooltip;
  final String Function() name, content;

  @override
  State<_ExportButton> createState() => _ExportButtonState();
}

class _ExportButtonState extends State<_ExportButton> {
  String _label = '导出';
  bool _busy = false;

  Future<void> _export() async {
    setState(() {
      _busy = true;
      _label = '导出中…';
    });
    String done;
    try {
      done = await _saveCsv(widget.name(), widget.content()) ? '已导出' : '导出';
    } catch (_) {
      done = '导出失败';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _label = done;
    });
    if (done == '导出') return;
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && !_busy) setState(() => _label = '导出');
    });
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: _Tap(
        onTap: _busy ? null : _export,
        color: const Color(0xFF293529),
        height: 22,
        padding: const EdgeInsets.symmetric(horizontal: 7),
        child: Text(_label, style: const TextStyle(color: Color(0xFFD7EAC5), fontSize: 11)),
      ),
    );
  }
}

class _BackPainter extends CustomPainter {
  const _BackPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = _C.icon
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    canvas.drawPath(
      Path()
        ..moveTo(size.width, 0)
        ..lineTo(0, size.height / 2)
        ..lineTo(size.width, size.height),
      p,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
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

class _GripPainter extends CustomPainter {
  const _GripPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = _C.icon.withValues(alpha: 0.7)
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round;
    final inset = Platform.isWindows ? 3.0 : 5.0;
    final corner = Offset(size.width - inset, size.height - inset);
    for (final d in [4.0, 8.0]) {
      canvas.drawLine(corner.translate(-d, 0), corner.translate(0, -d), p);
    }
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
