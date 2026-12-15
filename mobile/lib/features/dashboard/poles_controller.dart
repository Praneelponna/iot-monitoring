import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/providers.dart';
import '../../core/realtime.dart';
import '../../models/models.dart';
import '../authentication/auth_controller.dart';

/// Where the data on screen came from — drives the "live / stale / offline" indicator.
enum DataSource { none, live, cache }

class PolesState {
  const PolesState({
    this.byId = const {},
    this.loading = false,
    this.error,
    this.source = DataSource.none,
    this.syncedAt,
    this.unresolvedAlerts,
    this.criticalAlerts = 0,
    this.realtime = RealtimeStatus.disconnected,
  });

  final Map<String, Pole> byId;
  final bool loading;
  final ApiException? error;
  final DataSource source;

  /// Last time authoritative data was received (REST refresh or realtime event).
  final DateTime? syncedAt;
  final int? unresolvedAlerts;
  final int criticalAlerts;
  final RealtimeStatus realtime;

  bool get isLive => source == DataSource.live && realtime == RealtimeStatus.connected;
  StatusCounts get counts => StatusCounts.fromPoles(byId.values);

  PolesState copyWith({
    Map<String, Pole>? byId,
    bool? loading,
    ApiException? error,
    bool clearError = false,
    DataSource? source,
    DateTime? syncedAt,
    int? unresolvedAlerts,
    int? criticalAlerts,
    RealtimeStatus? realtime,
  }) =>
      PolesState(
        byId: byId ?? this.byId,
        loading: loading ?? this.loading,
        error: clearError ? null : (error ?? this.error),
        source: source ?? this.source,
        syncedAt: syncedAt ?? this.syncedAt,
        unresolvedAlerts: unresolvedAlerts ?? this.unresolvedAlerts,
        criticalAlerts: criticalAlerts ?? this.criticalAlerts,
        realtime: realtime ?? this.realtime,
      );
}

final polesControllerProvider = NotifierProvider<PolesController, PolesState>(PolesController.new);

/// Single source of truth for pole data on the device.
/// REST provides authoritative snapshots; realtime events patch them in between.
class PolesController extends Notifier<PolesState> {
  static const _cacheKey = 'poles';
  StreamSubscription<RealtimeEvent>? _eventsSub;
  StreamSubscription<RealtimeStatus>? _statusSub;
  Timer? _summaryDebounce;
  Timer? _refreshDebounce;

  @override
  PolesState build() {
    // Rebuilt from scratch whenever the signed-in user changes (no data leaks across accounts).
    if (ref.watch(currentUserProvider) == null) return const PolesState();
    final rt = ref.watch(realtimeProvider);
    _eventsSub = rt.events.listen(apply);
    _statusSub = rt.statusChanges.listen((s) {
      final was = state.realtime;
      state = state.copyWith(realtime: s);
      // Reconnected: fetch the authoritative state (events may have been missed).
      if (s == RealtimeStatus.connected && was != RealtimeStatus.connected) _scheduleRefresh(immediate: true);
    });
    ref.onDispose(() {
      _eventsSub?.cancel();
      _statusSub?.cancel();
      _summaryDebounce?.cancel();
      _refreshDebounce?.cancel();
    });
    Future.microtask(() async {
      await _loadCache();
      await refresh();
      rt.connect();
    });
    return PolesState(realtime: rt.status, loading: true);
  }

  Future<void> _loadCache() async {
    final cached = await ref.read(cacheStoreProvider).get(_cacheKey);
    if (cached == null || state.source == DataSource.live) return;
    try {
      final data = (cached.value as Map).cast<String, dynamic>();
      final poles = [for (final p in (data['poles'] as List).cast<Map>()) Pole.fromJson(p.cast<String, dynamic>())];
      state = state.copyWith(
        byId: {for (final p in poles) p.id: p},
        source: DataSource.cache,
        syncedAt: cached.savedAt,
        unresolvedAlerts: (data['unresolvedAlerts'] as num?)?.toInt(),
      );
    } catch (_) {/* ignore corrupt cache */}
  }

