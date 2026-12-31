import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:prism_app/core/services/account_cache_policy.dart';
import 'package:prism_app/features/monitoring/data/today_readings_store.dart';

/// One successful forecast stored by the PRiSM forecast API.
class ForecastRecord {
  const ForecastRecord({
    required this.id,
    required this.generatedAt,
    required this.predicted15,
    required this.predicted30,
    this.latestReadingAt,
    this.riskLevel,
    this.modelVersion,
    this.syntheticOnly = false,
    this.modelDataSource,
  });

  final String id;
  final DateTime generatedAt;
  final DateTime? latestReadingAt;
  final double? predicted15;
  final double? predicted30;
  final String? riskLevel;
  final String? modelVersion;
  final bool syntheticOnly;
  final String? modelDataSource;

  /// Forecasts are relative to the newest reading the model used; fall back to
  /// generation time for older documents without latest_reading_at.
  DateTime get baseTime => latestReadingAt ?? generatedAt;

  bool get isSimulatedModel =>
      syntheticOnly || (modelDataSource?.toLowerCase() == 'synthetic');
}

class PigTempReading {
  const PigTempReading(this.timestamp, this.value);

  final DateTime timestamp;
  final double value;

  /// Returns null when the reading is marked invalid or outside the sensor's
  /// accepted pig surface temperature range.
  static PigTempReading? fromData(DateTime timestamp, Map<String, dynamic> data) {
    if (data['pigBodyTempValid'] == false) return null;
    final raw = data['pigBodyTemp'];
    if (raw is! num) return null;
    final value = raw.toDouble();
    if (!value.isFinite || value < 0 || value > 80) return null;
    return PigTempReading(timestamp, value);
  }
}

class ForecastComparisonRow {
  const ForecastComparisonRow({
    required this.forecast,
    this.actual15,
    this.actual30,
  });

  final ForecastRecord forecast;
  final double? actual15;
  final double? actual30;

  double? get error15 => actual15 == null || forecast.predicted15 == null
      ? null
      : actual15! - forecast.predicted15!;
  double? get error30 => actual30 == null || forecast.predicted30 == null
      ? null
      : actual30! - forecast.predicted30!;

  bool get hasComparison => error15 != null || error30 != null;
}

class ForecastAccuracySummary {
  const ForecastAccuracySummary({
    required this.rows,
    required this.forecastCount,
    required this.compared15,
    required this.compared30,
    required this.mae15,
    required this.mae30,
    required this.bias15,
    required this.bias30,
    required this.includesSimulatedModel,
  });

  final List<ForecastComparisonRow> rows;
  final int forecastCount;
  final int compared15;
  final int compared30;
  final double? mae15;
  final double? mae30;

  /// Mean signed error (actual - predicted); positive means the forecast was
  /// lower than the recorded reading.
  final double? bias15;
  final double? bias30;
  final bool includesSimulatedModel;

  bool get hasComparisons => compared15 > 0 || compared30 > 0;
  int get comparedForecasts =>
      rows.where((row) => row.hasComparison).length;
}

class ForecastComparisonLoaders {
  const ForecastComparisonLoaders({
    required this.forecastLoader,
    required this.readingLoader,
  });

  final Future<List<ForecastRecord>> Function(DateTime now) forecastLoader;
  final Future<List<PigTempReading>> Function(DateTime start, DateTime end)
  readingLoader;
}

/// Loads stored forecast history and compares it with recorded pig surface
/// temperature readings. All comparisons use real stored values only.
class ForecastHistoryStore {
  static const Duration defaultWindow = Duration(hours: 12);
  static const Duration defaultTolerance = Duration(minutes: 2);

  static Future<ForecastAccuracySummary> loadComparison({
    DateTime Function()? clock,
    ForecastComparisonLoaders? loaders,
    Duration window = defaultWindow,
    Duration tolerance = defaultTolerance,
    int limit = 50,
  }) async {
    final now = (clock ?? DateTime.now)();
    final forecastLoader = loaders?.forecastLoader ?? _fetchRecent;
    final readingLoader = loaders?.readingLoader ?? _loadRawReadings;

    final forecasts = await forecastLoader(now);
    if (forecasts.isEmpty) {
      return ForecastAccuracySummary(
        rows: const [],
        forecastCount: 0,
        compared15: 0,
        compared30: 0,
        mae15: null,
        mae30: null,
        bias15: null,
        bias30: null,
        includesSimulatedModel: false,
      );
    }

    final dueTargets = <DateTime>[];
    for (final forecast in forecasts) {
      for (final minutes in const [15, 30]) {
        final predicted = minutes == 15
            ? forecast.predicted15
            : forecast.predicted30;
        if (predicted == null || !predicted.isFinite) continue;
        final target = forecast.baseTime.add(Duration(minutes: minutes));
        if (!target.isAfter(now)) dueTargets.add(target);
      }
    }

    var readings = const <PigTempReading>[];
    if (dueTargets.isNotEmpty) {
      dueTargets.sort();
      final earliest = dueTargets.first.subtract(tolerance);
      final latest = dueTargets.last.add(tolerance);
      readings = await readingLoader(earliest, latest.isAfter(now) ? now : latest);
    }

    return compareForecasts(
      forecasts,
      readings,
      now,
      tolerance: tolerance,
    );
  }

