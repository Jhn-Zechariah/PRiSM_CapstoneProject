import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/app_top_bar.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';
import 'package:prism_app/core/widgets/snackbar.dart';
import 'package:prism_app/features/monitoring/data/monitoring_report_export.dart';
import 'package:prism_app/features/monitoring/data/monitoring_report_service.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_error_text.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_report.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_thresholds.dart';
import 'package:prism_app/features/monitoring/domain/monitoring_time.dart';
import 'package:prism_app/features/monitoring/presentation/widgets/custom_range_sheet.dart';
import 'package:prism_app/features/monitoring/presentation/widgets/report_metric_summary_card.dart';
import 'package:prism_app/features/monitoring/presentation/widgets/report_trend_chart.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_labels.dart';
import 'package:prism_app/features/sprinkler/domain/sprinkler_recommendation.dart';
import 'package:prism_app/features/sprinkler/presentation/sprinkler_controller.dart';

/// Which report the screen is presenting. [temperature] is the dedicated pig
/// surface temperature report opened from the Temperature screen.
enum ReportFocus { all, temperature }

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({
    super.key,
    this.controller,
    this.initialFocus = ReportFocus.all,
    this.initialPreset = ReportPreset.today,
    this.embedded = false,
    this.showTopBar = true,
    this.service,
  });

  final SprinklerController? controller;
  final ReportFocus initialFocus;
  final ReportPreset initialPreset;

  /// Optional injected service for tests; production uses [controller] and the
  /// existing Firestore/Realtime Database loaders.
  final MonitoringReportService? service;

  /// When true the screen is hosted inside the main navigation tabs, so it
  /// uses the app drawer button and the parent Scaffold instead of pushing
  /// its own route.
  final bool embedded;

  /// When false the parent screen (the Monitoring hub) already provides the
  /// top bar with the drawer button.
  final bool showTopBar;

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  static const _rangeLabels = ['Today', '7 days', '30 days', 'Custom'];

  late MonitoringReportService _service;
  late ReportPreset _preset;
  DateTime? _customStart;
  DateTime? _customEnd;
  ReportRange? _range;
  MonitoringReport? _report;
  bool _loading = true;
  String? _error;
  String? _exporting;
  int _requestVersion = 0;

  bool get _isTemperatureReport =>
      widget.initialFocus == ReportFocus.temperature;

  @override
  void initState() {
    super.initState();
    _service =
        widget.service ??
        MonitoringReportService(controller: widget.controller);
    _preset = widget.initialPreset;
    _range = _currentRange(DateTime.now());
    _loadReport();
  }

  @override
  void didUpdateWidget(covariant ReportsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.service != widget.service) {
      // Sprinkler logs can become available after the farm claim is
      // verified; rebuild the report with the new controller.
      _service =
          widget.service ??
          MonitoringReportService(controller: widget.controller);
      _loadReport();
    }
  }

  ReportRange _currentRange(DateTime now) {
    switch (_preset) {
      case ReportPreset.today:
        return ReportRange.today(now);
      case ReportPreset.last7Days:
        return ReportRange.lastDays(now, 7, preset: ReportPreset.last7Days);
      case ReportPreset.last30Days:
        return ReportRange.lastDays(now, 30, preset: ReportPreset.last30Days);
      case ReportPreset.custom:
        if (_customStart != null && _customEnd != null) {
          return ReportRange.customSpan(_customStart!, _customEnd!, now);
        }
        return ReportRange.today(now);
    }
  }

  Future<void> _loadReport() async {
    final range = _currentRange(DateTime.now());
    final version = ++_requestVersion;
    setState(() {
      _range = range;
      _loading = true;
      _error = null;
      _report = null;
    });

    try {
      final report = await _service.build(range);
      if (!mounted || version != _requestVersion) return;
      setState(() {
        _report = report;
        _loading = false;
      });
    } catch (error) {
      debugPrint('[Reports] load failed: $error');
      if (!mounted || version != _requestVersion) return;
      setState(() {
        _loading = false;
        _error = describeMonitoringLoadError(
          error,
          fallback:
              'The report could not be built from the stored farm data. Pull '
              'down or tap Retry.',
        );
      });
    }
  }

  Future<void> _selectRange(int displayIndex) async {
    final selected = ReportPreset.values[displayIndex];
    if (selected == ReportPreset.custom) {
      await _pickCustomRange();
      return;
    }
    if (_preset == selected && !_loading && _error == null) return;
    setState(() => _preset = selected);
    await _loadReport();
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final firstDate = DateTime(2020);
    var initialEnd = _customEnd ?? now;
    if (initialEnd.isAfter(now)) initialEnd = now;
    var initialStart =
        _customStart ?? initialEnd.subtract(const Duration(days: 6));
    if (initialStart.isBefore(firstDate)) initialStart = firstDate;
    if (initialStart.isAfter(initialEnd)) initialStart = initialEnd;

    final picked = await showCustomRangeSheet(
      context,
      initialStart: initialStart,
      initialEnd: initialEnd,
    );
    if (!mounted || picked == null) return;

    final validation = ReportRange.validateCustomSpan(
      picked.start,
      picked.end,
      DateTime.now(),
    );
    if (validation != null) {
      CustomSnackbar.show(context: context, message: validation, isError: true);
      return;
    }

    setState(() {
      _preset = ReportPreset.custom;
      _customStart = picked.start;
      _customEnd = picked.end;
    });
    await _loadReport();
  }

  Future<void> _exportReport({required bool pdf}) async {
    final report = _report;
    if (report == null || _exporting != null) return;
    final formatLabel = pdf ? 'PDF' : 'CSV';

    setState(() => _exporting = pdf ? 'pdf' : 'csv');
    try {
      final stamp = DateFormat(
        'yyyyMMdd_HHmm',
      ).format(monitoringFarmTime(DateTime.now()));
      final prefix = _isTemperatureReport
          ? 'prism_temperature_report'
          : 'prism_monitoring_report';
      final Uint8List bytes;
      final String fileName;
      if (pdf) {
        bytes = await buildMonitoringReportPdf(
          report,
          temperatureOnly: _isTemperatureReport,
        );
        fileName = '${prefix}_$stamp.pdf';
      } else {
        final csv = buildMonitoringReportCsv(
          report,
          temperatureOnly: _isTemperatureReport,
        );
        bytes = Uint8List.fromList(utf8.encode('\uFEFF$csv'));
        fileName = '${prefix}_$stamp.csv';
      }

      final saved = await FlutterFileDialog.saveFile(
        params: SaveFileDialogParams(data: bytes, fileName: fileName),
      );
      if (!mounted) return;
      if (saved != null) {
        CustomSnackbar.show(
          context: context,
          message: '$formatLabel report saved as $fileName',
        );
      } else {
        CustomSnackbar.show(
          context: context,
          message: 'Export cancelled. No $formatLabel file was saved.',
        );
      }
    } catch (error) {
      debugPrint('[Reports] $formatLabel export failed: $error');
      if (!mounted) return;
      String message;
      if (error is PlatformException) {
        if (error.code.toLowerCase().contains('cancel')) {
          message = 'Export cancelled. No $formatLabel file was saved.';
        } else {
          message =
              'Could not save the $formatLabel file. Check available storage '
              'and try again.';
        }
      } else if (error is TimeoutException) {
        message =
            'Creating the $formatLabel report took too long. Please try again.';
      } else {
        message = 'Could not create the $formatLabel report. Please try again.';
      }
      CustomSnackbar.show(context: context, message: message, isError: true);
    } finally {
      if (mounted) setState(() => _exporting = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final content = SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: PrismSpacing.maxContentWidth,
          ),
          child: RefreshIndicator(
            onRefresh: _loadReport,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.showTopBar)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: AppTopBar(
                        title: _isTemperatureReport
                            ? 'Temperature Report'
                            : 'Reports',
                        showBackButton: !widget.embedded,
                        actions: [
                          if (_report != null && !_loading)
                            PopupMenuButton<String>(
                              tooltip: 'More export options',
                              enabled: _exporting == null,
                              icon: Icon(
                                Icons.ios_share,
                                color: c.textPrimary,
                              ),
                              onSelected: (value) =>
                                  _exportReport(pdf: value == 'pdf'),
                              itemBuilder: (context) => [
                                PopupMenuItem(
                                  value: 'csv',
                                  enabled: _exporting == null,
                                  child: const ListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    leading: Icon(Icons.table_chart_outlined),
                                    title: Text('Export CSV'),
                                    subtitle: Text('Spreadsheet-friendly data'),
                                  ),
                                ),
                                PopupMenuItem(
                                  value: 'pdf',
                                  enabled: _exporting == null,
                                  child: const ListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    leading: Icon(
                                      Icons.picture_as_pdf_outlined,
                                    ),
                                    title: Text('Export PDF'),
                                    subtitle: Text(
                                      'Formatted printable report',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          IconButton(
                            tooltip: 'Refresh report',
                            onPressed: _loading ? null : _loadReport,
                            icon: Icon(Icons.refresh, color: c.textPrimary),
                          ),
                        ],
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildHeader(),
                        const SizedBox(height: 12),
                        PrismSegmentedTabs(
                          tabs: _rangeLabels,
                          selectedIndex: _preset.index,
                          onTabSelected: _selectRange,
                        ),
                        if (_preset == ReportPreset.custom &&
                            _customStart != null &&
                            _customEnd != null) ...[
                          const SizedBox(height: 8),
                          _buildCustomBanner(),
                        ],
                        const SizedBox(height: 10),
                        _buildRangeBanner(),
                        if (_report?.coverage.hasGaps == true) ...[
                          const SizedBox(height: 10),
                          _buildCoverageBanner(),
                        ],
                        const SizedBox(height: 10),
                        _buildExportActions(),
                        const SizedBox(height: 14),
                        _buildBody(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.embedded) return content;
    return Scaffold(backgroundColor: c.pageBackground, body: content);
  }

  Widget _buildHeader() {
    final c = context.prism;
    final accent = _isTemperatureReport ? c.pigTemp : c.info;
    final description = _isTemperatureReport
        ? 'Pig surface temperature patterns from recorded readings.'
        : 'Sensor readings, trends and sprinkler activity from recorded data.';
    return PrismCard(
      accent: accent,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  _isTemperatureReport
                      ? Icons.thermostat
                      : Icons.summarize_outlined,
                  size: 20,
                  color: accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _isTemperatureReport
                          ? 'Pig surface temperature report'
                          : 'Farm monitoring report',
                      style: PrismText.sectionTitle.copyWith(
                        fontSize: 17,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      description,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.35,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const StatusPill(
            label: 'Recorded farm data only',
            tone: StatusTone.neutral,
            icon: Icons.dataset_outlined,
            dense: true,
          ),
        ],
      ),
    );
  }

  Widget _buildCustomBanner() {
    final c = context.prism;
    final range = _range;
    final start = range?.start ?? _customStart!;
    final end = range?.displayEnd ?? _customEnd!;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      decoration: BoxDecoration(
        color: c.info.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.info.withValues(alpha: 0.30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.date_range, size: 17, color: c.info),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${formatReportDateTime(start)} \u2013 '
                  '${formatReportDateTime(end)}',
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.35,
                    fontWeight: FontWeight.w700,
                    color: c.info,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Custom range in Philippine Time (UTC+8) \u00B7 the end time '
                  'is not included \u00B7 up to ${ReportRange.maxCustomDays} '
                  'days',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.35,
                    color: c.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: _pickCustomRange,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor: c.info,
              minimumSize: const Size(0, 40),
              textStyle: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            child: const Text('Change'),
          ),
        ],
      ),
    );
  }

  Widget _buildRangeBanner() {
    final c = context.prism;
    final range = _range;
    final generatedAt = _report?.generatedAt;
    final rangeText = range == null
        ? 'Selected range'
        : '${formatReportDateTime(range.start)} \u2013 '
              '${formatReportDateTime(range.displayEnd)}';
    final (statusLabel, statusTone, statusIcon, detail) = _loading
        ? (
            'Generating',
            StatusTone.info,
            Icons.hourglass_top,
            'Generating report from recorded readings...',
          )
        : _error != null
        ? (
            'Not ready',
            StatusTone.warning,
            Icons.warning_amber_rounded,
            'The report could not be generated. See the message below or retry.',
          )
        : generatedAt != null
        ? (
            'Ready',
            StatusTone.success,
            Icons.check_circle,
            'Generated ${formatReportDateTime(generatedAt)} '
                '(Philippine Time, UTC+8)',
          )
        : (
            'Pending',
            StatusTone.neutral,
            Icons.info_outline,
            'No report has been generated yet.',
          );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: c.border),
                ),
                child: Icon(Icons.date_range, size: 16, color: c.info),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'REPORT PERIOD',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                        color: c.textMuted,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      rangeText,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.3,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              StatusPill(
                label: statusLabel,
                tone: statusTone,
                icon: statusIcon,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(Icons.info_outline, size: 15, color: c.textMuted),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  detail,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: c.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCoverageBanner() {
    final coverage = _report!.coverage;
    final count = coverage.missingHours;
    return PrismStatusBanner(
      tone: StatusTone.warning,
      icon: Icons.warning_amber_rounded,
      title: 'Some monitoring periods have incomplete data',
      message: monitoringMissingHoursMessage(count),
    );
  }

  Widget _buildExportActions() {
    final c = context.prism;
    final enabled = _report != null && !_loading && _exporting == null;
    final exportingCsv = _exporting == 'csv';
    final exportingPdf = _exporting == 'pdf';
    final buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
    );
    final csvButton = Tooltip(
      message: enabled
          ? 'Save this report as a CSV spreadsheet'
          : 'CSV export is available once the report is ready',
      child: Semantics(
        container: true,
        button: true,
        enabled: enabled,
        label: exportingCsv ? 'Exporting CSV report' : 'Export CSV report',
        hint: enabled ? 'Saves a CSV file to your device' : null,
        excludeSemantics: true,
        child: OutlinedButton.icon(
          onPressed: enabled ? () => _exportReport(pdf: false) : null,
          icon: exportingCsv
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: c.info,
                  ),
                )
              : const Icon(Icons.table_chart_outlined, size: 18),
          label: Text(exportingCsv ? 'Exporting...' : 'Export CSV'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            shape: buttonShape,
            foregroundColor: c.info,
            backgroundColor: c.surface,
            side: BorderSide(color: c.border),
            textStyle: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
    final pdfButton = Tooltip(
      message: enabled
          ? 'Save this report as a PDF document'
          : 'PDF export is available once the report is ready',
      child: Semantics(
        container: true,
        button: true,
        enabled: enabled,
        label: exportingPdf ? 'Exporting PDF report' : 'Export PDF report',
        hint: enabled ? 'Saves a PDF file to your device' : null,
        excludeSemantics: true,
        child: FilledButton.icon(
          onPressed: enabled ? () => _exportReport(pdf: true) : null,
          icon: exportingPdf
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.picture_as_pdf_outlined, size: 18),
          label: Text(exportingPdf ? 'Exporting...' : 'Export PDF'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            shape: buttonShape,
            backgroundColor: c.brandNavy,
            foregroundColor: Colors.white,
            textStyle: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
    final String? availabilityHint = _loading
        ? 'Export options unlock when the report is ready.'
        : (_error != null || _report == null)
        ? 'Exports are unavailable until a report is generated.'
        : _exporting != null
        ? 'Preparing ${_exporting!.toUpperCase()} export...'
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            // Give each button its own full-width row on narrow phones so
            // labels never clip or compete for space.
            if (constraints.maxWidth < 350) {
              return Column(
                children: [
                  SizedBox(width: double.infinity, child: csvButton),
                  const SizedBox(height: 10),
                  SizedBox(width: double.infinity, child: pdfButton),
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: csvButton),
                const SizedBox(width: 10),
                Expanded(child: pdfButton),
              ],
            );
          },
        ),
        if (availabilityHint != null)
          Padding(
            padding: const EdgeInsets.only(top: 8, left: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.info_outline,
                    size: 14,
                    color: c.textMuted,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    availabilityHint,
                    style: PrismText.caption.copyWith(color: c.textMuted),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildBody() {
    if (_loading) return _loadingSkeleton();
    if (_error != null) {
      return PrismCard(
        child: PrismEmptyState(
          icon: Icons.cloud_off,
          title: 'Could not generate report',
          message: _error,
          actionLabel: 'Retry',
          onAction: _loadReport,
        ),
      );
    }
    final report = _report;
    if (report == null) {
      return PrismCard(
        child: PrismEmptyState(
          icon: Icons.description_outlined,
          title: 'Report unavailable',
          message: 'Pull down or tap refresh to try again.',
          actionLabel: 'Retry',
          onAction: _loadReport,
        ),
      );
    }
    return _ReportContent(
      report: report,
      temperatureOnly: _isTemperatureReport,
    );
  }

  Widget _loadingSkeleton() {
    final c = context.prism;
    Widget bar(double width, {double height = 14}) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
      ),
    );
    return Column(
      children: [
        for (var i = 0; i < 3; i++)
          PrismCard(
            margin: const EdgeInsets.only(bottom: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                bar(150, height: 18),
                const SizedBox(height: 10),
                bar(220),
                const SizedBox(height: 18),
                Container(
                  height: i == 0 ? 110 : 80,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: c.surfaceAlt,
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _ReportContent extends StatelessWidget {
  const _ReportContent({required this.report, required this.temperatureOnly});

  final MonitoringReport report;
  final bool temperatureOnly;

  @override
  Widget build(BuildContext context) {
    final hasSelectedData = temperatureOnly
        ? report.pigTemp.hasData
        : report.hasSensorData;
    final hasSelectedBuckets = temperatureOnly
        ? report.buckets.any((bucket) => bucket.pigTemp.hasData)
        : report.buckets.isNotEmpty;
    final emptyTitle = temperatureOnly
        ? 'No pig surface temperature readings in this range'
        : 'No sensor readings in this range';
    final emptyMessage = temperatureOnly
        ? 'No valid pig surface temperature readings were found in the '
              'selected range. Try another date range or refresh after the '
              'sensor records new data.'
        : 'No valid sensor readings were found in the selected range. Try '
              'another date range or refresh after the sensor records new '
              'data.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!hasSelectedData) ...[
          PrismCard(
            child: PrismEmptyState(
              icon: Icons.sensors_off,
              title: emptyTitle,
              message: emptyMessage,
            ),
          ),
          const SizedBox(height: 14),
        ] else ...[
          _sectionHeading(
            context,
            'Sensor summary',
            'Compare each average with its preferred range. Lowest and highest '
                'values are recorded readings; trend direction only describes '
                'change over time.',
          ),
          const SizedBox(height: 12),
          ReportMetricSummaryCard(
            title: 'Pig surface temperature',
            icon: Icons.thermostat,
            accent: context.prism.pigTemp,
            summary: report.pigTemp,
            formatValue: formatPigTemp,
            unit: '\u00B0C',
            preferredLow: MonitoringThresholds.pigTempLow,
            preferredHigh: MonitoringThresholds.pigTempHigh,
          ),
          if (!temperatureOnly) ...[
            const SizedBox(height: 12),
            ReportMetricSummaryCard(
              title: 'Air humidity',
              icon: Icons.water_drop_outlined,
              accent: context.prism.humidity,
              summary: report.humidity,
              formatValue: formatHumidity,
              unit: '%',
              preferredLow: MonitoringThresholds.humidityLow,
              preferredHigh: MonitoringThresholds.humidityHigh,
            ),
            const SizedBox(height: 12),
            ReportMetricSummaryCard(
              title: 'Air temperature',
              icon: Icons.air,
              accent: context.prism.airTemp,
              summary: report.airTemp,
              formatValue: formatAirTemp,
              unit: '\u00B0C',
              preferredLow: MonitoringThresholds.airTempLow,
              preferredHigh: MonitoringThresholds.airTempHigh,
            ),
          ],
          if (hasSelectedBuckets) ...[
            const SizedBox(height: 16),
            ReportTrendChart(report: report, temperatureOnly: temperatureOnly),
            const SizedBox(height: 6),
            _BreakdownCard(report: report, temperatureOnly: temperatureOnly),
          ],
        ],
        const SizedBox(height: 18),
        _sectionHeading(
          context,
          'Sprinkler activity',
          'Recorded sprinkler runs during the selected report period',
        ),
        const SizedBox(height: 12),
        _SprinklerActivityCard(report: report),
        const SizedBox(height: 18),
        _DataNotesCard(report: report, temperatureOnly: temperatureOnly),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _sectionHeading(BuildContext context, String title, String subtitle) {
    return PrismSectionHeader(title: title, subtitle: subtitle);
  }
}

class _BreakdownCard extends StatefulWidget {
  const _BreakdownCard({required this.report, required this.temperatureOnly});

  final MonitoringReport report;
  final bool temperatureOnly;

  @override
  State<_BreakdownCard> createState() => _BreakdownCardState();
}

class _BreakdownCardState extends State<_BreakdownCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final report = widget.report;
    final temperatureOnly = widget.temperatureOnly;
    final daily = report.bucketSize.inHours >= 24;
    final stacked = MediaQuery.sizeOf(context).width < 520;
    final buckets = temperatureOnly
        ? report.buckets.where((bucket) => bucket.pigTemp.hasData).toList()
        : report.buckets;
    final title = daily ? 'Daily breakdown' : 'Hourly breakdown';
    final unit = daily ? 'day' : 'hour';
    final countLabel = buckets.length == 1
        ? '1 recorded $unit'
        : '${buckets.length} recorded ${unit}s';

    return PrismCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: c.info.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.view_timeline_outlined,
                  size: 19,
                  color: c.info,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: PrismText.cardTitle.copyWith(
                        fontSize: 16,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Each period shows its average, then the lowest and '
                      'highest recorded readings (Philippine Time)',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildToggle(
            context,
            title: title,
            countLabel: countLabel,
            hasBuckets: buckets.isNotEmpty,
          ),
          if (_expanded && buckets.isNotEmpty) ...[
            const SizedBox(height: 12),
            if (stacked)
              for (var i = 0; i < buckets.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                _BreakdownTile(
                  bucket: buckets[i],
                  bucketSize: report.bucketSize,
                  temperatureOnly: temperatureOnly,
                ),
              ]
            else
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: c.surfaceAlt,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: c.border),
                ),
                child: Column(
                  children: [
                    const SizedBox(height: 6),
                    _BreakdownHeader(temperatureOnly: temperatureOnly),
                    const SizedBox(height: 4),
                    for (var i = 0; i < buckets.length; i++) ...[
                      if (i > 0) Divider(height: 1, color: c.border),
                      _BreakdownRow(
                        bucket: buckets[i],
                        bucketSize: report.bucketSize,
                        temperatureOnly: temperatureOnly,
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildToggle(
    BuildContext context, {
    required String title,
    required String countLabel,
    required bool hasBuckets,
  }) {
    final c = context.prism;
    final action = _expanded ? 'Hide $title' : 'Show $title';
    final semanticsLabel = hasBuckets
        ? '$action. $countLabel.'
        : 'No recorded periods to show.';
    return Semantics(
      button: true,
      expanded: _expanded,
      enabled: hasBuckets,
      label: semanticsLabel,
      excludeSemantics: true,
      child: Material(
        color: hasBuckets ? c.surfaceAlt : c.surface,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: hasBuckets
              ? () => setState(() => _expanded = !_expanded)
              : null,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
            ),
            child: Row(
              children: [
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 20,
                  color: hasBuckets ? c.info : c.textMuted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        action,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: hasBuckets ? c.info : c.textMuted,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        countLabel,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: c.textSecondary,
                        ),
                      ),
                    ],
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

String _breakdownPeriodLabel(ReportBucket bucket, Duration bucketSize) =>
    formatMonitoringBucketLabel(bucket.start, bucketSize);

String _breakdownSemanticsForMetric(
  String label,
  String unit,
  MetricAggregate aggregate,
) {
  if (!aggregate.hasData) return '$label: no data';
  return '$label: average ${formatReportNumber(aggregate.average)}$unit, '
      'minimum ${formatReportNumber(aggregate.minValue)}$unit, '
      'maximum ${formatReportNumber(aggregate.maxValue)}$unit, '
      '${aggregate.count} samples';
}

class _BreakdownHeader extends StatelessWidget {
  const _BreakdownHeader({required this.temperatureOnly});

  final bool temperatureOnly;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final style = TextStyle(
      fontSize: 12.5,
      height: 1.3,
      fontWeight: FontWeight.w700,
      color: c.textSecondary,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
      child: Row(
        children: [
          Expanded(flex: 2, child: Text('Period', style: style)),
          Expanded(
            flex: 4,
            child: Text(
              'Pig surface temperature (\u00B0C)',
              textAlign: TextAlign.end,
              style: style,
            ),
          ),
          if (!temperatureOnly) ...[
            Expanded(
              flex: 3,
              child: Text(
                'Air humidity (%)',
                textAlign: TextAlign.end,
                style: style,
              ),
            ),
            Expanded(
              flex: 3,
              child: Text(
                'Air temperature (\u00B0C)',
                textAlign: TextAlign.end,
                style: style,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _BreakdownRow extends StatelessWidget {
  const _BreakdownRow({
    required this.bucket,
    required this.bucketSize,
    required this.temperatureOnly,
  });

  final ReportBucket bucket;
  final Duration bucketSize;
  final bool temperatureOnly;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final label = _breakdownPeriodLabel(bucket, bucketSize);
    final semanticsLabel = [
      '$label.',
      _breakdownSemanticsForMetric(
        'Pig surface temperature',
        '\u00B0C',
        bucket.pigTemp,
      ),
      if (!temperatureOnly) ...[
        _breakdownSemanticsForMetric('Air humidity', '%', bucket.humidity),
        _breakdownSemanticsForMetric(
          'Air temperature',
          '\u00B0C',
          bucket.airTemp,
        ),
      ],
    ].join(' ');
    return Semantics(
      container: true,
      label: semanticsLabel,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 2,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  color: c.textPrimary,
                ),
              ),
            ),
            Expanded(
              flex: 4,
              child: _BucketCell(
                aggregate: bucket.pigTemp,
                format: formatReportNumber,
              ),
            ),
            if (!temperatureOnly) ...[
              Expanded(
                flex: 3,
                child: _BucketCell(
                  aggregate: bucket.humidity,
                  format: formatReportNumber,
                ),
              ),
              Expanded(
                flex: 3,
                child: _BucketCell(
                  aggregate: bucket.airTemp,
                  format: formatReportNumber,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Stacked breakdown tile for narrow phones, where a four-column table would
/// squeeze values and labels until they overlap.
class _BreakdownTile extends StatelessWidget {
  const _BreakdownTile({
    required this.bucket,
    required this.bucketSize,
    required this.temperatureOnly,
  });

  final ReportBucket bucket;
  final Duration bucketSize;
  final bool temperatureOnly;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final label = _breakdownPeriodLabel(bucket, bucketSize);
    final metrics = <(String, String, MetricAggregate, Color)>[
      ('Pig surface temperature', '\u00B0C', bucket.pigTemp, c.pigTemp),
      if (!temperatureOnly) ...[
        ('Air humidity', '%', bucket.humidity, c.humidity),
        ('Air temperature', '\u00B0C', bucket.airTemp, c.airTemp),
      ],
    ];
    final semanticsLabel = [
      label,
      for (final (name, unit, aggregate, _) in metrics)
        _breakdownSemanticsForMetric(name, unit, aggregate),
    ].join('. ');
    return Semantics(
      container: true,
      label: semanticsLabel,
      excludeSemantics: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.schedule, size: 16, color: c.textSecondary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.3,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            for (var i = 0; i < metrics.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              _StackedMetricRow(
                label: '${metrics[i].$1} (${metrics[i].$2})',
                aggregate: metrics[i].$3,
                color: metrics[i].$4,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StackedMetricRow extends StatelessWidget {
  const _StackedMetricRow({
    required this.label,
    required this.aggregate,
    required this.color,
  });

  final String label;
  final MetricAggregate aggregate;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
        const SizedBox(width: 7),
        Expanded(
          flex: 4,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              height: 1.35,
              fontWeight: FontWeight.w600,
              color: c.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 5,
          child: !aggregate.hasData
              ? Text(
                  'No data',
                  textAlign: TextAlign.end,
                  style: TextStyle(fontSize: 13, color: c.textMuted),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      formatReportNumber(aggregate.average),
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.25,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Lowest ${formatReportNumber(aggregate.minValue)} \u2013 '
                      'highest ${formatReportNumber(aggregate.maxValue)}',
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.3,
                        color: c.textMuted,
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _BucketCell extends StatelessWidget {
  const _BucketCell({required this.aggregate, required this.format});

  final MetricAggregate aggregate;
  final String Function(double?) format;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    if (!aggregate.hasData) {
      return Text(
        '--',
        textAlign: TextAlign.end,
        style: TextStyle(fontSize: 13, color: c.textMuted),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          format(aggregate.average),
          style: TextStyle(
            fontSize: 13.5,
            height: 1.3,
            fontWeight: FontWeight.w700,
            color: c.textPrimary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Text(
            '${format(aggregate.minValue)} \u2013 ${format(aggregate.maxValue)}',
            style: TextStyle(fontSize: 12.5, height: 1.3, color: c.textMuted),
          ),
        ),
      ],
    );
  }
}

class _SprinklerActivityCard extends StatelessWidget {
  const _SprinklerActivityCard({required this.report});

  final MonitoringReport report;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    if (!report.sprinklerAvailable) {
      return PrismCard(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, size: 19, color: c.textMuted),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                'Sprinkler activity is unavailable because this account '
                'cannot read sprinkler history.',
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  color: c.textSecondary,
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (report.sprinklerError != null) {
      return PrismStatusBanner(
        tone: StatusTone.warning,
        icon: Icons.warning_amber_rounded,
        title: 'Could not load sprinkler activity',
        message: report.sprinklerError,
      );
    }
    final summary = report.sprinkler;
    if (summary == null) {
      return PrismCard(
        child: Text(
          'No sprinkler activity is available for this range.',
          style: TextStyle(fontSize: 13.5, height: 1.4, color: c.textSecondary),
        ),
      );
    }

    final visibleRuns = summary.runs.take(10).toList();
    final warnings = sprinklerReportWarnings(summary);
    final tiles = <(String, String, IconData, Color, String?)>[
      (
        'Recorded runs',
        '${summary.runs.length}',
        Icons.water_drop_outlined,
        c.water,
        null,
      ),
      (
        'Applied water runs',
        '${summary.appliedWaterRuns}',
        Icons.opacity,
        c.info,
        null,
      ),
      (
        'Failed runs',
        '${summary.failedRuns}',
        Icons.error_outline,
        c.danger,
        null,
      ),
      (
        'Observed-only runs',
        '${summary.observedOnlyRuns}',
        Icons.visibility_outlined,
        c.textSecondary,
        null,
      ),
      (
        'Unknown status runs',
        '${summary.unknownStatusRuns}',
        Icons.help_outline,
        c.textSecondary,
        null,
      ),
      (
        'Running now',
        '${summary.runningRuns}',
        Icons.play_circle_outline,
        c.pump,
        null,
      ),
      (
        'Scheduled',
        '${summary.automaticRuns}',
        Icons.schedule,
        c.info,
        null,
      ),
      (
        'Manual',
        '${summary.manualRuns}',
        Icons.touch_app_outlined,
        c.pump,
        null,
      ),
      (
        'Unknown mode',
        '${summary.unknownModeRuns}',
        Icons.help_outline,
        c.textSecondary,
        null,
      ),
      (
        'Total watering time',
        formatReportDuration(summary.totalWateringDuration),
        Icons.timer_outlined,
        c.warning,
        summary.durationIncomplete ? 'Incomplete total' : null,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PrismCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final columns = constraints.maxWidth >= 520 ? 4 : 2;
                  final width =
                      (constraints.maxWidth - (columns - 1) * 10) / columns;
                  return Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final tile in tiles)
                        _SprinklerStat(
                          width: width,
                          label: tile.$1,
                          value: tile.$2,
                          icon: tile.$3,
                          color: tile.$4,
                          footnote: tile.$5,
                        ),
                    ],
                  );
                },
              ),
              if (warnings.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.warningContainer,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: c.warning.withValues(alpha: 0.30),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < warnings.length; i++) ...[
                        if (i > 0) const SizedBox(height: 4),
                        Text(
                          warnings[i],
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.45,
                            color: c.warning,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              if (summary.fromCache) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(Icons.cloud_off, size: 15, color: c.textMuted),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Showing offline-cached sprinkler history. Reconnect '
                        'and refresh for server-confirmed data.',
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.4,
                          color: c.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (summary.runs.isEmpty)
          PrismCard(
            child: Row(
              children: [
                Icon(Icons.water_drop_outlined, size: 18, color: c.textMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'No sprinkler runs were recorded in this range.',
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.4,
                      color: c.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          PrismCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Recent runs',
                  style: PrismText.cardTitle.copyWith(
                    fontSize: 17,
                    color: c.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Latest recorded sprinkler runs in this period',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: c.textSecondary,
                  ),
                ),
                const SizedBox(height: 2),
                for (final run in visibleRuns)
                  _RunRow(run: run, now: report.generatedAt),
                if (summary.runs.length > visibleRuns.length)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Showing the latest ${visibleRuns.length} of '
                      '${summary.runs.length} runs. Export CSV or PDF for the '
                      'full list.',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: c.textMuted,
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SprinklerStat extends StatelessWidget {
  const _SprinklerStat({
    required this.width,
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
    this.footnote,
  });

  final double width;
  final String label;
  final String value;
  final IconData icon;
  final Color color;
  final String? footnote;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    return SizedBox(
      width: width,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(icon, size: 16, color: color),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: c.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                style: PrismText.metricValueSmall.copyWith(
                  color: c.textPrimary,
                ),
              ),
            ),
            if (footnote != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  footnote!,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.3,
                    color: c.textMuted,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _RunRow extends StatelessWidget {
  const _RunRow({required this.run, required this.now});

  final SprinklerRun run;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final start = run.startedAt ?? run.recordedAt;
    final mode = sprinklerModeLabel(run.mode);
    final status = sprinklerStatusLabel(run.status);
    final statusTone = switch (run.status) {
      RunStatus.completed => StatusTone.success,
      RunStatus.interrupted || RunStatus.failed => StatusTone.warning,
      RunStatus.inProgress => StatusTone.info,
      RunStatus.observed => StatusTone.neutral,
      RunStatus.unknown => StatusTone.neutral,
    };
    final duration = sprinklerAppliedRunDuration(run, now: now);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  run.mode == ActivationMode.unknown
                      ? Icons.help_outline
                      : Icons.water_drop,
                  size: 16,
                  color: c.water,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '$mode run',
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.3,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              StatusPill(label: status, tone: statusTone, dense: true),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${run.startedAt == null ? 'Recorded ' : ''}'
            '${formatReportDateTime(start)}'
            '${duration == null ? '' : '  \u00B7  ${formatReportDuration(duration)}${run.status == RunStatus.inProgress ? ' (up to report time)' : ''}'}',
            style: TextStyle(fontSize: 13, height: 1.4, color: c.textSecondary),
          ),
          if (run.status == RunStatus.inProgress) ...[
            const SizedBox(height: 3),
            Text(
              'Still running at report time; duration is counted only up to the '
              'report time and is not final.',
              style: TextStyle(fontSize: 13, height: 1.4, color: c.textMuted),
            ),
          ],
          if (run.stopReason != null && run.stopReason!.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              'Stop reason: ${run.stopReason}',
              style: TextStyle(fontSize: 13, height: 1.4, color: c.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _DataNotesCard extends StatelessWidget {
  const _DataNotesCard({required this.report, required this.temperatureOnly});

  final MonitoringReport report;
  final bool temperatureOnly;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final notes = reportDataNotes(
      report,
      temperatureOnly: temperatureOnly,
      includeNoDataNote: false,
      includeSprinklerWarnings: false,
      includeMissingHoursNote: false,
    );
    return PrismCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, size: 18, color: c.info),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Data notes & limitations',
                  style: PrismText.cardTitle.copyWith(
                    fontSize: 17,
                    color: c.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final note in notes)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: c.textMuted,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      note,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.45,
                        color: c.textSecondary,
                      ),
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
