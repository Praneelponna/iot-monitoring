import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/models.dart';

/// Abstract key-value secure storage (lets tests use memory).
abstract class SecureKeyValue {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterSecureKeyValue implements SecureKeyValue {
  // Keychain (iOS) / EncryptedSharedPreferences-backed keystore (Android) / WebCrypto (web).
  final _s = const FlutterSecureStorage();
  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
}

class MemoryKeyValue implements SecureKeyValue {
  final Map<String, String> data = {};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> delete(String key) async => data.remove(key);
}

/// Session credentials live only in secure storage + memory (never shared_preferences).
class SessionStore {
  SessionStore(this._kv);
  final SecureKeyValue _kv;
  static const _key = 'iot_pole_session_v1';

  String? accessToken;
  String? refreshToken;
  AppUser? user;

  bool get hasSession => refreshToken != null && user != null;

  Future<void> load() async {
    try {
      final raw = await _kv.read(_key);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      accessToken = j['accessToken'] as String?;
      refreshToken = j['refreshToken'] as String?;
      user = j['user'] == null ? null : AppUser.fromJson((j['user'] as Map).cast<String, dynamic>());
    } catch (_) {
      await clear(); // corrupted entry: start clean
    }
  }

  Future<void> saveFromAuthResponse(Map<String, dynamic> j) async {
    accessToken = j['accessToken'] as String?;
    refreshToken = j['refreshToken'] as String?;
    if (j['user'] is Map) user = AppUser.fromJson((j['user'] as Map).cast<String, dynamic>());
    await _kv.write(_key, jsonEncode({'accessToken': accessToken, 'refreshToken': refreshToken, 'user': user?.toJson()}));
  }

  Future<void> clear() async {
    accessToken = null;
    refreshToken = null;
    user = null;
    await _kv.delete(_key);
  }
}
