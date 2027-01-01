import 'dart:async';

import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';

/// Consistent section heading used above groups of cards on every screen.
class PrismSectionHeader extends StatelessWidget {
  const PrismSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: PrismText.sectionTitle.copyWith(color: c.textPrimary),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle!,
                    style: PrismText.bodySmall.copyWith(color: c.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
    );
  }
}

/// Rounded card with the PRiSM surface, border and soft shadow. Matches the
/// card style used across the Dashboard, Monitoring and Analytics screens.
class PrismCard extends StatelessWidget {
  final Widget? child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final Color? accent;
  final VoidCallback? onTap;

  const PrismCard({
    super.key,
    this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.accent,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const radius = BorderRadius.all(Radius.circular(20));
    final side = BorderSide(
      color: accent?.withValues(alpha: 0.28) ?? c.border,
      width: 1.2,
    );
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.05),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(borderRadius: radius, side: side),
        clipBehavior: Clip.antiAlias,
        child: onTap == null
            ? Padding(padding: padding, child: child)
            : InkWell(
                onTap: onTap,
                child: Padding(padding: padding, child: child),
              ),
      ),
    );
  }
}

/// Small status pill using accessible semantic colours from [PrismColors].
class StatusPill extends StatelessWidget {
  final String label;
  final StatusTone tone;
  final IconData? icon;
  final bool dense;

  const StatusPill({
    super.key,
    required this.label,
    required this.tone,
    this.icon,
    this.dense = false,
  });

