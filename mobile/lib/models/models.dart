import 'pole_status.dart';

export 'pole_status.dart';

/// The six IoT parameters from the presentation (API keys).
const parameterKeys = ['pm10_inlet', 'pm10_outlet', 'pm25_inlet', 'pm25_outlet', 'fan_in', 'fan_out'];

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v)?.toUtc() : null;
double? _num(Object? v) => v is num ? v.toDouble() : null;
List<String> _strings(Object? v) => v is List ? v.whereType<String>().toList() : const [];

class ParameterDefinition {
  const ParameterDefinition({
    required this.key,
    required this.label,
    required this.shortLabel,
    required this.category,
    required this.valueType,
    this.unit,
    this.unitConfirmed = false,
    this.description,
  });

  final String key, label, shortLabel, category, valueType;
  final String? unit, description;
  final bool unitConfirmed;

  bool get isBoolean => valueType == 'boolean';

  factory ParameterDefinition.fromJson(Map<String, dynamic> j) => ParameterDefinition(
        key: j['key'] as String,
        label: j['label'] as String,
        shortLabel: j['shortLabel'] as String? ?? j['label'] as String,
        category: j['category'] as String? ?? 'particulate',
        valueType: j['valueType'] as String? ?? 'number',
        unit: j['unit'] as String?,
        unitConfirmed: j['unitConfirmed'] as bool? ?? false,
        description: j['description'] as String?,
      );

  /// Fallback labels if the registry has not loaded yet (units are unknown by design).
  static const defaults = <String, ParameterDefinition>{
    'pm10_inlet': ParameterDefinition(key: 'pm10_inlet', label: 'PM10 Inlet', shortLabel: 'PM10 In', category: 'particulate', valueType: 'number'),
    'pm10_outlet': ParameterDefinition(key: 'pm10_outlet', label: 'PM10 Outlet', shortLabel: 'PM10 Out', category: 'particulate', valueType: 'number'),
    'pm25_inlet': ParameterDefinition(key: 'pm25_inlet', label: 'PM2.5 Inlet', shortLabel: 'PM2.5 In', category: 'particulate', valueType: 'number'),
    'pm25_outlet': ParameterDefinition(key: 'pm25_outlet', label: 'PM2.5 Outlet', shortLabel: 'PM2.5 Out', category: 'particulate', valueType: 'number'),
    'fan_in': ParameterDefinition(key: 'fan_in', label: 'Fan In', shortLabel: 'Fan In', category: 'fan', valueType: 'number'),
    'fan_out': ParameterDefinition(key: 'fan_out', label: 'Fan Out', shortLabel: 'Fan Out', category: 'fan', valueType: 'number'),
  };
}

/// One parameter's latest value. `value == null` means unavailable — never shown as 0.
class ReadingValue {
  const ReadingValue({this.value, this.receivedAt, this.fresh = false});
  final double? value;
  final DateTime? receivedAt;
  final bool fresh;

  bool get hasValue => value != null;

  factory ReadingValue.fromJson(Map<String, dynamic>? j) => j == null
      ? const ReadingValue()
      : ReadingValue(value: _num(j['value']), receivedAt: _date(j['receivedAt']), fresh: j['fresh'] as bool? ?? false);

  Map<String, dynamic> toJson() => {'value': value, 'receivedAt': receivedAt?.toIso8601String(), 'fresh': fresh};

  /// Freshness judged on the client against server-corrected time, so values age
  /// correctly while the app is open (or disconnected).
  bool isFreshAt(DateTime serverNow, int freshnessSeconds) =>
      receivedAt != null && serverNow.difference(receivedAt!).inSeconds <= freshnessSeconds;
}

class PoleState {
  const PoleState({
    required this.status,
    required this.statusReason,
    required this.statusChangedAt,
    required this.missingParameters,
    required this.requiredParameters,
    required this.readings,
    required this.freshnessSeconds,
    this.lastReadingAt,
    this.lastContactAt,
  });

  final PoleStatus status;
  final String statusReason;
  final DateTime? statusChangedAt;
  final List<String> missingParameters, requiredParameters;
  final Map<String, ReadingValue> readings;
  final DateTime? lastReadingAt, lastContactAt;
  final int freshnessSeconds;

