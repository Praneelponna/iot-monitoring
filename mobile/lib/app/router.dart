import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/admin/admin_screen.dart';
import '../features/alerts/alerts_screen.dart';
import '../features/authentication/auth_controller.dart';
import '../features/authentication/login_screen.dart';
import '../features/dashboard/dashboard_screen.dart';
import '../features/map/map_screen.dart';
import '../features/poles/pole_details_screen.dart';
import '../features/settings/settings_screen.dart';
import 'shell.dart';

final _rootKey = GlobalKey<NavigatorState>(debugLabel: 'root');

/// Rebuilt when the signed-in role changes, so admins and site workers get
/// different destinations and nothing from the previous session survives.
final routerProvider = Provider<GoRouter>((ref) {
  final role = ref.watch(currentUserProvider.select((u) => u?.role));
  final signedIn = role != null;
  final isAdmin = role == 'admin';

  final router = GoRouter(
    navigatorKey: _rootKey,
    initialLocation: signedIn ? '/dashboard' : '/login',
    redirect: (context, state) {
      final atLogin = state.matchedLocation == '/login';
      if (!signedIn) return atLogin ? null : '/login';
      if (atLogin) return '/dashboard';
      if (!isAdmin && state.matchedLocation.startsWith('/admin')) return '/dashboard';
      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      GoRoute(
        path: '/poles/:id',
        parentNavigatorKey: _rootKey,
        builder: (_, s) => PoleDetailsScreen(poleId: s.pathParameters['id']!),
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) => AppShell(shell: shell, isAdmin: isAdmin),
        branches: [
          StatefulShellBranch(routes: [GoRoute(path: '/dashboard', builder: (_, _) => const DashboardScreen())]),
          StatefulShellBranch(routes: [
            GoRoute(path: '/map', builder: (_, s) => MapScreen(key: ValueKey(s.uri.queryParameters['pole']), focusPoleId: s.uri.queryParameters['pole'])),
          ]),
          StatefulShellBranch(routes: [GoRoute(path: '/alerts', builder: (_, _) => const AlertsScreen())]),
          if (isAdmin) StatefulShellBranch(routes: [GoRoute(path: '/admin', builder: (_, _) => const AdminScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen())]),
        ],
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
