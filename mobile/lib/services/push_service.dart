import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config.dart';
import '../core/providers.dart';

/// Push message shown as an in-app banner when the app is in the foreground.
class ForegroundPush {
  const ForegroundPush(this.title, this.body, this.poleId);
  final String title, body;
  final String? poleId;
}

final pushServiceProvider = Provider<PushService>((ref) => PushService(ref));

/// Firebase Cloud Messaging integration.
///
/// Disabled unless ENABLE_PUSH and the FCM_* dart-defines are supplied (see docs/setup.md).
/// Without them the app works normally and alerts still arrive in real time over the
/// WebSocket while the app is open. Delivery through FCM has NOT been verified in this
/// build because no Firebase project credentials were available.
class PushService {
  PushService(this._ref);
  final Ref _ref;
  final _foreground = StreamController<ForegroundPush>.broadcast();
  String? currentToken;
  bool _initialised = false;

  Stream<ForegroundPush> get foregroundMessages => _foreground.stream;
  bool get enabled => AppConfig.pushConfigured && !kIsWeb;

  Future<void> registerAfterLogin() async {
    if (!enabled) return;
    try {
      if (!_initialised) {
        await Firebase.initializeApp(
          options: const FirebaseOptions(
            apiKey: AppConfig.fcmApiKey,
            appId: AppConfig.fcmAppId,
            messagingSenderId: AppConfig.fcmSenderId,
            projectId: AppConfig.fcmProjectId,
          ),
        );
        FirebaseMessaging.onMessage.listen((m) {
          final n = m.notification;
          if (n != null) _foreground.add(ForegroundPush(n.title ?? 'Alert', n.body ?? '', m.data['poleId'] as String?));
        });
        // getToken/onTokenRefresh return FCM registration tokens, which is what the backend's
        // Admin SDK multicast send expects. firebase_messaging 17 deprecates them in favour of
        // register()/onRegistered (Firebase Installation IDs); migrate both sides together.
        // ignore: deprecated_member_use
        FirebaseMessaging.instance.onTokenRefresh.listen(_register);
        _initialised = true;
      }
      final settings = await FirebaseMessaging.instance.requestPermission(alert: true, badge: true, sound: true);
      if (settings.authorizationStatus == AuthorizationStatus.denied) return;
      // ignore: deprecated_member_use
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null) await _register(token);
    } catch (e) {
      debugPrint('Push registration skipped: $e');
    }
  }

  Future<void> _register(String token) async {
    currentToken = token;
    final platform = defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';
    await _ref.read(notificationsRepositoryProvider).registerToken(token, platform);
  }
}
