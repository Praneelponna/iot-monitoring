import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../services/directions.dart';
import '../../theme/app_theme.dart';
import '../../widgets/status_widgets.dart';
import '../../widgets/sync_indicator.dart';
import '../admin/pole_form.dart';
import '../alerts/alerts_controller.dart';
import '../alerts/alerts_screen.dart';
import '../authentication/auth_controller.dart';
import '../dashboard/poles_controller.dart';
import 'pole_widgets.dart';
import 'readings_chart.dart';

/// Pole from the live store when present; otherwise fetched directly (deep links,
/// disabled poles, poles outside the current list).
final poleByIdProvider = FutureProvider.autoDispose.family<Pole, String>((ref, id) => ref.read(polesRepositoryProvider).get(id));

final statusHistoryProvider = FutureProvider.autoDispose.family<List<StatusHistoryEntry>, String>((ref, id) async {
  final sub = ref.watch(realtimeProvider).events.where((e) => e.name == 'pole.status.changed' && e.data['poleId'] == id).listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref.read(polesRepositoryProvider).statusHistory(id);
});

final connectivityProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, id) => ref.read(polesRepositoryProvider).connectivity(id));

class PoleDetailsScreen extends ConsumerWidget {
  const PoleDetailsScreen({super.key, required this.poleId});
  final String poleId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final live = ref.watch(polesControllerProvider.select((s) => s.byId[poleId]));
    final code = live?.poleCode ?? ref.watch(poleByIdProvider(poleId)).value?.poleCode;
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(code ?? 'Pole'),
          const SyncIndicator(),
        ]),
        toolbarHeight: 64,
      ),
      body: Column(children: [
        const ConnectionBanner(),
        Expanded(child: PoleDetailsView(poleId: poleId)),
      ]),
    );
  }
}

/// Details body; also used as the right-hand pane in the tablet master-detail layout.
class PoleDetailsView extends ConsumerWidget {
  const PoleDetailsView({super.key, required this.poleId});
  final String poleId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final live = ref.watch(polesControllerProvider.select((s) => s.byId[poleId]));
    final fetched = live == null ? ref.watch(poleByIdProvider(poleId)) : null;
    final pole = live ?? fetched?.value;

