import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/services/account_cache_policy.dart';
import '../../../../core/widgets/snackbar.dart';
import '../../../auth/presentation/cubits/profile_cubit.dart';
import '../../../../core/services/notification_feedback.dart';

class NotificationControlsDialog extends StatefulWidget {
  final bool canAccessSensors;

  const NotificationControlsDialog({super.key, this.canAccessSensors = false});

  @override
  State<NotificationControlsDialog> createState() =>
      _NotificationControlsDialogState();
}

class _NotificationControlsDialogState
    extends State<NotificationControlsDialog> {
  bool isNotifEnabled = true;
  bool isHighTempAlert = true;
  bool isHighHumidityAlert = true;
  bool isHighAirTempAlert = true;
  bool isLowStockAlert = true;
  bool isVaxSchedAlert = true;
  bool isMedExpAlert = true;
  bool isSoundOn = true;
  bool isVibrateOn = true;
  bool _isLoading = true;
  bool _isSaving = false;
  bool _showingLocalPreferences = false;
  final String? _accountUid = FirebaseAuth.instance.currentUser?.uid;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    Map<dynamic, dynamic>? accountPreferences;
    var loadedFromAccount = false;
    final uid = _accountUid;

    if (uid != null && mounted && FirebaseAuth.instance.currentUser?.uid == uid) {
      try {
        final snapshot = await FirebaseFirestore.instance
            .collection('admins')
            .doc(uid)
            .getForAccount(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 10));
        if (!snapshot.metadata.hasPendingWrites) {
          final data = snapshot.data()?['notificationPreferences'];
          accountPreferences = data is Map ? data : null;
          loadedFromAccount = true;
        }
      } catch (error) {
        debugPrint('Could not load account notification preferences: $error');
      }
    }

    if (!mounted || FirebaseAuth.instance.currentUser?.uid != uid) return;
    bool preference(String key) {
      if (!loadedFromAccount) return prefs.getBool(key) ?? true;
      final value = accountPreferences?[key];
      return value is bool ? value : true;
    }

    setState(() {
      isNotifEnabled = preference('isNotifEnabled');
      isHighTempAlert = preference('isHighTempAlert');
      isHighHumidityAlert = preference('isHighHumidityAlert');
      isHighAirTempAlert = preference('isHighAirTempAlert');
      isLowStockAlert = preference('isLowStockAlert');
      isVaxSchedAlert = preference('isVaxSchedAlert');
      isMedExpAlert = preference('isMedExpAlert');
      isSoundOn = preference('isSoundOn');
      isVibrateOn = preference('isVibrateOn');
      _showingLocalPreferences = !loadedFromAccount;
      _isLoading = false;
    });
  }

  Future<void> _savePreferences() async {
    final uid = _accountUid;
    if (_isSaving || uid == null || FirebaseAuth.instance.currentUser?.uid != uid) return;

    final preferences = {
      'isNotifEnabled': isNotifEnabled,
      if (widget.canAccessSensors) ...{
        'isHighTempAlert': isHighTempAlert,
        'isHighHumidityAlert': isHighHumidityAlert,
        'isHighAirTempAlert': isHighAirTempAlert,
      },
      'isLowStockAlert': isLowStockAlert,
      'isVaxSchedAlert': isVaxSchedAlert,
      'isMedExpAlert': isMedExpAlert,
      'isSoundOn': isSoundOn,
      'isVibrateOn': isVibrateOn,
    };
    final profileCubit = context.read<ProfileCubit>();
    setState(() => _isSaving = true);

    var accountSaved = false;
    try {
      await profileCubit
          .syncNotificationPreferences(uid, preferences)
          .timeout(const Duration(seconds: 10));
      accountSaved = true;
      if (!mounted || FirebaseAuth.instance.currentUser?.uid != uid) return;

      final prefs = await SharedPreferences.getInstance();
      for (final entry in preferences.entries) {
        if (!mounted || FirebaseAuth.instance.currentUser?.uid != uid) return;
        if (!await prefs.setBool(entry.key, entry.value)) {
          throw StateError('This phone could not save notification preferences.');
        }
      }
      if (!mounted || FirebaseAuth.instance.currentUser?.uid != uid) return;

      CustomSnackbar.show(
        context: context,
        message: 'Notification preferences saved and synced!',
      );
      Navigator.pop(context);
    } catch (error) {
      debugPrint('Could not save notification preferences: $error');
      if (!mounted || FirebaseAuth.instance.currentUser?.uid != uid) return;
      CustomSnackbar.show(
        context: context,
        message: accountSaved
            ? 'Saved to your account, but this phone could not apply the settings.'
            : 'Could not confirm the save. Check your connection and try again.',
        isError: true,
      );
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
      return const Center(child: CircularProgressIndicator());
    }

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
                'Notification Preferences',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: Colors.orange[800],
                ),
              ),
            ),
            const SizedBox(height: 24),

            if (_showingLocalPreferences) ...[
              const Text('Showing settings saved on this phone.'),
              const SizedBox(height: 8),
            ],
            _buildSectionHeader('Notification', textColor),
            const SizedBox(height: 8),
            _buildSwitchRow(
              context: context,
              dotColor: Colors.blue[900]!,
              label: 'Enable Notifications',
              isEnabled: true,
              value: isNotifEnabled,
              onChanged: (val) {
                setState(() {
                  isNotifEnabled = val;
                  if (!val) {
                    if (widget.canAccessSensors) {
                      isHighTempAlert = false;
                      isHighHumidityAlert = false;
                      isHighAirTempAlert = false;
                    }
                    isLowStockAlert = false;
                    isVaxSchedAlert = false;
                    isMedExpAlert = false;
                    isSoundOn = false;
                    isVibrateOn = false;
                  }
                });
              },
            ),
            _buildDivider(isDark),

            _buildSectionHeader('Alert types', textColor),
            const SizedBox(height: 8),

            _buildSwitchRow(
              context: context,
              dotColor: Colors.blue[900]!,
              label: 'High pig surface temperature alert',
              value: widget.canAccessSensors && isHighTempAlert,
              onChanged: (val) => setState(() => isHighTempAlert = val),
              isEnabled: isNotifEnabled && widget.canAccessSensors,
            ),
            const SizedBox(height: 11),
            _buildSwitchRow(
              context: context,
              dotColor: Colors.red[600]!,
              label: 'High air humidity alert',
              value: widget.canAccessSensors && isHighHumidityAlert,
              onChanged: (val) => setState(() => isHighHumidityAlert = val),
              isEnabled: isNotifEnabled && widget.canAccessSensors,
            ),
            const SizedBox(height: 11),
            _buildSwitchRow(
              context: context,
              dotColor: Colors.orange[800]!,
              label: 'High air temperature alert',
              value: widget.canAccessSensors && isHighAirTempAlert,
              onChanged: (val) => setState(() => isHighAirTempAlert = val),
              isEnabled: isNotifEnabled && widget.canAccessSensors,
            ),
            const SizedBox(height: 11),
            _buildSwitchRow(
              context: context,
              dotColor: Colors.orange[800]!,
              label: 'Low stock alert',
              value: isLowStockAlert,
              onChanged: (val) => setState(() => isLowStockAlert = val),
              isEnabled: isNotifEnabled,
            ),
            const SizedBox(height: 11),
            _buildSwitchRow(
              context: context,
              dotColor: Colors.blue[900]!,
              label: 'Vaccination Schedule',
              value: isVaxSchedAlert,
              onChanged: (val) => setState(() => isVaxSchedAlert = val),
              isEnabled: isNotifEnabled,
            ),
            const SizedBox(height: 11),
            _buildSwitchRow(
              context: context,
              dotColor: Colors.red[600]!,
              label: 'Medicine Expiration',
              value: isMedExpAlert,
              onChanged: (val) => setState(() => isMedExpAlert = val),
              isEnabled: isNotifEnabled,
            ),
            _buildDivider(isDark),

            _buildSectionHeader('Settings', textColor),
            const SizedBox(height: 8),

            _buildSwitchRowSettings(
              context: context,
              logoIcon: const Icon(Icons.volume_up, size: 20),
              label: 'Sound',
              value: isSoundOn,
              onChanged: (val) {
                setState(
                  () => isSoundOn = val,
                ); // vibrate stays as the user set it
                if (val) NotificationFeedback.playSound(); // test sound
              },
              isEnabled: isNotifEnabled,
            ),
            const SizedBox(height: 8),

            _buildSwitchRowSettings(
              context: context,
              logoIcon: const Icon(Icons.vibration, size: 20),
              label: 'Vibration',
              value: isVibrateOn,
              onChanged: (val) {
                setState(() {
                  isVibrateOn = val;
                  if (val) isSoundOn = false; // vibrate ON -> sound OFF
                });
                if (val) NotificationFeedback.vibrate(); // test vibration
              },
              isEnabled: isNotifEnabled,
            ),

            const SizedBox(height: 24),

            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                _buildActionButton(
                  'Cancel',
                  textColor,
                  () => Navigator.pop(context),
                ),
                const SizedBox(width: 8),
                _buildActionButton(
                  _isSaving ? 'Saving…' : 'Save',
                  textColor,
                  _savePreferences,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  //helpers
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
      onPressed: _isSaving ? null : onPressed,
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
          onChanged: isEnabled && !_isSaving ? onChanged : null,
          activeThumbColor: Colors.white,
          activeTrackColor: Colors.green[600],
        ),
      ],
    );
  }

  Widget _buildSwitchRowSettings({
    required BuildContext context,
    required Icon logoIcon,
    required String label,
    required bool value,
    required bool isEnabled,
    required ValueChanged<bool> onChanged,
  }) {
    final theme = Theme.of(context);

    return Row(
      children: [
        logoIcon,
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14,
              color: theme.textTheme.bodyLarge?.color,
            ),
          ),
        ),
        Switch(
          value: value,
          onChanged: isEnabled && !_isSaving ? onChanged : null,
          activeThumbColor: Colors.white,
          activeTrackColor: Colors.green[600],
        ),
      ],
    );
  }
}
