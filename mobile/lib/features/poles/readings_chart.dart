import 'dart:async';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/status_widgets.dart';

enum ChartRange {
  h1('1 h', Duration(hours: 1)),
  h6('6 h', Duration(hours: 6)),
  d1('24 h', Duration(hours: 24)),
  d7('7 d', Duration(days: 7));

  const ChartRange(this.label, this.duration);
  final String label;
  final Duration duration;
}

typedef ReadingsKey = ({String poleId, ChartRange range});

final readingsSeriesProvider = FutureProvider.autoDispose.family<ReadingSeries, ReadingsKey>((ref, key) async {
  final to = DateTime.now().toUtc();
  return ref.read(polesRepositoryProvider).readings(key.poleId, to.subtract(key.range.duration), to);
});

/// Series colours: categorical slots 1 & 2 (validated for CVD separation in light and dark).
/// Inlet/Outlet keep the same colour in every chart; Outlet is also dashed so identity
/// never depends on colour alone. Status colours are reserved for statuses.
({Color inlet, Color outlet}) seriesColors(BuildContext context) => Theme.of(context).brightness == Brightness.dark
    ? (inlet: const Color(0xFF338CED), outlet: const Color(0xFFE76624))
    : (inlet: const Color(0xFF257DE0), outlet: const Color(0xFFF47230));

/// Builds chart spots with explicit gaps: a missing value or a pause longer than
/// [gapSeconds] breaks the line instead of drawing a misleading straight segment.
List<FlSpot> buildSpots(List<ReadingPoint> points, String key, DateTime origin, {required double gapSeconds}) {
  final out = <FlSpot>[];
  DateTime? prevT;
  for (final p in points) {
    final v = p.values[key];
    if (prevT != null && p.t.difference(prevT).inMilliseconds / 1000 > gapSeconds && out.isNotEmpty && !out.last.isNull()) {
      out.add(FlSpot.nullSpot);
    }
    prevT = p.t;
    if (v == null || v.isNaN) {
      if (out.isNotEmpty && !out.last.isNull()) out.add(FlSpot.nullSpot);
      continue;
    }
    out.add(FlSpot(p.t.difference(origin).inSeconds / 60.0, v));
  }
  while (out.isNotEmpty && out.last.isNull()) {
    out.removeLast();
  }
  return out;
}

/// Gap threshold: 3× the bucket size, or 3× the typical spacing of raw readings (≥ 60 s).
double gapThresholdSeconds(ReadingSeries s) {
  if (s.bucketSeconds != null) return s.bucketSeconds! * 2.5;
  if (s.points.length < 3) return 3600;
  final deltas = <int>[for (var i = 1; i < s.points.length; i++) s.points[i].t.difference(s.points[i - 1].t).inSeconds]..sort();
  final median = deltas[deltas.length ~/ 2];
  return math.max(60, median * 3).toDouble();
}

class TrendsCard extends ConsumerStatefulWidget {
  const TrendsCard({super.key, required this.poleId});
  final String poleId;
  @override
  ConsumerState<TrendsCard> createState() => _TrendsCardState();
}

