import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/dashboard/poles_controller.dart';
import '../services/push_service.dart';
import '../theme/app_theme.dart';

class _Dest {
  const _Dest(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon, selectedIcon;
}

/// Adaptive navigation: bottom bar on phones, navigation rail on tablets,
/// extended rail on large tablets / iPad landscape.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.shell, required this.isAdmin});
  final StatefulNavigationShell shell;
  final bool isAdmin;
  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> with WidgetsBindingObserver {
  StreamSubscription<ForegroundPush>? _pushSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pushSub = ref.read(pushServiceProvider).foregroundMessages.listen((m) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${m.title}: ${m.body}'),
        action: m.poleId == null ? null : SnackBarAction(label: 'Open', onPressed: () => context.push('/poles/${m.poleId}')),
      ));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back in the foreground: fetch authoritative state (the socket may have slept).
    if (state == AppLifecycleState.resumed) ref.read(polesControllerProvider.notifier).refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pushSub?.cancel();
    super.dispose();
  }

  List<_Dest> get _dests => [
        const _Dest('Dashboard', Icons.space_dashboard_outlined, Icons.space_dashboard_rounded),
        const _Dest('Map', Icons.map_outlined, Icons.map_rounded),
        const _Dest('Alerts', Icons.notifications_outlined, Icons.notifications_rounded),
        if (widget.isAdmin) const _Dest('Manage', Icons.tune_outlined, Icons.tune_rounded),
        const _Dest('Settings', Icons.settings_outlined, Icons.settings_rounded),
      ];

  void _go(int i) => widget.shell.goBranch(i, initialLocation: i == widget.shell.currentIndex);

  Widget _icon(_Dest d, bool selected, int? alerts) {
    final icon = Icon(selected ? d.selectedIcon : d.icon);
    if (d.label != 'Alerts' || alerts == null || alerts == 0) return icon;
    return Badge(label: Text(alerts > 99 ? '99+' : '$alerts'), child: icon);
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final alerts = ref.watch(polesControllerProvider.select((s) => s.unresolvedAlerts));
    final idx = widget.shell.currentIndex;
    final dests = _dests;

    if (width < Breakpoints.medium) {
      return Scaffold(
        body: widget.shell,
        bottomNavigationBar: NavigationBar(
          selectedIndex: idx,
          onDestinationSelected: _go,
          destinations: [
            for (final (i, d) in dests.indexed)
              NavigationDestination(icon: _icon(d, false, alerts), selectedIcon: _icon(d, true, alerts), label: d.label, tooltip: i == idx ? null : d.label),
          ],
        ),
      );
    }
    final extended = width >= Breakpoints.expanded + 200;
    return Scaffold(
      body: Row(children: [
        SafeArea(
          right: false,
          child: NavigationRail(
            extended: extended,
            selectedIndex: idx,
            onDestinationSelected: _go,
            labelType: extended ? NavigationRailLabelType.none : NavigationRailLabelType.all,
            leading: Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.md),
              child: Icon(Icons.cell_tower_rounded, color: Theme.of(context).colorScheme.primary, size: 28, semanticLabel: 'Pole Monitor'),
            ),
            destinations: [
              for (final d in dests) NavigationRailDestination(icon: _icon(d, false, alerts), selectedIcon: _icon(d, true, alerts), label: Text(d.label)),
            ],
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(child: widget.shell),
      ]),
    );
  }
}
