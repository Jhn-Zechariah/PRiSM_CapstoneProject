import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';

/// Shared two-or-more option tab bar. Delegates to [PrismSegmentedTabs] so
/// every tab bar is theme-aware (light + dark), has ink feedback and meets
/// the minimum touch-target size.
class CustomTabBar extends StatelessWidget {
  final int selectedIndex;
  final Function(int) onTabSelected;
  final List<String> tabs;

  const CustomTabBar({
    super.key,
    required this.selectedIndex,
    required this.onTabSelected,
    required this.tabs,
  });

  @override
  Widget build(BuildContext context) {
    return PrismSegmentedTabs(
      tabs: tabs,
      selectedIndex: selectedIndex,
      onTabSelected: onTabSelected,
    );
  }
}
