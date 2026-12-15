import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:iot_pole_monitor/core/api_client.dart';
import 'package:iot_pole_monitor/core/cache_store.dart';
import 'package:iot_pole_monitor/core/providers.dart';
import 'package:iot_pole_monitor/core/realtime.dart';
import 'package:iot_pole_monitor/core/session_store.dart';
import 'package:iot_pole_monitor/features/settings/settings_controller.dart';
import 'package:iot_pole_monitor/models/models.dart';
import 'package:iot_pole_monitor/services/location_service.dart';
import 'package:iot_pole_monitor/services/repositories.dart';

final testNow = DateTime.utc(2026, 12, 9, 8);

Map<String, dynamic> readingJson(double? v, {DateTime? at}) => {
      'value': v,
      'receivedAt': v == null ? null : (at ?? DateTime.now().toUtc()).toIso8601String(),
      'fresh': v != null,
    };

/// Builds a pole the way the API returns it. Readings default to fresh values.
Pole makePole(
  String code, {
  PoleStatus status = PoleStatus.active,
  Map<String, double?>? values,
  String location = 'Test location',
  bool isDemo = false,
  double? lat,
  double? lng,
  DateTime? readAt,
}) {
  final v = values ?? {for (final k in parameterKeys) k: 10.0};
  final missing = [for (final k in parameterKeys) if (v[k] == null) k];
  return Pole.fromJson({
    'id': 'id-$code',
    'poleCode': code,
    'locationText': location,
    'isDemo': isDemo,
    'latitude': lat,
    'longitude': lng,
    'state': {
      'status': status.name,
      'statusReason': switch (status) {
        PoleStatus.active => 'all_parameters_fresh',
        PoleStatus.partial => 'missing_parameters',
        PoleStatus.offline => 'no_recent_data',
      },
      'missingParameters': status == PoleStatus.offline ? parameterKeys : missing,
      'requiredParameters': parameterKeys,
      'freshnessSeconds': 300,
      'lastReadingAt': (readAt ?? DateTime.now().toUtc()).toIso8601String(),
      'readings': {for (final k in parameterKeys) k: readingJson(v[k], at: readAt)},
    },
  });
}

class FakePolesRepository extends PolesRepository {
  FakePolesRepository(this.poles, {this.unresolved = 0}) : super(ApiClient(SessionStore(MemoryKeyValue())));
  List<Pole> poles;
  int unresolved;
  Object? failWith;
  int listCalls = 0;

  @override
  Future<({List<Pole> poles, DateTime? serverTime})> list({bool includeDisabled = false}) async {
    listCalls++;
    if (failWith != null) throw failWith!;
    return (poles: poles, serverTime: DateTime.now().toUtc());
  }

  @override
  Future<DashboardSummary> summary() async {
    if (failWith != null) throw failWith!;
    return DashboardSummary(poles: StatusCounts.fromPoles(poles), unresolvedAlerts: unresolved, criticalAlerts: 0);
  }

  @override
  Future<Pole> get(String id) async => poles.firstWhere((p) => p.id == id, orElse: () => throw ApiException('Not found', statusCode: 404));

  @override
  Future<List<ParameterDefinition>> parameters() async => ParameterDefinition.defaults.values.toList();

  @override
  Future<List<Pole>> nearby(double lat, double lng, double radiusKm) async => [for (final p in poles) p.withDistance(0.4)];

  @override
  Future<List<StatusHistoryEntry>> statusHistory(String id) async => const [];

  @override
  Future<ReadingSeries> readings(String id, DateTime from, DateTime to) async =>
      ReadingSeries(from: from, to: to, resolution: 'raw', points: const []);
}

class FakeAlertsRepository extends AlertsRepository {
  FakeAlertsRepository([this.items = const []]) : super(ApiClient(SessionStore(MemoryKeyValue())));
  final List<AlertItem> items;
  @override
  Future<List<AlertItem>> list({String state = 'unresolved', String? poleId, String? severity, int limit = 100}) async =>
      [for (final a in items) if (poleId == null || a.poleId == poleId) a];
}

class FakeLocationService implements LocationService {
  FakeLocationService(this.result);
  LocationResult result;
  int calls = 0;
  @override
  Future<LocationResult> currentPosition() async {
    calls++;
    return result;
  }

  @override
  Future<void> openSettings() async {}
}

SessionStore signedInSession({String role = 'admin'}) {
  final s = SessionStore(MemoryKeyValue())
    ..accessToken = 'test-access'
    ..refreshToken = 'test-refresh'
    ..user = AppUser(id: 'u1', name: role == 'admin' ? 'Test Admin' : 'Test Worker', email: 't@example.test', role: role, siteIds: const ['s1']);
  return s;
}

/// Standard overrides: no network, no secure storage, no sockets.
List<Override> testOverrides({
  required SessionStore session,
  required FakePolesRepository poles,
  FakeRealtimeChannel? realtime,
  FakeAlertsRepository? alerts,
  CacheStore? cache,
  LocationService? location,
}) =>
    [
      sessionStoreProvider.overrideWithValue(session),
      cacheStoreProvider.overrideWithValue(cache ?? MemoryCacheStore()),
      preferencesStoreProvider.overrideWithValue(MemoryPreferencesStore()),
      polesRepositoryProvider.overrideWithValue(poles),
      alertsRepositoryProvider.overrideWithValue(alerts ?? FakeAlertsRepository()),
      realtimeProvider.overrideWithValue(realtime ?? FakeRealtimeChannel()),
      locationServiceProvider.overrideWithValue(location ?? FakeLocationService(const LocationResult.failed(LocationFailure.denied))),
    ];
