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
import '../dashboard/poles_controller.dart';
import 'pole_form.dart';

final adminPolesProvider = FutureProvider.autoDispose<List<Pole>>((ref) async => (await ref.read(polesRepositoryProvider).list(includeDisabled: true)).poles);
final usersProvider = FutureProvider.autoDispose<List<AppUser>>((ref) => ref.read(adminRepositoryProvider).users());
final auditProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) => ref.read(adminRepositoryProvider).auditLogs());

class AdminScreen extends ConsumerWidget {
  const AdminScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Manage'),
          bottom: const TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
            Tab(text: 'Poles'),
            Tab(text: 'Users'),
            Tab(text: 'Sites'),
            Tab(text: 'Audit log'),
          ]),
        ),
        body: const TabBarView(children: [_PolesTab(), _UsersTab(), _SitesTab(), _AuditTab()]),
      ),
    );
  }
}

Widget _asyncList<T>(AsyncValue<List<T>> v, VoidCallback retry, Widget Function(List<T>) build) => v.when(
      data: build,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ErrorState(message: ApiException.from(e).message, onRetry: retry),
    );

class _PolesTab extends ConsumerWidget {
  const _PolesTab();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> changed() async {
      ref.invalidate(adminPolesProvider);
      await ref.read(polesControllerProvider.notifier).refresh();
    }

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'add-pole',
        onPressed: () async {
          if (await showPoleForm(context) != null) await changed();
        },
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add pole'),
      ),
      body: _asyncList(ref.watch(adminPolesProvider), () => ref.invalidate(adminPolesProvider), (poles) {
        if (poles.isEmpty) return const EmptyState(icon: Icons.cell_tower_outlined, title: 'No poles registered', message: 'Add the first pole to start monitoring.');
        return RefreshIndicator(
          onRefresh: () async => ref.invalidate(adminPolesProvider),
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.lg, 96),
            itemCount: poles.length,
            separatorBuilder: (_, _) => const Divider(),
            itemBuilder: (context, i) {
              final p = poles[i];
              return ListTile(
                leading: Icon(p.state.status.icon, color: context.statusColors.color(p.state.status), semanticLabel: p.state.status.label),
                title: Row(children: [
                  Flexible(child: Text(p.displayName, overflow: TextOverflow.ellipsis)),
                  if (p.isDemo) ...[const SizedBox(width: Space.xs), const DemoTag()],
                ]),
                subtitle: Text('${p.site?.name ?? 'No site'} · ${p.monitoringEnabled ? p.state.status.label : 'Monitoring disabled'}'
                    '${p.hasCoordinates ? '' : ' · no coordinates'}'),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                    tooltip: 'Edit ${p.poleCode}',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () async {
                      if (await showPoleForm(context, pole: p) != null) await changed();
                    },
                  ),
                  IconButton(tooltip: 'Open ${p.poleCode}', icon: const Icon(Icons.chevron_right_rounded), onPressed: () => context.push('/poles/${p.id}')),
                ]),
              );
            },
          ),
        );
      }),
    );
  }
}

class _UsersTab extends ConsumerWidget {
  const _UsersTab();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(currentUserProvider);
    final sites = ref.watch(sitesProvider).value ?? const <Site>[];
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'add-user',
        onPressed: () async {
          if (await showUserForm(context) == true) ref.invalidate(usersProvider);
        },
        icon: const Icon(Icons.person_add_alt_1_rounded),
        label: const Text('Add user'),
      ),
      body: _asyncList(ref.watch(usersProvider), () => ref.invalidate(usersProvider), (users) {
        return ListView.separated(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.lg, 96),
          itemCount: users.length,
          separatorBuilder: (_, _) => const Divider(),
          itemBuilder: (context, i) {
            final u = users[i];
            final siteNames = [for (final s in sites) if (u.siteIds.contains(s.id)) s.code];
            return ListTile(
              leading: CircleAvatar(child: Icon(u.isAdmin ? Icons.admin_panel_settings_rounded : Icons.engineering_rounded)),
              title: Text('${u.name}${u.id == me?.id ? ' (you)' : ''}'),
              subtitle: Text([
                u.email,
                u.isAdmin ? 'Administrator' : 'Site worker${siteNames.isEmpty ? ' · no sites' : ' · ${siteNames.join(', ')}'}',
                if (u.status != 'active') 'DISABLED',
                if (u.lastLoginAt != null) 'Last sign-in ${shortDateTime(u.lastLoginAt!)}',
              ].join('\n')),
              isThreeLine: true,
              trailing: IconButton(
                tooltip: 'Edit ${u.name}',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () async {
                  if (await showUserForm(context, user: u) == true) ref.invalidate(usersProvider);
                },
              ),
            );
          },
        );
      }),
    );
  }
}

