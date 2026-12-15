import 'package:geolocator/geolocator.dart';

enum LocationFailure { serviceDisabled, denied, deniedForever, timeout, unavailable }

class LocationResult {
  const LocationResult.ok(this.latitude, this.longitude) : failure = null;
  const LocationResult.failed(this.failure)
      : latitude = null,
        longitude = null;
  final double? latitude, longitude;
  final LocationFailure? failure;
  bool get ok => failure == null;
}

/// One-shot location lookup, only when the user asks for nearby poles.
/// No background or continuous tracking.
abstract class LocationService {
  Future<LocationResult> currentPosition();
  Future<void> openSettings();
}

class GeolocatorLocationService implements LocationService {
  @override
  Future<LocationResult> currentPosition() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return const LocationResult.failed(LocationFailure.serviceDisabled);
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied) return const LocationResult.failed(LocationFailure.denied);
      if (perm == LocationPermission.deniedForever) return const LocationResult.failed(LocationFailure.deniedForever);
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)),
      );
      return LocationResult.ok(pos.latitude, pos.longitude);
    } on Exception catch (e) {
      return LocationResult.failed(e.toString().contains('TimeoutException') ? LocationFailure.timeout : LocationFailure.unavailable);
    }
  }

  @override
  Future<void> openSettings() => Geolocator.openAppSettings();
}
