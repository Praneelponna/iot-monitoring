import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/status_widgets.dart';
import '../authentication/auth_controller.dart';
import 'alerts_controller.dart';

class AlertsScreen extends ConsumerWidget {
  const AlertsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(alertsControllerProvider);
    final ctl = ref.read(alertsControllerProvider.notifier);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Alerts'),
        actions: [
          IconButton(tooltip: 'Refresh alerts', onPressed: s.loading ? null : ctl.load, icon: const Icon(Icons.refresh_rounded)),
        ],
      ),
      body: Column(children: [
        _Filters(filter: s.filter, onChanged: ctl.setFilter),
        if (s.loading) const LinearProgressIndicator(minHeight: 2) else const SizedBox(height: 2),
        Expanded(
          child: RefreshIndicator(
            onRefresh: ctl.load,
            child: Builder(builder: (context) {
              if (s.error != null && s.items.isEmpty) {
                return ListView(children: [ErrorState(message: s.error!.message, onRetry: ctl.load)]);
              }
              if (!s.loading && s.items.isEmpty) {
                return ListView(children: const [
                  EmptyState(icon: Icons.notifications_off_outlined, title: 'No alerts', message: 'Nothing matches these filters right now.'),
                ]);
              }
              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 840),
                  child: ListView.separated(
                    padding: const EdgeInsets.all(Space.lg),
                    itemCount: s.items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: Space.sm),
                    itemBuilder: (context, i) => AlertCard(alert: s.items[i], showPole: true),
                  ),
                ),
              );
            }),
          ),
        ),
      ]),
    );
  }
}

class _Filters extends StatelessWidget {
  const _Filters({required this.filter, required this.onChanged});
  final AlertFilter filter;
  final ValueChanged<AlertFilter> onChanged;

  static const _states = {'unresolved': 'Unresolved', 'open': 'New', 'acknowledged': 'Acknowledged', 'resolved': 'Resolved', 'all': 'All'};

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.sm),
      child: Row(children: [
        for (final e in _states.entries) ...[
          ChoiceChip(
            label: Text(e.value),
            selected: filter.state == e.key,
            onSelected: (_) => onChanged(AlertFilter(state: e.key, severity: filter.severity)),
          ),
          const SizedBox(width: Space.xs),
        ],
        const SizedBox(width: Space.sm),
        PopupMenuButton<AlertSeverity?>(
          tooltip: 'Filter by severity',
          initialValue: filter.severity,
          onSelected: (v) => onChanged(AlertFilter(state: filter.state, severity: v)),
          itemBuilder: (_) => [
            const PopupMenuItem(value: null, child: Text('All severities')),
            for (final s in AlertSeverity.values) PopupMenuItem(value: s, child: Text(s.label)),
          ],
          child: Chip(
            avatar: const Icon(Icons.tune_rounded, size: 18),
            label: Text(filter.severity?.label ?? 'Any severity'),
          ),
        ),
      ]),
    );
  }
}

Color severityColor(BuildContext context, AlertSeverity s) {
  final c = context.statusColors;
  return switch (s) {
    AlertSeverity.critical => c.offline,
    AlertSeverity.warning => c.partial,
    AlertSeverity.info => Theme.of(context).colorScheme.primary,
  };
}

IconData severityIcon(AlertSeverity s) => switch (s) {
      AlertSeverity.critical => Icons.error_rounded,
      AlertSeverity.warning => Icons.warning_amber_rounded,
      AlertSeverity.info => Icons.info_rounded,
    };

/// Alert row with acknowledge (any user in scope) and resolve (admins).
class AlertCard extends ConsumerStatefulWidget {
  const AlertCard({super.key, required this.alert, this.showPole = false, this.onChanged});
  final AlertItem alert;
  final bool showPole;
  final VoidCallback? onChanged;
  @override
  ConsumerState<AlertCard> createState() => _AlertCardState();
}

class _AlertCardState extends ConsumerState<AlertCard> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action, String done) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
      widget.onChanged?.call();
      messenger.showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(ApiException.from(e).message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resolve() async {
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Resolve alert'),
        content: TextField(
          controller: note,
          maxLength: 500,
          decoration: const InputDecoration(labelText: 'Resolution note (optional)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Resolve')),
        ],
      ),
    );
    final text = note.text.trim();
    note.dispose();
    if (ok != true || !mounted) return;
    await _run(() => ref.read(alertsControllerProvider.notifier).resolve(widget.alert.id, note: text.isEmpty ? null : text), 'Alert resolved');
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(nowTickerProvider);
    final a = widget.alert;
    final t = Theme.of(context);
    final color = severityColor(context, a.severity);
    final isAdmin = ref.watch(currentUserProvider)?.isAdmin ?? false;
    final now = DateTime.now().toUtc();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(severityIcon(a.severity), color: color, size: 20, semanticLabel: a.severity.label),
            const SizedBox(width: Space.sm),
            Expanded(child: Text(a.typeLabel, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
            _StateChip(alert: a),
          ]),
          const SizedBox(height: Space.xs),
          Text(a.message, style: t.textTheme.bodyMedium),
          const SizedBox(height: Space.sm),
          Wrap(spacing: Space.md, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('${a.severity.label} · ${relativeTime(a.lastOccurredAt ?? a.createdAt, now)}',
                style: t.textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w700)),
            if (a.occurrenceCount > 1) Text('${a.occurrenceCount}× occurrences', style: t.textTheme.labelSmall),
            if (a.acknowledgedByName != null && !a.isResolved) Text('Acknowledged by ${a.acknowledgedByName}', style: t.textTheme.labelSmall),
            if (a.isResolved && a.resolvedAt != null)
              Text('Resolved ${shortDateTime(a.resolvedAt!)}${a.resolution == 'auto' ? ' (automatically)' : ''}', style: t.textTheme.labelSmall),
            if (a.resolutionNote != null) Text('Note: ${a.resolutionNote}', style: t.textTheme.labelSmall),
          ]),
          if (widget.showPole || !a.isResolved) ...[
            const SizedBox(height: Space.xs),
            Row(children: [
              if (widget.showPole)
                TextButton.icon(
                  onPressed: () => context.push('/poles/${a.poleId}'),
                  icon: const Icon(Icons.cell_tower_rounded, size: 18),
                  label: Text(a.poleCode ?? 'Open pole'),
                ),
              const Spacer(),
              if (_busy)
                const Padding(padding: EdgeInsets.all(Space.sm), child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)))
              else ...[
                if (a.state == 'open')
                  TextButton(
                    onPressed: () => _run(() => ref.read(alertsControllerProvider.notifier).acknowledge(a.id), 'Alert acknowledged'),
                    child: const Text('Acknowledge'),
                  ),
                if (isAdmin && !a.isResolved) TextButton(onPressed: _resolve, child: const Text('Resolve')),
              ],
            ]),
          ],
        ]),
      ),
    );
  }
}

class _StateChip extends StatelessWidget {
  const _StateChip({required this.alert});
  final AlertItem alert;
  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final (label, icon) = switch (alert.state) {
      'resolved' => ('Resolved', Icons.task_alt_rounded),
      'acknowledged' => ('Acknowledged', Icons.visibility_rounded),
      _ => ('New', Icons.fiber_new_rounded),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 2),
      decoration: BoxDecoration(color: s.surfaceContainerHigh, borderRadius: BorderRadius.circular(Radii.chip)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: s.onSurfaceVariant),
        const SizedBox(width: 4),
        Text(label, style: Theme.of(context).textTheme.labelSmall),
      ]),
    );
  }
}
