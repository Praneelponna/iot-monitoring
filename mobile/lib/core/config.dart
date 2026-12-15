/// Build-time configuration via --dart-define (never hard-coded credentials).
///
///   flutter run --dart-define=API_BASE_URL=https://api.example.com \
///               --dart-define=WEBSOCKET_URL=https://api.example.com
///
/// See docs/setup.md for every key.
abstract final class AppConfig {
  static const apiBaseUrl = String.fromEnvironment('API_BASE_URL', defaultValue: 'http://localhost:8080');

  /// Socket.IO origin (path /realtime). Defaults to the API origin.
  static const websocketUrl = String.fromEnvironment('WEBSOCKET_URL', defaultValue: '');

  /// Map tiles. Defaults to OpenStreetMap's public tiles, which are for light use only —
  /// production deployments should use a tile provider with an API key.
  static const mapsTileUrl = String.fromEnvironment('MAPS_TILE_URL', defaultValue: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png');
  static const mapsApiKey = String.fromEnvironment('MAPS_API_KEY', defaultValue: '');
  static const mapsAttribution = String.fromEnvironment('MAPS_ATTRIBUTION', defaultValue: '© OpenStreetMap contributors');

  /// Firebase Cloud Messaging (optional). Push is disabled unless all values are supplied.
  static const enablePush = bool.fromEnvironment('ENABLE_PUSH', defaultValue: false);
  static const fcmApiKey = String.fromEnvironment('FCM_API_KEY', defaultValue: '');
  static const fcmAppId = String.fromEnvironment('FCM_APP_ID', defaultValue: '');
  static const fcmSenderId = String.fromEnvironment('FCM_SENDER_ID', defaultValue: '');
  static const fcmProjectId = String.fromEnvironment('FCM_PROJECT_ID', defaultValue: '');

  static String get realtimeUrl => websocketUrl.isNotEmpty ? websocketUrl : apiBaseUrl;
  static String get tileUrl => mapsTileUrl.replaceAll('{apiKey}', mapsApiKey);
  static bool get pushConfigured =>
      enablePush && fcmApiKey.isNotEmpty && fcmAppId.isNotEmpty && fcmSenderId.isNotEmpty && fcmProjectId.isNotEmpty;
}
