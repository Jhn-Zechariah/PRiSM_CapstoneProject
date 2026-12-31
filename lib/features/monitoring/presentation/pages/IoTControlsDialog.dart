import 'package:prism_app/core/services/account_cache_policy.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/widgets/snackbar.dart';
import '../../../auth/presentation/cubits/profile_cubit.dart';
import 'package:flutter/services.dart';

class IoTControlsDialog extends StatefulWidget {
  const IoTControlsDialog({super.key});

  @override
  State<IoTControlsDialog> createState() => _IoTControlsDialogState();
}

class _IoTControlsDialogState extends State<IoTControlsDialog> {
  bool isIotEnabled = true;
  bool isSprinklerAuto = true;

  // Allowed ranges for the IoT thresholds. Adjust these with your adviser.
  // Min surface temperature matches the firestore.rules guard (34-37 C) so the
  // dialog rejects values the backend would refuse.
  static const double _minTemp = 34.0;
  static const double _maxTempLimit = 37.0;
  static const double _minHumidity = 60.0;
  static const double _maxHumidityLimit = 70.0;
  static const double _minAirTemp = 15;
  static const double _maxAirTempLimit = 30;
  static const int _minDurationMins = 1;
  static const int _maxDurationMins = 30;

  // Only digits with at most 3 before and 1 after the decimal point
  // (e.g. "39", "39.5", "100"). Anything else is rejected as it is typed.
  static final _decimalFormatter = TextInputFormatter.withFunction(
    (oldValue, newValue) => RegExp(r'^\d{0,3}(\.\d?)?$').hasMatch(newValue.text)
        ? newValue
        : oldValue,
  );

  final TextEditingController _tempController = TextEditingController();
  final TextEditingController _humidityController = TextEditingController();
  final TextEditingController _airTempController = TextEditingController();
  final TextEditingController _scheduleController = TextEditingController();
  final TextEditingController _durationController = TextEditingController();

  final String? _accountUid = AccountCachePolicy.currentUid;
  bool _isLoading = true;
  bool _isSaving = false;
  String? _loadError;

  // Context under the dialog's own ScaffoldMessenger, so error messages are
  // drawn on top of the dialog instead of behind it.
  BuildContext? _messengerContext;

  void _showError(String message) {
    final ctx = _messengerContext;
    if (!mounted || ctx == null) return;
    ScaffoldMessenger.of(ctx).hideCurrentSnackBar();
    CustomSnackbar.show(context: ctx, message: message, isError: true);
  }

  @override
  void initState() {
    super.initState();
    _durationController.addListener(() {
      if (mounted) setState(() {});
    });
    _loadPreferences();
  }

  @override
  void dispose() {
    _tempController.dispose();
    _humidityController.dispose();
    _airTempController.dispose();
    _scheduleController.dispose();
    _durationController.dispose();
    super.dispose();
  }

