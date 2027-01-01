import 'package:intl/intl.dart';
import 'package:prism_app/core/theme/app_theme.dart';

import '../data/sprinkler_repository.dart';
import '../domain/sprinkler_recommendation.dart';

String formatSprinklerTime(DateTime? time, {bool date = false}) => time == null
    ? 'Unavailable'
    : DateFormat(
        date ? 'MMM d, h:mm a' : 'h:mm a',
      ).format(sprinklerFarmTime(time));

String formatLastSprinkling(DateTime? time, {required DateTime now}) {
  if (time == null) return 'Unavailable';

  final elapsed = now.difference(time);
  if (elapsed >= const Duration(days: 1)) {
    return DateFormat.yMMMd().format(sprinklerFarmTime(time));
  }
  if (elapsed.inMinutes <= 0) return 'just now';

  final hours = elapsed.inHours;
  if (hours > 0) return '$hours hour${hours == 1 ? '' : 's'} ago';

  final minutes = elapsed.inMinutes;
  return '$minutes minute${minutes == 1 ? '' : 's'} ago';
}

String formatSprinklerCountdown(Duration duration) {
  final seconds = duration.isNegative
      ? 0
      : (duration.inMilliseconds + 999) ~/ 1000;
  return [
    seconds ~/ 3600,
    (seconds ~/ 60) % 60,
    seconds % 60,
  ].map((part) => part.toString().padLeft(2, '0')).join(':');
}

String formatSprinklerDuration(Duration duration) {
  final minutes = duration.inMinutes;
  final seconds = duration.inSeconds % 60;
  return minutes == 0 ? '$seconds sec' : '$minutes min $seconds sec';
}

String sprinklerRiskLabel(HeatRisk risk) => switch (risk) {
  HeatRisk.normal => 'Normal',
  HeatRisk.mild => 'Mild heat stress risk',
  HeatRisk.moderate => 'Moderate heat stress risk',
  HeatRisk.severe => 'Severe heat stress risk',
};

String formatSprinklerReading(double? value, String unit) =>
    value == null ? 'Unavailable' : '${value.toStringAsFixed(1)}$unit';

StatusTone sprinklerRunStatusTone(RunStatus status) => switch (status) {
  RunStatus.completed => StatusTone.success,
  RunStatus.interrupted => StatusTone.warning,
  RunStatus.failed => StatusTone.danger,
  RunStatus.inProgress => StatusTone.info,
  RunStatus.observed || RunStatus.unknown => StatusTone.neutral,
};

String sprinklerActivationMethodLabel(ActivationMode mode) => switch (mode) {
  ActivationMode.manual => 'Turned on manually',
  ActivationMode.automatic => 'Turned on by schedule',
  ActivationMode.unknown => 'Activation method not recorded',
};

String? formatSprinklerStopReason(String? reason) {
  final text = reason?.trim();
  if (text == null || text.isEmpty) return null;
  return switch (text) {
    'Low water level' => 'Stopped because of low water level',
    'Wi-Fi connection lost' => 'Stopped because the Wi-Fi connection was lost',
    'Water sensor invalid' =>
      'Stopped because the water sensor reading was invalid',
    'Water reading stale' =>
      'Stopped because the water level reading was out of date',
    'Run time limit reached' =>
      'Stopped because the run time limit was reached',
    'Stop command received' => 'Stopped because a stop command was received',
    'Controller restarted' => 'Stopped because the controller restarted',
    _ => 'Stopped: $text',
  };
}

/// Observed change between two stored readings, calculated from the same
/// one-decimal values shown in the UI so the numbers always add up visibly.
double? sprinklerObservedTemperatureChange(double? start, double? end) {
  if (start == null || end == null) return null;
  final startShown = double.parse(start.toStringAsFixed(1));
  final endShown = double.parse(end.toStringAsFixed(1));
  return double.parse((endShown - startShown).toStringAsFixed(1));
}

double _roundTemperatureChange(double change) =>
    double.parse(change.toStringAsFixed(1));

String formatSprinklerObservedChange(double change) {
  final rounded = _roundTemperatureChange(change);
  if (rounded == 0) return '0.0\u00B0C';
  final sign = rounded > 0 ? '+' : '-';
  return '$sign${rounded.abs().toStringAsFixed(1)}\u00B0C';
}

String sprinklerTemperatureDirection(double change) {
  final rounded = _roundTemperatureChange(change);
  if (rounded == 0) return 'Nearly unchanged';
  return rounded < 0 ? 'Decreased' : 'Increased';
}

bool _sameFarmDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String formatSprinklerRunTimeRange(SprinklerRun run) {
  final start = run.startedAt == null
      ? null
      : sprinklerFarmTime(run.startedAt!);
  final end = (run.completedAt ?? run.observedOffAt) == null
      ? null
      : sprinklerFarmTime((run.completedAt ?? run.observedOffAt)!);

  if (start != null && end != null) {
    if (_sameFarmDay(start, end)) {
      return '${DateFormat.jm().format(start)} \u2013 '
          '${DateFormat.jm().format(end)}';
    }
    return '${DateFormat('MMM d, h:mm a').format(start)} \u2013 '
        '${DateFormat('MMM d, h:mm a').format(end)}';
  }
  if (start != null) {
    final suffix = run.status == RunStatus.inProgress
        ? 'Still running'
        : 'End time not recorded';
    return '${DateFormat.jm().format(start)} \u2013 $suffix';
  }
  if (end != null) {
    return 'End time ${DateFormat('MMM d, h:mm a').format(end)}';
  }
  return 'Start and end times not recorded';
}

String formatSprinklerDetailTime(
  DateTime? time,
  DateTime headerDate, {
  String empty = 'Not recorded',
}) {
  if (time == null) return empty;
  final farmTime = sprinklerFarmTime(time);
  final formatter = _sameFarmDay(farmTime, headerDate)
      ? DateFormat('h:mm:ss a')
      : DateFormat('MMM d, h:mm:ss a');
  return formatter.format(farmTime);
}
