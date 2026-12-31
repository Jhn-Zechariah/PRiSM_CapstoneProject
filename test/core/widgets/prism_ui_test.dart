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
}
