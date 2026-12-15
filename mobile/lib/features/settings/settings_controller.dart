import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-local, non-sensitive UI preferences (survive sign-out; never hold credentials).
abstract class PreferencesStore {
  String? getString(String key);
  Future<void> setString(String key, String value);
}

class SharedPreferencesStore implements PreferencesStore {
  SharedPreferencesStore(this._p);
  final SharedPreferences _p;
  static const _prefix = 'prefs.v1.';
  @override
  String? getString(String key) => _p.getString('$_prefix$key');
  @override
  Future<void> setString(String key, String value) => _p.setString('$_prefix$key', value);
}

class MemoryPreferencesStore implements PreferencesStore {
  final Map<String, String> data = {};
  @override
  String? getString(String key) => data[key];
  @override
  Future<void> setString(String key, String value) async => data[key] = value;
}

final preferencesStoreProvider = Provider<PreferencesStore>((ref) => throw UnimplementedError('preferencesStoreProvider not overridden'));

class AppSettings {
  const AppSettings({this.themeMode = ThemeMode.system, this.nearbyRadiusKm = 2});
  final ThemeMode themeMode;

  /// Radius for "poles near me" (configurable; default 2 km).
  final double nearbyRadiusKm;

  static const radiusOptions = [0.5, 1.0, 2.0, 5.0, 10.0, 25.0];
}

final settingsProvider = NotifierProvider<SettingsController, AppSettings>(SettingsController.new);

class SettingsController extends Notifier<AppSettings> {
  PreferencesStore get _store => ref.read(preferencesStoreProvider);

  @override
  AppSettings build() {
    final store = ref.watch(preferencesStoreProvider);
    final mode = ThemeMode.values.where((m) => m.name == store.getString('themeMode')).firstOrNull ?? ThemeMode.system;
    final radius = double.tryParse(store.getString('nearbyRadiusKm') ?? '') ?? 2;
    return AppSettings(themeMode: mode, nearbyRadiusKm: radius.clamp(0.1, 50).toDouble());
  }

  Future<void> setThemeMode(ThemeMode m) async {
    state = AppSettings(themeMode: m, nearbyRadiusKm: state.nearbyRadiusKm);
    await _store.setString('themeMode', m.name);
  }

  Future<void> setNearbyRadius(double km) async {
    state = AppSettings(themeMode: state.themeMode, nearbyRadiusKm: km);
    await _store.setString('nearbyRadiusKm', '$km');
  }
}
