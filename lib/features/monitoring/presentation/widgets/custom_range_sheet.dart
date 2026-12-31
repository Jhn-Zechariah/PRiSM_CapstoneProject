import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';

/// Opens the same custom date/time range picker used by Analytics and Reports.
Future<DateTimeRange?> showCustomRangeSheet(
  BuildContext context, {
  DateTime? initialStart,
  DateTime? initialEnd,
  DateTime Function()? clock,
}) {
  return showModalBottomSheet<DateTimeRange>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => CustomRangeSheet(
      initialStart: initialStart,
      initialEnd: initialEnd,
      clock: clock,
    ),
  );
}

/// Shared custom date and time range picker.
///
/// Both Analytics and Reports use this sheet so limits, validation messages and
/// the returned range behave the same way on both screens: a start time and an
/// exclusive end time, no future times, at least one hour and at most 31 days.
class CustomRangeSheet extends StatefulWidget {
  const CustomRangeSheet({
    super.key,
    this.initialStart,
    this.initialEnd,
    this.clock,
  });

  final DateTime? initialStart;
  final DateTime? initialEnd;
  final DateTime Function()? clock;

  @override
  State<CustomRangeSheet> createState() => _CustomRangeSheetState();
}

/// Calendar fields are edited in Philippine Time (UTC+8) regardless of the
/// device timezone. Internally [DateTime] values with those fields are used as
/// wall-clock values and converted back to real instants when returned.
class _CustomRangeSheetState extends State<CustomRangeSheet> {
  static final DateTime _firstDate = DateTime(2020, 1, 1);

  late DateTime _startDate, _endDate;
  late TimeOfDay _startTime, _endTime;

  DateTime _now() => (widget.clock ?? DateTime.now)();

  DateTime _wall(DateTime instant) {
    final farm = monitoringFarmTime(instant);
    return DateTime(
      farm.year,
      farm.month,
      farm.day,
      farm.hour,
      farm.minute,
    );
  }

  DateTime _instant(DateTime wall) => monitoringFarmDateTime(
    wall.year,
    wall.month,
    wall.day,
    wall.hour,
    wall.minute,
  );

  @override
  void initState() {
    super.initState();
    final now = _now();
    final latestMinute = _wall(now);
    var start = _wall(
      widget.initialStart ?? now.subtract(const Duration(hours: 24)),
    );
    var end = _wall(widget.initialEnd ?? latestMinute);
    if (end.isAfter(latestMinute)) end = latestMinute;
    if (start.isAfter(end)) start = end.subtract(const Duration(hours: 1));
    if (start.isBefore(_firstDate)) start = _firstDate;
    if (start.isAfter(end)) start = end;
    _startDate = start;
    _startTime = TimeOfDay.fromDateTime(start);
    _endDate = end;
    _endTime = TimeOfDay.fromDateTime(end);
  }

  DateTime get _fullStart => DateTime(
    _startDate.year,
    _startDate.month,
    _startDate.day,
    _startTime.hour,
    _startTime.minute,
  );
  DateTime get _fullEnd => DateTime(
    _endDate.year,
    _endDate.month,
    _endDate.day,
    _endTime.hour,
    _endTime.minute,
  );

  DateTime _clampInitial(DateTime value, DateTime now) {
    if (value.isBefore(_firstDate)) return _firstDate;
    final latest = _wall(now);
    return value.isAfter(latest) ? latest : value;
  }

  String? get _error => ReportRange.validateCustomSpan(
    _instant(_fullStart),
    _instant(_fullEnd),
    _now(),
  );

  String _dateLabel(DateTime date) =>
      DateFormat('MMM d, yyyy').format(date);

  Future<void> _pickDate(bool isStart) async {
    final nowWall = _wall(_now());
    final picked = await showDatePicker(
      context: context,
      initialDate: _clampInitial(isStart ? _startDate : _endDate, _now()),
      firstDate: _firstDate,
      lastDate: DateTime(nowWall.year, nowWall.month, nowWall.day),
    );
    if (picked == null || !mounted) return;
    setState(() => isStart ? _startDate = picked : _endDate = picked);
  }

  Future<void> _pickTime(bool isStart) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: isStart ? _startTime : _endTime,
      initialEntryMode: TimePickerEntryMode.dial,
    );
    if (picked == null || !mounted) return;
    setState(() => isStart ? _startTime = picked : _endTime = picked);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final error = _error;

    Widget chip(IconData icon, String label, VoidCallback onTap) => Expanded(
      child: Material(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 46),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
            ),
            child: Row(
              children: [
                Icon(icon, size: 16, color: c.info),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    Widget label(String t) => Text(
      t,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: c.textSecondary,
        letterSpacing: 0.5,
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.only(
          left: 24,
          right: 24,
          top: 20,
          bottom:
              MediaQuery.of(context).viewInsets.bottom +
              MediaQuery.of(context).padding.bottom +
              24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: c.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Icon(Icons.date_range, color: c.info, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Custom date range',
                    style: PrismText.cardTitle.copyWith(
                      fontSize: 17,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(Icons.close, color: c.textSecondary, size: 22),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Start and end date/time in Philippine Time (UTC+8), up to '
              '${ReportRange.maxCustomDays} days and at least 1 hour. Future '
              'times are not allowed. The end time is not included in the '
              'selected period.',
              style: PrismText.bodySmall.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: 16),
            label('From'),
            const SizedBox(height: 8),
            Row(
              children: [
                chip(
                  Icons.calendar_today_outlined,
                  _dateLabel(_startDate),
                  () => _pickDate(true),
                ),
                const SizedBox(width: 8),
                chip(
                  Icons.access_time,
                  _startTime.format(context),
                  () => _pickTime(true),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: Divider(color: c.border)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Icon(Icons.arrow_downward, size: 16, color: c.textMuted),
                ),
                Expanded(child: Divider(color: c.border)),
              ],
            ),
            const SizedBox(height: 12),
            label('To'),
            const SizedBox(height: 8),
            Row(
              children: [
                chip(
                  Icons.calendar_today_outlined,
                  _dateLabel(_endDate),
                  () => _pickDate(false),
                ),
                const SizedBox(width: 8),
                chip(
                  Icons.access_time,
                  _endTime.format(context),
                  () => _pickTime(false),
                ),
              ],
            ),
            if (error != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(Icons.error_outline, size: 14, color: c.danger),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      error,
                      style: TextStyle(color: c.danger, fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton(
                onPressed: error != null
                    ? null
                    : () => Navigator.pop(
                        context,
                        DateTimeRange(
                          start: _instant(_fullStart),
                          end: _instant(_fullEnd),
                        ),
                      ),
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text(
                  'Apply range',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
