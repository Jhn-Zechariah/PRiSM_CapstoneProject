import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_bottom_nav.dart';

const _items = [
  PrismNavItem(
    icon: Icons.savings_outlined,
    selectedIcon: Icons.savings,
    label: 'Pigs',
  ),
  PrismNavItem(
    icon: Icons.sensors_outlined,
    selectedIcon: Icons.sensors,
    label: 'Monitoring',
  ),
  PrismNavItem(
    icon: Icons.home_outlined,
    selectedIcon: Icons.home,
    label: 'Home',
  ),
  PrismNavItem(
    icon: Icons.restaurant_outlined,
    selectedIcon: Icons.restaurant,
    label: 'Feeding',
  ),
  PrismNavItem(
    icon: Icons.monitor_heart_outlined,
    selectedIcon: Icons.monitor_heart,
    label: 'Healthcare',
  ),
];

Future<List<int>> _pumpNav(
  WidgetTester tester, {
  required Size size,
  required bool dark,
  int initialIndex = 2,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final taps = <int>[];
  var selectedIndex = initialIndex;
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
      home: StatefulBuilder(
        builder: (context, setState) => Scaffold(
          body: const SizedBox.expand(),
          bottomNavigationBar: PrismBottomNav(
            selectedIndex: selectedIndex,
            items: _items,
            onSelected: (index) {
              taps.add(index);
              setState(() => selectedIndex = index);
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return taps;
}

void main() {
  for (final dark in [false, true]) {
    for (final size in const [Size(320, 640), Size(360, 800)]) {
      testWidgets(
        'PrismBottomNav selects all destinations without overflow '
        '(${size.width.toInt()}dp, ${dark ? 'dark' : 'light'})',
        (tester) async {
          final taps = await _pumpNav(tester, size: size, dark: dark);
          final colors = dark ? PrismColors.dark : PrismColors.light;

          expect(tester.takeException(), isNull);
          for (final item in _items) {
            expect(find.text(item.label), findsOneWidget);
          }

          // Home is selected by default: filled icon + light-blue pill.
          expect(find.byIcon(Icons.home), findsOneWidget);
          expect(find.byIcon(Icons.home_outlined), findsNothing);
          expect(find.byIcon(Icons.savings_outlined), findsOneWidget);
          final selectedSemantics = tester
              .widgetList<Semantics>(find.byType(Semantics))
              .where((widget) => widget.properties.label == 'Home')
              .single;
          expect(selectedSemantics.properties.selected, isTrue);
          expect(selectedSemantics.properties.button, isTrue);

          final pills = tester
              .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
              .toList();
          final selectedPill = pills.where((pill) {
            final decoration = pill.decoration as BoxDecoration?;
            return decoration?.color == colors.infoContainer;
          });
          expect(selectedPill, hasLength(1));
          expect(
            tester.widget<Icon>(find.byIcon(Icons.home)).color,
            colors.primary,
          );
          expect(
            tester
                .widgetList<AnimatedDefaultTextStyle>(
                  find.byType(AnimatedDefaultTextStyle),
                )
                .where(
                  (style) =>
                      style.style.color == colors.primary &&
                      style.style.fontWeight == FontWeight.w700,
                ),
            hasLength(1),
          );

          // Tap every destination and verify the callback + active state.
          const expectedOrder = [0, 1, 2, 3, 4];
          for (final index in expectedOrder) {
            final item = _items[index];
            await tester.tap(find.text(item.label));
            await tester.pumpAndSettle();
            expect(taps.last, index);
            expect(find.byIcon(item.selectedIcon), findsOneWidget);
            expect(find.byIcon(item.icon), findsNothing);
            expect(tester.takeException(), isNull);
          }
          expect(taps, expectedOrder);
        },
      );
    }
  }
}