  static IconData _iconForTone(StatusTone tone) => switch (tone) {
    StatusTone.success => Icons.check_circle,
    StatusTone.warning => Icons.warning_amber_rounded,
    StatusTone.danger => Icons.error,
    StatusTone.info => Icons.info,
    StatusTone.neutral => Icons.circle,
  };

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final fg = c.toneFg(tone);
    final bg = c.toneBg(tone);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 8 : 10,
        vertical: dense ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: fg.withValues(alpha: 0.30)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon ?? _iconForTone(tone), size: dense ? 13 : 15, color: fg),
          SizedBox(width: dense ? 4 : 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: dense ? 12.5 : 13,
                fontWeight: FontWeight.w700,
                height: 1.15,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Primary reading tile: label, large value with unit, optional status pill
/// and footer. Used on the Dashboard and Monitoring screens.
class MetricCard extends StatelessWidget {
  final String label;
  final String value;
  final String unit;
  final IconData icon;
  final Color accent;
  final String? statusLabel;
  final StatusTone statusTone;
  final String? footer;
  final VoidCallback? onTap;
  final bool loading;
  final bool dense;

  /// Tighter layout, label and value so three tiles fit in one row on phones.
  final bool compact;

  const MetricCard({
    super.key,
    required this.label,
    required this.value,
    required this.unit,
    required this.icon,
    required this.accent,
    this.statusLabel,
    this.statusTone = StatusTone.neutral,
    this.footer,
    this.onTap,
    this.loading = false,
    this.dense = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return PrismCard(
      padding: EdgeInsets.all(compact ? 10 : (dense ? 14 : 16)),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: EdgeInsets.all(compact ? 4 : 6),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(compact ? 7 : 9),
                ),
                child: Icon(icon, size: compact ? 14 : 17, color: accent),
              ),
              SizedBox(width: compact ? 6 : 8),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(top: compact ? 0 : 2),
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: PrismText.label.copyWith(
                      color: c.textSecondary,
                      fontSize: compact ? 11 : null,
                      height: compact ? 1.2 : null,
                    ),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 8 : (dense ? 10 : 12)),
          if (loading)
            SizedBox(
              height: compact ? 28 : 36,
              width: compact ? 28 : 36,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: accent),
            )
          else
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    value,
                    style: PrismText.metricValue.copyWith(
                      color: c.textPrimary,
                      fontSize: compact ? 21 : (dense ? 28 : 34),
                    ),
                  ),
                  if (unit.isNotEmpty) ...[
                    SizedBox(width: compact ? 2 : 4),
                    Text(
                      unit,
                      style: TextStyle(
                        fontSize: compact ? 11 : (dense ? 14 : 16),
                        fontWeight: FontWeight.w600,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          if (statusLabel != null || footer != null) ...[
            SizedBox(height: compact ? 6 : 10),
            if (statusLabel != null)
              StatusPill(label: statusLabel!, tone: statusTone, dense: true),
            if (footer != null)
              Padding(
                padding: EdgeInsets.only(top: statusLabel != null ? 6 : 0),
                child: Text(
                  footer!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PrismText.caption.copyWith(color: c.textMuted),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// Shared height for every live-sensor card so the boxes line up consistently
/// across the Dashboard, Temperature and Humidity screens.
const double kLiveSensorCardHeight = 126;

const double _readingCardContentHeight = 102;

/// Live-reading card used across the Dashboard, Temperature and Humidity
/// screens. Use the stacked layout inside a row of cards and [horizontal] for
/// a single full-width reading. A [trailing] widget (such as the date and
/// sprinkler action) can be added to the stacked layout without changing its
/// design. All variants share [kLiveSensorCardHeight].
class SensorReadingCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color accent;
  final String? statusLabel;
  final StatusTone statusTone;
  final String? footer;
  final bool loading;
  final bool horizontal;
  final bool muted;
  final VoidCallback? onTap;
  final Widget? trailing;

  const SensorReadingCard({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.accent,
    this.statusLabel,
    this.statusTone = StatusTone.neutral,
    this.footer,
    this.loading = false,
    this.horizontal = false,
    this.muted = false,
    this.onTap,
    this.trailing,
  });

  Widget _iconBadge(double size, double iconSize, double radius) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Icon(icon, size: iconSize, color: accent),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    if (horizontal) {
      return PrismCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: _readingCardContentHeight,
          ),
          child: Row(
            children: [
              _iconBadge(36, 18, 10),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.textSecondary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                    if (statusLabel != null) ...[
                      const SizedBox(height: 6),
                      StatusPill(
                        label: statusLabel!,
                        tone: statusTone,
                        dense: true,
                      ),
                    ],
                    if (footer != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        footer!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: PrismText.caption.copyWith(color: c.textMuted),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (loading)
                SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: accent,
                  ),
                )
              else
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 25,
                    fontWeight: FontWeight.w800,
                    height: 1.1,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: muted ? c.textMuted : c.textPrimary,
                  ),
                ),
              if (onTap != null)
                Padding(
                  padding: const EdgeInsets.only(left: 2),
                  child: Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: c.textMuted,
                    semanticLabel: 'View details',
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _readingCardContentHeight),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _iconBadge(30, 15, 8),
              const SizedBox(width: 8),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c.textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
              if (onTap != null)
                Padding(
                  padding: const EdgeInsets.only(left: 2, top: 1),
                  child: Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: c.textMuted,
                    semanticLabel: 'View details',
                  ),
                ),
            ],
          ),
          SizedBox(height: footer == null ? 10 : 2),
          if (loading)
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: accent),
            )
          else
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  height: 1.1,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: muted ? c.textMuted : c.textPrimary,
                ),
              ),
            ),
          if (statusLabel != null) ...[
            SizedBox(height: footer == null ? 8 : 2),
            StatusPill(label: statusLabel!, tone: statusTone, dense: true),
          ],
          if (footer != null) ...[
            Text(
              footer!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PrismText.caption.copyWith(color: c.textMuted),
            ),
          ],
        ],
      ),
    );

    if (trailing == null) {
      return PrismCard(
        padding: const EdgeInsets.all(12),
        onTap: onTap,
        child: content,
      );
    }

    return PrismCard(
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: onTap == null
                ? content
                : InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: onTap,
                    child: content,
                  ),
          ),
          const SizedBox(width: 10),
          trailing!,
        ],
      ),
    );
  }
}

/// Full-width banner for the overall system status.
class PrismStatusBanner extends StatelessWidget {
  final StatusTone tone;
  final IconData icon;
  final String title;
  final String? message;
  final DateTime? updatedAt;

