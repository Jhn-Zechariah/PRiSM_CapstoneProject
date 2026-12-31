import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';

void main() {
  testWidgets('live sensor cards share the same height on phones', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 360,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SensorReadingCard(
                      key: const ValueKey('pig-card'),
                      label: 'Pig surface temperature',
                      value: '33.3°C',
                      icon: Icons.thermostat_outlined,
                      accent: Colors.red,
                      statusLabel: 'Normal',
                      statusTone: StatusTone.success,
                      trailing: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          const Text('27-12-2026'),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: 128,
                            height: 44,
                            child: FilledButton(
                              onPressed: () {},
                              child: const Text('Activate'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SensorReadingCard(
                      key: const ValueKey('preferred-pig-card'),
                      label: 'Pig surface temperature',
                      value: '33.3°C',
                      icon: Icons.thermostat_outlined,
                      accent: Colors.red,
                      statusLabel: 'Normal',
                      statusTone: StatusTone.success,
                      footer: 'Preferred 32 - 37 °C',
                      trailing: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          const Text('27-12-2026'),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: 128,
                            height: 44,
                            child: FilledButton(
                              onPressed: () {},
                              child: const Text('Activate'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    const SensorReadingCard(
                      key: ValueKey('horizontal-card'),
                      horizontal: true,
                      label: 'Air temperature',
                      value: '30.2°C',
                      icon: Icons.air,
                      accent: Colors.orange,
                      statusLabel: 'High',
                      statusTone: StatusTone.danger,
                      footer: 'Preferred 15 - 30 °C',
                    ),
                    const SizedBox(height: 12),
                    const IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            flex: 12,
                            child: SensorReadingCard(
                              key: ValueKey('vertical-card'),
                              label: 'Air humidity',
                              value: '70.2%',
                              icon: Icons.water_drop_outlined,
                              accent: Colors.blue,
                              statusLabel: 'High',
                              statusTone: StatusTone.danger,
                              footer: 'Preferred 60 - 70%',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    for (final key in const [
      ValueKey('pig-card'),
      ValueKey('preferred-pig-card'),
      ValueKey('horizontal-card'),
      ValueKey('vertical-card'),
    ]) {
      expect(
        tester.getSize(find.byKey(key)).height,
        kLiveSensorCardHeight,
        reason: '$key should match the shared live sensor card height',
      );
    }
  });

  testWidgets('horizontal pig temperature card fits narrow phones', (
    tester,
  ) async {
    for (final width in const [320.0, 360.0]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: SensorReadingCard(
                    key: ValueKey('horizontal-pig-card'),
                    horizontal: true,
                    label: 'Pig Surface Temperature',
                    value: '36.4°C',
                    icon: Icons.thermostat_outlined,
                    accent: Colors.deepOrange,
                    statusLabel: 'Normal',
                    statusTone: StatusTone.success,
                    footer: 'Preferred 32–37 °C',
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Pig Surface Temperature'), findsOneWidget);
      expect(find.text('36.4°C'), findsOneWidget);
    }
  });

  testWidgets('two live reading cards align side by side on narrow phones', (
    tester,
  ) async {
    for (final width in const [320.0, 360.0]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Expanded(
                          child: SensorReadingCard(
                            key: ValueKey('humidity-card'),
                            label: 'Air Humidity',
                            value: '64.2%',
                            icon: Icons.water_drop_outlined,
                            accent: Colors.blue,
                            statusLabel: 'Normal',
                            statusTone: StatusTone.success,
                            footer: 'Preferred 60–70%',
                          ),
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: SensorReadingCard(
                            key: ValueKey('air-card'),
                            label: 'Air Temperature',
                            value: '28.1°C',
                            icon: Icons.air,
                            accent: Colors.orange,
                            statusLabel: 'Normal',
                            statusTone: StatusTone.success,
                            footer: 'Preferred 15–30 °C',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final humiditySize = tester.getSize(
        find.byKey(const ValueKey('humidity-card')),
      );
      final airSize = tester.getSize(find.byKey(const ValueKey('air-card')));
      expect(humiditySize.width, airSize.width);
      expect(humiditySize.height, airSize.height);
    }
  });

  testWidgets('LastUpdatedText shows optional date and custom empty label', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LastUpdatedText(timestamp: now, showDate: true)),
      ),
    );

    expect(find.textContaining('Updated just now'), findsOneWidget);
    expect(find.textContaining(' · '), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: LastUpdatedText(emptyLabel: 'Reading time unavailable'),
        ),
      ),
    );

    expect(find.text('Reading time unavailable'), findsOneWidget);
  });
}
