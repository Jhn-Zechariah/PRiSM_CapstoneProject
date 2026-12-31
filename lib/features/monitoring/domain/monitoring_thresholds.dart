/// Approved PRiSM monitoring thresholds.
///
/// These values are the existing veterinary/operational ranges already used by
/// the Temperature and Humidity monitoring screens. Analytics, Reports and the
/// CSV/PDF exports read them from here so every screen gives the same verdict
/// for the same reading.
class MonitoringThresholds {
  const MonitoringThresholds._();

  static const double pigTempLow = 32.0;
  static const double pigTempHigh = 37.0;

  static const double humidityLow = 60.0;
  static const double humidityHigh = 70.0;

  static const double airTempLow = 15.0;
  static const double airTempHigh = 30.0;
}

/// Where a reading sits relative to an approved preferred range.
enum MonitoringRangeStatus { below, inRange, above }

MonitoringRangeStatus monitoringRangeStatus(
  double value,
  double low,
  double high,
) {
  if (value < low) return MonitoringRangeStatus.below;
  if (value > high) return MonitoringRangeStatus.above;
  return MonitoringRangeStatus.inRange;
}

/// Classifies an average against a preferred range, or returns null when the
/// range has no valid readings.
MonitoringRangeStatus? monitoringAverageStatus(
  double? average, {
  required double low,
  required double high,
}) {
  if (average == null || !average.isFinite) return null;
  return monitoringRangeStatus(average, low, high);
}

/// Formats a threshold the way it is shown on monitoring screens (32, 37.5).
String formatMonitoringThreshold(double value) {
  if (!value.isFinite) return '--';
  return value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1);
}

/// Plain-language preferred range such as `32–37 °C` or `60–70%`.
String monitoringPreferredRangeText(double low, double high, String unit) {
  final range =
      '${formatMonitoringThreshold(low)}\u2013'
      '${formatMonitoringThreshold(high)}';
  return unit == '%' ? '$range%' : '$range $unit';
}

/// Smallest change that counts as a real trend change for [unit]. Shared by
/// Analytics, Reports and exports so the same data always gets the same trend.
double monitoringFlatThreshold(String unit) => unit == '%' ? 1.0 : 0.3;

/// Severity shown on live monitoring cards.
///
/// Keeps the approved preferred range as the source of truth while giving
/// non-technical users a clearer three-level signal: Normal, Elevated (just
/// outside the range) and Critical (far outside it). Low readings keep a
/// direction-specific "Low" label unless they are far below the range.
enum MonitoringSeverity { normal, low, elevated, critical }

MonitoringSeverity monitoringSeverityFor(
  double value, {
  required double low,
  required double high,
  required double elevatedMargin,
  required double criticalMargin,
}) {
  if (value < low - criticalMargin || value > high + criticalMargin) {
    return MonitoringSeverity.critical;
  }
  if (value > high) return MonitoringSeverity.elevated;
  if (value < low) return MonitoringSeverity.low;
  return MonitoringSeverity.normal;
}

String monitoringSeverityLabel(MonitoringSeverity severity) =>
    switch (severity) {
      MonitoringSeverity.normal => 'Normal',
      MonitoringSeverity.low => 'Low',
      MonitoringSeverity.elevated => 'Elevated',
      MonitoringSeverity.critical => 'Critical',
    };

/// Clear label for the average's position relative to the preferred range.
String monitoringAverageStatusLabel(MonitoringRangeStatus status) =>
    switch (status) {
      MonitoringRangeStatus.below => 'Average below preferred range',
      MonitoringRangeStatus.inRange => 'Average within preferred range',
      MonitoringRangeStatus.above => 'Average above preferred range',
    };

/// Short, plain-language label used by status pills.
String monitoringRangeLabel(
  MonitoringRangeStatus status, {
  String prefix = 'Average',
}) {
  return switch (status) {
    MonitoringRangeStatus.below => '$prefix below preferred range',
    MonitoringRangeStatus.inRange => '$prefix within preferred range',
    MonitoringRangeStatus.above => '$prefix above preferred range',
  };
}

/// Percentage of plotted period averages that fall inside the preferred range.
///
/// Analytics plots one point per bucket (e.g. hourly or 3-hour average), so
/// this percentage describes plotted periods rather than individual sensor
/// readings.
int? monitoringPlottedInRangePercent(
  Iterable<double> plottedPeriodAverages, {
  required double low,
  required double high,
}) {
  var total = 0;
  var inside = 0;
  for (final value in plottedPeriodAverages) {
    if (!value.isFinite) continue;
    total++;
    if (monitoringRangeStatus(value, low, high) ==
        MonitoringRangeStatus.inRange) {
      inside++;
    }
  }
  if (total == 0) return null;
  return (inside * 100 / total).round();
}

/// Accurate explanation of the plotted-period in-range percentage.
String monitoringPlottedInRangeExplanation({
  required int inside,
  required int total,
  required String periodLabel,
}) {
  final pct = total == 0 ? 0 : (inside * 100 / total).round();
  final unit = periodLabel.endsWith('period')
      ? periodLabel
      : '$periodLabel periods';
  return '$pct% of plotted $unit ($inside of $total period averages) '
      'were inside the preferred range.';
}