class _TrendsCardState extends ConsumerState<TrendsCard> {
  ChartRange _range = ChartRange.h1;
  bool _table = false;
  StreamSubscription<dynamic>? _sub;
  DateTime _lastInvalidate = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    // Short ranges follow live readings (throttled to one reload per 15 s).
    _sub = ref.read(realtimeProvider).events.where((e) => e.name == 'pole.reading.updated' && e.data['poleId'] == widget.poleId).listen((_) {
      if (_range.duration > const Duration(hours: 6)) return;
      final now = DateTime.now();
      if (now.difference(_lastInvalidate) < const Duration(seconds: 15)) return;
      _lastInvalidate = now;
      ref.invalidate(readingsSeriesProvider((poleId: widget.poleId, range: _range)));
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final key = (poleId: widget.poleId, range: _range);
    final async = ref.watch(readingsSeriesProvider(key));
    final defs = ref.watch(parametersProvider).value;
    final series = async.value;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: Space.md, runSpacing: Space.sm, crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.spaceBetween, children: [
            Text('Trends', style: t.textTheme.titleMedium),
            Row(mainAxisSize: MainAxisSize.min, children: [
              SegmentedButton<ChartRange>(
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: [for (final r in ChartRange.values) ButtonSegment(value: r, label: Text(r.label))],
                selected: {_range},
                onSelectionChanged: (s) => setState(() => _range = s.first),
              ),
              IconButton(
                tooltip: _table ? 'Show charts' : 'Show as table',
                isSelected: _table,
                onPressed: () => setState(() => _table = !_table),
                icon: Icon(_table ? Icons.show_chart_rounded : Icons.table_rows_outlined),
              ),
            ]),
          ]),
          const SizedBox(height: Space.sm),
          if (async.isLoading && series == null)
            const Padding(padding: EdgeInsets.all(Space.xl), child: Center(child: CircularProgressIndicator()))
          else if (async.hasError && series == null)
            ErrorState(message: ApiException.from(async.error!).message, onRetry: () => ref.invalidate(readingsSeriesProvider(key)))
          else if (series != null) ...[
            if (series.resolution != 'raw')
              Text('Averaged per ${_bucketLabel(series.bucketSeconds)} · gaps mean no data was received',
                  style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant))
            else
              Text('Individual readings · gaps mean no data was received',
                  style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            const SizedBox(height: Space.md),
            if (_table)
              _SeriesTable(series: series, defs: defs)
            else
              LayoutBuilder(builder: (context, box) {
                final panels = [
                  _ChartPanel(title: 'PM10', inKey: 'pm10_inlet', outKey: 'pm10_outlet', series: series, defs: defs, range: _range, zeroBased: true),
                  _ChartPanel(title: 'PM2.5', inKey: 'pm25_inlet', outKey: 'pm25_outlet', series: series, defs: defs, range: _range, zeroBased: true),
                  _ChartPanel(title: 'Fans', inKey: 'fan_in', outKey: 'fan_out', series: series, defs: defs, range: _range, zeroBased: false),
                ];
                if (box.maxWidth < 760) {
                  return Column(children: [for (final p in panels) Padding(padding: const EdgeInsets.only(bottom: Space.lg), child: p)]);
                }
                return Wrap(spacing: Space.lg, runSpacing: Space.lg, children: [
                  for (final p in panels) SizedBox(width: (box.maxWidth - Space.lg) / 2, child: p),
                ]);
              }),
          ],
        ]),
      ),
    );
  }

  static String _bucketLabel(int? s) {
    if (s == null) return 'interval';
    if (s < 3600) return '${(s / 60).round()} min';
    if (s < 86400) return '${(s / 3600).round()} h';
    return '${(s / 86400).round()} d';
  }
}

class _ChartPanel extends StatelessWidget {
  const _ChartPanel({
    required this.title,
    required this.inKey,
    required this.outKey,
    required this.series,
    required this.defs,
    required this.range,
    required this.zeroBased,
  });
  final String title, inKey, outKey;
  final ReadingSeries series;
  final Map<String, ParameterDefinition>? defs;
  final ChartRange range;
  final bool zeroBased;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final colors = seriesColors(context);
    final inDef = paramDef(defs, inKey), outDef = paramDef(defs, outKey);
    final gap = gapThresholdSeconds(series);
    final inSpots = buildSpots(series.points, inKey, series.from, gapSeconds: gap);
    final outSpots = buildSpots(series.points, outKey, series.from, gapSeconds: gap);
    final unit = unitLabel(inDef);
    final hasData = inSpots.any((s) => !s.isNull()) || outSpots.any((s) => !s.isNull());
    final grid = t.brightness == Brightness.dark ? const Color(0xFF303030) : const Color(0xFFE7E7E7);
    final axis = t.brightness == Brightness.dark ? const Color(0xFF474747) : const Color(0xFFC2C2C2);
    final ink2 = t.colorScheme.onSurfaceVariant;
    final maxX = series.to.difference(series.from).inSeconds / 60.0;
    final fmt = range.duration > const Duration(hours: 24) ? DateFormat('d MMM') : DateFormat.Hm();

