import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';

final sitesProvider = FutureProvider.autoDispose<List<Site>>((ref) => ref.read(adminRepositoryProvider).sites());

/// Create (pole == null) or edit a pole. Returns the saved pole, and for a new pole
/// shows the one-time device credentials.
Future<Pole?> showPoleForm(BuildContext context, {Pole? pole}) => Navigator.of(context).push<Pole>(
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => PoleFormScreen(pole: pole)),
    );

class PoleFormScreen extends ConsumerStatefulWidget {
  const PoleFormScreen({super.key, this.pole});
  final Pole? pole;
  @override
  ConsumerState<PoleFormScreen> createState() => _PoleFormScreenState();
}

class _PoleFormScreenState extends ConsumerState<PoleFormScreen> {
  final _form = GlobalKey<FormState>();
  late final _code = TextEditingController(text: widget.pole?.poleCode);
  late final _name = TextEditingController(text: widget.pole?.name);
  late final _location = TextEditingController(text: widget.pole?.locationText);
  late final _lat = TextEditingController(text: widget.pole?.latitude?.toString());
  late final _lng = TextEditingController(text: widget.pole?.longitude?.toString());
  late final _freshness = TextEditingController(text: (widget.pole?.config['freshnessSeconds'] as num?)?.toString() ?? '');
  late final _interval = TextEditingController(text: (widget.pole?.config['expectedIntervalSeconds'] as num?)?.toString() ?? '');
  late bool _verified = widget.pole?.coordinatesVerified ?? false;
  late bool _monitoring = widget.pole?.monitoringEnabled ?? true;
  late String? _siteId = widget.pole?.site?.id;
  late final Set<String> _required = {...((widget.pole?.config['requiredParameters'] as List?)?.cast<String>() ?? parameterKeys)};
  bool _busy = false;
  String? _error;

  bool get _isNew => widget.pole == null;