Future<bool?> showUserForm(BuildContext context, {AppUser? user}) =>
    showDialog<bool>(context: context, builder: (_) => _UserDialog(user: user));

class _UserDialog extends ConsumerStatefulWidget {
  const _UserDialog({this.user});
  final AppUser? user;
  @override
  ConsumerState<_UserDialog> createState() => _UserDialogState();
}

class _UserDialogState extends ConsumerState<_UserDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.user?.name);
  late final _email = TextEditingController(text: widget.user?.email);
  final _password = TextEditingController();
  late String _role = widget.user?.role ?? 'site_worker';
  late bool _active = (widget.user?.status ?? 'active') == 'active';
  late final Set<String> _sites = {...?widget.user?.siteIds};
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(adminRepositoryProvider);
      if (widget.user == null) {
        await repo.createUser({'name': _name.text.trim(), 'email': _email.text.trim(), 'password': _password.text, 'role': _role, 'siteIds': _sites.toList()});
      } else {
        await repo.updateUser(widget.user!.id, {
          'name': _name.text.trim(),
          'role': _role,
          'status': _active ? 'active' : 'disabled',
          'siteIds': _sites.toList(),
          if (_password.text.isNotEmpty) 'password': _password.text,
        });
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = ApiException.from(e).message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.user == null;
    final sites = ref.watch(sitesProvider);
    return AlertDialog(
      title: Text(isNew ? 'Add user' : 'Edit user'),
      content: SizedBox(
        width: 460,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (_error != null) Padding(padding: const EdgeInsets.only(bottom: Space.sm), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
              TextFormField(controller: _name, decoration: const InputDecoration(labelText: 'Name'), validator: (v) => (v ?? '').trim().isEmpty ? 'Enter a name' : null),
              const SizedBox(height: Space.md),
              TextFormField(
                controller: _email,
                enabled: isNew,
                decoration: const InputDecoration(labelText: 'Email'),
                keyboardType: TextInputType.emailAddress,
                validator: (v) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch((v ?? '').trim()) ? null : 'Enter a valid email',
              ),
              const SizedBox(height: Space.md),
              TextFormField(
                controller: _password,
                obscureText: true,
                autofillHints: const [AutofillHints.newPassword],
                decoration: InputDecoration(labelText: isNew ? 'Initial password' : 'New password (leave empty to keep)', helperText: 'At least 10 characters'),
                validator: (v) {
                  if (!isNew && (v ?? '').isEmpty) return null;
                  return (v ?? '').length < 10 ? 'Use at least 10 characters' : null;
                },
              ),
              const SizedBox(height: Space.md),
              DropdownButtonFormField<String>(
                initialValue: _role,
                decoration: const InputDecoration(labelText: 'Role'),
                items: const [
                  DropdownMenuItem(value: 'site_worker', child: Text('Site worker')),
                  DropdownMenuItem(value: 'admin', child: Text('Administrator')),
                ],
                onChanged: (v) => setState(() => _role = v ?? _role),
              ),
              if (!isNew)
                SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Account active'), value: _active, onChanged: (v) => setState(() => _active = v)),
              if (_role == 'site_worker') ...[
                const SizedBox(height: Space.md),
                Text('Assigned sites', style: Theme.of(context).textTheme.labelLarge),
                sites.when(
                  data: (list) => Wrap(spacing: Space.xs, children: [
                    for (final s in list)
                      FilterChip(
                        label: Text(s.code),
                        tooltip: s.name,
                        selected: _sites.contains(s.id),
                        onSelected: (on) => setState(() => on ? _sites.add(s.id) : _sites.remove(s.id)),
                      ),
                  ]),
                  loading: () => const LinearProgressIndicator(),
                  error: (e, _) => Text(ApiException.from(e).message),
                ),
              ],
            ]),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Saving…' : 'Save')),
      ],
    );
  }
}

