import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/status_widgets.dart';

/// Pole summary card used in lists. Whole card opens details.
class PoleCard extends ConsumerWidget {
  const PoleCard({super.key, required this.pole, required this.onOpen, this.selected = false, this.onDirections});
  final Pole pole;
  final VoidCallback onOpen;
  final VoidCallback? onDirections;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(nowTickerProvider);
    final defs = ref.watch(parametersProvider).value;
    final t = Theme.of(context);
    final c = context.statusColors;
    final s = pole.state;
    final now = correctedNow(ref.read(realtimeProvider));

    return Card(
      clipBehavior: Clip.antiAlias,
      color: selected ? t.colorScheme.secondaryContainer.withValues(alpha: 0.5) : null,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(Space.lg),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 4,
                height: 40,
                margin: const EdgeInsets.only(right: Space.md),
                decoration: BoxDecoration(color: c.color(s.status), borderRadius: BorderRadius.circular(2)),
              ),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Wrap(spacing: Space.sm, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text(pole.poleCode, style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                    if (pole.isDemo) const DemoTag(),
                  ]),
                  const SizedBox(height: 2),
                  Text(
                    pole.locationText,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                  ),
                ]),
              ),
              const SizedBox(width: Space.sm),
              StatusBadge(s.status, dense: true),
            ]),
            const SizedBox(height: Space.md),
            _MiniReadings(pole: pole, defs: defs, now: now),
            if (s.missingParameters.isNotEmpty && s.status != PoleStatus.offline) ...[
              const SizedBox(height: Space.sm),
              Text(
                'Not receiving: ${s.missingParameters.map(paramLabel).join(', ')}',
                style: t.textTheme.bodySmall?.copyWith(color: c.partial, fontWeight: FontWeight.w600),
              ),
            ],
            const SizedBox(height: Space.md),
            Row(children: [
              Icon(Icons.schedule_rounded, size: 14, color: t.colorScheme.onSurfaceVariant),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  s.lastReadingAt == null ? 'No readings yet' : 'Updated ${relativeTime(s.lastReadingAt, now)}',
                  style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                ),
              ),
              if (pole.distanceKm != null) ...[
                Icon(Icons.near_me_rounded, size: 14, color: t.colorScheme.onSurfaceVariant),
                const SizedBox(width: 2),
                Text(_distance(pole.distanceKm!), style: t.textTheme.labelSmall),
                const SizedBox(width: Space.sm),
              ],
              if (onDirections != null && pole.hasCoordinates)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Directions to ${pole.poleCode}',
                  icon: const Icon(Icons.directions_rounded),
                  onPressed: onDirections,
                ),
              TextButton.icon(
                onPressed: onOpen,
                iconAlignment: IconAlignment.end,
                icon: const Icon(Icons.chevron_right_rounded, size: 18),
                label: const Text('View details'),
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  static String _distance(double km) => km < 1 ? '${(km * 1000).round()} m' : '${km.toStringAsFixed(1)} km';
}

class _MiniReadings extends StatelessWidget {
  const _MiniReadings({required this.pole, required this.defs, required this.now});
  final Pole pole;
  final Map<String, ParameterDefinition>? defs;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Wrap(
      spacing: Space.sm,
      runSpacing: Space.sm,
      children: [
        for (final k in parameterKeys)
          Builder(builder: (context) {
            final def = paramDef(defs, k);
            final r = pole.state.readings[k]!;
            final fresh = r.isFreshAt(now, pole.state.freshnessSeconds);
            final text = fresh ? formatReading(r.value, def) : null;
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 4),
              decoration: BoxDecoration(
                color: t.colorScheme.surfaceContainerHigh.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(text: '${def.shortLabel} ', style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                  TextSpan(
                    text: text ?? '—',
                    style: t.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700, fontFeatures: tabular, color: text == null ? t.colorScheme.outline : null),
                  ),
                ]),
                semanticsLabel: '${def.label}: ${text ?? 'unavailable'}',
              ),
            );
          }),
      ],
    );
  }
}

/// Large live reading tile for the details screen. Missing / stale values show
/// "Unavailable" with the last value — never a zero.
class ReadingTile extends StatelessWidget {
  const ReadingTile({super.key, required this.def, required this.reading, required this.freshnessSeconds, required this.now});
  final ParameterDefinition def;
  final ReadingValue reading;
  final int freshnessSeconds;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final fresh = reading.isFreshAt(now, freshnessSeconds);
    final value = formatReading(reading.value, def);
    final unit = unitLabel(def);
    final available = fresh && value != null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: Semantics(
          label: available ? '${def.label}: $value $unit' : '${def.label}: unavailable',
          excludeSemantics: true,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(def.category == 'fan' ? Icons.mode_fan_off_outlined : Icons.blur_on_rounded, size: 16, color: t.colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(child: Text(def.label, style: t.textTheme.labelLarge, overflow: TextOverflow.ellipsis)),
            ]),
            const SizedBox(height: Space.sm),
            AnimatedSwitcher(
              duration: context.motion(const Duration(milliseconds: 250)),
              transitionBuilder: (child, anim) => FadeTransition(opacity: anim, child: child),
              layoutBuilder: (current, previous) => Stack(alignment: Alignment.centerLeft, children: [...previous, ?current]),
              // Scale down (never clip) in narrow tiles so "Unavailable" and values stay fully readable.
              child: FittedBox(
                key: ValueKey(available ? value : 'na'),
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: available
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(value, style: t.textTheme.headlineSmall?.copyWith(fontFeatures: tabular)),
                          if (unit.isNotEmpty) ...[
                            const SizedBox(width: 4),
                            Text(unit, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                          ],
                        ],
                      )
                    : Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.do_not_disturb_on_outlined, size: 18, color: t.colorScheme.outline),
                        const SizedBox(width: 6),
                        Text('Unavailable', style: t.textTheme.titleMedium?.copyWith(color: t.colorScheme.outline)),
                      ]),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              available
                  ? relativeTime(reading.receivedAt, now)
                  : reading.hasValue
                      ? 'Last value ${value ?? ''} · ${relativeTime(reading.receivedAt, now)}'
                      : 'No data received',
              style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ]),
        ),
      ),
    );
  }
}