  Future<void> refresh() async {
    state = state.copyWith(loading: true, clearError: true);
    final repo = ref.read(polesRepositoryProvider);
    try {
      final results = await Future.wait([repo.list(), repo.summary()]);
      final list = results[0] as ({List<Pole> poles, DateTime? serverTime});
      final summary = results[1] as DashboardSummary;
      state = state.copyWith(
        byId: {for (final p in list.poles) p.id: p},
        loading: false,
        source: DataSource.live,
        syncedAt: DateTime.now().toUtc(),
        unresolvedAlerts: summary.unresolvedAlerts,
        criticalAlerts: summary.criticalAlerts,
      );
      await ref.read(cacheStoreProvider).put(_cacheKey, {
        'poles': [for (final p in list.poles) p.toJson()],
        'unresolvedAlerts': summary.unresolvedAlerts,
      });
    } catch (e) {
      final err = ApiException.from(e);
      if (state.source != DataSource.live || err.isNetwork) {
        if (state.byId.isEmpty) await _loadCache();
        state = state.copyWith(loading: false, error: err, source: state.byId.isEmpty ? DataSource.none : DataSource.cache);
      } else {
        state = state.copyWith(loading: false, error: err);
      }
    }
  }

  /// Applies a realtime event to the local store.
  void apply(RealtimeEvent e) {
    final d = e.data;
    final id = d['poleId'] as String?;
    switch (e.name) {
      case 'pole.reading.updated':
        final existing = id == null ? null : state.byId[id];
        if (existing == null || d['state'] is! Map) {
          _scheduleRefresh();
          return;
        }
        _put(existing.withState(PoleState.fromJson((d['state'] as Map).cast<String, dynamic>())));
      case 'pole.status.changed':
        final existing = id == null ? null : state.byId[id];
        if (existing == null) {
          _scheduleRefresh();
          return;
        }
        _put(existing.withState(existing.state.copyWithStatus(
          status: PoleStatus.parse(d['status']),
          reason: d['reason'] as String? ?? '',
          missing: ((d['missingParameters'] as List?) ?? const []).cast<String>(),
          changedAt: DateTime.tryParse('${d['changedAt']}'),
        )));
      case 'pole.metadata.updated':
        if (id != null) _refetchOne(id);
      case 'alert.created' || 'alert.resolved' || 'alert.updated':
        _scheduleSummary();
    }
  }

  void _put(Pole p) {
    state = state.copyWith(byId: {...state.byId, p.id: p}, syncedAt: DateTime.now().toUtc(), source: DataSource.live);
  }

  Future<void> _refetchOne(String id) async {
    try {
      final p = await ref.read(polesRepositoryProvider).get(id);
      _put(p);
    } on ApiException catch (e) {
      if (e.statusCode == 404) state = state.copyWith(byId: {...state.byId}..remove(id));
    }
  }

  void _scheduleSummary() {
    _summaryDebounce?.cancel();
    _summaryDebounce = Timer(const Duration(milliseconds: 800), () async {
      try {
        final s = await ref.read(polesRepositoryProvider).summary();
        state = state.copyWith(unresolvedAlerts: s.unresolvedAlerts, criticalAlerts: s.criticalAlerts);
      } catch (_) {}
    });
  }

  void _scheduleRefresh({bool immediate = false}) {
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(immediate ? Duration.zero : const Duration(seconds: 1), refresh);
  }
}

/// Dashboard filter: status chip + free-text search.
class PoleFilter {
  const PoleFilter({this.status, this.query = ''});
  final PoleStatus? status;
  final String query;
}

final poleFilterProvider = NotifierProvider<PoleFilterController, PoleFilter>(PoleFilterController.new);

class PoleFilterController extends Notifier<PoleFilter> {
  @override
  PoleFilter build() {
    // Per-account UI state: reset on sign-out / account switch so a previous user's
    // filter or search never silently hides poles from the next user.
    ref.watch(currentUserProvider.select((u) => u?.id));
    return const PoleFilter();
  }
  void setStatus(PoleStatus? s) => state = PoleFilter(status: s, query: state.query);
  void setQuery(String q) => state = PoleFilter(status: state.status, query: q);
}

/// Pure filtering/sorting (unit-tested): problems first, then by Pole ID.
List<Pole> filterPoles(Iterable<Pole> poles, PoleFilter f) {
  final q = f.query.trim().toLowerCase();
  final out = poles.where((p) {
    if (f.status != null && p.state.status != f.status) return false;
    if (q.isEmpty) return true;
    return p.poleCode.toLowerCase().contains(q) ||
        (p.name?.toLowerCase().contains(q) ?? false) ||
        p.locationText.toLowerCase().contains(q) ||
        (p.site?.name?.toLowerCase().contains(q) ?? false);
  }).toList()
    ..sort((a, b) {
      final r = a.state.status.severityRank.compareTo(b.state.status.severityRank);
      return r != 0 ? r : a.poleCode.compareTo(b.poleCode);
    });
  return out;
}

final filteredPolesProvider = Provider<List<Pole>>((ref) {
  final poles = ref.watch(polesControllerProvider.select((s) => s.byId));
  return filterPoles(poles.values, ref.watch(poleFilterProvider));
});
