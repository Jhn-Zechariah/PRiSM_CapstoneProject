import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_confirmation.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_control_card.dart';

const _lowWater =
    'Water level is low (15% or less). Refill the tank before turning on the sprinkler.';

Widget _actionHarness({
  required Future<void> Function(BuildContext context) onRun,
}) {
  return MaterialApp(
    theme: AppTheme.lightTheme,
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => onRun(context),
          child: const Text('run'),
        ),
      ),
    ),
  );
}

void main() {
  group('resolveSprinklerControlState', () {
    test('never treats missing hardware telemetry as OFF or RUNNING', () {
      expect(
        resolveSprinklerControlState(desiredOn: false, hardwareOn: null),
        SprinklerControlState.notResponding,
      );
      expect(
        resolveSprinklerControlState(desiredOn: true, hardwareOn: null),
        SprinklerControlState.notResponding,
      );
    });

    test('reports hardware-confirmed OFF and RUNNING', () {
      expect(
        resolveSprinklerControlState(desiredOn: false, hardwareOn: false),
        SprinklerControlState.off,
      );
      expect(
        resolveSprinklerControlState(desiredOn: true, hardwareOn: true),
        SprinklerControlState.running,
      );
    });

    test('shows STARTING and STOPPING only while request is unconfirmed', () {
      expect(
        resolveSprinklerControlState(desiredOn: true, hardwareOn: false),
        SprinklerControlState.starting,
      );
      expect(
        resolveSprinklerControlState(desiredOn: false, hardwareOn: true),
        SprinklerControlState.stopping,
      );
    });
  });

  group('SprinklerControlCard', () {
    testWidgets('renders shared sprinkler status and action label', (
      tester,
    ) async {
      final desired = ValueNotifier<bool>(false);
      addTearDown(desired.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SprinklerControlCard(
              controller: null,
              desiredState: desired,
              onPressed: () {},
            ),
          ),
        ),
      );

      expect(find.text('Sprinkler'), findsOneWidget);
      expect(find.text('Not Responding'), findsOneWidget);
      expect(find.text('Activate Sprinkler'), findsOneWidget);

      desired.value = true;
      await tester.pump();

      expect(find.text('Stop Sprinkler'), findsOneWidget);

      // Dispose the card so its one-second ticker is cancelled.
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('fits narrow phone and wide card layouts without overflow', (
      tester,
    ) async {
      final desired = ValueNotifier<bool>(false);
      addTearDown(desired.dispose);

      for (final width in const [288.0, 640.0]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: width,
                  child: SprinklerControlCard(
                    controller: null,
                    desiredState: desired,
                    onPressed: () {},
                  ),
                ),
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        expect(find.text('Sprinkler'), findsOneWidget);
        expect(find.text('Activate Sprinkler'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  });

  group('SprinklerInlineControl', () {
    testWidgets('shows compact action, loading and notice beside a reading', (
      tester,
    ) async {
      final desired = ValueNotifier<bool>(false);
      addTearDown(desired.dispose);

      Widget build({bool loading = false}) => MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Expanded(child: Text('Pig surface temperature')),
                  SprinklerInlineControl(
                    controller: null,
                    desiredState: desired,
                    loading: loading,
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(build());
      expect(find.text('Activate'), findsOneWidget);
      expect(find.text('Sprinkler not responding'), findsOneWidget);

      desired.value = true;
      await tester.pump();
      expect(find.text('Stop'), findsOneWidget);

      await tester.pumpWidget(build(loading: true));
      expect(find.text('Sending...'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('handleManualSprinklerAction', () {
    testWidgets('OFF sends immediately with no dialog even when offline', (
      tester,
    ) async {
      final toggles = <bool>[];
      await tester.pumpWidget(
        _actionHarness(
          onRun: (context) => handleManualSprinklerAction(
            context,
            isOn: true,
            sensorOnline: false,
            onToggle: (turnOn) async => toggles.add(turnOn),
          ),
        ),
      );

      await tester.tap(find.text('run'));
      await tester.pumpAndSettle();

      expect(toggles, [false]);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('sensor offline blocks activation with plain message', (
      tester,
    ) async {
      final toggles = <bool>[];
      var errorChecks = 0;
      await tester.pumpWidget(
        _actionHarness(
          onRun: (context) => handleManualSprinklerAction(
            context,
            isOn: false,
            sensorOnline: false,
            activationError: () {
              errorChecks++;
              return null;
            },
            onToggle: (turnOn) async => toggles.add(turnOn),
          ),
        ),
      );

      await tester.tap(find.text('run'));
      await tester.pumpAndSettle();

      expect(find.text('Sensor Not Connected'), findsOneWidget);
      expect(find.text('Got It'), findsOneWidget);
      expect(errorChecks, 0);
      expect(toggles, isEmpty);

      await tester.tap(find.text('Got It'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('low water is checked before the activation dialog', (
      tester,
    ) async {
      final toggles = <bool>[];
      await tester.pumpWidget(
        _actionHarness(
          onRun: (context) => handleManualSprinklerAction(
            context,
            isOn: false,
            sensorOnline: true,
            activationError: () => _lowWater,
            onToggle: (turnOn) async => toggles.add(turnOn),
          ),
        ),
      );

      await tester.tap(find.text('run'));
      await tester.pumpAndSettle();

      expect(find.text('Activate Sprinkler?'), findsNothing);
      expect(find.text('Water Level Too Low'), findsOneWidget);
      expect(find.text(_lowWater), findsOneWidget);
      expect(toggles, isEmpty);
    });

    testWidgets('activation cancel sends nothing and confirms with plain copy', (
      tester,
    ) async {
      final toggles = <bool>[];
      await tester.pumpWidget(
        _actionHarness(
          onRun: (context) => handleManualSprinklerAction(
            context,
            isOn: false,
            sensorOnline: true,
            onToggle: (turnOn) async => toggles.add(turnOn),
          ),
        ),
      );

      await tester.tap(find.text('run'));
      await tester.pumpAndSettle();

      expect(find.text('Activate Sprinkler?'), findsOneWidget);
      expect(
        find.text(
          'Water will spray from the sprinkler onto the pigs. This uses water from your tank.',
        ),
        findsOneWidget,
      );
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.text('Yes, Activate'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(toggles, isEmpty);

      await tester.tap(find.text('run'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes, Activate'));
      await tester.pumpAndSettle();
      expect(toggles, [true]);
    });

    testWidgets('drying period warning offers Wait or Start Anyway', (
      tester,
    ) async {
      final toggles = <bool>[];
      await tester.pumpWidget(
        _actionHarness(
          onRun: (context) => handleManualSprinklerAction(
            context,
            isOn: false,
            sensorOnline: true,
            dryingElapsed: const Duration(seconds: 30),
            onToggle: (turnOn) async => toggles.add(turnOn),
          ),
        ),
      );

      await tester.tap(find.text('run'));
      await tester.pumpAndSettle();

      expect(find.text('Start Sprinkler Again?'), findsOneWidget);
      expect(
        find.textContaining(
          'The sprinkler stopped less than a minute ago. The pigs may still be wet',
        ),
        findsOneWidget,
      );
      expect(find.text('Wait'), findsOneWidget);
      expect(find.text('Start Anyway'), findsOneWidget);

      await tester.tap(find.text('Wait'));
      await tester.pumpAndSettle();
      expect(toggles, isEmpty);

      await tester.tap(find.text('run'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start Anyway'));
      await tester.pumpAndSettle();
      expect(toggles, [true]);
    });
  });
}
