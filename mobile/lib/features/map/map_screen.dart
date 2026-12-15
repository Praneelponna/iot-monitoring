import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../services/directions.dart';
import '../../theme/app_theme.dart';
import '../../widgets/status_widgets.dart';
import '../../widgets/sync_indicator.dart';
import '../dashboard/nearby_controller.dart';
import '../dashboard/poles_controller.dart';
import '../poles/pole_widgets.dart';

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key, this.focusPoleId});
  final String? focusPoleId;
  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  final _map = MapController();
  bool _ready = false;
  String? _handledFocus;

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  void _fit(List<LatLng> points) {
    if (!_ready || points.isEmpty) return;
    if (points.length == 1) {
      _map.move(points.first, 15);
    } else {
      _map.fitCamera(CameraFit.bounds(bounds: LatLngBounds.fromPoints(points), padding: const EdgeInsets.all(64), maxZoom: 16));
    }
  }

  void _maybeFocus(Map<String, Pole> byId) {
    final id = widget.focusPoleId;
    if (!_ready || id == null || id == _handledFocus) return;
    final p = byId[id];
    if (p == null || !p.hasCoordinates) return;
    _handledFocus = id;
    _map.move(LatLng(p.latitude!, p.longitude!), 16);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openSheet(p.id);
    });
  }

  void _openSheet(String poleId) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (_) => PoleMapSheet(poleId: poleId),
    );
  }

  @override
  Widget build(BuildContext context) {
    final byId = ref.watch(polesControllerProvider.select((s) => s.byId));
    final filter = ref.watch(poleFilterProvider);
    final nearby = ref.watch(nearbyControllerProvider);
    final c = context.statusColors;
    final poles = filterPoles(byId.values, PoleFilter(status: filter.status));
    final mapped = poles.where((p) => p.hasCoordinates).toList();
    final unmapped = poles.length - mapped.length;
    final points = [for (final p in mapped) LatLng(p.latitude!, p.longitude!)];
    final me = nearby.latitude != null ? LatLng(nearby.latitude!, nearby.longitude!) : null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeFocus(byId));

    ref.listen(nearbyControllerProvider, (prev, next) {
      // Frame the user's one-time position and the poles found around it.
      if (next.phase == NearbyPhase.ready && next.latitude != null && prev?.checkedAt != next.checkedAt) {
        final center = LatLng(next.latitude!, next.longitude!);
        _fit([center, for (final p in next.poles) if (p.hasCoordinates) LatLng(p.latitude!, p.longitude!)]);
      }
    });

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('Map'), SyncIndicator()]),
        actions: [
          IconButton(tooltip: 'Show all poles', onPressed: () => _fit(points), icon: const Icon(Icons.zoom_out_map_rounded)),
          const SizedBox(width: Space.xs),
        ],
      ),
      body: Column(children: [
        const ConnectionBanner(),
        Expanded(
          child: Stack(children: [
            FlutterMap(
              mapController: _map,
              options: MapOptions(
                initialCenter: points.isNotEmpty ? points.first : const LatLng(20, 0),
                initialZoom: points.isNotEmpty ? 12 : 2,
                initialCameraFit: points.length > 1
                    ? CameraFit.bounds(bounds: LatLngBounds.fromPoints(points), padding: const EdgeInsets.all(64), maxZoom: 16)
                    : null,
                interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
                onMapReady: () {
                  _ready = true;
                  _maybeFocus(byId);
                },
              ),
              children: [
                TileLayer(urlTemplate: AppConfig.tileUrl, userAgentPackageName: 'com.iotpole.iot_pole_monitor', maxZoom: 19),
                if (me != null && nearby.radiusKm != null)
                  CircleLayer(circles: [
                    CircleMarker(
                      point: me,
                      radius: nearby.radiusKm! * 1000,
                      useRadiusInMeter: true,
                      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.08),
                      borderColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.6),
                      borderStrokeWidth: 1.5,
                    ),
                  ]),
                MarkerLayer(markers: [
                  for (final p in mapped)
                    Marker(
                      point: LatLng(p.latitude!, p.longitude!),
                      width: 48,
                      height: 48,
                      child: _PoleMarker(pole: p, onTap: () => _openSheet(p.id)),
                    ),
                  if (me != null)
                    Marker(
                      point: me,
                      width: 22,
                      height: 22,
                      child: Semantics(
                        label: 'Your location (one-time)',
                        child: Container(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Theme.of(context).colorScheme.primary,
                            border: Border.all(color: Colors.white, width: 3),
                          ),
                        ),
                      ),
                    ),
                ]),
              ],
            ),
            Positioned(
              left: Space.md,
              right: Space.md,
              top: Space.md,
              child: Wrap(spacing: Space.xs, runSpacing: Space.xs, children: [
                _FilterChip(label: 'All', selected: filter.status == null, onTap: () => ref.read(poleFilterProvider.notifier).setStatus(null)),
                for (final s in PoleStatus.values)
                  _FilterChip(
                    label: '${s.label} ${byId.values.where((p) => p.state.status == s).length}',
                    icon: s.icon,
                    color: c.color(s),
                    selected: filter.status == s,
                    onTap: () => ref.read(poleFilterProvider.notifier).setStatus(filter.status == s ? null : s),
                  ),
              ]),
            ),
            Positioned(
              right: Space.md,
              bottom: 40,
              child: FloatingActionButton.extended(
                heroTag: 'near-me',
                onPressed: nearby.busy ? null : ref.read(nearbyControllerProvider.notifier).locate,
                icon: nearby.busy
                    ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.my_location_rounded),
                label: const Text('Near me'),
              ),
            ),
            Positioned(
              left: Space.md,
              bottom: 40,
              right: 160,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                if (nearby.phase == NearbyPhase.failed && nearby.failure != null)
                  _MapNote(text: locationFailureText(nearby.failure!), icon: Icons.location_off_outlined),
                if (unmapped > 0) _MapNote(text: '$unmapped pole${unmapped == 1 ? ' has' : 's have'} no coordinates and ${unmapped == 1 ? 'is' : 'are'} not shown', icon: Icons.info_outline_rounded),
                if (mapped.any((p) => !p.coordinatesVerified)) const _MapNote(text: 'Some positions are not verified on site', icon: Icons.help_outline_rounded),
              ]),
            ),
            const Positioned(right: 4, bottom: 4, child: _Attribution()),
          ]),
        ),
      ]),
    );
  }
}

