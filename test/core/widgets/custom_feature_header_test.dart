import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/header.dart';

void main() {
  testWidgets(
    'CustomFeatureHeader keeps trailing actions visible on narrow screens',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                size: Size(240, 600),
                textScaler: TextScaler.linear(1.5),
              ),
              child: SizedBox(
                width: 240,
                child: CustomFeatureHeader(
                  title: 'A very long healthcare feature title',
                  icon: Icons.vaccines_outlined,
                  trailing: IconButton(
                    tooltip: 'Add Medicine',
                    icon: const Icon(Icons.add),
                    onPressed: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final trailingRect = tester.getRect(find.byTooltip('Add Medicine'));
      expect(trailingRect.right, lessThanOrEqualTo(240));
      expect(find.byIcon(Icons.add), findsOneWidget);
    },
  );
}
