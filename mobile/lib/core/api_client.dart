import 'dart:async';

import 'package:dio/dio.dart';

import 'config.dart';
import 'session_store.dart';

/// Normalised API error. `isNetwork` = could not reach the server (show cached data).
class ApiException implements Exception {
  ApiException(this.message, {this.statusCode, this.code, this.isNetwork = false});
  final String message;
  final int? statusCode;
  final String? code;
  final bool isNetwork;

  bool get isUnauthorized => statusCode == 401;

  static ApiException from(Object e) {
    if (e is ApiException) return e;
    if (e is DioException) {
      final data = e.response?.data;
      final err = data is Map ? data['error'] : null;
      if (err is Map) {
        return ApiException(err['message']?.toString() ?? 'Request failed', statusCode: e.response?.statusCode, code: err['code']?.toString());
      }
      switch (e.type) {
        case DioExceptionType.connectionError:
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.sendTimeout:
          return ApiException('Cannot reach the server. Check your connection.', isNetwork: true);
        default:
          if (e.response == null) return ApiException('Cannot reach the server. Check your connection.', isNetwork: true);
          return ApiException('Server error (${e.response?.statusCode})', statusCode: e.response?.statusCode);
      }
    }
    return ApiException(e.toString());
  }

  @override
  String toString() => message;
}

/// HTTP client for the backend. All data goes through the REST API — the app never
/// talks to the database. Attaches the access token and transparently refreshes it once.
class ApiClient {
  ApiClient(this._session, {Dio? dio, String? baseUrl})
      : dio = dio ??
            Dio(BaseOptions(
              baseUrl: '${baseUrl ?? AppConfig.apiBaseUrl}/api/v1',
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 20),
              contentType: 'application/json',
            )) {
    this.dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) {
        final token = _session.accessToken;
        if (token != null && options.extra['skipAuth'] != true) options.headers['Authorization'] = 'Bearer $token';
        handler.next(options);
      },
      onError: (error, handler) async {
        final code = (error.response?.data is Map) ? (error.response!.data['error']?['code']) : null;
        final retried = error.requestOptions.extra['retried'] == true;
        if (error.response?.statusCode == 401 && code == 'token_expired' && !retried) {
          final ok = await refreshSession();
          if (ok) {
            final opts = error.requestOptions..extra['retried'] = true;
            opts.headers['Authorization'] = 'Bearer ${_session.accessToken}';
            try {
              return handler.resolve(await this.dio.fetch(opts));
            } on DioException catch (e) {
              return handler.next(e);
            }
          }
        }
        if (error.response?.statusCode == 401 && code != 'invalid_credentials') onSessionInvalid?.call();
        handler.next(error);
      },
    ));
  }

  final Dio dio;
  final SessionStore _session;
  Future<bool>? _refreshing;

  /// Called when the session can no longer be refreshed (expired, revoked, disabled).
  void Function()? onSessionInvalid;

  /// Single-flight refresh shared by REST and realtime reconnects.
  Future<bool> refreshSession() {
    return _refreshing ??= _doRefresh().whenComplete(() => _refreshing = null);
  }

  Future<bool> _doRefresh() async {
    final rt = _session.refreshToken;
    if (rt == null) return false;
    try {
      final res = await dio.post<Map<String, dynamic>>('/auth/refresh', data: {'refreshToken': rt}, options: Options(extra: {'skipAuth': true}));
      await _session.saveFromAuthResponse(res.data!);
      return true;
    } on DioException catch (e) {
      // Network failure ≠ invalid session: keep the session so the app works when back online.
      if (e.response == null) return false;
      await _session.clear();
      return false;
    }
  }

  Future<T> get<T>(String path, {Map<String, dynamic>? query}) => _wrap(() => dio.get<T>(path, queryParameters: query));
  Future<T> post<T>(String path, {Object? data}) => _wrap(() => dio.post<T>(path, data: data ?? const <String, dynamic>{}));
  Future<T> patch<T>(String path, {Object? data}) => _wrap(() => dio.patch<T>(path, data: data));
  Future<T> put<T>(String path, {Object? data}) => _wrap(() => dio.put<T>(path, data: data));
  Future<T> delete<T>(String path, {Object? data}) => _wrap(() => dio.delete<T>(path, data: data));

  Future<T> _wrap<T>(Future<Response<T>> Function() call) async {
    try {
      return (await call()).data as T;
    } catch (e) {
      throw ApiException.from(e);
    }
  }
}
