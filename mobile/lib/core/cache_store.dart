import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Last-known data for offline use. Non-sensitive monitoring data only (no tokens).
/// Every entry carries `savedAt` so the UI can label it as last-known / stale.
class CachedValue<T> {
  const CachedValue(this.value, this.savedAt);
  final T value;
  final DateTime savedAt;
}

abstract class CacheStore {
  Future<void> put(String key, Object? json);
  Future<CachedValue<dynamic>?> get(String key);
  Future<void> clearAll();
}

class PrefsCacheStore implements CacheStore {
  PrefsCacheStore(this._prefs);
  final SharedPreferences _prefs;
  static const _prefix = 'cache.v1.';

  @override
  Future<void> put(String key, Object? json) async {
    await _prefs.setString('$_prefix$key', jsonEncode({'savedAt': DateTime.now().toUtc().toIso8601String(), 'data': json}));
  }

  @override
  Future<CachedValue<dynamic>?> get(String key) async {
    final raw = _prefs.getString('$_prefix$key');
    if (raw == null) return null;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      return CachedValue<dynamic>(j['data'], DateTime.parse(j['savedAt'] as String));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> clearAll() async {
    for (final k in _prefs.getKeys().where((k) => k.startsWith(_prefix)).toList()) {
      await _prefs.remove(k);
    }
  }
}

class MemoryCacheStore implements CacheStore {
  final Map<String, CachedValue<dynamic>> data = {};
  @override
  Future<void> put(String key, Object? json) async => data[key] = CachedValue(jsonDecode(jsonEncode(json)), DateTime.now().toUtc());
  @override
  Future<CachedValue<dynamic>?> get(String key) async => data[key];
  @override
  Future<void> clearAll() async => data.clear();
}
