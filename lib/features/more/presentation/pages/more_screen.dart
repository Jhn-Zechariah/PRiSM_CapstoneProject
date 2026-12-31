import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/app_top_bar.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';

/// Records hub for features that are not part of the primary bottom navigation.
class MoreScreen extends StatelessWidget {
  const MoreScreen({
    super.key,
    required this.onOpenPigProfiles,
    required this.onOpenFeedingRecords,
    required this.onOpenHealthcare,
    required this.onOpenMedicineVaccination,
  });

  final VoidCallback onOpenPigProfiles;
  final VoidCallback onOpenFeedingRecords;
  final VoidCallback onOpenHealthcare;
  final VoidCallback onOpenMedicineVaccination;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;

    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 8, 12, 0),
                child: AppTopBar(title: 'More'),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Pig & health records',
                      style: PrismText.pageTitle.copyWith(color: c.textPrimary),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Manage pig details, feeding, treatments and vaccinations.',
                      style: PrismText.body.copyWith(color: c.textSecondary),
                    ),
                    const SizedBox(height: 24),
                    _Section(
                      title: 'Pigs & feeding',
                      description:
                          'Pig details, weight history and daily feed records.',
                      children: [
                        _MoreTile(
                          icon: Icons.savings_outlined,
                          title: 'Pig profiles',
                          description: 'View pig details and weight history',
                          onTap: onOpenPigProfiles,
                        ),
                        _MoreTile(
                          icon: Icons.restaurant_outlined,
                          title: 'Feeding records',
                          description: 'Log daily feeds and review past records',
                          onTap: onOpenFeedingRecords,
                        ),
                      ],
                    ),
                    _Section(
                      title: 'Health',
                      description: 'Treatments, medicine stock and vaccinations.',
                      children: [
                        _MoreTile(
                          icon: Icons.vaccines_outlined,
                          title: 'Healthcare',
                          description: 'Treatments and health checks',
                          onTap: onOpenHealthcare,
                        ),
                        _MoreTile(
                          icon: Icons.medication_outlined,
                          title: 'Medicine & vaccination',
                          description:
                              'Medicine stock, expiry dates and schedule',
                          onTap: onOpenMedicineVaccination,
                        ),
                      ],
                    ),
                    const _SideMenuNote(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.description,
    required this.children,
  });

  final String title;
  final String description;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: PrismText.sectionTitle.copyWith(
                      color: c.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  description,
                  style: PrismText.bodySmall.copyWith(
                    fontSize: 13,
                    height: 1.4,
                    color: c.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          _TileLayout(children: children),
        ],
      ),
    );
  }
}

class _TileLayout extends StatelessWidget {
  const _TileLayout({required this.children});

  final List<Widget> children;

  static const double _wideBreakpoint = 600;
  static const double _gap = 12;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < _wideBreakpoint) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const SizedBox(height: 12),
                children[i],
              ],
            ],
          );
        }

        return Column(
          children: [
            for (var i = 0; i < children.length; i += 2) ...[
              if (i > 0) const SizedBox(height: _gap),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: children[i]),
                    const SizedBox(width: _gap),
                    Expanded(
                      child: i + 1 < children.length
                          ? children[i + 1]
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _MoreTile extends StatelessWidget {
  const _MoreTile({
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final accent = c.primary;
    return Semantics(
      button: true,
      label: '$title. $description',
      onTap: onTap,
      excludeSemantics: true,
      child: PrismCard(
        padding: const EdgeInsets.all(14),
        onTap: onTap,
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 22, color: accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: PrismText.cardTitle.copyWith(color: c.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    description,
                    style: PrismText.bodySmall.copyWith(
                      fontSize: 13,
                      height: 1.4,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right, size: 22, color: c.textSecondary),
          ],
        ),
      ),
    );
  }
}

class _SideMenuNote extends StatelessWidget {
  const _SideMenuNote();

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return PrismCard(
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 18, color: c.textMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Farm controls, alerts, profile and settings are in the side menu.',
              style: PrismText.bodySmall.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}
