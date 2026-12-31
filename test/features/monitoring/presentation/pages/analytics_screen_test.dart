import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';
import 'package:prism_app/features/monitoring/presentation/pages/analytics_screen.dart';

AnalyticsSampleData _sampleData() => AnalyticsSampleData(
  from: monitoringFarmDateTime(2026, 12, 21, 8),
  to: monitoringFarmDateTime(2026, 12, 21, 10),
  samples: [
    AnalyticsSample(
      time: monitoringFarmDateTime(2026, 12, 21, 8, 30),
      pigTemp: 34.0,
      humidity: 56.0,
      airTemp: 22.0,
    ),
    AnalyticsSample(
      time: monitoringFarmDateTime(2026, 12, 21, 9, 30),
      pigTemp: 35.0,
      humidity: 58.0,
      airTemp: 26.0,
    ),
  ],
);

Future<void> _pumpAnalytics(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  bool dark = false,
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
        body: AnalyticsScreen(
          key: UniqueKey(),
          embedded: true,
          preloadedData: _sampleData(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Analytics shows key statistics, preferred ranges and period-based range wording',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await _pumpAnalytics(tester);

      expect(find.text('Key statistics'), findsOneWidget);
      expect(
        find.textContaining('Average, lowest and highest recorded values'),
        findsOneWidget,
      );
      // Two key-stat pills plus the two matching quick-note badges.
      expect(find.text('Average within preferred range'), findsNWidgets(4));
      expect(find.text('Average below preferred range'), findsNWidgets(2));
      expect(find.text('Preferred 32\u201337 \u00B0C'), findsOneWidget);
      expect(find.text('Preferred 60\u201370%'), findsOneWidget);
      expect(find.text('Preferred 15\u201330 \u00B0C'), findsOneWidget);
      expect(
        find.textContaining(
          '100% of plotted hourly periods were inside the preferred range',
        ),
        findsNWidgets(2),
      );
      expect(
        find.textContaining(
          '0% of plotted hourly periods were inside the preferred range',
        ),
        findsWidgets,
      );
      expect(find.text('Sensor trends'), findsOneWidget);
      expect(find.textContaining('today'), findsWidgets);
      expect(
        find.bySemanticsLabel(
          RegExp(
            r'^Pig surface temperature\. Average 34\.5\u00B0C, lowest recorded '
            r'34\.0\u00B0C, highest recorded 35\.0\u00B0C\. '
            r'Average within preferred range\. Preferred 32\u201337 \u00B0C\.$',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(
          RegExp(
            r'^Air humidity\. Average 57\.0%, lowest recorded 56\.0%, '
            r'highest recorded 58\.0%\. Average below preferred range\. '
            r'Preferred 60\u201370%\.$',
          ),
        ),
        findsOneWidget,
      );
      semantics.dispose();
    },
  );

  testWidgets('Analytics chart toggles to an exact plotted-period table', (
    tester,
  ) async {
    await _pumpAnalytics(tester);

    final tableButtons = find.text('Table view');
    expect(tableButtons, findsNWidgets(3));
    await tester.ensureVisible(tableButtons.first);
    await tester.pumpAndSettle();
    await tester.tap(tableButtons.first);
    await tester.pumpAndSettle();

    expect(find.text('Chart view'), findsOneWidget);
    expect(find.text('Plotted period'), findsOneWidget);
    expect(find.text('Pig surface temperature'), findsWidgets);
    expect(find.text('Dec 21, 8:00 AM \u2013 9:00 AM'), findsOneWidget);
    expect(find.text('Dec 21, 9:00 AM \u2013 10:00 AM'), findsOneWidget);
    expect(find.text('34.0\u00B0C'), findsWidgets);
    expect(find.text('35.0\u00B0C'), findsWidgets);

    final chartButton = find.text('Chart view');
    await tester.ensureVisible(chartButton);
    await tester.pumpAndSettle();
    await tester.tap(chartButton);
    await tester.pumpAndSettle();
    expect(find.text('Plotted period'), findsNothing);
    expect(find.text('Table view'), findsNWidgets(3));
  });

  testWidgets('Analytics key-stat cards open matching detail tabs', (
    tester,
  ) async {
    await _pumpAnalytics(tester);

    await tester.tap(find.text('Pig surface temperature').first);
    await tester.pumpAndSettle();
    expect(find.text('Pig surface temperature trend'), findsOneWidget);
    expect(find.byTooltip('About this chart'), findsOneWidget);
    expect(find.text('Air humidity trend'), findsNothing);

    await tester.tap(find.text('Humidity & air'));
    await tester.pumpAndSettle();
    expect(find.text('Air humidity trend'), findsOneWidget);
    expect(find.text('Air temperature trend'), findsOneWidget);
    expect(find.text('Pig surface temperature trend'), findsNothing);
    expect(find.textContaining('Preferred 60\u201370%'), findsWidgets);
    expect(find.textContaining('Preferred 15\u201330 \u00B0C'), findsWidgets);
  });

  testWidgets('Analytics opens the shared custom range sheet and closes cleanly', (
    tester,
  ) async {
    await _pumpAnalytics(tester);

    await tester.tap(find.text('Custom').first);
    await tester.pumpAndSettle();
    expect(find.text('Custom date range'), findsOneWidget);
    expect(find.text('From'), findsOneWidget);
    expect(find.text('To'), findsOneWidget);
    expect(find.text('Apply range'), findsOneWidget);
    expect(find.byTooltip('Close'), findsOneWidget);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Custom date range'), findsNothing);
    expect(
      tester.widget<PrismSegmentedTabs>(find.byType(PrismSegmentedTabs).first)
          .selectedIndex,
      0,
    );
  });

  testWidgets(
    'Analytics renders without overflow across phone sizes and themes',
    (tester) async {
      for (final dark in [false, true]) {
        for (final size in const [
          Size(320, 700),
          Size(360, 800),
          Size(390, 844),
          Size(430, 932),
          Size(600, 900),
        ]) {
          await _pumpAnalytics(tester, size: size, dark: dark);
          expect(
            tester.takeException(),
            isNull,
            reason: 'Unexpected exception at $size dark=$dark',
          );
          expect(find.text('Key statistics'), findsOneWidget);
          expect(find.text('Sensor trends'), findsOneWidget);

          await tester.tap(find.text('Temperature'));
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Temperature tab overflow at $size dark=$dark',
          );
          expect(find.text('Pig surface temperature trend'), findsOneWidget);

          await tester.tap(find.text('Humidity & air'));
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Humidity tab overflow at $size dark=$dark',
          );
          expect(find.text('Air humidity trend'), findsOneWidget);
          expect(find.text('Air temperature trend'), findsOneWidget);
        }
      }
    },
  );
}