class _PoleMarker extends StatelessWidget {
  const _PoleMarker({required this.pole, required this.onTap});
  final Pole pole;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = context.statusColors;
    final s = pole.state.status;
    return Semantics(
      button: true,
      label: '${pole.poleCode}, ${s.label}',
      child: GestureDetector(
        onTap: onTap,
        child: Center(
          child: AnimatedContainer(
            duration: context.motion(const Duration(milliseconds: 300)),
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: c.color(s),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2.5),
              boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 6, offset: Offset(0, 2))],
            ),
            child: Icon(s.icon, color: Colors.white, size: 18),
          ),
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onTap, this.icon, this.color});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Material(
      color: selected ? s.secondaryContainer : s.surfaceContainerLowest,
      elevation: 2,
      borderRadius: BorderRadius.circular(Radii.chip),
      child: InkWell(
        borderRadius: BorderRadius.circular(Radii.chip),
        onTap: onTap,
        child: Semantics(
          selected: selected,
          button: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Icon(icon, size: 16, color: color), const SizedBox(width: 4)],
              Text(label, style: Theme.of(context).textTheme.labelLarge),
            ]),
          ),
        ),
      ),
    );
  }
}

class _MapNote extends StatelessWidget {
  const _MapNote({required this.text, required this.icon});
  final String text;
  final IconData icon;
  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(top: Space.xs),
      padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 6),
      decoration: BoxDecoration(color: s.surfaceContainerLowest.withValues(alpha: 0.95), borderRadius: BorderRadius.circular(8)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: s.onSurfaceVariant),
        const SizedBox(width: 6),
        Flexible(child: Text(text, style: Theme.of(context).textTheme.labelSmall)),
      ]),
    );
  }
}

/// Required map-data attribution (tile provider terms).
class _Attribution extends StatelessWidget {
  const _Attribution();
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        color: const Color(0xCCFFFFFF),
        child: const Text(AppConfig.mapsAttribution, style: TextStyle(fontSize: 10, color: Color(0xFF333333))),
      );
}

/// Bottom sheet shown when a marker is tapped. Reads the live store so it updates in place.
class PoleMapSheet extends ConsumerWidget {
  const PoleMapSheet({super.key, required this.poleId});
  final String poleId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(nowTickerProvider);
    final pole = ref.watch(polesControllerProvider.select((s) => s.byId[poleId]));
    final defs = ref.watch(parametersProvider).value;
    final t = Theme.of(context);
    if (pole == null) return const SizedBox(height: 120, child: Center(child: Text('Pole no longer available')));
    final now = correctedNow(ref.read(realtimeProvider));
    final s = pole.state;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.lg),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Wrap(spacing: Space.sm, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text(pole.poleCode, style: t.textTheme.titleLarge),
                if (pole.isDemo) const DemoTag(),
              ]),
            ),
            StatusBadge(s.status),
          ]),
          const SizedBox(height: 2),
          Text(pole.locationText, style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          const SizedBox(height: Space.sm),
          Text('${statusReasonText(s.statusReason)} · last reading ${relativeTime(s.lastReadingAt, now)}', style: t.textTheme.bodySmall),
          const SizedBox(height: Space.md),
          LayoutBuilder(builder: (context, box) {
            final cols = box.maxWidth < 420 ? 2 : 3;
            final w = (box.maxWidth - Space.sm * (cols - 1)) / cols;
            return Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
              for (final k in parameterKeys)
                SizedBox(width: w, child: ReadingTile(def: paramDef(defs, k), reading: s.readings[k]!, freshnessSeconds: s.freshnessSeconds, now: now)),
            ]);
          }),
          const SizedBox(height: Space.md),
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: () {
                  Navigator.of(context).pop();
                  context.push('/poles/${pole.id}');
                },
                icon: const Icon(Icons.open_in_full_rounded),
                label: const Text('View details'),
              ),
            ),
            const SizedBox(width: Space.sm),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  final ok = await openDirections(pole);
                  if (!ok && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No maps app is available to open directions.')));
                  }
                },
                icon: const Icon(Icons.directions_rounded),
                label: const Text('Directions'),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}
