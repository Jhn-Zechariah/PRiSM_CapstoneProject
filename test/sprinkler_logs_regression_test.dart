import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_app/features/sprinkler/data/sprinkler_repository.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_formatting.dart';

void main() {
  // 11:58 PM to 12:03 AM, Philippine time
  final start = DateTime.utc(2026, 1, 1, 15, 58);
  final end = DateTime.utc(2026, 1, 1, 16, 3);

  SprinklerRun run(String? status, {String id = 'a'}) => decodeRun(id, {
    'timestamp': Timestamp.fromDate(start),
    'endedAt': Timestamp.fromDate(end),
    'durationSec': 300,
    if (status != null) ...{
      'schemaVersion': 2,
      'status': status,
      'startConfirmed': true,
    },
  })!;

  test('status does not depend on endedAt', () {
    expect(run('completed').status, RunStatus.completed);
    expect(run('interrupted').status, RunStatus.interrupted);
    expect(run(null, id: 'observed_1').status, RunStatus.observed);
  });

  test('temperature change handles missing readings', () {
    expect(sprinklerObservedTemperatureChange(38.46, 36.94), -1.6);
    expect(sprinklerObservedTemperatureChange(null, 36.9), isNull);
    expect(sprinklerObservedTemperatureChange(38.5, null), isNull);
  });

  test('midnight run shows both dates and splits duration', () {
    final text = formatSprinklerRunTimeRange(run('completed'));
    expect(text, contains('Jan 1'));
    expect(text, contains('Jan 2'));

    final totals = sprinklerDailyTotals(
      [run('completed')],
      DateTime.utc(2025, 12, 31, 16),
      end,
    );
    expect(totals.count, 1);
    expect(totals.duration, const Duration(minutes: 2));
  });
}