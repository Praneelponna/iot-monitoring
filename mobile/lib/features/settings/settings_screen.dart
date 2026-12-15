import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/config.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../services/push_service.dart';
import '../../theme/app_theme.dart';
import '../authentication/auth_controller.dart';
import 'settings_controller.dart';

const _alertTypes = {
  'pole_offline': 'Pole offline',
  'pole_partial': 'Pole partial',
  'pole_recovered': 'Pole recovered',
  'missing_sensor_data': 'Missing sensor data',
  'device_communication_failure': 'Communication failure',
  'pm_threshold': 'PM threshold',
};

final notificationPrefsProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) => ref.read(notificationsRepositoryProvider).preferences());

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final user = ref.watch(currentUserProvider);
    final settings = ref.watch(settingsProvider);
    final push = ref.watch(pushServiceProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(padding: const EdgeInsets.all(Space.lg), children: [
            if (user != null)
              Card(
                child: ListTile(
                  leading: CircleAvatar(child: Text(user.name.isEmpty ? '?' : user.name[0].toUpperCase())),
                  title: Text(user.name),
                  subtitle: Text('${user.email}\n${user.isAdmin ? 'Administrator' : 'Site worker'}'),
                  isThreeLine: true,
                ),
              ),
            const SizedBox(height: Space.lg),
            Text('Appearance', style: t.textTheme.titleMedium),
            const SizedBox(height: Space.sm),
            SegmentedButton<ThemeMode>(
              segments: const [
                ButtonSegment(value: ThemeMode.system, label: Text('System'), icon: Icon(Icons.brightness_auto_rounded)),
                ButtonSegment(value: ThemeMode.light, label: Text('Light'), icon: Icon(Icons.light_mode_rounded)),
                ButtonSegment(value: ThemeMode.dark, label: Text('Dark'), icon: Icon(Icons.dark_mode_rounded)),
              ],
              selected: {settings.themeMode},
              onSelectionChanged: (s) => ref.read(settingsProvider.notifier).setThemeMode(s.first),
            ),
            const SizedBox(height: Space.xs),
            Text('Animations follow your device\'s "reduce motion" setting.', style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            const SizedBox(height: Space.lg),
            Text('Nearby poles', style: t.textTheme.titleMedium),
            const SizedBox(height: Space.sm),
            DropdownButtonFormField<double>(
              initialValue: AppSettings.radiusOptions.contains(settings.nearbyRadiusKm) ? settings.nearbyRadiusKm : 2.0,
              decoration: const InputDecoration(labelText: 'Search radius'),
              items: [for (final r in AppSettings.radiusOptions) DropdownMenuItem(value: r, child: Text(r < 1 ? '${(r * 1000).round()} m' : '${r % 1 == 0 ? r.toInt() : r} km'))],
              onChanged: (v) => v == null ? null : ref.read(settingsProvider.notifier).setNearbyRadius(v),
            ),
            const SizedBox(height: Space.xs),
            Text('Your location is only read when you tap "Find poles near me". It is not stored or tracked in the background.',
                style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            const SizedBox(height: Space.lg),
            Text('Notifications', style: t.textTheme.titleMedium),
            const SizedBox(height: Space.sm),
            if (!push.enabled)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.notifications_paused_outlined),
                  title: const Text('Push notifications are not set up in this build'),
                  subtitle: Text(kIsWeb
                      ? 'Push is not supported in the web build. Alerts still update live while the app is open.'
                      : 'Firebase is not configured. Alerts still update live while the app is open.'),
                ),
              ),
            const _NotificationPrefs(),
            const SizedBox(height: Space.lg),
            Text('About', style: t.textTheme.titleMedium),
            Card(
              child: Column(children: [
                ListTile(dense: true, title: const Text('Server'), subtitle: Text(AppConfig.apiBaseUrl)),
                const ListTile(
                  dense: true,
                  title: Text('Readings and units'),
                  subtitle: Text('Parameter units are shown only once they are confirmed for the installed sensors. '
                      'Missing data is shown as "Unavailable", never as zero.'),
                ),
                const ListTile(
                  dense: true,
                  title: Text('Demo data'),
                  subtitle: Text('Poles marked DEMO are produced by the simulator and are not real measurements.'),
                ),
              ]),
            ),
            const SizedBox(height: Space.xl),
            OutlinedButton.icon(
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Sign out?'),
                    content: const Text('Cached data on this device will be cleared.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Sign out')),
                    ],
                  ),
                );
                if (ok == true) await ref.read(authControllerProvider.notifier).logout();
              },
              icon: const Icon(Icons.logout_rounded),
              label: const Text('Sign out'),
            ),
          ]),
        ),
      ),
    );
  }
}

class _NotificationPrefs extends ConsumerStatefulWidget {
  const _NotificationPrefs();
  @override
  ConsumerState<_NotificationPrefs> createState() => _NotificationPrefsState();
}

class _NotificationPrefsState extends ConsumerState<_NotificationPrefs> {
  bool? _enabled;
  AlertSeverity? _min;
  Set<String>? _muted;
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ref.read(notificationsRepositoryProvider).savePreferences(pushEnabled: _enabled!, minSeverity: _min!.name, mutedTypes: _muted!.toList());
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Notification preferences saved')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(notificationPrefsProvider);
    return prefs.when(
      loading: () => const LinearProgressIndicator(),
      error: (e, _) => Text('Could not load notification preferences: ${ApiException.from(e).message}'),
      data: (p) {
        _enabled ??= p['pushEnabled'] as bool? ?? true;
        _min ??= AlertSeverity.parse(p['minSeverity']);
        _muted ??= {...((p['mutedTypes'] as List?) ?? const []).cast<String>()};
        return Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.sm),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SwitchListTile(
                title: const Text('Send me push alerts'),
                subtitle: const Text('Saved on the server for all your devices'),
                value: _enabled!,
                onChanged: (v) => setState(() => _enabled = v),
              ),
              ListTile(
                title: const Text('Minimum severity'),
                trailing: DropdownButton<AlertSeverity>(
                  value: _min,
                  onChanged: _enabled! ? (v) => setState(() => _min = v) : null,
                  items: [for (final s in AlertSeverity.values) DropdownMenuItem(value: s, child: Text(s.label))],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.lg),
                child: Wrap(spacing: Space.xs, runSpacing: Space.xs, children: [
                  for (final e in _alertTypes.entries)
                    FilterChip(
                      label: Text(e.value),
                      selected: !_muted!.contains(e.key),
                      onSelected: _enabled! ? (on) => setState(() => on ? _muted!.remove(e.key) : _muted!.add(e.key)) : null,
                    ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.all(Space.lg),
                child: FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save preferences')),
              ),
            ]),
          ),
        );
      },
    );
  }
}
