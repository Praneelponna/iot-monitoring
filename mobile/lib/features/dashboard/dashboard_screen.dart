import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../models/models.dart';
import '../../services/location_service.dart';
import '../../services/directions.dart';
import '../../theme/app_theme.dart';
import '../../widgets/kpi_tiles.dart';
import '../../widgets/status_widgets.dart';
import '../../widgets/sync_indicator.dart';
import '../authentication/auth_controller.dart';
import '../poles/pole_details_screen.dart';
import '../poles/pole_widgets.dart';
import '../settings/settings_controller.dart';
import 'nearby_controller.dart';
import 'poles_controller.dart';

/// Pole selected in the master-detail layout (large tablets / iPad landscape).
final selectedPoleIdProvider = NotifierProvider<SelectedPoleController, String?>(SelectedPoleController.new);

class SelectedPoleController extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(currentUserProvider.select((u) => u?.id)); // reset on sign-out / account switch
    return null;
  }

  void select(String? id) => state = id;
}

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final isAdmin = user?.isAdmin ?? false;
    final width = MediaQuery.sizeOf(context).width;
    final masterDetail = width >= Breakpoints.expanded;
    final selected = ref.watch(selectedPoleIdProvider);

    void open(Pole p) {
      if (masterDetail) {
        ref.read(selectedPoleIdProvider.notifier).select(p.id);
      } else {
        context.push('/poles/${p.id}');
      }
    }

    final list = _DashboardList(isAdmin: isAdmin, onOpen: open, selectedId: masterDetail ? selected : null);

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(isAdmin ? 'Network overview' : 'My poles'),
          const SyncIndicator(),
        ]),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: () => ref.read(polesControllerProvider.notifier).refresh(),
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: Space.xs),
        ],
      ),
      body: Column(children: [
        const ConnectionBanner(),
        Expanded(
          child: masterDetail
              ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  SizedBox(width: 460, child: list),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: selected == null
                        ? const EmptyState(icon: Icons.touch_app_outlined, title: 'Select a pole', message: 'Details, live readings and trends appear here.')
                        : PoleDetailsView(key: ValueKey(selected), poleId: selected),
                  ),
                ])
              : list,
        ),
      ]),
    );
  }
}

class _DashboardList extends ConsumerWidget {
  const _DashboardList({required this.isAdmin, required this.onOpen, this.selectedId});
  final bool isAdmin;
  final ValueChanged<Pole> onOpen;
  final String? selectedId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(polesControllerProvider);
    final filter = ref.watch(poleFilterProvider);
    final poles = ref.watch(filteredPolesProvider);
    final ctl = ref.read(polesControllerProvider.notifier);
    final hasDemo = s.byId.values.any((p) => p.isDemo);
    final firstLoad = s.loading && s.byId.isEmpty;

    return RefreshIndicator(
      onRefresh: ctl.refresh,
      child: CustomScrollView(slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, 0),
          sliver: SliverList.list(children: [
            if (hasDemo) const _DemoNotice(),
            if (!isAdmin) ...[const NearbyPanel(), const SizedBox(height: Space.md)],
            if (firstLoad)
              const _KpiSkeleton()
            else
              KpiGrid(
                counts: s.byId.isEmpty && s.error != null ? null : s.counts,
                unresolvedAlerts: s.unresolvedAlerts,
                criticalAlerts: s.criticalAlerts,
                selected: filter.status,
                onSelectStatus: ref.read(poleFilterProvider.notifier).setStatus,
                onAlerts: () => context.go('/alerts'),
              ),
            const SizedBox(height: Space.md),
            _SearchAndFilter(filter: filter),
            SectionHeader(
              isAdmin ? 'All poles' : 'Poles at your sites',
              subtitle: '${poles.length} shown · problems first',
            ),
          ]),
        ),
        if (firstLoad)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg),
            sliver: SliverList.list(children: [
              for (var i = 0; i < 4; i++) const Padding(padding: EdgeInsets.only(bottom: Space.sm), child: Skeleton(height: 140, radius: Radii.card)),
            ]),
          )
        else if (s.byId.isEmpty && s.error != null)
          SliverFillRemaining(hasScrollBody: false, child: ErrorState(message: s.error!.message, onRetry: ctl.refresh))
        else if (s.byId.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              icon: Icons.cell_tower_outlined,
              title: 'No poles yet',
              message: isAdmin ? 'Add poles from the Manage tab.' : 'No poles are assigned to your sites. Contact your administrator.',
            ),
          )
        else if (poles.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(icon: Icons.search_off_rounded, title: 'No matching poles', message: 'Try another search or status filter.'),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.xxl),
            sliver: SliverList.separated(
              itemCount: poles.length,
              separatorBuilder: (_, _) => const SizedBox(height: Space.sm),
              itemBuilder: (context, i) {
                final p = poles[i];
                return PoleCard(
                  key: ValueKey(p.id),
                  pole: p,
                  selected: p.id == selectedId,
                  onOpen: () => onOpen(p),
                  onDirections: isAdmin ? null : () => _directions(context, p),
                );
              },
            ),
          ),
      ]),
    );
  }
}

Future<void> _directions(BuildContext context, Pole p) async {
  final ok = await openDirections(p);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No maps app is available to open directions.')));
  }
}

class _SearchAndFilter extends ConsumerStatefulWidget {
  const _SearchAndFilter({required this.filter});
  final PoleFilter filter;
  @override
  ConsumerState<_SearchAndFilter> createState() => _SearchAndFilterState();
}

