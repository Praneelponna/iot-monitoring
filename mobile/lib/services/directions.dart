import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/models.dart';

/// Opens turn-by-turn directions in the device's maps app (Apple Maps on iOS,
/// the default maps app / Google Maps elsewhere). Returns false if nothing could open it.
Future<bool> openDirections(Pole pole) async {
  if (!pole.hasCoordinates) return false;
  final lat = pole.latitude!, lng = pole.longitude!;
  final label = Uri.encodeComponent(pole.poleCode);
  final candidates = <Uri>[
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) Uri.parse('https://maps.apple.com/?daddr=$lat,$lng&q=$label'),
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) Uri.parse('google.navigation:q=$lat,$lng'),
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) Uri.parse('geo:$lat,$lng?q=$lat,$lng($label)'),
    Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng'),
  ];
  for (final uri in candidates) {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return true;
    } catch (_) {/* try next */}
  }
  return false;
}
