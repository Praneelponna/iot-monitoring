import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/format.dart';
import '../core/providers.dart';
import '../core/realtime.dart';
import '../features/dashboard/poles_controller.dart';
import '../theme/app_theme.dart';
import 'status_widgets.dart';

enum SyncLevel { live, connecting, stale, offline }

/// Pure mapping (unit-tested): never claims "Live" unless the realtime channel is connected
/// and the data came from the server.
SyncLevel syncLevel(PolesState s) {
  if (s.source == DataSource.cache || (s.error?.isNetwork ?? false)) return SyncLevel.offline;
  if (s.realtime == RealtimeStatus.connected && s.source == DataSource.live) return SyncLevel.live;
  if (s.realtime == RealtimeStatus.connecting || (s.syncedAt == null && s.loading)) return SyncLevel.connecting;
  return SyncLevel.stale;
}

String syncText(SyncLevel level, DateTime? syncedAt, DateTime now) {
  final when = syncedAt == null ? 'no data yet' : 'updated ${relativeTime(syncedAt, now)}';
  final at = syncedAt == null ? '' : ' from ${clockTime(syncedAt)}';
  return switch (level) {
    SyncLevel.live => 'Live · $when',
    SyncLevel.connecting => syncedAt == null ? 'Connecting…' : 'Reconnecting… · $when',
    SyncLevel.stale => 'Not live · showing data$at',
    SyncLevel.offline => 'Offline · last-known data$at',
  };
}

/// Compact "last synchronised" indicator used in app bars.
class SyncIndicator extends ConsumerWidget {
  const SyncIndicator({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(nowTickerProvider);
    final s = ref.watch(polesControllerProvider);
    final level = syncLevel(s);
    final palette = context.statusColors;
    final color = switch (level) {
      SyncLevel.live => palette.active,
      SyncLevel.connecting => palette.partial,
      SyncLevel.stale => palette.partial,
      SyncLevel.offline => palette.offline,
    };
    final icon = switch (level) {
      SyncLevel.live => null,
      SyncLevel.connecting => Icons.sync_rounded,
      SyncLevel.stale => Icons.sync_problem_rounded,
      SyncLevel.offline => Icons.wifi_off_rounded,
    };
    final text = syncText(level, s.syncedAt, DateTime.now());
    return Semantics(
      liveRegion: true,
      label: text,
      excludeSemantics: true,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon == null) PulseDot(color: color, size: 8) else Icon(icon, size: 16, color: color),
        const SizedBox(width: Space.xs),
        Flexible(
          child: Text(text,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
      ]),
    );
  }
}

/// Prominent banner when the data on screen is not live (accessible, not colour-only).
class ConnectionBanner extends ConsumerWidget {
  const ConnectionBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(polesControllerProvider);
    final level = syncLevel(s);
    final show = level == SyncLevel.offline || (level == SyncLevel.stale && s.syncedAt != null);
    final palette = context.statusColors;
    return AnimatedSize(
      duration: context.motion(const Duration(milliseconds: 220)),
      child: !show
          ? const SizedBox(width: double.infinity)
          : Material(
              color: level == SyncLevel.offline ? palette.offlineContainer : palette.partialContainer,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
                child: Row(children: [
                  Icon(level == SyncLevel.offline ? Icons.wifi_off_rounded : Icons.sync_problem_rounded,
                      size: 18, color: level == SyncLevel.offline ? palette.offline : palette.partial),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Text(
                      level == SyncLevel.offline
                          ? 'You are offline. Showing last-known readings${s.syncedAt != null ? ' from ${shortDateTime(s.syncedAt!)}' : ''}. Statuses may have changed.'
                          : 'Live updates paused. Data may be out of date.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: palette.onContainer),
                    ),
                  ),
                  TextButton(onPressed: () => ref.read(polesControllerProvider.notifier).refresh(), child: const Text('Retry')),
                ]),
              ),
            ),
    );
  }
}