  const PrismStatusBanner({
    super.key,
    required this.tone,
    required this.icon,
    required this.title,
    this.message,
    this.updatedAt,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final fg = c.toneFg(tone);
    final bg = c.toneBg(tone);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: fg.withValues(alpha: 0.30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
                if (message != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      message!,
                      style: PrismText.bodySmall.copyWith(
                        color: c.textSecondary,
                      ),
                    ),
                  ),
                if (updatedAt != null || message != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: LastUpdatedText(
                      timestamp: updatedAt,
                      style: PrismText.caption.copyWith(color: c.textMuted),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "Updated 8s ago" style freshness label. Rebuilds itself every few seconds
/// so the relative time stays accurate without rebuilding the whole screen.
class LastUpdatedText extends StatefulWidget {
  final DateTime? timestamp;
  final TextStyle? style;

  /// Shows the timestamp date/time after the relative freshness label.
  final bool showDate;

  /// Text shown when no timestamp is available.
  final String emptyLabel;

  const LastUpdatedText({
    super.key,
    this.timestamp,
    this.style,
    this.showDate = false,
    this.emptyLabel = 'Waiting for reading',
  });

  @override
  State<LastUpdatedText> createState() => _LastUpdatedTextState();
}

class _LastUpdatedTextState extends State<LastUpdatedText> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static String formatLabel(DateTime? t, DateTime now) {
    if (t == null) return 'Waiting for reading';
    final diff = now.difference(t);
    if (diff.isNegative || diff.inSeconds < 15) return 'Updated just now';
    if (diff.inSeconds < 60) return 'Updated ${diff.inSeconds}s ago';
    if (diff.inMinutes < 60) return 'Updated ${diff.inMinutes} min ago';
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final m = t.minute.toString().padLeft(2, '0');
    final p = t.hour < 12 ? 'AM' : 'PM';
    return 'Updated $h:$m $p';
  }

  @override
  Widget build(BuildContext context) {
    final timestamp = widget.timestamp;
    if (timestamp == null) {
      return Text(
        widget.emptyLabel,
        style: widget.style ?? const TextStyle(fontSize: 12),
      );
    }
    final relative = formatLabel(timestamp, DateTime.now());
    final showClock =
        relative == 'Updated just now' || relative.endsWith(' ago');
    final date = DateFormat('MMM d, yyyy').format(timestamp);
    final time = DateFormat('h:mm a').format(timestamp);
    final label = widget.showDate
        ? (showClock ? '$relative · $date, $time' : '$relative · $date')
        : relative;
    return Text(label, style: widget.style ?? const TextStyle(fontSize: 12));
  }
}

/// Consistent icon + caption guidance row used under live monitoring cards.
class PrismGuidanceRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;

  const PrismGuidanceRow({
    super.key,
    required this.icon,
    required this.color,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Padding(
      padding: const EdgeInsets.only(left: 4, top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 14, color: color),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: PrismText.caption.copyWith(
                color: c.textSecondary,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Friendly empty / no-data placeholder with an optional action.
class PrismEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;

  const PrismEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 34, color: c.textMuted),
            const SizedBox(height: 8),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: c.textPrimary,
              ),
            ),
            if (message != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  message!,
                  textAlign: TextAlign.center,
                  style: PrismText.bodySmall.copyWith(color: c.textSecondary),
                ),
              ),
            if (actionLabel != null && onAction != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: TextButton(
                  onPressed: onAction,
                  child: Text(actionLabel!),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Accessible, theme-aware segmented control used for Temperature/Humidity
/// switches, Analytics range/tab selectors and any other top-level tabs.
class PrismSegmentedTabs extends StatelessWidget {
  final List<String> tabs;
  final int selectedIndex;
  final ValueChanged<int> onTabSelected;
  final List<IconData?> icons;

  const PrismSegmentedTabs({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.onTabSelected,
    this.icons = const [],
  });

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          for (var i = 0; i < tabs.length; i++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _segment(
                  context,
                  i,
                  tabs[i],
                  i < icons.length ? icons[i] : null,
                  isDark,
                  c,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _segment(
    BuildContext context,
    int index,
    String label,
    IconData? icon,
    bool isDark,
    PrismColors c,
  ) {
    final selected = selectedIndex == index;
    final fg = selected
        ? (isDark ? c.pageBackground : Colors.white)
        : c.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? c.info : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onTabSelected(index),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 42),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 16, color: fg),
                    const SizedBox(width: 5),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 2,
                      softWrap: true,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w600,
                        color: fg,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Maps a reading status string (LOW / NORMAL / HIGH / empty) to a tone and
/// a friendly label so every screen reports status the same way.
StatusTone statusToneFor(String status) {
  switch (status.toUpperCase()) {
    case 'NORMAL':
    case 'GOOD':
      return StatusTone.success;
    case 'LOW':
      return StatusTone.info;
    case 'ELEVATED':
      return StatusTone.warning;
    case 'HIGH':
    case 'CRITICAL':
      return StatusTone.danger;
    default:
      return StatusTone.neutral;
  }
}
