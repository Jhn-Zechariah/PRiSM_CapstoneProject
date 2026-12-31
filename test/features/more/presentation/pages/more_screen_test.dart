import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/features/more/presentation/pages/more_screen.dart';

Widget _wrap() {
  return MaterialApp(
    theme: AppTheme.lightTheme,
    home: Scaffold(
      body: MoreScreen(
        onOpenPigProfiles: () {},
        onOpenFeedingRecords: () {},
        onOpenHealthcare: () {},
        onOpenMedicineVaccination: () {},
      ),
    ),
  );
}

void main() {
  testWidgets('More hub shows the records hub copy and tiles', (tester) async {
    await tester.pumpWidget(_wrap());

    for (final label in [
      'More',
      'Pig & health records',
      'Manage pig details, feeding, treatments and vaccinations.',
      'Pigs & feeding',
      'Pig details, weight history and daily feed records.',
      'Pig profiles',
      'View pig details and weight history',
      'Feeding records',
      'Log daily feeds and review past records',
      'Health',
      'Treatments, medicine stock and vaccinations.',
      'Healthcare',
      'Treatments and health checks',
      'Medicine & vaccination',
      'Medicine stock, expiry dates and schedule',
      'Farm controls, alerts, profile and settings are in the side menu.',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }

    for (final removed in [
      'Farm tools',
      'Account & app',
      'IoT Control',
      'Sprinkler Logs',
      'Notifications',
      'User Profile',
      'Settings',
      'Log Out',
    ]) {
      expect(find.text(removed), findsNothing, reason: removed);
    }
  });

  testWidgets('More hub invokes the matching action when a tile is tapped', (
    tester,
  ) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: MoreScreen(
            onOpenPigProfiles: () => opened.add('pigs'),
            onOpenFeedingRecords: () => opened.add('feeding'),
            onOpenHealthcare: () => opened.add('healthcare'),
            onOpenMedicineVaccination: () => opened.add('medicine'),
          ),
        ),
      ),
    );

    for (final (label, action) in [
      ('Pig profiles', 'pigs'),
      ('Feeding records', 'feeding'),
      ('Healthcare', 'healthcare'),
      ('Medicine & vaccination', 'medicine'),
    ]) {
      await tester.tap(find.text(label));
      await tester.pump();
      expect(opened.last, action);
    }
    expect(opened, ['pigs', 'feeding', 'healthcare', 'medicine']);
  });

  testWidgets('More hub uses two columns on wide screens', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_wrap());

    expect(
      tester.getTopLeft(find.text('Pig profiles')).dy,
      tester.getTopLeft(find.text('Feeding records')).dy,
    );
    expect(
      tester.getTopLeft(find.text('Healthcare')).dy,
      tester.getTopLeft(find.text('Medicine & vaccination')).dy,
    );
  });
}
