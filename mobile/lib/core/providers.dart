import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/authentication/auth_controller.dart';
import '../models/models.dart';
import '../services/location_service.dart';
import '../services/repositories.dart';
import 'api_client.dart';
import 'cache_store.dart';
import 'realtime.dart';
import 'session_store.dart';

/// Overridden in main() after async initialisation (and in tests with fakes).
final sessionStoreProvider = Provider<SessionStore>((ref) => throw UnimplementedError('sessionStoreProvider not overridden'));
final cacheStoreProvider = Provider<CacheStore>((ref) => throw UnimplementedError('cacheStoreProvider not overridden'));

final apiClientProvider = Provider<ApiClient>((ref) {
  final api = ApiClient(ref.watch(sessionStoreProvider));
  api.onSessionInvalid = () => ref.read(authControllerProvider.notifier).sessionInvalid();
  return api;
});

final realtimeProvider = Provider<RealtimeChannel>((ref) {
  final ch = SocketRealtimeChannel(
    ref.watch(sessionStoreProvider),
    ref.watch(apiClientProvider),
    onSessionInvalid: () => ref.read(authControllerProvider.notifier).sessionInvalid(),
  );
  ref.onDispose(ch.dispose);
  return ch;
});

final authRepositoryProvider = Provider((ref) => AuthRepository(ref.watch(apiClientProvider)));
final polesRepositoryProvider = Provider((ref) => PolesRepository(ref.watch(apiClientProvider)));
final alertsRepositoryProvider = Provider((ref) => AlertsRepository(ref.watch(apiClientProvider)));
final adminRepositoryProvider = Provider((ref) => AdminRepository(ref.watch(apiClientProvider)));
final notificationsRepositoryProvider = Provider((ref) => NotificationsRepository(ref.watch(apiClientProvider)));
final locationServiceProvider = Provider<LocationService>((ref) => GeolocatorLocationService());

/// Parameter labels / units from the backend registry; falls back to built-in labels
/// (with no units) if it cannot be loaded.
final parametersProvider = FutureProvider<Map<String, ParameterDefinition>>((ref) async {
  try {
    final list = await ref.watch(polesRepositoryProvider).parameters();
    return {for (final p in list) p.key: p};
  } catch (_) {
    return ParameterDefinition.defaults;
  }
});

ParameterDefinition paramDef(Map<String, ParameterDefinition>? defs, String key) =>
    defs?[key] ?? ParameterDefinition.defaults[key]!;

/// Ticks so relative times ("12 s ago") and client-side freshness stay current.
final nowTickerProvider = StreamProvider<DateTime>((ref) => Stream.periodic(const Duration(seconds: 5), (_) => DateTime.now()));

/// Device time corrected by the server clock offset learned from the realtime handshake.
DateTime correctedNow(RealtimeChannel ch) => DateTime.now().add(ch.serverOffset).toUtc();