    final values = [...inSpots, ...outSpots].where((s) => !s.isNull()).map((s) => s.y);
    double? minY, maxY;
    if (values.isNotEmpty) {
      final hi = values.reduce(math.max), lo = values.reduce(math.min);
      final pad = math.max((hi - lo) * 0.1, hi.abs() * 0.05 + 0.5);
      maxY = hi + pad;
      minY = zeroBased ? 0 : lo - pad;
    }

    return Semantics(
      label: '$title trend chart, ${range.label}. Inlet and outlet series. Use the table view for exact values.',
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(title, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Text(unit.isEmpty ? (inDef.isBoolean ? 'On / Off' : 'unit not yet confirmed') : unit,
                style: t.textTheme.labelSmall?.copyWith(color: ink2), overflow: TextOverflow.ellipsis),
          ),
        ]),
        const SizedBox(height: Space.xs),
        Wrap(spacing: Space.lg, children: [
          _LegendItem(color: colors.inlet, label: inDef.label, dashed: false),
          _LegendItem(color: colors.outlet, label: outDef.label, dashed: true),
        ]),
        const SizedBox(height: Space.sm),
        SizedBox(
          height: 180,
          child: !hasData
              ? Center(child: Text('No readings in this period', style: t.textTheme.bodySmall?.copyWith(color: ink2)))
              : LineChart(
                  duration: context.motion(const Duration(milliseconds: 250)),
                  LineChartData(
                    minX: 0,
                    maxX: maxX,
                    minY: minY,
                    maxY: maxY,
                    clipData: const FlClipData.all(),
                    gridData: FlGridData(
                      drawVerticalLine: false,
                      getDrawingHorizontalLine: (_) => FlLine(color: grid, strokeWidth: 1),
                    ),
                    borderData: FlBorderData(show: true, border: Border(bottom: BorderSide(color: axis))),
                    titlesData: FlTitlesData(
                      topTitles: const AxisTitles(),
                      rightTitles: const AxisTitles(),
                      leftTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 40,
                          getTitlesWidget: (v, meta) => SideTitleWidget(
                            meta: meta,
                            child: Text(meta.formattedValue, style: t.textTheme.labelSmall?.copyWith(color: ink2, fontFeatures: tabular)),
                          ),
                        ),
                      ),
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 24,
                          interval: maxX / 4,
                          getTitlesWidget: (v, meta) {
                            if (v == meta.max || v == meta.min) return const SizedBox.shrink();
                            final at = series.from.add(Duration(seconds: (v * 60).round()));
                            return SideTitleWidget(meta: meta, child: Text(fmt.format(at.toLocal()), style: t.textTheme.labelSmall?.copyWith(color: ink2)));
                          },
                        ),
                      ),
                    ),
                    lineTouchData: LineTouchData(
                      handleBuiltInTouches: true,
                      getTouchedSpotIndicator: (bar, idx) => [
                        for (final _ in idx)
                          TouchedSpotIndicatorData(
                            FlLine(color: axis, strokeWidth: 1),
                            FlDotData(
                              getDotPainter: (spot, _, b, _) =>
                                  FlDotCirclePainter(radius: 4, color: b.color ?? colors.inlet, strokeWidth: 2, strokeColor: t.colorScheme.surface),
                            ),
                          ),
                      ],
                      touchTooltipData: LineTouchTooltipData(
                        fitInsideHorizontally: true,
                        fitInsideVertically: true,
                        maxContentWidth: 200,
                        tooltipBorderRadius: BorderRadius.circular(8),
                        tooltipBorder: BorderSide(color: t.colorScheme.outlineVariant),
                        getTooltipColor: (_) => t.colorScheme.surfaceContainerHighest,
                        getTooltipItems: (spots) => [
                          for (final (i, s) in spots.indexed)
                            LineTooltipItem(
                              '${i == 0 ? '${DateFormat('d MMM HH:mm:ss').format(series.from.add(Duration(seconds: (s.x * 60).round())).toLocal())}\n' : ''}'
                              '${s.barIndex == 0 ? inDef.shortLabel : outDef.shortLabel}: ${formatReading(s.y, s.barIndex == 0 ? inDef : outDef)}',
                              t.textTheme.labelMedium!.copyWith(color: t.colorScheme.onSurface, fontFeatures: tabular),
                            ),
                        ],
                      ),
                    ),
                    lineBarsData: [
                      _bar(inSpots, colors.inlet, dashed: false),
                      _bar(outSpots, colors.outlet, dashed: true),
                    ],
                  ),
                ),
        ),
      ]),
    );
  }

  LineChartBarData _bar(List<FlSpot> spots, Color c, {required bool dashed}) {
    // Points isolated by gaps get a dot (a lone point would otherwise be invisible).
    final isolated = <double>{
      for (var i = 0; i < spots.length; i++)
        if (!spots[i].isNull() && (i == 0 || spots[i - 1].isNull()) && (i == spots.length - 1 || spots[i + 1].isNull())) spots[i].x,
    };
    return LineChartBarData(
      spots: spots,
      color: c,
      barWidth: 2,
      isCurved: false,
      isStrokeCapRound: true,
      dashArray: dashed ? const [6, 4] : null,
      dotData: FlDotData(
        show: isolated.isNotEmpty,
        checkToShowDot: (spot, _) => isolated.contains(spot.x),
        getDotPainter: (s, _, b, _) => FlDotCirclePainter(radius: 3, color: c, strokeWidth: 0),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.color, required this.label, required this.dashed});
  final Color color;
  final String label;
  final bool dashed;
  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        width: 22,
        height: 10,
        child: CustomPaint(painter: _LegendLinePainter(color, dashed)),
      ),
      const SizedBox(width: 6),
      Text(label, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
    ]);
  }
}

