import 'package:prism_app/features/monitoring/data/monitoring_report_service.dart';

import '../domain/sprinkler_recommendation.dart';

/// Loads raw 10-second sensor readings for a single sprinkler run window.
typedef SprinklerRunHistoryLoader =
    Future<List<RawReportReading>> Function(DateTime start, DateTime end);

/// Summary of valid pen-level pig surface readings recorded while a run was on.
class SprinklerDuringRunSummary {
  const SprinklerDuringRunSummary({
    required this.average,
    required this.minimum,
    required this.maximum,
    required this.sampleCount,
  });

  final double average;
  final double minimum;
  final double maximum;
  final int sampleCount;
}

/// The confirmed, elapsed time window of a run that applied water.
///
/// Observed, failed, and still-running logs do not have both confirmed edges,
/// so their during-run history is intentionally unavailable rather than guessed.
({DateTime start, DateTime end})? sprinklerDuringRunRange(SprinklerRun run) {
  final start = run.startedAt;
  final end = run.completedAt;
  if (!run.appliedWater ||
      run.status == RunStatus.inProgress ||
      start == null ||
      end == null ||
      !end.isAfter(start)) {
    return null;
  }
  return (start: start, end: end);
}

/// Builds a summary from actual readings inside [start] and [end] inclusive.
///
/// Invalid or missing readings are skipped; nothing is interpolated or filled.
/// Returns null when there is no valid reading in the run window.
SprinklerDuringRunSummary? summarizeSprinklerDuringRun(
  Iterable<RawReportReading> readings, {
  required DateTime start,
  required DateTime end,
}) {
  var count = 0;
  var sum = 0.0;
  double? minimum;
  double? maximum;

  for (final reading in readings) {
    final timestamp = reading.timestamp;
    if (timestamp.isBefore(start) || timestamp.isAfter(end)) continue;
    final value = SprinklerMeasurements.sensorNumber(
      reading.data['pigBodyTemp'],
      min: 0,
      max: 80,
      valid: reading.data['pigBodyTempValid'],
    );
    if (value == null) continue;
    count++;
    sum += value;
    if (minimum == null || value < minimum) minimum = value;
    if (maximum == null || value > maximum) maximum = value;
  }

  if (count == 0 || minimum == null || maximum == null) return null;
  return SprinklerDuringRunSummary(
    average: sum / count,
    minimum: minimum,
    maximum: maximum,
    sampleCount: count,
  );
}

/// Loads the raw readings for [start, end] using the existing monitoring
/// history source. The monitoring loader uses an exclusive end, so one
/// millisecond is added to include a reading recorded at the stop instant.
Future<List<RawReportReading>> loadSprinklerRunHistory(
  DateTime start,
  DateTime end, {
  required DateTime now,
}) {
  final inclusiveEnd = end.add(const Duration(milliseconds: 1));
  return loadRawReportReadings(start, inclusiveEnd, now: now);
}
