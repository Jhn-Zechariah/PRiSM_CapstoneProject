import 'package:intl/intl.dart';

import '../data/sprinkler_repository.dart';
import '../domain/sprinkler_recommendation.dart';

String formatSprinklerTime(DateTime? time, {bool date = false}) => time == null
    ? 'Unavailable'
    : DateFormat(
        date ? 'MMM d, h:mm a' : 'h:mm a',
      ).format(sprinklerFarmTime(time));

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