class _LegendLinePainter extends CustomPainter {
  _LegendLinePainter(this.color, this.dashed);
  final Color color;
  final bool dashed;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    final y = size.height / 2;
    if (!dashed) {
      canvas.drawLine(Offset(1, y), Offset(size.width - 1, y), p);
    } else {
      for (double x = 1; x < size.width; x += 9) {
        canvas.drawLine(Offset(x, y), Offset(math.min(x + 5, size.width - 1), y), p);
      }
    }
  }

  @override
  bool shouldRepaint(_LegendLinePainter old) => old.color != color || old.dashed != dashed;
}

/// Accessible table alternative to the charts (newest first, up to 60 rows).
class _SeriesTable extends StatelessWidget {
  const _SeriesTable({required this.series, required this.defs});
  final ReadingSeries series;
  final Map<String, ParameterDefinition>? defs;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final rows = series.points.reversed.take(60).toList();
    if (rows.isEmpty) {
      return Padding(padding: const EdgeInsets.all(Space.lg), child: Text('No readings in this period', style: t.textTheme.bodySmall));
    }
    final fmt = DateFormat('d MMM HH:mm:ss');
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingTextStyle: t.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
        dataTextStyle: t.textTheme.bodySmall?.copyWith(fontFeatures: tabular),
        columnSpacing: Space.lg,
        headingRowHeight: 36,
        dataRowMinHeight: 32,
        dataRowMaxHeight: 36,
        columns: [
          const DataColumn(label: Text('Time')),
          for (final k in parameterKeys) DataColumn(numeric: true, label: Text(paramDef(defs, k).shortLabel)),
        ],
        rows: [
          for (final p in rows)
            DataRow(cells: [
              DataCell(Text(fmt.format(p.t.toLocal()))),
              for (final k in parameterKeys) DataCell(Text(formatReading(p.values[k], paramDef(defs, k)) ?? '—')),
            ]),
        ],
      ),
    );
  }
}
