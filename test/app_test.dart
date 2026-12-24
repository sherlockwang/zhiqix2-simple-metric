import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trainer_power/dashboard.dart';
import 'package:trainer_power/main.dart';
import 'package:trainer_power/ride.dart';
import 'package:trainer_power/trainer.dart';

import 'dashboard_test.dart';

void main() {
  testWidgets('ride detail renders curves and hover values', (tester) async {
    final store = MemoryStore(Candidate('id', 'Think X2', cycling: true));
    final ride = RideRecord(
      start: DateTime(2026, 12, 20, 19, 5),
      elapsedMs: 600000,
      energyJ: 120000,
      maxPower: 310,
      cadenceSum: 85.0 * 600000,
      cadenceMs: 600000,
    );
    for (var i = 0; i < 120; i++) {
      ride.addSample(150 + i.toDouble(), i < 60 ? 85 : null, 30);
    }
    store.rides = [ride, RideRecord(start: DateTime(2026, 1, 1), elapsedMs: 60000)];
    final d = Dashboard(FakeRadio(), store, clock: () => 0);
    d.start();
    await tester.pumpWidget(TrainerApp(d));
    d.toggleHistory();
    await tester.pump();
    await tester.tap(find.text('12月20日 19:05'));
    await tester.pump();
    expect(find.text('功率'), findsOneWidget);
    expect(find.text('平均 200 · 最高 310'), findsOneWidget);
    expect(find.text('10:00'), findsWidgets);
    expect(find.text('平均 85 · 最高 85'), findsOneWidget);
    expect(find.text('导出'), findsOneWidget);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    final chart = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter.runtimeType.toString() == '_ChartPainter',
    );
    expect(chart, findsNWidgets(3));
    final box = tester.getRect(chart.at(1));
    await mouse.moveTo(Offset(box.left + box.width * 0.7505, box.center.dy));
    await tester.pump();
    expect(find.text('240'), findsOneWidget);
    expect(find.text('—'), findsWidgets);
    expect(find.text('7:30'), findsOneWidget);

    await tester.tap(find.byTooltip('返回记录列表'));
    await tester.pump();
    expect(find.text('功率'), findsNothing);
    d.openRide(store.rides[1]);
    await tester.pump();
    expect(find.text('这条记录没有曲线数据'), findsOneWidget);
    expect(tester.takeException(), isNull);
    d.dispose();
  });

  testWidgets('desktop scale shrinks to fit the work area and grows back', (tester) async {
    final store = MemoryStore(Candidate('id', 'Think X2', cycling: true));
    final ride = RideRecord(start: DateTime(2026, 12, 20, 19, 5), elapsedMs: 600000);
    for (var i = 0; i < 120; i++) {
      ride.addSample(200, 85, 30);
    }
    store.rides = [ride];
    final d = Dashboard(FakeRadio(), store, clock: () => 0)..start();
    final sizes = <Size>[];
    await tester.pumpWidget(
      TrainerApp(d, scale: 3, onSize: (size, _) => sizes.add(size), workArea: () => const Size(1000, 900)),
    );
    await tester.pump();
    final closed = sizes.last;
    expect(closed.width, closeTo(264 * 3, 0.01));

    d.toggleHistory();
    d.openRide(ride);
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect(sizes.last.height, lessThanOrEqualTo(892));
    expect(sizes.last.width, lessThan(264 * 3));

    d.closeRide();
    d.toggleHistory();
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect(sizes.last, closed);
    expect(tester.takeException(), isNull);
    d.dispose();
  });

  for (final screen in const [Size(360, 800), Size(800, 360), Size(800, 1280), Size(1280, 800)]) {
    testWidgets('mobile layout fills a ${screen.width.toInt()}x${screen.height.toInt()} screen', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = screen;
      addTearDown(tester.view.reset);
      final d = Dashboard(FakeRadio(), MemoryStore(Candidate('id', 'Think X2', cycling: true)), clock: () => 0)
        ..start();
      await tester.pumpWidget(TrainerApp(d));
      await tester.pump();
      final content = find.descendant(of: find.byType(FittedBox).first, matching: find.byType(Focus)).first;
      final rect = tester.getRect(content);
      expect(rect.left, closeTo(0, 0.5));
      expect(rect.top, closeTo(0, 0.5));
      expect(rect.right, closeTo(screen.width, 0.5));
      expect(rect.bottom, closeTo(screen.height, 0.5));

      d.toggleGrade();
      await tester.pump();
      await tester.showKeyboard(find.byType(EditableText));
      tester.view.viewInsets = FakeViewPadding(bottom: screen.height * 0.4);
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.getRect(find.text('应用')).bottom, lessThanOrEqualTo(screen.height * 0.6));
      tester.view.viewInsets = FakeViewPadding.zero;
      d.toggleHistory();
      await tester.pump();
      expect(tester.getRect(content).bottom, lessThanOrEqualTo(screen.height + 0.5));
      expect(tester.takeException(), isNull);
      d.dispose();
    });
  }
}