  factory PoleState.fromJson(Map<String, dynamic> j) {
    final r = (j['readings'] as Map?)?.cast<String, dynamic>() ?? const {};
    return PoleState(
      status: PoleStatus.parse(j['status']),
      statusReason: j['statusReason'] as String? ?? '',
      statusChangedAt: _date(j['statusChangedAt']),
      missingParameters: _strings(j['missingParameters']),
      requiredParameters: _strings(j['requiredParameters']),
      readings: {for (final k in parameterKeys) k: ReadingValue.fromJson((r[k] as Map?)?.cast<String, dynamic>())},
      lastReadingAt: _date(j['lastReadingAt']),
      lastContactAt: _date(j['lastContactAt']),
      freshnessSeconds: (j['freshnessSeconds'] as num?)?.toInt() ?? 300,
    );
  }

  Map<String, dynamic> toJson() => {
        'status': status.name,
        'statusReason': statusReason,
        'statusChangedAt': statusChangedAt?.toIso8601String(),
        'missingParameters': missingParameters,
        'requiredParameters': requiredParameters,
        'readings': readings.map((k, v) => MapEntry(k, v.toJson())),
        'lastReadingAt': lastReadingAt?.toIso8601String(),
        'lastContactAt': lastContactAt?.toIso8601String(),
        'freshnessSeconds': freshnessSeconds,
      };

  PoleState copyWithStatus({required PoleStatus status, required String reason, required List<String> missing, DateTime? changedAt}) => PoleState(
        status: status,
        statusReason: reason,
        statusChangedAt: changedAt ?? statusChangedAt,
        missingParameters: missing,
        requiredParameters: requiredParameters,
        readings: readings,
        lastReadingAt: lastReadingAt,
        lastContactAt: lastContactAt,
        freshnessSeconds: freshnessSeconds,
      );
}

class SiteRef {
  const SiteRef({required this.id, this.code, this.name});
  final String id;
  final String? code, name;
  factory SiteRef.fromJson(Map<String, dynamic> j) => SiteRef(id: j['id'] as String, code: j['code'] as String?, name: j['name'] as String?);
  Map<String, dynamic> toJson() => {'id': id, 'code': code, 'name': name};
}

class Pole {
  const Pole({
    required this.id,
    required this.poleCode,
    required this.locationText,
    required this.state,
    this.name,
    this.latitude,
    this.longitude,
    this.coordinatesVerified = false,
    this.site,
    this.isDemo = false,
    this.monitoringEnabled = true,
    this.installationDate,
    this.installationNotes,
    this.deviceId,
    this.distanceKm,
    this.config = const {},
  });

  final String id, poleCode, locationText;
  final String? name, installationDate, installationNotes, deviceId;
  final double? latitude, longitude, distanceKm;
  final bool coordinatesVerified, isDemo, monitoringEnabled;
  final SiteRef? site;
  final PoleState state;
  final Map<String, dynamic> config;

  bool get hasCoordinates => latitude != null && longitude != null;
  String get displayName => name == null || name!.isEmpty ? poleCode : '$poleCode · $name';

  factory Pole.fromJson(Map<String, dynamic> j) => Pole(
        id: j['id'] as String,
        poleCode: j['poleCode'] as String,
        name: j['name'] as String?,
        locationText: j['locationText'] as String? ?? '',
        latitude: _num(j['latitude']),
        longitude: _num(j['longitude']),
        coordinatesVerified: j['coordinatesVerified'] as bool? ?? false,
        site: j['site'] is Map ? SiteRef.fromJson((j['site'] as Map).cast<String, dynamic>()) : null,
        isDemo: j['isDemo'] as bool? ?? false,
        monitoringEnabled: j['monitoringEnabled'] as bool? ?? true,
        installationDate: j['installationDate'] as String?,
        installationNotes: j['installationNotes'] as String?,
        deviceId: j['deviceId'] as String?,
        distanceKm: _num(j['distanceKm']),
        config: (j['config'] as Map?)?.cast<String, dynamic>() ?? const {},
        state: PoleState.fromJson((j['state'] as Map).cast<String, dynamic>()),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'poleCode': poleCode,
        'name': name,
        'locationText': locationText,
        'latitude': latitude,
        'longitude': longitude,
        'coordinatesVerified': coordinatesVerified,
        'site': site?.toJson(),
        'isDemo': isDemo,
        'monitoringEnabled': monitoringEnabled,
        'installationDate': installationDate,
        'installationNotes': installationNotes,
        'deviceId': deviceId,
        'distanceKm': distanceKm,
        'config': config,
        'state': state.toJson(),
      };

