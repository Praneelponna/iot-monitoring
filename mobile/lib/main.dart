import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/app.dart';
import 'core/cache_store.dart';
import 'core/providers.dart';
import 'core/session_store.dart';
import 'features/settings/settings_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Session tokens live in the platform secure store (Keychain / Android Keystore).
  final session = SessionStore(FlutterSecureKeyValue());
  await session.load();
  // Non-sensitive data only: last-known pole data and UI preferences.
  final prefs = await SharedPreferences.getInstance();

  runApp(
    ProviderScope(
      // Errors are surfaced in the UI with explicit Retry buttons instead of silent retries.
      retry: (_, _) => null,
      overrides: [
        sessionStoreProvider.overrideWithValue(session),
        cacheStoreProvider.overrideWithValue(PrefsCacheStore(prefs)),
        preferencesStoreProvider.overrideWithValue(SharedPreferencesStore(prefs)),
      ],
      child: const PoleMonitorApp(),
    ),
  );
}
