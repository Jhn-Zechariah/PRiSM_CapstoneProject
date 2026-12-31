import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';
import 'package:prism_app/features/monitoring/data/monitoring_report_service.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/presentation/pages/reports_screen.dart';

import '../../report_test_fixture.dart';

class _FakeReportService extends MonitoringReportService {
  _FakeReportService(this.onBuild);

  final Future<MonitoringReport> Function(ReportRange range) onBuild;
  int calls = 0;

  @override
  Future<MonitoringReport> build(ReportRange range) {
    calls++;
    return onBuild(range);
  }
}

Future<void> _pumpReports(
  WidgetTester tester, {
  required MonitoringReportService service,
  Size size = const Size(390, 844),
  bool dark = false,
  ReportFocus focus = ReportFocus.all,
  ReportPreset preset = ReportPreset.last7Days,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
      home: Scaffold(
        body: ReportsScreen(
          key: UniqueKey(),
          embedded: true,
          initialFocus: focus,
          initialPreset: preset,
          service: service,
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

void main() {
  testWidgets(
    'Reports shows ready status, preferred ranges and separate trend direction',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final report = buildFixtureReport();
      await _pumpReports(
        tester,
        service: _FakeReportService((_) async => report),
      );

      expect(find.text('Ready'), findsOneWidget);
      expect(find.textContaining('Generated '), findsOneWidget);
      expect(find.text('Pig surface temperature'), findsOneWidget);
      expect(find.text('Air humidity'), findsOneWidget);
      expect(find.text('Air temperature'), findsOneWidget);
      expect(
        find.text('Preferred range: 32\u201337 \u00B0C'),
        findsOneWidget,
      );
      expect(find.text('Preferred range: 60\u201370%'), findsOneWidget);
      expect(
        find.text('Preferred range: 15\u201330 \u00B0C'),
        findsOneWidget,
      );
      expect(find.text('Average within preferred range'), findsNWidgets(2));
      expect(find.text('Average below preferred range'), findsOneWidget);
      expect(find.textContaining('Rising (+0.9\u00B0C)'), findsOneWidget);
      expect(
        find.textContaining('It is not a health status'),
        findsWidgets,
      );
      expect(
        find.bySemanticsLabel(
          RegExp(
            r'Pig surface temperature\. Average within preferred range \(32\u201337 \u00B0C\)',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(
          RegExp(r'Pig surface temperature trend from 4 recorded hourly'),
        ),
        findsOneWidget,
      );
      expect(find.text('Recorded trend'), findsOneWidget);
      expect(find.byTooltip('Save this report as a CSV spreadsheet'), findsOneWidget);
      expect(find.byTooltip('Save this report as a PDF document'), findsOneWidget);
      expect(find.byTooltip('More export options'), findsOneWidget);
      expect(find.byTooltip('Refresh report'), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.ancestor(
                of: find.text('Export CSV'),
                matching: find.byType(OutlinedButton),
              ),
            )
            .onPressed,
        isNotNull,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.ancestor(
                of: find.text('Export PDF'),
                matching: find.byType(FilledButton),
              ),
            )
            .onPressed,
        isNotNull,
      );
      semantics.dispose();
    },
  );

  testWidgets('Reports trend chart switches metric and exposes accessible table', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final report = buildFixtureReport();
    await _pumpReports(
      tester,
      service: _FakeReportService((_) async => report),
    );
    await tester.ensureVisible(find.text('Recorded trend'));
    await tester.pumpAndSettle();

    final trendTabs = find.byType(PrismSegmentedTabs).last;
    expect(tester.widget<PrismSegmentedTabs>(trendTabs).selectedIndex, 0);

    await tester.tap(
      find.descendant(
        of: trendTabs,
        matching: find.text('Humidity'),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<PrismSegmentedTabs>(trendTabs).selectedIndex, 1);
    expect(
      find.bySemanticsLabel(
        RegExp(r'Air humidity trend from 4 recorded hourly'),
      ),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(RegExp(r'Average below preferred range')),
      findsWidgets,
    );

    await tester.tap(find.text('Table view'));
    await tester.pumpAndSettle();
    expect(find.text('Chart view'), findsOneWidget);
    expect(find.text('Average (%)'), findsOneWidget);
    expect(find.text('Recorded min\u2013max (%)'), findsOneWidget);
    expect(find.text('56.0%'), findsOneWidget);
    expect(find.text('55.0% \u2013 57.0%'), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        RegExp(
          r'^Dec 21, 8:00 AM: average 56\.0%, minimum 55\.0%, '
          r'maximum 57\.0%',
        ),
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.descendant(of: trendTabs, matching: find.text('Pig surface')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Average (\u00B0C)'), findsOneWidget);
    expect(find.text('Recorded min\u2013max (\u00B0C)'), findsOneWidget);
    expect(find.text('57.8%'), findsOneWidget); // Summary stays visible.
    expect(find.text('Pig surface'), findsOneWidget);
    expect(find.text('Air temp'), findsOneWidget);

    await tester.tap(find.text('Chart view'));
    await tester.pumpAndSettle();
    expect(find.text('Table view'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('Reports stacks breakdown on narrow phones and uses a table on wide ones', (
    tester,
  ) async {
    final report = buildFixtureReport();
    await _pumpReports(
      tester,
      size: const Size(320, 900),
      service: _FakeReportService((_) async => report),
      dark: true,
    );
    expect(find.text('Show Hourly breakdown'), findsOneWidget);
    expect(find.text('4 recorded hours'), findsOneWidget);
    expect(find.text('Period'), findsNothing);
    expect(find.text('34.5'), findsNothing);

    await tester.ensureVisible(find.text('Show Hourly breakdown'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show Hourly breakdown'));
    await tester.pumpAndSettle();
    expect(find.text('Hide Hourly breakdown'), findsOneWidget);
    expect(find.text('Period'), findsNothing);
    expect(find.text('Pig surface temperature (\u00B0C)'), findsNWidgets(4));
    expect(find.text('Air humidity (%)'), findsNWidgets(4));
    expect(find.text('Air temperature (\u00B0C)'), findsNWidgets(4));
    expect(find.text('34.5'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _pumpReports(
      tester,
      size: const Size(640, 1000),
      service: _FakeReportService((_) async => report),
    );
    await tester.ensureVisible(find.text('Show Hourly breakdown'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show Hourly breakdown'));
    await tester.pumpAndSettle();
    expect(find.text('Period'), findsOneWidget);
    expect(find.text('Pig surface temperature (\u00B0C)'), findsOneWidget);
    expect(find.text('Air humidity (%)'), findsOneWidget);
    expect(find.text('Air temperature (\u00B0C)'), findsOneWidget);
    expect(find.text('34.5'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Reports layouts render without overflow across phone sizes and themes',
    (tester) async {
      final report = buildFixtureReport();
      for (final dark in [false, true]) {
        for (final size in const [
          Size(320, 700),
          Size(360, 800),
          Size(390, 844),
          Size(430, 932),
          Size(600, 900),
        ]) {
          await _pumpReports(
            tester,
            size: size,
            dark: dark,
            service: _FakeReportService((_) async => report),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: 'Unexpected exception at $size dark=$dark',
          );
          expect(find.text('Ready'), findsOneWidget);
          expect(find.text('Export CSV'), findsOneWidget);
          expect(find.text('Export PDF'), findsOneWidget);
        }
      }
    },
  );

  testWidgets('Reports shows specific load errors and can retry', (tester) async {
    var calls = 0;
    final report = buildFixtureReport();
    await _pumpReports(
      tester,
      service: _FakeReportService((_) async {
        calls++;
        if (calls == 1) {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'unavailable',
          );
        }
        return report;
      }),
    );

    expect(find.text('Could not generate report'), findsOneWidget);
    expect(find.text('Not ready'), findsOneWidget);
    expect(
      find.textContaining('Could not reach the farm database'),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Ready'), findsNothing);

    await tester.ensureVisible(find.text('Retry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('Ready'), findsOneWidget);
    expect(find.text('Could not generate report'), findsNothing);
  });

  testWidgets('Reports surfaces StateError messages without blaming the network', (
    tester,
  ) async {
    await _pumpReports(
      tester,
      service: _FakeReportService(
        (_) async => throw StateError('Sensor history is unavailable.'),
      ),
    );
    expect(find.text('Sensor history is unavailable.'), findsOneWidget);
    expect(find.textContaining('internet'), findsNothing);
  });

  testWidgets('Reports shows loading state and enables exports when ready', (
    tester,
  ) async {
    final completer = Completer<MonitoringReport>();
    final report = buildFixtureReport();
    await _pumpReports(
      tester,
      service: _FakeReportService((_) => completer.future),
      settle: false,
    );

    expect(find.text('Generating'), findsOneWidget);
    expect(find.textContaining('Generating report'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.ancestor(
              of: find.text('Export CSV'),
              matching: find.byType(OutlinedButton),
            ),
          )
          .onPressed,
      isNull,
    );
    expect(find.byTooltip('More export options'), findsNothing);

    completer.complete(report);
    await tester.pumpAndSettle();
    expect(find.text('Ready'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.ancestor(
              of: find.text('Export CSV'),
              matching: find.byType(OutlinedButton),
            ),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('Export buttons generate real CSV/PDF bytes and handle cancel', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    var saveCount = 0;
    const channel = MethodChannel('flutter_file_dialog');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          saveCount++;
          return saveCount <= 2 ? '/saved/report' : null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final report = buildFixtureReport();
    await _pumpReports(
      tester,
      service: _FakeReportService((_) async => report),
    );

    await tester.tap(find.text('Export CSV'));
    await tester.pumpAndSettle();
    expect(calls, hasLength(1));
    expect(calls.single.method, 'saveFile');
    final csvArgs = Map<String, dynamic>.from(calls.single.arguments as Map);
    expect(csvArgs['fileName'], endsWith('.csv'));
    final csvText = utf8.decode(csvArgs['data'] as Uint8List);
    expect(csvText, contains('PRiSM Farm Monitoring Report'));
    expect(csvText, contains('Preferred range'));
    expect(find.textContaining('CSV report saved as'), findsOneWidget);
    ScaffoldMessenger.of(
      tester.element(find.byType(ReportsScreen)),
    ).clearSnackBars();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Export PDF'));
    await tester.pumpAndSettle();
    expect(calls, hasLength(2));
    final pdfArgs = Map<String, dynamic>.from(calls.last.arguments as Map);
    expect(pdfArgs['fileName'], endsWith('.pdf'));
    final pdfBytes = pdfArgs['data'] as Uint8List;
    expect(String.fromCharCodes(pdfBytes.take(4)), '%PDF');
    expect(pdfBytes.length, greaterThan(1000));
    expect(find.textContaining('PDF report saved as'), findsOneWidget);
    ScaffoldMessenger.of(
      tester.element(find.byType(ReportsScreen)),
    ).clearSnackBars();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Export CSV'));
    await tester.pumpAndSettle();
    expect(calls, hasLength(3));
    expect(
      find.text('Export cancelled. No CSV file was saved.'),
      findsOneWidget,
    );
  });

  testWidgets('Custom range tab opens the shared custom range sheet', (
    tester,
  ) async {
    await _pumpReports(
      tester,
      service: _FakeReportService((_) async => buildFixtureReport()),
    );

    await tester.tap(find.text('Custom'));
    await tester.pumpAndSettle();
    expect(find.text('Custom date range'), findsOneWidget);
    expect(find.text('Apply range'), findsOneWidget);
    expect(find.text('From'), findsOneWidget);
    expect(find.text('To'), findsOneWidget);
    expect(find.byTooltip('Close'), findsOneWidget);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Custom date range'), findsNothing);
    // Closing without applying keeps the previous preset selected.
    expect(
      tester.widget<PrismSegmentedTabs>(find.byType(PrismSegmentedTabs).first)
          .selectedIndex,
      1,
    );
  });
}