  @override
  void dispose() {
    for (final c in [_code, _name, _location, _lat, _lng, _freshness, _interval]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _coord(String? v, double min, double max) {
    final s = v?.trim() ?? '';
    if (s.isEmpty) return null;
    final d = double.tryParse(s);
    if (d == null || d < min || d > max) return 'Enter a number between $min and $max';
    return null;
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    final lat = double.tryParse(_lat.text.trim()), lng = double.tryParse(_lng.text.trim());
    if ((lat == null) != (lng == null)) {
      setState(() => _error = 'Enter both latitude and longitude, or leave both empty.');
      return;
    }
    if (_required.isEmpty) {
      setState(() => _error = 'Select at least one required parameter.');
      return;
    }
    final freshness = int.tryParse(_freshness.text.trim());
    final interval = int.tryParse(_interval.text.trim());
    final body = <String, dynamic>{
      if (_isNew) 'poleCode': _code.text.trim(),
      'name': _name.text.trim().isEmpty ? null : _name.text.trim(),
      'locationText': _location.text.trim(),
      'latitude': lat,
      'longitude': lng,
      'coordinatesVerified': lat != null && _verified,
      'siteId': _siteId,
      'monitoringEnabled': _monitoring,
      'config': {
        'requiredParameters': [for (final k in parameterKeys) if (_required.contains(k)) k],
        'freshnessSeconds': ?freshness,
        'expectedIntervalSeconds': ?interval,
      },
    };
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(polesRepositoryProvider);
      if (_isNew) {
        final created = await repo.create(body);
        if (!mounted) return;
        await showDeviceCredentials(context, deviceId: created.deviceId, deviceKey: created.deviceKey, poleCode: created.pole.poleCode);
        if (mounted) Navigator.of(context).pop(created.pole);
      } else {
        final updated = await repo.update(widget.pole!.id, body);
        if (mounted) Navigator.of(context).pop(updated);
      }
    } catch (e) {
      setState(() => _error = ApiException.from(e).message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final sites = ref.watch(sitesProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(_isNew ? 'Add pole' : 'Edit ${widget.pole!.poleCode}'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: Space.sm),
            child: FilledButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Saving…' : 'Save')),
          ),
        ],
      ),
      body: Form(
        key: _form,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(padding: const EdgeInsets.all(Space.lg), children: [
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: Space.md),
                  child: Text(_error!, style: TextStyle(color: t.colorScheme.error, fontWeight: FontWeight.w600)),
                ),
              TextFormField(
                controller: _code,
                enabled: _isNew,
                decoration: const InputDecoration(labelText: 'Pole ID', helperText: 'Letters, digits, . _ - (cannot be changed later)'),
                validator: (v) => (v == null || !RegExp(r'^[A-Za-z0-9._-]{1,64}$').hasMatch(v.trim())) ? 'Enter a valid Pole ID' : null,
              ),
              const SizedBox(height: Space.md),
              TextFormField(controller: _name, decoration: const InputDecoration(labelText: 'Name (optional)')),
              const SizedBox(height: Space.md),
              TextFormField(
                controller: _location,
                decoration: const InputDecoration(labelText: 'Pole Location', helperText: 'Description of where the pole is installed'),
                validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter the pole location' : null,
                maxLines: 2,
              ),
              const SizedBox(height: Space.md),
              Row(children: [
                Expanded(
                  child: TextFormField(
                    controller: _lat,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[-0-9.]'))],
                    decoration: const InputDecoration(labelText: 'Latitude (optional)'),
                    validator: (v) => _coord(v, -90, 90),
                  ),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: TextFormField(
                    controller: _lng,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[-0-9.]'))],
                    decoration: const InputDecoration(labelText: 'Longitude (optional)'),
                    validator: (v) => _coord(v, -180, 180),
                  ),
                ),
              ]),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Coordinates verified on site'),
                subtitle: const Text('Only mark as verified after confirming the position at the pole.'),
                value: _verified,
                onChanged: (v) => setState(() => _verified = v),
              ),
              const SizedBox(height: Space.sm),
              sites.when(
                data: (list) => DropdownButtonFormField<String?>(
                  initialValue: list.any((s) => s.id == _siteId) ? _siteId : null,
                  decoration: const InputDecoration(labelText: 'Site'),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('No site (admins only)')),
                    for (final s in list) DropdownMenuItem(value: s.id, child: Text('${s.code} · ${s.name}')),
                  ],
                  onChanged: (v) => setState(() => _siteId = v),
                ),
                loading: () => const LinearProgressIndicator(),
                error: (e, _) => Text('Could not load sites: ${ApiException.from(e).message}'),
              ),
              const SizedBox(height: Space.lg),
              Text('Status rules', style: t.textTheme.titleMedium),
              const SizedBox(height: Space.xs),
              Text('Required parameters decide Active / Partial. Leave timing empty to use the server defaults.',
                  style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
              const SizedBox(height: Space.sm),
              Wrap(spacing: Space.sm, runSpacing: Space.xs, children: [
                for (final k in parameterKeys)
                  FilterChip(
                    label: Text(ParameterDefinition.defaults[k]!.label),
                    selected: _required.contains(k),
                    onSelected: (on) => setState(() => on ? _required.add(k) : _required.remove(k)),
                  ),
              ]),
              const SizedBox(height: Space.md),
              Row(children: [
                Expanded(
                  child: TextFormField(
                    controller: _freshness,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(labelText: 'Freshness window (s)', helperText: 'Data older than this is missing'),
                    validator: (v) {
                      final n = int.tryParse(v ?? '');
                      if ((v ?? '').isEmpty) return null;
                      return n == null || n < 10 || n > 604800 ? '10 – 604800' : null;
                    },
                  ),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: TextFormField(
                    controller: _interval,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(labelText: 'Expected interval (s)', helperText: 'How often the device reports'),
                    validator: (v) {
                      final n = int.tryParse(v ?? '');
                      if ((v ?? '').isEmpty) return null;
                      return n == null || n < 1 || n > 86400 ? '1 – 86400' : null;
                    },
                  ),
                ),
              ]),
              const SizedBox(height: Space.md),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Monitoring enabled'),
                subtitle: const Text('Disabled poles are hidden from dashboards and raise no alerts.'),
                value: _monitoring,
                onChanged: (v) => setState(() => _monitoring = v),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Shows device credentials exactly once, with copy buttons. They are not stored on the phone.
Future<void> showDeviceCredentials(BuildContext context, {required String deviceId, required String deviceKey, required String poleCode}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) {
      final t = Theme.of(ctx);
      Widget row(String label, String value) => ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(label),
            subtitle: SelectableText(value, style: t.textTheme.bodySmall?.copyWith(fontFamily: 'monospace')),
            trailing: IconButton(
              tooltip: 'Copy $label',
              icon: const Icon(Icons.copy_rounded),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: value));
                ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(SnackBar(content: Text('$label copied')));
              },
            ),
          );
      return AlertDialog(
        title: Text('Device credentials · $poleCode'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Configure the pole controller with these values. The key is shown only once and is not stored in the app — '
                'if it is lost, rotate it.', style: t.textTheme.bodySmall),
            const SizedBox(height: Space.md),
            row('Device ID', deviceId),
            row('Device key', deviceKey),
          ]),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('I have stored the key'))],
      );
    },
  );
}
