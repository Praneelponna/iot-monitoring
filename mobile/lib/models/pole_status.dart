import 'package:material_ui/material_ui.dart';

/// The three statuses from the presentation. Exactly three — no others.
enum PoleStatus {
  active('Active', Icons.check_circle_rounded, 'All required parameters received'),
  partial('Partial', Icons.warning_rounded, 'Some required parameters missing'),
  offline('Offline', Icons.cloud_off_rounded, 'No parameters received');

  const PoleStatus(this.label, this.icon, this.description);
  final String label;
  final IconData icon;
  final String description;

  static PoleStatus parse(Object? v) => switch (v) {
        'active' => PoleStatus.active,
        'partial' => PoleStatus.partial,
        _ => PoleStatus.offline,
      };

  /// Sort order: problems first.
  int get severityRank => switch (this) {
        PoleStatus.offline => 0,
        PoleStatus.partial => 1,
        PoleStatus.active => 2,
      };
}

/// Human text for backend status reasons.
String statusReasonText(String reason) => switch (reason) {
      'all_parameters_fresh' => 'All required parameters received',
      'missing_parameters' => 'Some required parameters are not being received',
      'never_reported' => 'Device has never reported',
      'no_recent_data' => 'No data received within the monitoring window',
      'connected_no_valid_parameters' => 'Device connects but sends no valid parameters',
      _ => reason.replaceAll('_', ' '),
    };