  Future<void> _loadPreferences() async {
    final uid = _accountUid;
    try {
      if (uid == null) throw StateError('Sign in to manage IoT settings.');
      AccountCachePolicy.checkSession(uid);
      final firestore = FirebaseFirestore.instance;
      final snapshots = await Future.wait([
        firestore.collection('admins').doc(uid).getForAccount(),
        firestore.collection('sprinkler_settings').doc('config').getForAccount(),
      ]);
      AccountCachePolicy.checkSession(uid);
      if (!mounted) return;

      final thresholds = snapshots[0].data()?['iotThresholds'];
      final settings = snapshots[1].data();
      String thresholdText(String key) {
        final value = thresholds is Map ? thresholds[key] : null;
        return value is num ? value.toString() : '';
      }

      setState(() {
        _tempController.text = thresholdText('maxTemp');
        _humidityController.text = thresholdText('maxHumidity');
        _airTempController.text = thresholdText('maxAirTemp');
        isIotEnabled = settings?['isIotEnabled'] as bool? ?? true;
        isSprinklerAuto = settings?['isSprinklerAuto'] as bool? ?? true;
        _scheduleController.text = settings?['schedule'] as String? ?? '';
        _durationController.text = settings?['durationMins']?.toString() ?? '';
        _isLoading = false;
      });
    } catch (error) {
      debugPrint('Could not load IoT settings: $error');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadError = 'Could not load IoT settings. Reopen IoT Control from an authorized farm account.';
      });
    }
  }

  // Opens a clock picker and writes the time like "6:00 PM"
  Future<void> _pickScheduleTime() async {
    TimeOfDay initial = TimeOfDay.now();

    final m = RegExp(
      r'^(\d{1,2}):(\d{2})\s*(AM|PM)$',
    ).firstMatch(_scheduleController.text.trim().toUpperCase());
    if (m != null) {
      int h = int.parse(m.group(1)!);
      final min = int.parse(m.group(2)!);
      final pm = m.group(3) == 'PM';
      if (h == 12) {
        h = pm ? 12 : 0;
      } else if (pm) {
        h += 12;
      }
      initial = TimeOfDay(hour: h, minute: min);
    }

    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked != null) {
      final h12 = picked.hourOfPeriod == 0 ? 12 : picked.hourOfPeriod;
      final mm = picked.minute.toString().padLeft(2, '0');
      final ap = picked.period == DayPeriod.am ? 'AM' : 'PM';
      setState(() => _scheduleController.text = '$h12:$mm $ap');
    }
  }

  // Shows the current schedule at the top of the sprinkler section
  Widget _buildScheduleSummary(ThemeData theme) {
    final schedule = _scheduleController.text.trim();
    final duration = _durationController.text.trim();
    final active = isIotEnabled && isSprinklerAuto && schedule.isNotEmpty;

    final text = schedule.isEmpty
        ? 'No schedule set'
        : 'Daily at $schedule • ${duration.isEmpty ? '5' : duration} mins • '
              '${active ? 'Active' : 'Paused'}';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: (active ? Colors.green : Colors.grey).withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            Icons.schedule,
            size: 18,
            color: active ? Colors.green[600] : Colors.grey,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _savePreferences() async {
    if (_isSaving) return;
    final uid = _accountUid;
    if (uid == null || uid != AccountCachePolicy.currentUid) {
      _showError('Account changed. Reopen IoT Control before saving.');
      return;
    }
    // Validate schedule: format like 6:00 PM or 11:30 AM
    final scheduleRaw = _scheduleController.text.trim().toUpperCase();
    final match = RegExp(
      r'^(0?[1-9]|1[0-2]):([0-5]\d)\s*(AM|PM)$',
    ).firstMatch(scheduleRaw);

    if (scheduleRaw.isNotEmpty && match == null) {
      _showError("Schedule must look like 6:00 PM");
      return;
    }

    // Validate thresholds (empty = no limit)
    final tempText = _tempController.text.trim();
    final humidityText = _humidityController.text.trim();
    final airTempText = _airTempController.text.trim();
    final tempValue = double.tryParse(tempText);
    final humidityValue = double.tryParse(humidityText);
    final airTempValue = double.tryParse(airTempText);

    if (tempText.isNotEmpty &&
        (tempValue == null ||
            !tempValue.isFinite ||
            tempValue < _minTemp ||
            tempValue > _maxTempLimit)) {
      _showError(
        "Max surface temperature must be between ${_minTemp.toStringAsFixed(0)} and ${_maxTempLimit.toStringAsFixed(0)} °C",
      );
      return;
    }

    if (humidityText.isNotEmpty &&
        (humidityValue == null ||
            humidityValue < _minHumidity ||
            humidityValue > _maxHumidityLimit)) {
      _showError(
        "Max humidity must be between ${_minHumidity.toStringAsFixed(0)} and ${_maxHumidityLimit.toStringAsFixed(0)} %",
      );
      return;
    }

    if (airTempText.isNotEmpty &&
        (airTempValue == null ||
            airTempValue < _minAirTemp ||
            airTempValue > _maxAirTempLimit)) {
      _showError(
        "Max air temperature must be between ${_minAirTemp.toStringAsFixed(0)} and ${_maxAirTempLimit.toStringAsFixed(0)} °C",
      );
      return;
    }

    // Validate duration (empty = default of 5 mins)
    final durationText = _durationController.text.trim();
    final durationValue = int.tryParse(durationText);
    if (durationText.isNotEmpty &&
        (durationValue == null ||
            durationValue < _minDurationMins ||
            durationValue > _maxDurationMins)) {
      _showError(
        "Activation duration must be between $_minDurationMins and $_maxDurationMins mins",
      );
      return;
    }
    // Store the clean number, e.g. "05" becomes "5"
    _durationController.text = durationValue?.toString() ?? '';

    // Clean version, e.g. "06:00pm" becomes "6:00 PM"
    final scheduleText = match == null
        ? ''
        : '${int.parse(match.group(1)!)}:${match.group(2)} ${match.group(3)}';
    _scheduleController.text = scheduleText;

    final profileCubit = context.read<ProfileCubit>();
    setState(() => _isSaving = true);
    try {
      await profileCubit.syncIotSettings(uid, {
        'isIotEnabled': isIotEnabled,
        'isSprinklerAuto': isSprinklerAuto,
        'schedule': scheduleText,
        'durationMins': durationValue ?? 5,
        'maxTemp': tempValue,
      }, {
        'maxHumidity': humidityValue,
        'maxAirTemp': airTempValue,
      });
      if (!mounted) return;
      if (uid != AccountCachePolicy.currentUid) {
        _showError('Account changed. Reopen IoT Control.');
        return;
      }
      CustomSnackbar.show(context: context, message: 'IoT settings saved!');
      Navigator.pop(context);
    } catch (error) {
      debugPrint('Could not save IoT settings: $error');
      _showError('Could not save IoT settings. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final textColor = theme.textTheme.bodyLarge?.color;

    if (_isLoading) {
      return const Dialog(
        child: Padding(
          padding: EdgeInsets.all(32.0),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: CircularProgressIndicator(),
          ),
        ),
      );
    }

    final loadError = _loadError;
    if (loadError != null) {
      return AlertDialog(
        content: Text(loadError),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      );
    }

    // The dialog gets its own ScaffoldMessenger so error messages show on top
    // of it. Taps outside the dialog still close it.
    return ScaffoldMessenger(
      child: Builder(
        builder: (messengerContext) {
          _messengerContext = messengerContext;
          return Scaffold(
            backgroundColor: Colors.transparent,
            body: Stack(
              children: [
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => Navigator.pop(context),
                  ),
                ),
                _buildDialog(theme, isDark, textColor),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildDialog(ThemeData theme, bool isDark, Color? textColor) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Text(
                "IoT Controls",
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: Colors.orange[800],
                ),
              ),
            ),
            const SizedBox(height: 24),

            _buildSectionHeader('Overall control', textColor),
            const SizedBox(height: 8),
            _buildSwitchRow(
              context: context,
              dotColor: Colors.blue[900]!,
              label: 'Enable IoT System',
              value: isIotEnabled,
              isEnabled: true,
              onChanged: (val) {
                setState(() {
                  isIotEnabled = val;
                  isSprinklerAuto = val;
                });
              },
            ),
            _buildDivider(isDark),

            _buildSectionHeader('Sensor control', textColor),
            const SizedBox(height: 12),
            _buildInputRow(
              context: context,
              dotColor: Colors.blue[900]!,
              label: 'Max surface temperature',
              controller: _tempController,
              hintText: '34–37 °C',
              enabled: isIotEnabled,
              inputFormatters: [_decimalFormatter],
            ),
            const SizedBox(height: 12),
            _buildInputRow(
              context: context,
              dotColor: Colors.red[600]!,
              label: 'Max humidity',
              controller: _humidityController,
              hintText: '60–70 %',
              enabled: isIotEnabled,
              inputFormatters: [_decimalFormatter],
            ),
            const SizedBox(height: 12),
            _buildInputRow(
              context: context,
              dotColor: Colors.orange[800]!,
              label: 'Max air temperature for alert',
              controller: _airTempController,
              hintText: '${_minAirTemp.toStringAsFixed(0)}–${_maxAirTempLimit.toStringAsFixed(0)} °C',
              enabled: isIotEnabled,
              inputFormatters: [_decimalFormatter],
            ),
            _buildDivider(isDark),

            _buildSectionHeader('Sprinkler control', textColor),
            const SizedBox(height: 8),
            _buildScheduleSummary(theme),
            const SizedBox(height: 12),
            _buildSwitchRow(
              context: context,
              dotColor: Colors.blue[900]!,
              label: 'Sprinkler automatic activation',
              value: isSprinklerAuto,
              onChanged: (val) => setState(() => isSprinklerAuto = val),
              isEnabled: isIotEnabled,
            ),
            const SizedBox(height: 12),
            _buildInputRow(
              context: context,
              dotColor: Colors.red[600]!,
              label: 'Activation schedule',
              controller: _scheduleController,
              hintText: 'Tap to set',
              enabled: isIotEnabled,
              readOnly: true,
              onTap: _pickScheduleTime,
            ),
            const SizedBox(height: 12),
            _buildInputRow(
              context: context,
              dotColor: Colors.orange[800]!,
              label: 'Activation duration',
              controller: _durationController,
              hintText: '1-30 mins',
              enabled: isIotEnabled,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(2),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Automatic activation is executed by the ESP32 controller using '
              'the schedule and Max surface temperature saved here. Keep the '
              'controller powered and online; the app stores settings and '
              'sends reminders but does not switch the relay itself.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.35,
                color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.75),
              ),
            ),
            const SizedBox(height: 24),

            // Action buttons
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                _buildActionButton(
                  'Cancel',
                  textColor,
                  () => Navigator.pop(context),
                ),
                const SizedBox(width: 8),
                _buildActionButton('Save', textColor, _savePreferences),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // --- Helper Methods ---

  Widget _buildSectionHeader(String title, Color? color) {
    return Text(
      title,
      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: color),
    );
  }

  Widget _buildDivider(bool isDark) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      child: Divider(
        color: isDark ? Colors.white24 : Colors.grey[400],
        thickness: 0.5,
      ),
    );
  }

  Widget _buildActionButton(
    String label,
    Color? color,
    VoidCallback onPressed,
  ) {
    return TextButton(
      onPressed: onPressed,
      child: Text(
        label,
        style: TextStyle(color: color, fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget _buildSwitchRow({
    required BuildContext context,
    required Color dotColor,
    required String label,
    required bool value,
    required bool isEnabled,
    required ValueChanged<bool> onChanged,
  }) {
    final textColor = Theme.of(context).textTheme.bodyLarge?.color;
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: isEnabled ? dotColor : Colors.grey,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(label, style: TextStyle(fontSize: 14, color: textColor)),
        ),
        Switch(
          value: value,
          onChanged: isEnabled ? onChanged : null,
          activeThumbColor: Colors.white,
          activeTrackColor: Colors.green[600],
        ),
      ],
    );
  }

  Widget _buildInputRow({
    required BuildContext context,
    required Color dotColor,
    required String label,
    required TextEditingController controller,
    required bool enabled,
    String? hintText,
    bool readOnly = false,
    VoidCallback? onTap,
    List<TextInputFormatter>? inputFormatters,
    TextInputType? keyboardType,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: enabled ? dotColor : Colors.grey,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 3,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14,
              color: enabled
                  ? theme.textTheme.bodyLarge?.color
                  : theme.disabledColor,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 2,
          child: Opacity(
            opacity: enabled ? 1.0 : 0.5,
            child: Container(
              height: 32,
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.1)
                    : Colors.grey[300],
                borderRadius: BorderRadius.circular(6),
                boxShadow: isDark
                    ? []
                    : [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.1),
                          blurRadius: 2,
                          offset: const Offset(0, 1),
                        ),
                      ],
              ),
              child: TextField(
                controller: controller,
                enabled: enabled,
                readOnly: readOnly,
                onTap: onTap,
                inputFormatters: inputFormatters,
                style: TextStyle(
                  color: theme.textTheme.bodyLarge?.color,
                  fontSize: 13,
                ),
                decoration: InputDecoration(
                  hintText: hintText,
                  hintStyle: TextStyle(color: theme.hintColor, fontSize: 11),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 12,
                  ),
                ),
                keyboardType: keyboardType ??
                    (label.contains("schedule")
                        ? TextInputType.text
                        : const TextInputType.numberWithOptions(decimal: true)),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
