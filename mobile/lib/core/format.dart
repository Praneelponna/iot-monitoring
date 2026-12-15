import 'package:intl/intl.dart';

import '../models/models.dart';

String relativeTime(DateTime? t, DateTime now) {
  if (t == null) return 'never';
  final d = now.toUtc().difference(t.toUtc());
  if (d.inSeconds < 0) return 'just now';
  if (d.inSeconds < 10) return 'just now';
  if (d.inSeconds < 60) return '${d.inSeconds} s ago';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return '${d.inDays} d ago';
}

String clockTime(DateTime t) => DateFormat.Hms().format(t.toLocal());
String shortDateTime(DateTime t) => DateFormat('d MMM, HH:mm').format(t.toLocal());

/// Formats a reading. Returns null for missing data — callers show "Unavailable", never 0.
String? formatReading(double? v, ParameterDefinition def) {
  if (v == null) return null;
  if (def.isBoolean) return v >= 0.5 ? 'On' : 'Off';
  final s = v.abs() >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// Unit label — explicitly "unit unconfirmed" until confirmed against sensor specs.
String unitLabel(ParameterDefinition def) {
  if (def.isBoolean) return '';
  if (def.unit != null && def.unit!.isNotEmpty) return def.unitConfirmed ? def.unit! : '${def.unit} (unconfirmed)';
  return '';
}

String paramLabel(String key) => ParameterDefinition.defaults[key]?.label ?? key;
