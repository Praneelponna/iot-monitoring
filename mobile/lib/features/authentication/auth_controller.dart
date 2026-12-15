import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../services/push_service.dart';

sealed class AuthState {
  const AuthState();
}

class AuthSignedOut extends AuthState {
  const AuthSignedOut([this.message]);
  final String? message;
}

class AuthSignedIn extends AuthState {
  const AuthSignedIn(this.user);
  final AppUser user;
}

final authControllerProvider = NotifierProvider<AuthController, AuthState>(AuthController.new);

/// Current user (null when signed out).
final currentUserProvider = Provider<AppUser?>((ref) {
  final s = ref.watch(authControllerProvider);
  return s is AuthSignedIn ? s.user : null;
});

class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() {
    final session = ref.read(sessionStoreProvider);
    // Session was restored from secure storage in main(); tokens refresh on demand.
    return session.hasSession ? AuthSignedIn(session.user!) : const AuthSignedOut();
  }

  Future<void> login(String email, String password) async {
    final json = await ref.read(authRepositoryProvider).login(email, password);
    await ref.read(sessionStoreProvider).saveFromAuthResponse(json);
    state = AuthSignedIn(ref.read(sessionStoreProvider).user!);
    // Push registration is best-effort and never blocks sign-in.
    ref.read(pushServiceProvider).registerAfterLogin().ignore();
  }

  Future<void> logout() async {
    final session = ref.read(sessionStoreProvider);
    final rt = session.refreshToken;
    if (rt != null) {
      try {
        await ref.read(authRepositoryProvider).logout(rt, pushToken: ref.read(pushServiceProvider).currentToken);
      } on ApiException {
        // Offline logout still clears the device; the server token expires on its own.
      }
    }
    await _clearLocal();
    state = const AuthSignedOut();
  }

  /// Session can no longer be refreshed (expired, revoked or account disabled).
  Future<void> sessionInvalid() async {
    if (state is AuthSignedOut) return;
    await _clearLocal();
    state = const AuthSignedOut('Your session has ended. Please sign in again.');
  }

  Future<void> _clearLocal() async {
    ref.read(realtimeProvider).disconnect();
    await ref.read(sessionStoreProvider).clear();
    await ref.read(cacheStoreProvider).clearAll(); // cached monitoring data is per-user scope
  }
}
