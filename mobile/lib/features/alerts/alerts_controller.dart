import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../authentication/auth_controller.dart';

class AlertFilter {
  const AlertFilter({this.state = 'unresolved', this.severity});
  final String state; // open | acknowledged | unresolved | resolved | all
  final AlertSeverity? severity;
}

class AlertsState {
  const AlertsState({this.filter = const AlertFilter(), this.items = const [], this.loading = false, this.error, this.loadedAt});
  final AlertFilter filter;
  final List<AlertItem> items;
  final bool loading;
  final ApiException? error;
  final DateTime? loadedAt;
  AlertsState copyWith({AlertFilter? filter, List<AlertItem>? items, bool? loading, ApiException? error, bool clearError = false, DateTime? loadedAt}) => AlertsState(
        filter: filter ?? this.filter,
        items: items ?? this.items,
        loading: loading ?? this.loading,
        error: clearError ? null : error ?? this.error,
        loadedAt: loadedAt ?? this.loadedAt,
      );
}

final alertsControllerProvider = NotifierProvider<AlertsController, AlertsState>(AlertsController.new);

/// Alert inbox. Reloads (debounced) whenever the realtime channel reports alert changes.
class AlertsController extends Notifier<AlertsState> {
  Timer? _debounce;
  StreamSubscription<dynamic>? _sub;

  @override
  AlertsState build() {
    if (ref.watch(currentUserProvider) == null) return const AlertsState();
    _sub = ref.watch(realtimeProvider).events.where((e) => e.name.startsWith('alert.')).listen((_) => _scheduleReload());
    ref.onDispose(() {
      _sub?.cancel();
      _debounce?.cancel();
    });
    Future.microtask(load);
    return const AlertsState(loading: true);
  }

  void _scheduleReload() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 700), load);
  }

  Future<void> load() async {
    state = state.copyWith(loading: true, clearError: true);
    final f = state.filter;
    try {
      final items = await ref.read(alertsRepositoryProvider).list(state: f.state, severity: f.severity?.name, limit: 200);
      if (!identical(f, state.filter)) return; // filter changed while loading
      state = state.copyWith(items: items, loading: false, loadedAt: DateTime.now().toUtc());
    } catch (e) {
      state = state.copyWith(loading: false, error: ApiException.from(e));
    }
  }

  void setFilter(AlertFilter f) {
    state = state.copyWith(filter: f, items: const []);
    load();
  }

  Future<void> acknowledge(String id) async {
    final updated = await ref.read(alertsRepositoryProvider).acknowledge(id);
    _replace(updated);
  }

  Future<void> resolve(String id, {String? note}) async {
    final updated = await ref.read(alertsRepositoryProvider).resolve(id, note: note);
    _replace(updated);
  }

  void _replace(AlertItem a) {
    final keep = switch (state.filter.state) {
      'open' => a.state == 'open',
      'acknowledged' => a.state == 'acknowledged',
      'unresolved' => !a.isResolved,
      'resolved' => a.isResolved,
      _ => true,
    };
    state = state.copyWith(items: [
      for (final x in state.items)
        if (x.id != a.id) x else if (keep) a,
    ]);
  }
}

/// Unresolved + recent alerts for one pole (details screen).
final poleAlertsProvider = FutureProvider.autoDispose.family<List<AlertItem>, String>((ref, poleId) async {
  // Re-fetch when alert events for this pole arrive.
  final sub = ref.watch(realtimeProvider).events.where((e) => e.name.startsWith('alert.') && e.data['poleId'] == poleId).listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref.read(alertsRepositoryProvider).list(state: 'all', poleId: poleId, limit: 20);
});