class _SearchAndFilterState extends ConsumerState<_SearchAndFilter> {
  late final _q = TextEditingController(text: widget.filter.query);

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.filter;
    final c = context.statusColors;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextField(
        controller: _q,
        onChanged: ref.read(poleFilterProvider.notifier).setQuery,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Search Pole ID, name or location',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: f.query.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Clear search',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () {
                    _q.clear();
                    ref.read(poleFilterProvider.notifier).setQuery('');
                  },
                ),
        ),
      ),
      const SizedBox(height: Space.sm),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          ChoiceChip(label: const Text('All'), selected: f.status == null, onSelected: (_) => ref.read(poleFilterProvider.notifier).setStatus(null)),
          for (final s in PoleStatus.values) ...[
            const SizedBox(width: Space.xs),
            ChoiceChip(
              avatar: Icon(s.icon, size: 16, color: c.color(s)),
              label: Text(s.label),
              selected: f.status == s,
              onSelected: (on) => ref.read(poleFilterProvider.notifier).setStatus(on ? s : null),
            ),
          ],
        ]),
      ),
    ]);
  }
}

class _KpiSkeleton extends StatelessWidget {
  const _KpiSkeleton();
  @override
  Widget build(BuildContext context) => Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
        for (var i = 0; i < 5; i++) const SizedBox(width: 150, child: Skeleton(height: 104, radius: Radii.card)),
      ]);
}

class _DemoNotice extends StatelessWidget {
  const _DemoNotice();
  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: Space.md),
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(color: s.tertiaryContainer, borderRadius: BorderRadius.circular(Radii.tile)),
      child: Row(children: [
        Icon(Icons.science_outlined, color: s.onTertiaryContainer, size: 20),
        const SizedBox(width: Space.sm),
        Expanded(
          child: Text(
            'Poles marked DEMO are simulated. Their readings and locations are not real measurements.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: s.onTertiaryContainer),
          ),
        ),
      ]),
    );
  }
}

/// Site worker: "poles near me". Location is read once, only when the button is pressed.
class NearbyPanel extends ConsumerWidget {
  const NearbyPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final n = ref.watch(nearbyControllerProvider);
    final ctl = ref.read(nearbyControllerProvider.notifier);
    final radius = ref.watch(settingsProvider.select((s) => s.nearbyRadiusKm));
    // Live statuses come from the shared store so nearby cards update in real time.
    final live = ref.watch(polesControllerProvider.select((s) => s.byId));

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.near_me_rounded, color: t.colorScheme.primary),
            const SizedBox(width: Space.sm),
            Expanded(child: Text('Poles near me', style: t.textTheme.titleMedium)),
            PopupMenuButton<double>(
              tooltip: 'Search radius',
              initialValue: radius,
              onSelected: ctl.changeRadius,
              itemBuilder: (_) => [for (final r in AppSettings.radiusOptions) PopupMenuItem(value: r, child: Text(_km(r)))],
              child: Chip(avatar: const Icon(Icons.radar_rounded, size: 16), label: Text('Within ${_km(radius)}')),
            ),
          ]),
          const SizedBox(height: Space.sm),
          if (n.phase == NearbyPhase.idle)
            Text('Uses your current location once to list poles around you. Your location is not stored or tracked.',
                style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          if (n.phase == NearbyPhase.failed && n.failure != null) ...[
            Text(locationFailureText(n.failure!), style: t.textTheme.bodySmall),
            if (n.failure == LocationFailure.deniedForever || n.failure == LocationFailure.serviceDisabled)
              TextButton(onPressed: () => ref.read(locationServiceProvider).openSettings(), child: const Text('Open settings')),
          ],
          if (n.phase == NearbyPhase.failed && n.error != null) Text(n.error!.message, style: t.textTheme.bodySmall),
          if (n.phase == NearbyPhase.ready && n.poles.isEmpty)
            Text('No poles within ${_km(n.radiusKm ?? radius)} of you.', style: t.textTheme.bodySmall),
          if (n.poles.isNotEmpty) ...[
            for (final p in n.poles.take(5))
              _NearbyRow(pole: live[p.id]?.withDistance(p.distanceKm) ?? p),
          ],
          const SizedBox(height: Space.sm),
          FilledButton.tonalIcon(
            onPressed: n.busy ? null : ctl.locate,
            icon: n.busy
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.my_location_rounded),
            label: Text(n.phase == NearbyPhase.locating
                ? 'Getting location…'
                : n.phase == NearbyPhase.loading
                    ? 'Finding poles…'
                    : n.phase == NearbyPhase.idle
                        ? 'Find poles near me'
                        : 'Update'),
          ),
        ]),
      ),
    );
  }

  static String _km(double r) => r < 1 ? '${(r * 1000).round()} m' : '${r % 1 == 0 ? r.toInt() : r} km';
}

class _NearbyRow extends StatelessWidget {
  const _NearbyRow({required this.pole});
  final Pole pole;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final d = pole.distanceKm;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      onTap: () => context.push('/poles/${pole.id}'),
      leading: Icon(pole.state.status.icon, color: context.statusColors.color(pole.state.status), semanticLabel: pole.state.status.label),
      title: Text(pole.poleCode, style: t.textTheme.titleSmall),
      subtitle: Text(
        '${pole.state.status.label}${d == null ? '' : ' · ${d < 1 ? '${(d * 1000).round()} m' : '${d.toStringAsFixed(1)} km'} away'}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: pole.hasCoordinates
          ? IconButton(tooltip: 'Directions to ${pole.poleCode}', icon: const Icon(Icons.directions_rounded), onPressed: () => _directions(context, pole))
          : null,
    );
  }
}
