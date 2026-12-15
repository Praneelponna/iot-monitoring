import '../core/api_client.dart';
import '../models/models.dart';

/// Thin typed wrappers over the REST API. Interfaces are implicit (Dart classes) so
/// tests can override providers with fakes.
class AuthRepository {
  AuthRepository(this._api);
  final ApiClient _api;

  Future<Map<String, dynamic>> login(String email, String password) =>
      _api.post<Map<String, dynamic>>('/auth/login', data: {'email': email.trim(), 'password': password});

  Future<void> logout(String refreshToken, {String? pushToken}) =>
      _api.post<dynamic>('/auth/logout', data: {'refreshToken': refreshToken, 'pushToken': ?pushToken});
}

class PolesRepository {
  PolesRepository(this._api);
  final ApiClient _api;

  Future<({List<Pole> poles, DateTime? serverTime})> list({bool includeDisabled = false}) async {
    final j = await _api.get<Map<String, dynamic>>('/poles', query: {'limit': 1000, if (includeDisabled) 'includeDisabled': 'true'});
    return (
      poles: [for (final p in (j['poles'] as List).cast<Map>()) Pole.fromJson(p.cast<String, dynamic>())],
      serverTime: DateTime.tryParse('${j['serverTime']}'),
    );
  }

  Future<DashboardSummary> summary() async =>
      DashboardSummary.fromJson(await _api.get<Map<String, dynamic>>('/dashboard/summary'));

  Future<Pole> get(String id) async =>
      Pole.fromJson(((await _api.get<Map<String, dynamic>>('/poles/$id'))['pole'] as Map).cast<String, dynamic>());

  /// The worker's location is sent in the request body only — never stored.
  Future<List<Pole>> nearby(double lat, double lng, double radiusKm) async {
    final j = await _api.post<Map<String, dynamic>>('/poles/nearby', data: {'latitude': lat, 'longitude': lng, 'radiusKm': radiusKm, 'limit': 100});
    return [for (final p in (j['poles'] as List).cast<Map>()) Pole.fromJson(p.cast<String, dynamic>())];
  }

  Future<ReadingSeries> readings(String id, DateTime from, DateTime to) async => ReadingSeries.fromJson(
        await _api.get<Map<String, dynamic>>('/poles/$id/readings', query: {
          'from': from.toUtc().toIso8601String(),
          'to': to.toUtc().toIso8601String(),
        }),
      );

  Future<List<StatusHistoryEntry>> statusHistory(String id) async {
    final j = await _api.get<Map<String, dynamic>>('/poles/$id/status-history', query: {'limit': 50});
    return [for (final e in (j['history'] as List).cast<Map>()) StatusHistoryEntry.fromJson(e.cast<String, dynamic>())];
  }

  Future<Map<String, dynamic>> connectivity(String id) => _api.get<Map<String, dynamic>>('/poles/$id/connectivity');

  Future<List<ParameterDefinition>> parameters() async {
    final j = await _api.get<Map<String, dynamic>>('/parameters');
    return [for (final p in (j['parameters'] as List).cast<Map>()) ParameterDefinition.fromJson(p.cast<String, dynamic>())];
  }

  // ---- admin ----
  Future<({Pole pole, String deviceId, String deviceKey})> create(Map<String, dynamic> body) async {
    final j = await _api.post<Map<String, dynamic>>('/poles', data: body);
    final cred = (j['deviceCredentials'] as Map).cast<String, dynamic>();
    return (pole: Pole.fromJson((j['pole'] as Map).cast<String, dynamic>()), deviceId: cred['deviceId'] as String, deviceKey: cred['deviceKey'] as String);
  }

  Future<Pole> update(String id, Map<String, dynamic> body) async =>
      Pole.fromJson(((await _api.patch<Map<String, dynamic>>('/poles/$id', data: body))['pole'] as Map).cast<String, dynamic>());

  Future<String> rotateKey(String id) async => (await _api.post<Map<String, dynamic>>('/poles/$id/rotate-device-key'))['deviceKey'] as String;
}

class AlertsRepository {
  AlertsRepository(this._api);
  final ApiClient _api;

  Future<List<AlertItem>> list({String state = 'unresolved', String? poleId, String? severity, int limit = 100}) async {
    final j = await _api.get<Map<String, dynamic>>('/alerts', query: {
      'state': state,
      'limit': limit,
      'poleId': ?poleId,
      'severity': ?severity,
    });
    return [for (final a in (j['alerts'] as List).cast<Map>()) AlertItem.fromJson(a.cast<String, dynamic>())];
  }

  Future<AlertItem> acknowledge(String id) async =>
      AlertItem.fromJson(((await _api.post<Map<String, dynamic>>('/alerts/$id/acknowledge'))['alert'] as Map).cast<String, dynamic>());

  Future<AlertItem> resolve(String id, {String? note}) async => AlertItem.fromJson(
      ((await _api.post<Map<String, dynamic>>('/alerts/$id/resolve', data: {'note': ?note}))['alert'] as Map).cast<String, dynamic>());
}

class AdminRepository {
  AdminRepository(this._api);
  final ApiClient _api;

  Future<List<AppUser>> users() async {
    final j = await _api.get<Map<String, dynamic>>('/users');
    return [for (final u in (j['users'] as List).cast<Map>()) AppUser.fromJson(u.cast<String, dynamic>())];
  }

  Future<AppUser> createUser(Map<String, dynamic> body) async =>
      AppUser.fromJson(((await _api.post<Map<String, dynamic>>('/users', data: body))['user'] as Map).cast<String, dynamic>());

  Future<AppUser> updateUser(String id, Map<String, dynamic> body) async =>
      AppUser.fromJson(((await _api.patch<Map<String, dynamic>>('/users/$id', data: body))['user'] as Map).cast<String, dynamic>());

  Future<List<Site>> sites() async {
    final j = await _api.get<Map<String, dynamic>>('/sites');
    return [for (final s in (j['sites'] as List).cast<Map>()) Site.fromJson(s.cast<String, dynamic>())];
  }

  Future<Site> createSite(Map<String, dynamic> body) async =>
      Site.fromJson(((await _api.post<Map<String, dynamic>>('/sites', data: body))['site'] as Map).cast<String, dynamic>());

  Future<List<Map<String, dynamic>>> auditLogs() async =>
      ((await _api.get<Map<String, dynamic>>('/audit-logs', query: {'limit': 100}))['entries'] as List).cast<Map<String, dynamic>>();
}

class NotificationsRepository {
  NotificationsRepository(this._api);
  final ApiClient _api;

  Future<void> registerToken(String token, String platform) =>
      _api.post<dynamic>('/notifications/tokens', data: {'token': token, 'platform': platform});

  Future<Map<String, dynamic>> preferences() async =>
      ((await _api.get<Map<String, dynamic>>('/notifications/preferences'))['preferences'] as Map).cast<String, dynamic>();

  Future<void> savePreferences({required bool pushEnabled, required String minSeverity, required List<String> mutedTypes}) =>
      _api.put<dynamic>('/notifications/preferences', data: {'pushEnabled': pushEnabled, 'minSeverity': minSeverity, 'mutedTypes': mutedTypes});
}
