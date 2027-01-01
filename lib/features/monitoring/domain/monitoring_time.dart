import 'package:intl/intl.dart';

/// The farm and all monitoring screens use Philippine Time (UTC+8).
///
/// [monitoringFarmTime] returns a UTC-flagged DateTime whose fields are the
/// Philippine wall-clock date and time. Use it only for formatting or for
/// reading calendar fields; never compare it with real instants.
DateTime monitoringFarmTime(DateTime instant) =>
    instant.toUtc().add(const Duration(hours: 8));

/// Converts Philippine wall-clock fields into the real UTC instant.
DateTime monitoringFarmDateTime(
  int year,
  int month,
  int day, [
  int hour = 0,
  int minute = 0,
  int second = 0,
  int millisecond = 0,
]) => DateTime.utc(
  year,
  month,
  day,
  hour,
  minute,
  second,
  millisecond,
).subtract(const Duration(hours: 8));

/// Start of the Philippine calendar day containing [instant].
DateTime monitoringFarmDayStart(DateTime instant) {
  final farm = monitoringFarmTime(instant);
  return monitoringFarmDateTime(farm.year, farm.month, farm.day);
}

/// Start of the Philippine clock hour containing [instant].
DateTime monitoringFarmHourStart(DateTime instant) {
  final farm = monitoringFarmTime(instant);
  return monitoringFarmDateTime(
    farm.year,
    farm.month,
    farm.day,
    farm.hour,
  );
}

/// First whole Philippine clock hour at or after [instant].
DateTime monitoringCeilHour(DateTime instant) {
  final floor = monitoringFarmHourStart(instant);
  return floor.isAtSameMomentAs(instant)
      ? floor
      : floor.add(const Duration(hours: 1));
}

/// Last whole Philippine clock hour at or before [instant].
DateTime monitoringFloorHour(DateTime instant) => monitoringFarmHourStart(instant);

DateTime monitoringNextHour(DateTime hourStart) =>
    hourStart.add(const Duration(hours: 1));

/// Start of the Philippine-aligned bucket (hourly, 3-hour, 12-hour, ...)
/// containing [instant].
DateTime monitoringBucketStart(DateTime instant, Duration bucket) {
  final ms = bucket.inMilliseconds;
  if (ms <= 0) return instant;
  final dayStart = monitoringFarmDayStart(instant);
  final elapsed = instant.difference(dayStart).inMilliseconds;
  final index = elapsed >= 0 ? elapsed ~/ ms : -((-elapsed + ms - 1) ~/ ms);
  return dayStart.add(Duration(milliseconds: index * ms));
}

String formatMonitoringDateTime(DateTime instant) =>
    DateFormat('MMM d, yyyy h:mm a').format(monitoringFarmTime(instant));

String formatMonitoringDate(DateTime instant) =>
    DateFormat('MMM d, yyyy').format(monitoringFarmTime(instant));

String formatMonitoringClock(DateTime instant) =>
    DateFormat('h:mm:ss a').format(monitoringFarmTime(instant));

String formatMonitoringShortDateTime(DateTime instant) =>
    DateFormat('MMM d, h:mm a').format(monitoringFarmTime(instant));

String formatMonitoringShortDate(DateTime instant) =>
    DateFormat('MMM d').format(monitoringFarmTime(instant));

String formatMonitoringTime(DateTime instant) =>
    DateFormat('h:mm a').format(monitoringFarmTime(instant));

/// Label for a report breakdown/trend bucket. Daily buckets show only the
/// date (never a misleading "12:00 AM"); shorter buckets show date and time.
String formatMonitoringBucketLabel(DateTime bucketStart, Duration bucketSize) {
  final farm = monitoringFarmTime(bucketStart);
  if (bucketSize.inHours >= 24) return DateFormat('MMM d').format(farm);
  return DateFormat('MMM d, h:mm a').format(farm);
}

/// Human-readable period for a plotted average, using Philippine Time.
String formatMonitoringPeriod(DateTime start, DateTime end) {
  final s = monitoringFarmTime(start);
  final e = monitoringFarmTime(end);
  final sameDay = s.year == e.year && s.month == e.month && s.day == e.day;
  final startText = DateFormat('MMM d, h:mm a').format(s);
  final endText = sameDay
      ? DateFormat('h:mm a').format(e)
      : DateFormat('MMM d, h:mm a').format(e);
  return '$startText \u2013 $endText';
}

/// X-axis tick label for time-series charts.
String formatMonitoringAxisTime(DateTime instant, Duration span) {
  final farm = monitoringFarmTime(instant);
  if (span <= const Duration(hours: 24)) {
    return farm.minute == 0
        ? DateFormat('h a').format(farm)
        : DateFormat('h:mm a').format(farm);
  }
  return DateFormat('MMM d').format(farm);
}

/// One duration format used on screens and in CSV/PDF exports. Seconds are
/// kept for longer runs too so short differences are not silently dropped.
String formatMonitoringDuration(Duration duration) {
  final totalSeconds = duration.isNegative ? 0 : duration.inSeconds;
  if (totalSeconds < 60) return '$totalSeconds sec';
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) return '$hours hr $minutes min $seconds sec';
  return '$minutes min $seconds sec';
}