class _SitesTab extends ConsumerWidget {
  const _SitesTab();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'add-site',
        onPressed: () async {
          if (await showDialog<bool>(context: context, builder: (_) => const _SiteDialog()) == true) ref.invalidate(sitesProvider);
        },
        icon: const Icon(Icons.add_business_rounded),
        label: const Text('Add site'),
      ),
      body: _asyncList(ref.watch(sitesProvider), () => ref.invalidate(sitesProvider), (sites) {
        if (sites.isEmpty) return const EmptyState(icon: Icons.apartment_rounded, title: 'No sites', message: 'Sites group poles and decide which workers see them.');
        return ListView.separated(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.lg, 96),
          itemCount: sites.length,
          separatorBuilder: (_, _) => const Divider(),
          itemBuilder: (context, i) {
            final s = sites[i];
            return ListTile(
              leading: const Icon(Icons.apartment_rounded),
              title: Row(children: [Flexible(child: Text('${s.code} · ${s.name}')), if (s.isDemo) ...[const SizedBox(width: Space.xs), const DemoTag()]]),
              subtitle: Text('${s.poleCount} pole${s.poleCount == 1 ? '' : 's'}'),
            );
          },
        );
      }),
    );
  }
}

class _SiteDialog extends ConsumerStatefulWidget {
  const _SiteDialog();
  @override
  ConsumerState<_SiteDialog> createState() => _SiteDialogState();
}

class _SiteDialogState extends ConsumerState<_SiteDialog> {
  final _form = GlobalKey<FormState>();
  final _code = TextEditingController();
  final _name = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() => _busy = true);
    try {
      await ref.read(adminRepositoryProvider).createSite({'code': _code.text.trim(), 'name': _name.text.trim()});
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() {
        _error = ApiException.from(e).message;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Add site'),
        content: Form(
          key: _form,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            TextFormField(
              controller: _code,
              decoration: const InputDecoration(labelText: 'Site code'),
              validator: (v) => RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$').hasMatch((v ?? '').trim()) ? null : 'Letters, digits, . _ -',
            ),
            const SizedBox(height: Space.md),
            TextFormField(controller: _name, decoration: const InputDecoration(labelText: 'Site name'), validator: (v) => (v ?? '').trim().isEmpty ? 'Enter a name' : null),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: _busy ? null : _save, child: const Text('Add')),
        ],
      );
}

class _AuditTab extends ConsumerWidget {
  const _AuditTab();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    return _asyncList(ref.watch(auditProvider), () => ref.invalidate(auditProvider), (entries) {
      if (entries.isEmpty) return const EmptyState(icon: Icons.history_rounded, title: 'No audit entries yet');
      return RefreshIndicator(
        onRefresh: () async => ref.invalidate(auditProvider),
        child: ListView.separated(
          padding: const EdgeInsets.all(Space.lg),
          itemCount: entries.length,
          separatorBuilder: (_, _) => const Divider(),
          itemBuilder: (context, i) {
            final e = entries[i];
            final at = DateTime.tryParse('${e['createdAt']}');
            return ListTile(
              dense: true,
              leading: const Icon(Icons.receipt_long_outlined),
              title: Text('${e['action']}'),
              subtitle: Text('${e['actorEmail'] ?? 'system'} · ${e['entityType']}${at != null ? ' · ${shortDateTime(at)}' : ''}', style: t.textTheme.bodySmall),
            );
          },
        ),
      );
    });
  }
}