    if (pole == null) {
      if (fetched?.hasError ?? false) {
        final err = ApiException.from(fetched!.error!);
        return ErrorState(
          message: err.statusCode == 404 ? 'This pole does not exist or is not assigned to you.' : err.message,
          onRetry: () => ref.invalidate(poleByIdProvider(poleId)),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }

    ref.watch(nowTickerProvider);
    final now = correctedNow(ref.read(realtimeProvider));
    final isAdmin = ref.watch(currentUserProvider)?.isAdmin ?? false;

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(statusHistoryProvider(poleId));
        ref.invalidate(poleAlertsProvider(poleId));
        ref.invalidate(readingsSeriesProvider);
        if (isAdmin) ref.invalidate(connectivityProvider(poleId));
        await ref.read(polesControllerProvider.notifier).refresh();
      },
      child: LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= 900;
        final left = [
          _Header(pole: pole, now: now),
          const SizedBox(height: Space.lg),
          _ReadingsGrid(pole: pole, now: now),
          const SizedBox(height: Space.lg),
          _InletOutlet(pole: pole, now: now),
          const SizedBox(height: Space.lg),
          TrendsCard(poleId: pole.id),
        ];
        final right = [
          _AlertsSection(poleId: pole.id),
          const SizedBox(height: Space.lg),
          _HistorySection(poleId: pole.id),
          if (isAdmin) ...[const SizedBox(height: Space.lg), _AdminSection(pole: pole)],
        ];
        return ListView(
          padding: const EdgeInsets.all(Space.lg),
          children: wide
              ? [
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(flex: 3, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: left)),
                    const SizedBox(width: Space.lg),
                    Expanded(flex: 2, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: right)),
                  ]),
                ]
              : [...left, const SizedBox(height: Space.lg), ...right],
        );
      }),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.pole, required this.now});
  final Pole pole;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.statusColors;
    final s = pole.state;
    final color = c.color(s.status);
    return AnimatedContainer(
      duration: context.motion(const Duration(milliseconds: 300)),
      decoration: BoxDecoration(
        color: c.container(s.status),
        borderRadius: BorderRadius.circular(Radii.card),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      padding: const EdgeInsets.all(Space.lg),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: Space.sm, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text(pole.poleCode, style: t.textTheme.headlineSmall?.copyWith(color: c.onContainer)),
                if (pole.isDemo) const DemoTag(),
                if (!pole.monitoringEnabled) const Chip(label: Text('Monitoring disabled'), visualDensity: VisualDensity.compact),
              ]),
              if (pole.name != null && pole.name!.isNotEmpty) Text(pole.name!, style: t.textTheme.titleSmall?.copyWith(color: c.onContainer)),
            ]),
          ),
          StatusBadge(s.status),
        ]),
        const SizedBox(height: Space.sm),
        Text(statusReasonText(s.statusReason), style: t.textTheme.bodyMedium?.copyWith(color: c.onContainer, fontWeight: FontWeight.w600)),
        if (s.missingParameters.isNotEmpty && s.status == PoleStatus.partial)
          Text('Not receiving: ${s.missingParameters.map(paramLabel).join(', ')}', style: t.textTheme.bodySmall?.copyWith(color: c.onContainer)),
        const SizedBox(height: Space.md),
        _Fact(icon: Icons.place_outlined, text: pole.locationText),
        if (pole.site?.name != null) _Fact(icon: Icons.apartment_rounded, text: 'Site: ${pole.site!.name}'),
        if (pole.hasCoordinates)
          _Fact(
            icon: Icons.my_location_rounded,
            text: '${pole.latitude!.toStringAsFixed(5)}, ${pole.longitude!.toStringAsFixed(5)}'
                '${pole.coordinatesVerified ? '' : ' · not verified on site'}',
          )
        else
          const _Fact(icon: Icons.location_disabled_rounded, text: 'No map coordinates recorded'),
        _Fact(
          icon: Icons.schedule_rounded,
          text: 'Last reading ${relativeTime(s.lastReadingAt, now)}'
              '${s.statusChangedAt != null ? ' · ${s.status.label} since ${shortDateTime(s.statusChangedAt!)}' : ''}',
        ),
        if (s.lastContactAt != null && s.lastContactAt != s.lastReadingAt)
          _Fact(icon: Icons.sensors_rounded, text: 'Last contact ${relativeTime(s.lastContactAt, now)}'),
        const SizedBox(height: Space.md),
        Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
          if (pole.hasCoordinates)
            FilledButton.tonalIcon(
              onPressed: () async {
                final ok = await openDirections(pole);
                if (!ok && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No maps app is available to open directions.')));
                }
              },
              icon: const Icon(Icons.directions_rounded),
              label: const Text('Directions'),
            ),
          if (pole.hasCoordinates)
            OutlinedButton.icon(
              onPressed: () => context.go('/map?pole=${pole.id}'),
              icon: const Icon(Icons.map_outlined),
              label: const Text('Show on map'),
            ),
        ]),
      ]),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.icon, required this.text});
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) {
    final c = context.statusColors;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 16, color: c.onContainer.withValues(alpha: 0.75)),
        const SizedBox(width: Space.sm),
        Expanded(child: Text(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.onContainer))),
      ]),
    );
  }
}

class _ReadingsGrid extends ConsumerWidget {
  const _ReadingsGrid({required this.pole, required this.now});
  final Pole pole;
  final DateTime now;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final defs = ref.watch(parametersProvider).value;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionHeader('Live readings', subtitle: 'Values older than ${pole.state.freshnessSeconds} s are shown as unavailable'),
      LayoutBuilder(builder: (context, box) {
        final cols = box.maxWidth >= 620 ? 3 : 2;
        final w = (box.maxWidth - Space.sm * (cols - 1)) / cols;
        return Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
          for (final k in parameterKeys)
            SizedBox(
              width: w,
              child: ReadingTile(def: paramDef(defs, k), reading: pole.state.readings[k]!, freshnessSeconds: pole.state.freshnessSeconds, now: now),
            ),
        ]);
      }),
    ]);
  }
}

