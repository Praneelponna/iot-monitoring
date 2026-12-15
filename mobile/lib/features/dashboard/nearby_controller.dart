import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../services/location_service.dart';
import '../authentication/auth_controller.dart';
import '../settings/settings_controller.dart';

enum NearbyPhase { idle, locating, loading, ready, failed }

class NearbyState {
  const NearbyState({this.phase = NearbyPhase.idle, this.poles = const [], this.failure, this.error, this.radiusKm, this.checkedAt, this.latitude, this.longitude});
  final NearbyPhase phase;

  /// Nearby poles with distance from the server. Live status comes from the poles store.
  final List<Pole> poles;
  final LocationFailure? failure;
  final ApiException? error;
  final double? radiusKm;
  final DateTime? checkedAt;
  final double? latitude, longitude;

  bool get busy => phase == NearbyPhase.locating || phase == NearbyPhase.loading;
}

final nearbyControllerProvider = NotifierProvider<NearbyController, NearbyState>(NearbyController.new);

/// "Poles near me". Location is requested only when the user taps the button,
/// read once, sent to the API in the request body, and kept in memory only.
/// There is no background or continuous tracking.
class NearbyController extends Notifier<NearbyState> {
  @override
  NearbyState build() {
    ref.watch(currentUserProvider); // reset on sign-out / account switch
    return const NearbyState();
  }

  Future<void> locate() async {
    if (state.busy) return;
    final radius = ref.read(settingsProvider).nearbyRadiusKm;
    state = NearbyState(phase: NearbyPhase.locating, poles: state.poles, radiusKm: radius);
    final pos = await ref.read(locationServiceProvider).currentPosition();
    if (!pos.ok) {
      state = NearbyState(phase: NearbyPhase.failed, failure: pos.failure, radiusKm: radius);
      return;
    }
    await _search(pos.latitude!, pos.longitude!, radius);
  }

  /// Re-run with a new radius using the last position (no new location request).
  Future<void> changeRadius(double km) async {
    await ref.read(settingsProvider.notifier).setNearbyRadius(km);
    if (state.latitude != null && state.longitude != null) await _search(state.latitude!, state.longitude!, km);
  }

  Future<void> _search(double lat, double lng, double radius) async {
    state = NearbyState(phase: NearbyPhase.loading, poles: state.poles, radiusKm: radius, latitude: lat, longitude: lng);
    try {
      final poles = await ref.read(polesRepositoryProvider).nearby(lat, lng, radius);
      state = NearbyState(phase: NearbyPhase.ready, poles: poles, radiusKm: radius, checkedAt: DateTime.now().toUtc(), latitude: lat, longitude: lng);
    } catch (e) {
      state = NearbyState(phase: NearbyPhase.failed, error: ApiException.from(e), radiusKm: radius, latitude: lat, longitude: lng);
    }
  }

  void clear() => state = const NearbyState();
}

String locationFailureText(LocationFailure f) => switch (f) {
      LocationFailure.serviceDisabled => 'Location services are turned off. Turn them on to find poles near you.',
      LocationFailure.denied => 'Location permission was not granted. You can still browse all your assigned poles.',
      LocationFailure.deniedForever => 'Location permission is blocked. Enable it in system settings to find nearby poles.',
      LocationFailure.timeout => 'Could not get a location fix in time. Try again in an open area.',
      LocationFailure.unavailable => 'Your location is not available on this device right now.',
    };
