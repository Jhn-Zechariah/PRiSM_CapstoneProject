import 'sprinkler_recommendation.dart';

/// Consistent user-facing labels shared by Analytics, Reports, CSV and PDF.
String sprinklerModeLabel(ActivationMode mode) => switch (mode) {
  ActivationMode.automatic => 'Scheduled',
  ActivationMode.manual => 'Manual',
  ActivationMode.unknown => 'Unknown mode',
};

String sprinklerStatusLabel(RunStatus status) => switch (status) {
  RunStatus.completed => 'Completed',
  RunStatus.interrupted => 'Interrupted',
  RunStatus.failed => 'Failed',
  RunStatus.inProgress => 'Running',
  RunStatus.observed => 'Observed',
  RunStatus.unknown => 'Unknown',
};

/// Duration of a run that applied water, or null when it cannot be known.
///
/// A run that is still running is counted only up to [now], so callers must
/// present it as an estimate/so far rather than a final duration.
Duration? sprinklerAppliedRunDuration(SprinklerRun run, {DateTime? now}) {
  if (!run.appliedWater) return null;
  final start = run.startedAt;
  if (start == null) return null;
  if (run.status == RunStatus.inProgress) {
    if (now == null) return null;
    final end = now.isAfter(start) ? now : start;
    return end.difference(start);
  }
  if (run.duration != null && !run.duration!.isNegative) return run.duration;
  final end = run.completedAt;
  if (end == null || end.isBefore(start)) return null;
  return end.difference(start);
}

/// Union of clipped watering intervals, so overlapping runs are never counted
/// twice in the total watering time.
Duration mergedWateringDuration(
  Iterable<(DateTime, DateTime)> intervals, {
  required DateTime rangeStart,
  required DateTime rangeEndExclusive,
}) {
  final clipped = <(DateTime, DateTime)>[];
  for (final (start, end) in intervals) {
    final from = start.isBefore(rangeStart) ? rangeStart : start;
    final to = end.isAfter(rangeEndExclusive)
        ? rangeEndExclusive
        : end;
    if (to.isAfter(from)) clipped.add((from, to));
  }
  if (clipped.isEmpty) return Duration.zero;
  clipped.sort((a, b) => a.$1.compareTo(b.$1));
  var total = Duration.zero;
  var currentStart = clipped.first.$1;
  var currentEnd = clipped.first.$2;
  for (var i = 1; i < clipped.length; i++) {
    final (start, end) = clipped[i];
    if (start.isAfter(currentEnd)) {
      total += currentEnd.difference(currentStart);
      currentStart = start;
      currentEnd = end;
    } else if (end.isAfter(currentEnd)) {
      currentEnd = end;
    }
  }
  total += currentEnd.difference(currentStart);
  return total;
}
