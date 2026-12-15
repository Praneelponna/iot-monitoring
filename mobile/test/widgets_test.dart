import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iot_pole_monitor/app/app.dart';
import 'package:iot_pole_monitor/core/realtime.dart';
import 'package:iot_pole_monitor/features/poles/pole_widgets.dart';
import 'package:iot_pole_monitor/models/models.dart';
import 'package:iot_pole_monitor/theme/app_theme.dart';
import 'package:iot_pole_monitor/widgets/status_widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';

Widget themed(Widget child, {bool reduceMotion = false}) => MaterialApp(
      theme: buildTheme(Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: Scaffold(body: Center(child: child)),
      ),
    );

Future<void> pumpApp(WidgetTester tester, {required Size size, String role = 'admin', FakePolesRepository? repo, FakeRealtimeChannel? rt}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: testOverrides(
      session: signedInSession(role: role),
      poles: repo ??
          FakePolesRepository([
            makePole('ALPHA-01'),
            makePole('BRAVO-02', status: PoleStatus.partial, values: {for (final k in parameterKeys) k: k == 'fan_in' ? null : 7.0}),
            makePole('CHARLIE-03', status: PoleStatus.offline, values: {for (final k in parameterKeys) k: null}),
          ], unresolved: 3),
      realtime: rt,
    ),
    child: const PoleMonitorApp(),
  ));
  // Let the controller load (avoid pumpAndSettle: the live dot animates forever).
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('StatusBadge always shows icon + text label (never colour alone)', (tester) async {
    for (final s in PoleStatus.values) {
      await tester.pumpWidget(themed(StatusBadge(s)));
      expect(find.text(s.label.toUpperCase()), findsOneWidget);
      expect(find.byIcon(s.icon), findsOneWidget);
    }
  });

  testWidgets('ReadingTile shows "Unavailable" for missing and stale data, never 0', (tester) async {
    const def = ParameterDefinition(key: 'fan_out', label: 'Fan Out', shortLabel: 'Fan Out', category: 'fan', valueType: 'number');
    await tester.pumpWidget(themed(SizedBox(width: 200, child: ReadingTile(def: def, reading: const ReadingValue(), freshnessSeconds: 300, now: testNow))));
    expect(find.text('Unavailable'), findsOneWidget);
    expect(find.text('0'), findsNothing);
    expect(find.text('No data received'), findsOneWidget);

    final stale = ReadingValue(value: 42, receivedAt: testNow.subtract(const Duration(minutes: 20)));
    await tester.pumpWidget(themed(SizedBox(width: 200, child: ReadingTile(def: def, reading: stale, freshnessSeconds: 300, now: testNow))));
    expect(find.text('Unavailable'), findsOneWidget);
    expect(find.textContaining('Last value 42'), findsOneWidget);

    final fresh = ReadingValue(value: 42, receivedAt: testNow.subtract(const Duration(seconds: 5)));
    await tester.pumpWidget(themed(SizedBox(width: 200, child: ReadingTile(def: def, reading: fresh, freshnessSeconds: 300, now: testNow))));
    await tester.pump(const Duration(milliseconds: 400)); // let the value cross-fade finish
    expect(find.text('42'), findsOneWidget);
    expect(find.text('Unavailable'), findsNothing);
  });

  testWidgets('PulseDot does not animate when reduce motion is on', (tester) async {
    await tester.pumpWidget(themed(const PulseDot(color: Color(0xFF00AA00)), reduceMotion: true));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('admin dashboard: KPIs from API data, live updates, status filter (phone layout)', (tester) async {
    final rt = FakeRealtimeChannel();
    await pumpApp(tester, size: const Size(420, 1700), rt: rt);

    expect(find.text('Network overview'), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.text('Total poles'), findsOneWidget);
    expect(find.text('Unresolved alerts'), findsOneWidget);
    expect(find.text('3'), findsWidgets); // total poles + unresolved alerts
    expect(find.textContaining('Live ·'), findsOneWidget);
    expect(find.text('Manage'), findsOneWidget); // admin-only destination

    // Problems first: CHARLIE (offline) is listed before ALPHA (active).
    final charlie = tester.getTopLeft(find.text('CHARLIE-03')).dy;
    final alpha = tester.getTopLeft(find.text('ALPHA-01')).dy;
    expect(charlie, lessThan(alpha));

    // Realtime event flips ALPHA to offline without a reload.
    rt.emit('pole.status.changed', {'poleId': 'id-ALPHA-01', 'status': 'offline', 'reason': 'no_recent_data', 'missingParameters': parameterKeys});
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('OFFLINE'), findsNWidgets(2));

    // Status filter chip.
    await tester.tap(find.widgetWithText(ChoiceChip, 'Partial'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('BRAVO-02'), findsOneWidget);
    expect(find.text('CHARLIE-03'), findsNothing);
  });

  testWidgets('site worker sees nearby panel and no admin destination', (tester) async {
    await pumpApp(tester, size: const Size(400, 900), role: 'site_worker');
    expect(find.text('My poles'), findsOneWidget);
    expect(find.text('Poles near me'), findsOneWidget);
    expect(find.text('Find poles near me'), findsOneWidget);
    expect(find.text('Manage'), findsNothing);
  });

  testWidgets('tablet layout uses a navigation rail; iPad landscape shows master-detail', (tester) async {
    await pumpApp(tester, size: const Size(800, 1100));
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);

    await pumpApp(tester, size: const Size(1366, 1024));
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.text('Select a pole'), findsOneWidget);
  });

  testWidgets('not live: banner and indicator say so when realtime drops', (tester) async {
    final rt = FakeRealtimeChannel();
    await pumpApp(tester, size: const Size(400, 900), rt: rt);
    rt.setStatus(RealtimeStatus.disconnected);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Live ·'), findsNothing);
    expect(find.textContaining('Live updates paused'), findsOneWidget);
  });
}
