import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../theme/app_theme.dart';

/// One KPI tile. Numbers animate when they change (instantly under reduce-motion).
class KpiTile extends StatelessWidget {
  const KpiTile({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
    this.selected = false,
    this.onTap,
    this.caption,
  });

  final String label;
  final int? value;
  final IconData icon;
  final Color color;
  final bool selected;
  final VoidCallback? onTap;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final shown = value?.toString() ?? '—';
    return Semantics(
      button: onTap != null,
      selected: selected,
      label: '$label: ${value ?? 'unknown'}${caption != null ? ', $caption' : ''}',
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: context.motion(const Duration(milliseconds: 200)),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.12) : t.colorScheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(Radii.card),
          border: Border.all(color: selected ? color : t.colorScheme.outlineVariant.withValues(alpha: 0.6), width: selected ? 2 : 1),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.card),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(color: color.withValues(alpha: 0.14), shape: BoxShape.circle),
                    child: Icon(icon, size: 16, color: color),
                  ),
                  const Spacer(),
                  if (selected) Icon(Icons.filter_alt_rounded, size: 16, color: color),
                ]),
                const SizedBox(height: Space.sm),
                AnimatedSwitcher(
                  duration: context.motion(const Duration(milliseconds: 300)),
                  transitionBuilder: (child, a) => FadeTransition(
                    opacity: a,
                    child: SlideTransition(position: Tween(begin: const Offset(0, 0.25), end: Offset.zero).animate(a), child: child),
                  ),
                  child: Text(shown, key: ValueKey(shown), style: t.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800, fontFeatures: tabular)),
                ),
                Text(label, style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.onSurfaceVariant), maxLines: 1, overflow: TextOverflow.ellipsis),
                if (caption != null)
                  Text(caption!, style: t.textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// The five dashboard KPIs from real API data. Status tiles double as filters.
class KpiGrid extends StatelessWidget {
  const KpiGrid({
    super.key,
    required this.counts,
    required this.unresolvedAlerts,
    required this.criticalAlerts,
    required this.selected,
    required this.onSelectStatus,
    required this.onAlerts,
  });

  final StatusCounts? counts;
  final int? unresolvedAlerts;
  final int criticalAlerts;
  final PoleStatus? selected;
  final ValueChanged<PoleStatus?> onSelectStatus;
  final VoidCallback onAlerts;

  @override
  Widget build(BuildContext context) {
    final c = context.statusColors;
    final scheme = Theme.of(context).colorScheme;
    final tiles = [
      KpiTile(
        label: 'Total poles',
        value: counts?.total,
        icon: Icons.cell_tower_rounded,
        color: scheme.primary,
        selected: selected == null,
        onTap: () => onSelectStatus(null),
      ),
      for (final s in PoleStatus.values)
        KpiTile(
          label: s.label,
          value: counts?.of(s),
          icon: s.icon,
          color: c.color(s),
          selected: selected == s,
          onTap: () => onSelectStatus(selected == s ? null : s),
        ),
      KpiTile(
        label: 'Unresolved alerts',
        value: unresolvedAlerts,
        icon: Icons.notifications_active_rounded,
        color: (unresolvedAlerts ?? 0) > 0 ? c.offline : scheme.primary,
        caption: criticalAlerts > 0 ? '$criticalAlerts critical' : null,
        onTap: onAlerts,
      ),
    ];
    return LayoutBuilder(builder: (context, box) {
      final cols = box.maxWidth >= 900 ? 5 : (box.maxWidth >= 560 ? 3 : 2);
      final w = (box.maxWidth - Space.sm * (cols - 1)) / cols;
      return Wrap(
        spacing: Space.sm,
        runSpacing: Space.sm,
        children: [for (final t in tiles) SizedBox(width: w, child: t)],
      );
    });
  }
}
