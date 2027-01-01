import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/app_top_bar.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';
import 'package:prism_app/features/monitoring/presentation/pages/analytics_screen.dart';
import 'package:prism_app/features/monitoring/presentation/pages/humiditymonitoring.dart';
import 'package:prism_app/features/monitoring/presentation/pages/reports_screen.dart';
import 'package:prism_app/features/monitoring/presentation/pages/temperaturemonitoring.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_controller.dart';

/// Sections available inside the Monitoring bottom-navigation destination.
///
/// [temperature] and [humidity] are live monitoring sections. [analytics] and
/// [reports] are historical destinations offered from the same Monitoring
/// screen so they never become separate bottom-navigation items.
enum MonitoringSection { temperature, humidity, analytics, reports }

/// Monitoring hub that keeps live sensor readings separate from historical
/// Analytics and Reports while providing one consistent access point for each.
class MonitoringScreen extends StatefulWidget {
  const MonitoringScreen({
    super.key,
    required this.section,
    required this.onSectionChanged,
    required this.canAccessReports,
    this.sprinklerController,
  });

  final MonitoringSection section;
  final ValueChanged<MonitoringSection> onSectionChanged;
  final bool canAccessReports;
  final SprinklerController? sprinklerController;

  @override
  State<MonitoringScreen> createState() => _MonitoringScreenState();
}

class _MonitoringScreenState extends State<MonitoringScreen> {
  late MonitoringSection _section;
  late final Set<MonitoringSection> _visited;

  @override
  void initState() {
    super.initState();
    _section = widget.section;
    _visited = {widget.section};
  }

  @override
  void didUpdateWidget(covariant MonitoringScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.section != widget.section) {
      _section = widget.section;
      _visited.add(_section);
    }
  }

  void _select(MonitoringSection section) {
    if (_section == section) return;
    setState(() {
      _section = section;
      _visited.add(section);
    });
    widget.onSectionChanged(section);
  }

  @override
  Widget build(BuildContext context) {
    final liveIndex = switch (_section) {
      MonitoringSection.temperature => 0,
      MonitoringSection.humidity => 1,
      _ => -1,
    };

    return Column(
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 8, 12, 0),
          child: AppTopBar(title: 'Monitoring'),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PrismSegmentedTabs(
                tabs: const ['Temperature', 'Humidity'],
                icons: const [
                  Icons.thermostat_outlined,
                  Icons.water_drop_outlined,
                ],
                selectedIndex: liveIndex,
                onTabSelected: (index) => _select(
                  index == 0
                      ? MonitoringSection.temperature
                      : MonitoringSection.humidity,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _MonitoringShortcut(
                      icon: Icons.insights_outlined,
                      title: 'Analytics',
                      subtitle: 'History & trends',
                      selected: _section == MonitoringSection.analytics,
                      onTap: () => _select(MonitoringSection.analytics),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _MonitoringShortcut(
                      icon: widget.canAccessReports
                          ? Icons.description_outlined
                          : Icons.lock_outline,
                      title: 'Reports',
                      subtitle: widget.canAccessReports
                          ? 'Summary & export'
                          : 'Farm accounts only',
                      selected: _section == MonitoringSection.reports,
                      onTap: () => _select(MonitoringSection.reports),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _section.index,
            children: [
              for (final section in MonitoringSection.values)
                TickerMode(
                  enabled: _section == section,
                  child: _visited.contains(section)
                      ? _buildSection(section)
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSection(MonitoringSection section) {
    switch (section) {
      case MonitoringSection.temperature:
        return TemperatureMonitoring(
          embeddedInHub: true,
          sprinklerController: widget.sprinklerController,
        );
      case MonitoringSection.humidity:
        return HumidityMonitoring(
          embeddedInHub: true,
          sprinklerController: widget.sprinklerController,
        );
      case MonitoringSection.analytics:
        return AnalyticsScreen(
          controller: widget.sprinklerController,
          embedded: true,
          showTopBar: false,
        );
      case MonitoringSection.reports:
        if (!widget.canAccessReports) {
          return _buildReportsLocked();
        }
        return ReportsScreen(
          controller: widget.sprinklerController,
          embedded: true,
          showTopBar: false,
        );
    }
  }

  Widget _buildReportsLocked() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: const PrismCard(
            child: PrismEmptyState(
              icon: Icons.lock_outline,
              title: 'Reports are for farm accounts',
              message:
                  'Use a farm account to generate and export reports from '
                  'recorded sensor readings.',
            ),
          ),
        ),
      ),
    );
  }
}

/// Secondary destination card used for Analytics and Reports inside Monitoring.
/// It is visually distinct from the live Temperature/Humidity segmented tabs so
/// live readings and historical information are easy to tell apart.
class _MonitoringShortcut extends StatelessWidget {
  const _MonitoringShortcut({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final radius = BorderRadius.circular(14);
    final fg = selected ? c.info : c.textPrimary;
    final subFg = selected ? c.info : c.textSecondary;

    return Semantics(
      button: true,
      selected: selected,
      label: '$title. $subtitle',
      excludeSemantics: true,
      child: Material(
        color: selected ? c.infoContainer : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected ? c.info.withValues(alpha: 0.55) : c.border,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 19, color: selected ? c.info : c.primary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.2,
                          fontWeight: FontWeight.w700,
                          color: fg,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.25,
                    fontWeight: FontWeight.w500,
                    color: subFg,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
