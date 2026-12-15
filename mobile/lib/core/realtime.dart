import 'dart:async';

import 'package:socket_io_client/socket_io_client.dart' as io;

import 'api_client.dart';
import 'config.dart';
import 'session_store.dart';

enum RealtimeStatus { disconnected, connecting, connected }

class RealtimeEvent {
  const RealtimeEvent(this.name, this.data);
  final String name;
  final Map<String, dynamic> data;
}

/// Normalises a Socket.IO event argument to the event's JSON object.
/// socket_io_client 3.x delivers the server's single argument wrapped in a List
/// (`[{...}]`); older versions pass the Map directly. Anything else is ignored.
Map<String, dynamic>? realtimePayload(Object? data) {
  if (data is Map) return data.cast<String, dynamic>();
  if (data is List && data.isNotEmpty && data.first is Map) return (data.first as Map).cast<String, dynamic>();
  return null;
}

/// Live channel to the backend. Abstract so tests can drive events directly.
abstract class RealtimeChannel {
  Stream<RealtimeEvent> get events;
  Stream<RealtimeStatus> get statusChanges;
  RealtimeStatus get status;

  /// server time − device time (corrects freshness on devices with wrong clocks).
  Duration get serverOffset;
  void connect();
  void disconnect();
  void dispose();
}

const realtimeEventNames = [
  'pole.reading.updated',
  'pole.status.changed',
  'pole.metadata.updated',
  'alert.created',
  'alert.updated',
  'alert.resolved',
];

/// Socket.IO implementation. Reconnects with exponential backoff (handled by the client),
/// supplies a fresh access token on every attempt, and refreshes the session when the
/// server reports the token expired.
class SocketRealtimeChannel implements RealtimeChannel {
  SocketRealtimeChannel(this._session, this._api, {this.onSessionInvalid});

  final SessionStore _session;
  final ApiClient _api;
  final void Function()? onSessionInvalid;

  final _events = StreamController<RealtimeEvent>.broadcast();
  final _status = StreamController<RealtimeStatus>.broadcast();
  io.Socket? _socket;
  RealtimeStatus _current = RealtimeStatus.disconnected;
  Duration _offset = Duration.zero;
  bool _wantConnected = false;

  @override
  Stream<RealtimeEvent> get events => _events.stream;
  @override
  Stream<RealtimeStatus> get statusChanges => _status.stream;
  @override
  RealtimeStatus get status => _current;
  @override
  Duration get serverOffset => _offset;

  void _set(RealtimeStatus s) {
    if (_current == s) return;
    _current = s;
    _status.add(s);
  }

  @override
  void connect() {
    _wantConnected = true;
    if (_socket != null) {
      if (!(_socket!.connected)) _socket!.connect();
      return;
    }
    _set(RealtimeStatus.connecting);
    final socket = io.io(
      AppConfig.realtimeUrl,
      io.OptionBuilder()
          .setPath('/realtime')
          .setTransports(['websocket'])
          .disableAutoConnect()
          .enableReconnection()
          .setReconnectionDelay(1000)
          .setReconnectionDelayMax(15000)
          .setRandomizationFactor(0.5)
          .enableForceNew()
          .setAuthFn((cb) => cb({'token': _session.accessToken ?? ''}))
          .build(),
    );
    socket.onConnect((_) => _set(RealtimeStatus.connected));
    socket.onReconnectAttempt((_) => _set(RealtimeStatus.connecting));
    socket.onDisconnect((reason) async {
      _set(RealtimeStatus.disconnected);
      // Server-initiated disconnect: token expired or access changed. Refresh, then rejoin.
      if (reason == 'io server disconnect' && _wantConnected) await _refreshAndReconnect();
    });
    socket.onConnectError((err) async {
      _set(RealtimeStatus.disconnected);
      final msg = realtimePayload(err)?['message']?.toString() ?? err?.toString();
      if (msg != null && (msg.contains('token_expired') || msg.contains('unauthorized'))) {
        await _refreshAndReconnect();
      } else if (msg != null && msg.contains('account_disabled')) {
        _wantConnected = false;
        onSessionInvalid?.call();
      }
    });
    socket.on('server.hello', (data) {
      final p = realtimePayload(data);
      final t = p == null ? null : DateTime.tryParse('${p['serverTime']}');
      if (t != null) _offset = t.difference(DateTime.now());
    });
    for (final name in realtimeEventNames) {
      socket.on(name, (data) {
        final p = realtimePayload(data);
        if (p != null) _events.add(RealtimeEvent(name, p));
      });
    }
    _socket = socket;
    socket.connect();
  }

  Future<void> _refreshAndReconnect() async {
    final ok = await _api.refreshSession();
    if (!ok) {
      if (!_session.hasSession) {
        _wantConnected = false;
        onSessionInvalid?.call();
      }
      return; // network problem: the client's own backoff keeps retrying
    }
    if (_wantConnected && !(_socket?.connected ?? false)) {
      _set(RealtimeStatus.connecting);
      _socket?.connect();
    }
  }

  @override
  void disconnect() {
    _wantConnected = false;
    _socket?.dispose();
    _socket = null;
    _set(RealtimeStatus.disconnected);
  }

  @override
  void dispose() {
    disconnect();
    _events.close();
    _status.close();
  }
}

/// Test / offline implementation.
class FakeRealtimeChannel implements RealtimeChannel {
  final _events = StreamController<RealtimeEvent>.broadcast();
  final _status = StreamController<RealtimeStatus>.broadcast();
  RealtimeStatus _current = RealtimeStatus.disconnected;
  @override
  Stream<RealtimeEvent> get events => _events.stream;
  @override
  Stream<RealtimeStatus> get statusChanges => _status.stream;
  @override
  RealtimeStatus get status => _current;
  @override
  Duration get serverOffset => Duration.zero;
  void emit(String name, Map<String, dynamic> data) => _events.add(RealtimeEvent(name, data));
  void setStatus(RealtimeStatus s) {
    _current = s;
    _status.add(s);
  }

  @override
  void connect() => setStatus(RealtimeStatus.connected);
  @override
  void disconnect() => setStatus(RealtimeStatus.disconnected);
  @override
  void dispose() {
    _events.close();
    _status.close();
  }
}