/// Inlet − outlet difference as a plain number. No efficiency or health claim is made:
/// sensor placement, units and calibration have not been confirmed.
class _InletOutlet extends ConsumerWidget {
  const _InletOutlet({required this.pole, required this.now});
  final Pole pole;
  final DateTime now;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final defs = ref.watch(parametersProvider).value;
    Widget row(String label, String inKey, String outKey) {
      final r = pole.state.readings;
      final f = pole.state.freshnessSeconds;
      final a = r[inKey]!, b = r[outKey]!;
      final ok = a.isFreshAt(now, f) && b.isFreshAt(now, f) && a.hasValue && b.hasValue;
      final diff = ok ? a.value! - b.value! : null;
      final unit = unitLabel(paramDef(defs, inKey));
      return ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text('$label difference (inlet − outlet)'),
        trailing: Text(
          diff == null ? 'Unavailable' : '${diff >= 0 ? '+' : ''}${formatReading(diff, paramDef(defs, inKey))}${unit.isEmpty ? '' : ' $unit'}',
          style: t.textTheme.titleSmall?.copyWith(fontFeatures: tabular, color: diff == null ? t.colorScheme.outline : null),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          row('PM10', 'pm10_inlet', 'pm10_outlet'),
          row('PM2.5', 'pm25_inlet', 'pm25_outlet'),
          Text('Shown for comparison only — not a filtration-efficiency figure.',
              style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          const SizedBox(height: Space.xs),
        ]),
      ),
    );
  }
}

class _AlertsSection extends ConsumerWidget {
  const _AlertsSection({required this.poleId});
  final String poleId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final alerts = ref.watch(poleAlertsProvider(poleId));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SectionHeader('Alerts', subtitle: 'Most recent 20 for this pole'),
      alerts.when(
        data: (list) => list.isEmpty
            ? const Card(child: Padding(padding: EdgeInsets.all(Space.lg), child: Text('No alerts for this pole.')))
            : Column(children: [
                for (final a in list)
                  Padding(
                    padding: const EdgeInsets.only(bottom: Space.sm),
                    child: AlertCard(alert: a, onChanged: () => ref.invalidate(poleAlertsProvider(poleId))),
                  ),
              ]),
        loading: () => const Skeleton(height: 80),
        error: (e, _) => ErrorState(message: ApiException.from(e).message, onRetry: () => ref.invalidate(poleAlertsProvider(poleId))),
      ),
    ]);
  }
}

class _HistorySection extends ConsumerWidget {
  const _HistorySection({required this.poleId});
  final String poleId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final c = context.statusColors;
    final history = ref.watch(statusHistoryProvider(poleId));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SectionHeader('Status history'),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(Space.lg),
          child: history.when(
            data: (list) => list.isEmpty
                ? const Text('No status changes recorded yet.')
                : Column(children: [
                    for (final (i, e) in list.indexed)
                      IntrinsicHeight(
                        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Column(children: [
                            Icon(e.status.icon, size: 18, color: c.color(e.status), semanticLabel: e.status.label),
                            if (i < list.length - 1) Expanded(child: Container(width: 2, color: t.colorScheme.outlineVariant)),
                          ]),
                          const SizedBox(width: Space.md),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.only(bottom: Space.md),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(
                                  e.previousStatus == null ? e.status.label : '${e.previousStatus!.label} → ${e.status.label}${e.restored ? ' (recovered)' : ''}',
                                  style: t.textTheme.titleSmall,
                                ),
                                Text(statusReasonText(e.reason), style: t.textTheme.bodySmall),
                                if (e.missingParameters.isNotEmpty && e.status == PoleStatus.partial)
                                  Text('Missing: ${e.missingParameters.map(paramLabel).join(', ')}', style: t.textTheme.bodySmall),
                                Text(shortDateTime(e.changedAt), style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                              ]),
                            ),
                          ),
                        ]),
                      ),
                  ]),
            loading: () => const Skeleton(height: 60),
            error: (e, _) => Text('Could not load history: ${ApiException.from(e).message}'),
          ),
        ),
      ),
    ]);
  }
}

class _AdminSection extends ConsumerStatefulWidget {
  const _AdminSection({required this.pole});
  final Pole pole;
  @override
  ConsumerState<_AdminSection> createState() => _AdminSectionState();
}

class _AdminSectionState extends ConsumerState<_AdminSection> {
  bool _busy = false;