  Pole withState(PoleState s) => _copy(state: s, distanceKm: distanceKm);

  /// Same pole with a distance from a nearby search attached.
  Pole withDistance(double? km) => _copy(state: state, distanceKm: km);

  Pole _copy({required PoleState state, required double? distanceKm}) => Pole(
        id: id, poleCode: poleCode, name: name, locationText: locationText, latitude: latitude, longitude: longitude,
        coordinatesVerified: coordinatesVerified, site: site, isDemo: isDemo, monitoringEnabled: monitoringEnabled,
        installationDate: installationDate, installationNotes: installationNotes, deviceId: deviceId, distanceKm: distanceKm,
        config: config, state: state,
      );
}

class StatusCounts {
  const StatusCounts({this.total = 0, this.active = 0, this.partial = 0, this.offline = 0});
  final int total, active, partial, offline;
  factory StatusCounts.fromJson(Map<String, dynamic> j) => StatusCounts(
        total: (j['total'] as num?)?.toInt() ?? 0,
        active: (j['active'] as num?)?.toInt() ?? 0,
        partial: (j['partial'] as num?)?.toInt() ?? 0,
        offline: (j['offline'] as num?)?.toInt() ?? 0,
      );
  factory StatusCounts.fromPoles(Iterable<Pole> poles) {
    var a = 0, p = 0, o = 0;
    for (final x in poles) {
      switch (x.state.status) {
        case PoleStatus.active: a++;
        case PoleStatus.partial: p++;
        case PoleStatus.offline: o++;
      }
    }
    return StatusCounts(total: a + p + o, active: a, partial: p, offline: o);
  }
  int of(PoleStatus s) => switch (s) { PoleStatus.active => active, PoleStatus.partial => partial, PoleStatus.offline => offline };
  Map<String, dynamic> toJson() => {'total': total, 'active': active, 'partial': partial, 'offline': offline};
}

enum AlertSeverity {
  critical('Critical'), warning('Warning'), info('Info');
  const AlertSeverity(this.label);
  final String label;
  static AlertSeverity parse(Object? v) => switch (v) { 'critical' => critical, 'warning' => warning, _ => info };
}

class AlertItem {
  const AlertItem({
    required this.id,
    required this.poleId,
    required this.type,
    required this.severity,
    required this.message,
    required this.createdAt,
    required this.state,
    this.poleCode,
    this.siteId,
    this.lastOccurredAt,
    this.acknowledgedAt,
    this.acknowledgedByName,
    this.resolvedAt,
    this.resolution,
    this.resolutionNote,
    this.occurrenceCount = 1,
    this.notificationState,
  });

  final String id, poleId, type, message, state;
  final String? poleCode, siteId, acknowledgedByName, resolution, resolutionNote, notificationState;
  final AlertSeverity severity;
  final DateTime createdAt;
  final DateTime? lastOccurredAt, acknowledgedAt, resolvedAt;
  final int occurrenceCount;

  bool get isResolved => state == 'resolved';
  bool get isAcknowledged => state == 'acknowledged';

  String get typeLabel => switch (type) {
        'pole_offline' => 'Pole offline',
        'pole_partial' => 'Pole partial',
        'pole_recovered' => 'Pole recovered',
        'missing_sensor_data' => 'Missing sensor data',
        'device_communication_failure' => 'Communication failure',
        'pm_threshold' => 'PM threshold',
        _ => type,
      };

  factory AlertItem.fromJson(Map<String, dynamic> j) => AlertItem(
        id: j['id'] as String,
        poleId: j['poleId'] as String,
        poleCode: j['poleCode'] as String?,
        siteId: j['siteId'] as String?,
        type: j['type'] as String,
        severity: AlertSeverity.parse(j['severity']),
        message: j['message'] as String? ?? '',
        createdAt: _date(j['createdAt']) ?? DateTime.now().toUtc(),
        lastOccurredAt: _date(j['lastOccurredAt']),
        acknowledgedAt: _date(j['acknowledgedAt']),
        acknowledgedByName: (j['acknowledgedBy'] as Map?)?['name'] as String?,
        resolvedAt: _date(j['resolvedAt']),
        resolution: j['resolution'] as String?,
        resolutionNote: j['resolutionNote'] as String?,
        occurrenceCount: (j['occurrenceCount'] as num?)?.toInt() ?? 1,
        notificationState: j['notificationState'] as String?,
        state: j['state'] as String? ?? 'open',
      );
}

