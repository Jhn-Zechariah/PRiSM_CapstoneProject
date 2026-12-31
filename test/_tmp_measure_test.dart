import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/features/monitoring/data/monitoring_report_service.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/presentation/pages/reports_screen.dart';

class _FakeService extends MonitoringReportService {
  _FakeService(this.onBuild);
  final Future<MonitoringReport> Function(ReportRange range) onBuild;
  @override
  Future<MonitoringReport> build(ReportRange range) => onBuild(range);
}

void main() {
  testWidgets('measure', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: ReportsScreen(
            embedded: true,
            initialPreset: ReportPreset.last7Days,
            service: _FakeService(
              (_) async => throw FirebaseException(
                plugin: 'cloud_firestore',
                code: 'unavailable',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final label in [
      'Farm monitoring report',
      'REPORT PERIOD',
      'Export CSV',
      'Could not generate report',
      'Retry',
    ]) {
      final f = find.text(label);
      if (f.evaluate().isNotEmpty) {
        final box = tester.getRect(f.first);
        debugPrint('MEASURE $label: $box');
      }
    }
    final r = tester.getRect(find.text('Retry'));
    debugPrint('MEASURE retry center=${r.center}');
  });
}
