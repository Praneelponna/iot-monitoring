import 'package:flutter_test/flutter_test.dart';
import 'package:iot_pole_monitor/core/format.dart';
import 'package:iot_pole_monitor/features/authentication/login_screen.dart';
import 'package:iot_pole_monitor/features/dashboard/poles_controller.dart';
import 'package:iot_pole_monitor/models/models.dart';

import 'support/fakes.dart';

void main() {
  group('models', () {
    test('parses a pole with partial readings; missing values stay null (never 0)', () {
      final p = makePole('P-1', status: PoleStatus.partial, values: {
        'pm10_inlet': 12.5, 'pm10_outlet': 8, 'pm25_inlet': 5, 'pm25_outlet': 3, 'fan_in': 1, 'fan_out': null,
      });
      expect(p.state.status, PoleStatus.partial);
      expect(p.state.missingParameters, ['fan_out']);
      expect(p.state.readings['fan_out']!.value, isNull);
      expect(p.state.readings['fan_out']!.hasValue, isFalse);
      expect(p.state.readings['pm10_inlet']!.value, 12.5);
      // Round-trips through the offline cache format.
      final again = Pole.fromJson(p.toJson());
      expect(again.state.readings['fan_out']!.value, isNull);
      expect(again.state.status, PoleStatus.partial);
    });

    test('unknown status from the server is treated as offline (fail safe)', () {
      expect(PoleStatus.parse('weird'), PoleStatus.offline);
      expect(PoleStatus.parse(null), PoleStatus.offline);
    });

    test('client-side freshness ages values against server-corrected time', () {
      final at = testNow.subtract(const Duration(seconds: 200));
      final r = ReadingValue(value: 4, receivedAt: at);
      expect(r.isFreshAt(testNow, 300), isTrue);
      expect(r.isFreshAt(testNow.add(const Duration(seconds: 101)), 300), isFalse);
      expect(const ReadingValue().isFreshAt(testNow, 300), isFalse);
    });

    test('status counts come from the data', () {
      final c = StatusCounts.fromPoles([
        makePole('A'), makePole('B'), makePole('C', status: PoleStatus.partial), makePole('D', status: PoleStatus.offline),
      ]);
      expect((c.total, c.active, c.partial, c.offline), (4, 2, 1, 1));
    });
  });

  group('formatting', () {
    const num = ParameterDefinition(key: 'pm10_inlet', label: 'PM10 Inlet', shortLabel: 'PM10 In', category: 'particulate', valueType: 'number');
    const flag = ParameterDefinition(key: 'fan_in', label: 'Fan In', shortLabel: 'Fan In', category: 'fan', valueType: 'boolean');

    test('missing reading formats to null so the UI shows "Unavailable"', () {
      expect(formatReading(null, num), isNull);
      expect(formatReading(0, num), '0');
      expect(formatReading(12.34, num), '12.3');
      expect(formatReading(150.4, num), '150');
    });

    test('boolean fans show On/Off', () {
      expect(formatReading(1, flag), 'On');
      expect(formatReading(0, flag), 'Off');
    });

    test('units are never invented: unconfirmed units are labelled', () {
      expect(unitLabel(num), '');
      const withUnit = ParameterDefinition(key: 'k', label: 'K', shortLabel: 'K', category: 'particulate', valueType: 'number', unit: 'µg/m³');
      expect(unitLabel(withUnit), 'µg/m³ (unconfirmed)');
    });

    test('relative time', () {
      expect(relativeTime(null, testNow), 'never');
      expect(relativeTime(testNow.subtract(const Duration(seconds: 30)), testNow), '30 s ago');
      expect(relativeTime(testNow.subtract(const Duration(minutes: 5)), testNow), '5 min ago');
    });
  });

  group('filterPoles', () {
    final poles = [
      makePole('B-2', location: 'North gate'),
      makePole('A-1', status: PoleStatus.offline, location: 'Car park'),
      makePole('C-3', status: PoleStatus.partial, location: 'North yard'),
      makePole('A-0'),
    ];

    test('orders problems first, then by Pole ID', () {
      expect(filterPoles(poles, const PoleFilter()).map((p) => p.poleCode), ['A-1', 'C-3', 'A-0', 'B-2']);
    });

    test('filters by status and search text', () {
      expect(filterPoles(poles, const PoleFilter(status: PoleStatus.active)).map((p) => p.poleCode), ['A-0', 'B-2']);
      expect(filterPoles(poles, const PoleFilter(query: 'north')).map((p) => p.poleCode), ['C-3', 'B-2']);
      expect(filterPoles(poles, const PoleFilter(query: 'a-1')).single.poleCode, 'A-1');
      expect(filterPoles(poles, const PoleFilter(status: PoleStatus.offline, query: 'north')), isEmpty);
    });
  });

  group('login validation', () {
    test('email and password', () {
      expect(validateEmail(''), isNotNull);
      expect(validateEmail('not-an-email'), isNotNull);
      expect(validateEmail(' worker@site.example '), isNull);
      expect(validatePassword(''), isNotNull);
      expect(validatePassword('x'), isNull);
    });
  });
}
