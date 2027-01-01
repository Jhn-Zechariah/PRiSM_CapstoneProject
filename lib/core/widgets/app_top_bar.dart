import 'package:flutter_svg/svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';

class AppTopBar extends StatelessWidget {
  final String? title;
  final bool showBackButton; // New parameter
  final List<Widget> actions;

  const AppTopBar({
    super.key,
    this.title,
    this.showBackButton = false,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Builder(
          builder: (context) => IconButton(
            tooltip: showBackButton ? 'Back' : 'Open menu',
            icon: Icon(
              showBackButton ? Icons.arrow_back : Icons.menu,
              color: c.textPrimary,
              size: 26,
            ),
            onPressed: () {
              if (showBackButton) {
                Navigator.of(context).pop();
              } else {
                Scaffold.of(context).openDrawer();
              }
            },
          ),
        ),
        Expanded(
          child: Center(
            child: title != null
                ? Text(
                    title!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
        ...actions,
        SvgPicture.asset(
          isDarkMode ? 'assets/logo_dark.svg' : 'assets/logo_light.svg',
          height: 38,
          errorBuilder: (context, error, stackTrace) => Icon(
            Icons.business,
            size: 38,
            color: c.textMuted,
          ),
        ),
      ],
    );
  }
}
