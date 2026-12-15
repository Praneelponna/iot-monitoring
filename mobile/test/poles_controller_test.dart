import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iot_pole_monitor/core/api_client.dart';
import 'package:iot_pole_monitor/core/cache_store.dart';
import 'package:iot_pole_monitor/core/realtime.dart';
import 'package:iot_pole_monitor/features/authentication/auth_controller.dart';
import 'package:iot_pole_monitor/features/dashboard/dashboard_screen.dart';
import 'package:iot_pole_monitor/features/dashboard/nearby_controller.dart';
import 'package:iot_pole_monitor/features/dashboard/poles_controller.dart';
import 'package:iot_pole_monitor/features/poles/readings_chart.dart';
import 'package:iot_pole_monitor/models/models.dart';
import 'package:iot_pole_monitor/services/location_service.dart';
import 'package:iot_pole_monitor/widgets/sync_indicator.dart';

import 'support/fakes.dart';

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late FakePolesRepository repo;
  late FakeRealtimeChannel rt;
  late ProviderContainer c;

  setUp(() {
    repo = FakePolesRepository([makePole('P-1'), makePole('P-2', status: PoleStatus.partial, values: {
      for (final k in parameterKeys) k: k == 'fan_out' ? null : 3.0,
    })], unresolved: 2);
    rt = FakeRealtimeChannel();
    c = ProviderContainer(overrides: testOverrides(session: signedInSession(), poles: repo, realtime: rt));
    addTearDown(c.dispose);
  });

  test('loads poles + KPI summary from the API and connects realtime', () async {
    final sub = c.listen(polesControllerProvider, (_, _) {});
    addTearDown(sub.close);
    await settle();
    final s = c.read(polesControllerProvider);
    expect(s.byId.length, 2);
    expect(s.counts.active, 1);
    expect(s.counts.partial, 1);
    expect(s.unresolvedAlerts, 2);
    expect(s.source, DataSource.live);
    expect(rt.status, RealtimeStatus.connected);
    expect(syncLevel(s), SyncLevel.live);
  });

  test('applies realtime status changes and reading updates', () async {
    final sub = c.listen(polesControllerProvider, (_, _) {});
    addTearDown(sub.close);
    await settle();

    rt.emit('pole.status.changed', {'poleId': 'id-P-1', 'status': 'offline', 'reason': 'no_recent_data', 'missingParameters': parameterKeys});
    await settle();
    expect(c.read(polesControllerProvider).byId['id-P-1']!.state.status, PoleStatus.offline);
    expect(c.read(polesControllerProvider).counts.offline, 1);

    final recovered = makePole('P-1').state.toJson();
    rt.emit('pole.reading.updated', {'poleId': 'id-P-1', 'state': recovered});
    await settle();
    expect(c.read(polesControllerProvider).byId['id-P-1']!.state.status, PoleStatus.active);
  });

  test('reconnect triggers an authoritative refresh (missed events are recovered)', () async {
    final sub = c.listen(polesControllerProvider, (_, _) {});
    addTearDown(sub.close);
    await settle();
    final before = repo.listCalls;
    rt.setStatus(RealtimeStatus.disconnected);
    rt.setStatus(RealtimeStatus.connected);
    await settle();
    expect(repo.listCalls, greaterThan(before));
  });

  test('offline: falls back to cached data and labels it as not live', () async {
    final cache = MemoryCacheStore();
    await cache.put('poles', {'poles': [makePole('CACHED').toJson()], 'unresolvedAlerts': 1});
    repo.failWith = ApiException('Cannot reach the server.', isNetwork: true);
    final c2 = ProviderContainer(overrides: testOverrides(session: signedInSession(), poles: repo, realtime: FakeRealtimeChannel(), cache: cache));
    addTearDown(c2.dispose);
    final sub = c2.listen(polesControllerProvider, (_, _) {});
    addTearDown(sub.close);
    await settle();
    final s = c2.read(polesControllerProvider);
    expect(s.byId.values.single.poleCode, 'CACHED');
    expect(s.source, DataSource.cache);
    expect(syncLevel(s), SyncLevel.offline);
    expect(syncText(SyncLevel.offline, s.syncedAt, DateTime.now()), startsWith('Offline · last-known data from'));
  });

  test('nearby: location is requested only when asked, and a denial is handled', () async {
    final loc = FakeLocationService(const LocationResult.failed(LocationFailure.denied));
    final c3 = ProviderContainer(overrides: testOverrides(session: signedInSession(role: 'site_worker'), poles: repo, location: loc));
    addTearDown(c3.dispose);
    final sub = c3.listen(nearbyControllerProvider, (_, _) {});
    addTearDown(sub.close);
    expect(loc.calls, 0);
    await c3.read(nearbyControllerProvider.notifier).locate();
    expect(loc.calls, 1);
    expect(c3.read(nearbyControllerProvider).phase, NearbyPhase.failed);
    expect(c3.read(nearbyControllerProvider).failure, LocationFailure.denied);

    loc.result = const LocationResult.ok(17.44, 78.35);
    await c3.read(nearbyControllerProvider.notifier).locate();
    final n = c3.read(nearbyControllerProvider);
    expect(n.phase, NearbyPhase.ready);
    expect(n.poles, hasLength(2));
    expect(n.poles.first.distanceKm, 0.4);
  });

  test('signing out resets per-account dashboard state (filter, search, selection)', () async {
    c.read(polesControllerProvider);
    c.read(poleFilterProvider.notifier)
      ..setStatus(PoleStatus.active)
      ..setQuery('P-2');
    c.read(selectedPoleIdProvider.notifier).select('P-2');
    // Keep the providers alive the way the mounted dashboard would.
    final subs = [c.listen(poleFilterProvider, (_, _) {}), c.listen(selectedPoleIdProvider, (_, _) {})];
    expect(c.read(filteredPolesProvider), isEmpty); // P-2 is partial, filter is Active

    await c.read(authControllerProvider.notifier).sessionInvalid();
    expect(c.read(poleFilterProvider).status, isNull);
    expect(c.read(poleFilterProvider).query, isEmpty);
    expect(c.read(selectedPoleIdProvider), isNull);
    for (final s in subs) {
      s.close();
    }
  });

  test('realtime payloads are unwrapped whether the client passes a Map or [Map]', () {
    // Regression: socket_io_client 3.x wraps the server's single argument in a List,
    // which previously made the app silently drop every live event.
    expect(realtimePayload({'poleId': 'a'}), {'poleId': 'a'});
    expect(realtimePayload([{'poleId': 'a'}]), {'poleId': 'a'});
    expect(realtimePayload('oops'), isNull);
    expect(realtimePayload(const []), isNull);
  });

  group('chart gaps', () {
    final t0 = DateTime.utc(2026, 12, 9, 8);
    ReadingPoint pt(int s, double? v) => ReadingPoint(t0.add(Duration(seconds: s)), {'pm10_inlet': v});

    test('missing values and long pauses break the line instead of joining it', () {
      final pts = [pt(0, 1), pt(5, 2), pt(10, null), pt(15, 4), pt(200, 5), pt(205, 6)];
      final spots = buildSpots(pts, 'pm10_inlet', t0, gapSeconds: 30);
      final nulls = spots.where((s) => s.isNull()).length;
      expect(nulls, 2); // one for the null value, one for the 185 s pause
      expect(spots.where((s) => !s.isNull()).map((s) => s.y), [1, 2, 4, 5, 6]);
    });

    test('gap threshold follows the data spacing', () {
      final series = ReadingSeries(from: t0, to: t0.add(const Duration(minutes: 10)), resolution: 'raw', points: [for (var i = 0; i < 10; i++) pt(i * 30, 1)]);
      expect(gapThresholdSeconds(series), 90);
      final bucketed = ReadingSeries(from: t0, to: t0, resolution: 'bucket', bucketSeconds: 600, points: const []);
      expect(gapThresholdSeconds(bucketed), 1500);
    });
  });
}