  /// Pure comparison used by the UI and tests.
  static ForecastAccuracySummary compareForecasts(
    List<ForecastRecord> forecasts,
    List<PigTempReading> readings,
    DateTime now, {
    Duration tolerance = defaultTolerance,
  }) {
    final sortedReadings = [...readings]
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final sortedForecasts = [...forecasts]
      ..sort((a, b) => b.generatedAt.compareTo(a.generatedAt));

    final rows = <ForecastComparisonRow>[];
    final errors15 = <double>[];
    final errors30 = <double>[];

    double? nearest(DateTime target) {
      if (sortedReadings.isEmpty) return null;
      var low = 0;
      var high = sortedReadings.length;
      while (low < high) {
        final mid = (low + high) ~/ 2;
        if (sortedReadings[mid].timestamp.isBefore(target)) {
          low = mid + 1;
        } else {
          high = mid;
        }
      }
      PigTempReading? best;
      Duration? bestDelta;
      for (final index in [low - 1, low]) {
        if (index < 0 || index >= sortedReadings.length) continue;
        final reading = sortedReadings[index];
        final delta = reading.timestamp.difference(target).abs();
        if (delta > tolerance) continue;
        if (bestDelta == null || delta < bestDelta) {
          best = reading;
          bestDelta = delta;
        }
      }
      return best?.value;
    }

    for (final forecast in sortedForecasts) {
      double? actual15;
      double? actual30;
      final target15 = forecast.baseTime.add(const Duration(minutes: 15));
      final target30 = forecast.baseTime.add(const Duration(minutes: 30));
      if (forecast.predicted15 != null &&
          forecast.predicted15!.isFinite &&
          !target15.isAfter(now)) {
        actual15 = nearest(target15);
        if (actual15 != null) {
          errors15.add(actual15 - forecast.predicted15!);
        }
      }
      if (forecast.predicted30 != null &&
          forecast.predicted30!.isFinite &&
          !target30.isAfter(now)) {
        actual30 = nearest(target30);
        if (actual30 != null) {
          errors30.add(actual30 - forecast.predicted30!);
        }
      }
      rows.add(
        ForecastComparisonRow(
          forecast: forecast,
          actual15: actual15,
          actual30: actual30,
        ),
      );
    }

    double? mean(List<double> values, {required bool absolute}) {
      if (values.isEmpty) return null;
      var sum = 0.0;
      for (final value in values) {
        sum += absolute ? value.abs() : value;
      }
      return sum / values.length;
    }

    return ForecastAccuracySummary(
      rows: List.unmodifiable(rows),
      forecastCount: sortedForecasts.length,
      compared15: errors15.length,
      compared30: errors30.length,
      mae15: mean(errors15, absolute: true),
      mae30: mean(errors30, absolute: true),
      bias15: mean(errors15, absolute: false),
      bias30: mean(errors30, absolute: false),
      includesSimulatedModel: sortedForecasts.any((f) => f.isSimulatedModel),
    );
  }

  static Future<List<ForecastRecord>> _fetchRecent(DateTime now) async {
    final collection = FirebaseFirestore.instance.collection('forecast_history');
    final snap = await collection
        .where(
          'generated_at',
          isGreaterThanOrEqualTo: Timestamp.fromDate(now.subtract(defaultWindow)),
        )
        .orderBy('generated_at', descending: true)
        .limit(50)
        .getForAccount()
        .timeout(const Duration(seconds: 30));
    final out = <ForecastRecord>[];
    for (final doc in snap.docs) {
      final record = forecastRecordFromMap(doc.id, doc.data());
      if (record != null) out.add(record);
    }
    return out;
  }

  static Future<List<PigTempReading>> _loadRawReadings(
    DateTime start,
    DateTime end,
  ) async {
    final rows = await TodayReadingsStore.readingsAfter(
      start.subtract(const Duration(milliseconds: 1)),
    );
    final out = <PigTempReading>[];
    for (final row in rows) {
      if (row.ts.isBefore(start)) continue;
      if (row.ts.isAfter(end)) break;
      final reading = PigTempReading.fromData(row.ts, row.data);
      if (reading != null) out.add(reading);
    }
    return out;
  }
}

DateTime? _asDateTime(Object? value) => switch (value) {
  Timestamp ts => ts.toDate(),
  DateTime dt => dt,
  String str => DateTime.tryParse(str),
  _ => null,
};

ForecastRecord? forecastRecordFromMap(String id, Map<String, dynamic> data) {
  final generatedAt = _asDateTime(data['generated_at']);
  if (generatedAt == null) return null;
  double? number(String key) {
    final value = data[key];
    if (value is! num) return null;
    final parsed = value.toDouble();
    return parsed.isFinite ? parsed : null;
  }

  final predicted15 = number('predicted_pig_temp_15min_c');
  final predicted30 = number('predicted_pig_temp_30min_c');
  if (predicted15 == null && predicted30 == null) return null;
  return ForecastRecord(
    id: id,
    generatedAt: generatedAt,
    latestReadingAt: _asDateTime(data['latest_reading_at']),
    predicted15: predicted15,
    predicted30: predicted30,
    riskLevel: data['risk_level'] as String?,
    modelVersion: data['model_version'] as String?,
    syntheticOnly: data['synthetic_only_model'] == true,
    modelDataSource: data['model_data_source'] as String?,
  );
}