class AppUser {
  const AppUser({required this.id, required this.name, required this.email, required this.role, this.status = 'active', this.siteIds = const [], this.lastLoginAt});
  final String id, name, email, role, status;
  final List<String> siteIds;
  final DateTime? lastLoginAt;
  bool get isAdmin => role == 'admin';
  factory AppUser.fromJson(Map<String, dynamic> j) => AppUser(
        id: j['id'] as String,
        name: j['name'] as String,
        email: j['email'] as String,
        role: j['role'] as String,
        status: j['status'] as String? ?? 'active',
        siteIds: _strings(j['siteIds']),
        lastLoginAt: _date(j['lastLoginAt']),
      );
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'email': email, 'role': role, 'status': status, 'siteIds': siteIds};
}

class Site {
  const Site({required this.id, required this.code, required this.name, this.poleCount = 0, this.isDemo = false, this.latitude, this.longitude});
  final String id, code, name;
  final int poleCount;
  final bool isDemo;
  final double? latitude, longitude;
  factory Site.fromJson(Map<String, dynamic> j) => Site(
        id: j['id'] as String,
        code: j['code'] as String,
        name: j['name'] as String,
        poleCount: (j['poleCount'] as num?)?.toInt() ?? 0,
        isDemo: j['isDemo'] as bool? ?? false,
        latitude: _num(j['latitude']),
        longitude: _num(j['longitude']),
      );
}

class StatusHistoryEntry {
  const StatusHistoryEntry({required this.status, required this.reason, required this.changedAt, this.previousStatus, this.missingParameters = const [], this.restored = false});
  final PoleStatus status;
  final PoleStatus? previousStatus;
  final String reason;
  final DateTime changedAt;
  final List<String> missingParameters;
  final bool restored;
  factory StatusHistoryEntry.fromJson(Map<String, dynamic> j) => StatusHistoryEntry(
        status: PoleStatus.parse(j['status']),
        previousStatus: j['previousStatus'] == null ? null : PoleStatus.parse(j['previousStatus']),
        reason: j['reason'] as String? ?? '',
        changedAt: _date(j['changedAt']) ?? DateTime.now().toUtc(),
        missingParameters: _strings(j['missingParameters']),
        restored: j['restored'] as bool? ?? false,
      );
}

class ReadingPoint {
  const ReadingPoint(this.t, this.values);
  final DateTime t;
  final Map<String, double?> values;
}

class ReadingSeries {
  const ReadingSeries({required this.from, required this.to, required this.resolution, required this.points, this.bucketSeconds});
  final DateTime from, to;
  final String resolution;
  final int? bucketSeconds;
  final List<ReadingPoint> points;
  factory ReadingSeries.fromJson(Map<String, dynamic> j) => ReadingSeries(
        from: _date(j['from'])!,
        to: _date(j['to'])!,
        resolution: j['resolution'] as String? ?? 'raw',
        bucketSeconds: (j['bucketSeconds'] as num?)?.toInt(),
        points: [
          for (final p in (j['points'] as List? ?? const []).cast<Map>())
            ReadingPoint(_date(p['t'])!, {for (final k in parameterKeys) k: _num((p['values'] as Map?)?[k])}),
        ],
      );
}

class DashboardSummary {
  const DashboardSummary({required this.poles, required this.unresolvedAlerts, required this.criticalAlerts, this.serverTime});
  final StatusCounts poles;
  final int unresolvedAlerts, criticalAlerts;
  final DateTime? serverTime;
  factory DashboardSummary.fromJson(Map<String, dynamic> j) => DashboardSummary(
        poles: StatusCounts.fromJson((j['poles'] as Map).cast<String, dynamic>()),
        unresolvedAlerts: ((j['unresolvedAlerts'] as Map?)?['total'] as num?)?.toInt() ?? 0,
        criticalAlerts: ((j['unresolvedAlerts'] as Map?)?['critical'] as num?)?.toInt() ?? 0,
        serverTime: _date(j['serverTime']),
      );
  Map<String, dynamic> toJson() => {
        'poles': poles.toJson(),
        'unresolvedAlerts': {'total': unresolvedAlerts, 'critical': criticalAlerts},
        'serverTime': serverTime?.toIso8601String(),
      };
}