  Future<void> _edit() async {
    final updated = await showPoleForm(context, pole: widget.pole);
    if (updated != null) {
      ref.invalidate(poleByIdProvider(widget.pole.id));
      unawaited(ref.read(polesControllerProvider.notifier).refresh());
    }
  }

  Future<void> _rotate() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rotate device key?'),
        content: const Text('The current key stops working immediately. The pole will be unable to send data until its controller is updated with the new key.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Rotate key')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final key = await ref.read(polesRepositoryProvider).rotateKey(widget.pole.id);
      if (!mounted) return;
      await showDeviceCredentials(context, deviceId: widget.pole.deviceId ?? '', deviceKey: key, poleCode: widget.pole.poleCode);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final conn = ref.watch(connectivityProvider(widget.pole.id));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionHeader('Administration',
          trailing: IconButton(tooltip: 'Reload connectivity', onPressed: () => ref.invalidate(connectivityProvider(widget.pole.id)), icon: const Icon(Icons.refresh_rounded))),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(Space.lg),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Connectivity (last 24 h)', style: t.textTheme.titleSmall),
            const SizedBox(height: Space.sm),
            conn.when(
              data: (c) => _ConnectivityFacts(c: c),
              loading: () => const LinearProgressIndicator(),
              error: (e, _) => Text(ApiException.from(e).message),
            ),
            const Divider(height: Space.xl),
            if (widget.pole.deviceId != null) Text('Device ID: ${widget.pole.deviceId}', style: t.textTheme.bodySmall),
            const SizedBox(height: Space.sm),
            Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
              OutlinedButton.icon(onPressed: _edit, icon: const Icon(Icons.edit_outlined), label: const Text('Edit pole')),
              OutlinedButton.icon(
                onPressed: _busy ? null : _rotate,
                icon: const Icon(Icons.key_rounded),
                label: const Text('Rotate device key'),
              ),
            ]),
          ]),
        ),
      ),
    ]);
  }
}

class _ConnectivityFacts extends StatelessWidget {
  const _ConnectivityFacts({required this.c});
  final Map<String, dynamic> c;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final rejections = (c['rejectionsLast24h'] as Map?)?.cast<String, dynamic>() ?? const {};
    final notes = (c['validationNotesLast24h'] as Map?)?.cast<String, dynamic>() ?? const {};
    final lag = (c['deviceClockLagSeconds'] as Map?)?.cast<String, dynamic>() ?? const {};
    final events = ((c['recentEvents'] as List?) ?? const []).cast<Map>();
    String n(Object? v) => v == null ? '—' : (v is num ? (v % 1 == 0 ? '$v' : v.toStringAsFixed(1)) : '$v');
    Widget kv(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(k, style: t.textTheme.bodySmall)),
            Text(v, style: t.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700, fontFeatures: tabular)),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      kv('Readings in the last hour', '${n(c['readingsLastHour'])}${c['expectedReadingsPerHour'] != null ? ' of ~${c['expectedReadingsPerHour']} expected' : ''}'),
      kv('Readings in 24 h', n(c['readingsLast24h'])),
      kv('Incomplete readings in 24 h', n(c['incompleteReadingsLast24h'])),
      kv('Device clock lag (avg / max, s)', '${n(lag['average'])} / ${n(lag['max'])}'),
      if (rejections.isEmpty) kv('Rejected / duplicate messages', '0'),
      for (final e in rejections.entries) kv(e.key.replaceAll('_', ' '), n(e.value)),
      if (notes.isNotEmpty) ...[
        const SizedBox(height: Space.sm),
        Text('Validation notes', style: t.textTheme.labelLarge),
        for (final e in notes.entries) kv(e.key.replaceAll('_', ' '), n(e.value)),
      ],
      if (events.isNotEmpty) ...[
        const SizedBox(height: Space.sm),
        Text('Recent ingestion problems', style: t.textTheme.labelLarge),
        for (final e in events.take(5))
          Text('${shortDateTime(DateTime.parse('${e['createdAt']}'))} · ${'${e['outcome']}'.replaceAll('_', ' ')}${e['detail'] != null ? ' — ${e['detail']}' : ''}',
              style: t.textTheme.bodySmall),
      ],
    ]);
  }
}
