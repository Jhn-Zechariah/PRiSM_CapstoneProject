import 'package:material_ui/material_ui.dart';
import 'package:prism_app/core/theme/app_theme.dart';

/// Plain-language feedback shared by every sprinkler control location.
abstract final class SprinklerMessages {
  static const commandFailed =
      "Couldn't send the command. Check your internet connection and try again.";
  static const starting =
      'Activating the sprinkler. Waiting for the device to confirm.';
  static const stopping =
      'Stopping the sprinkler. Waiting for the device to confirm.';
  static const notResponding =
      "The sprinkler didn't respond. Check that the device is powered on and connected, then try again.";
  static const guidanceFailed =
      "Sprinkler guidance couldn't be loaded.";
}

Future<void> _showSprinklerNotice(
  BuildContext context, {
  required String title,
  required String message,
  required IconData icon,
  String buttonLabel = 'OK',
}) async {
  final c = context.prism;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          Icon(icon, color: c.toneFg(StatusTone.danger), size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: c.textPrimary,
              ),
            ),
          ),
        ],
      ),
      content: Text(
        message,
        style: TextStyle(fontSize: 14.5, height: 1.4, color: c.textSecondary),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext),
          style: FilledButton.styleFrom(minimumSize: const Size(88, 44)),
          child: Text(buttonLabel),
        ),
      ],
    ),
  );
}

Future<void> showSprinklerSensorOfflineDialog(BuildContext context) {
  return _showSprinklerNotice(
    context,
    title: 'Sensor Not Connected',
    message:
        "The sensor isn't connected, so the sprinkler can't be turned on safely. Check that the device is powered on and connected to Wi-Fi, then try again.",
    icon: Icons.sensors_off,
    buttonLabel: 'Got It',
  );
}

Future<void> showSprinklerWaterDialog(
  BuildContext context, {
  required String message,
}) {
  final lowWater = message.toLowerCase().contains('low');
  return _showSprinklerNotice(
    context,
    title: lowWater ? 'Water Level Too Low' : 'Water Level Unavailable',
    message: message,
    icon: Icons.water_drop_outlined,
  );
}

/// Confirms only turning the sprinkler on.
///
/// Turning it off never needs a dialog, so a request with [turnOn] false is
/// accepted immediately.
Future<bool> confirmManualSprinklerChange(
  BuildContext context, {
  required bool turnOn,
  Duration? dryingElapsed,
}) async {
  if (!turnOn) return true;

  final c = context.prism;
  final drying = dryingElapsed != null;
  final String title;
  final String message;
  final String actionLabel;
  final String cancelLabel;

  if (drying) {
    final elapsed = dryingElapsed.isNegative
        ? Duration.zero
        : dryingElapsed;
    final minutes = elapsed.inMinutes;
    final timeAgo = switch (minutes) {
      0 => 'less than a minute ago',
      1 => 'about 1 minute ago',
      _ => 'about $minutes minutes ago',
    };
    title = 'Start Sprinkler Again?';
    message =
        'The sprinkler stopped $timeAgo. The pigs may still be wet — waiting helps them cool down properly and avoids using too much water.';
    actionLabel = 'Start Anyway';
    cancelLabel = 'Wait';
  } else {
    title = 'Activate Sprinkler?';
    message =
        'Water will spray from the sprinkler onto the pigs. This uses water from your tank.';
    actionLabel = 'Yes, Activate';
    cancelLabel = 'Cancel';
  }

  return await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          final scheme = Theme.of(dialogContext).colorScheme;
          return AlertDialog(
            backgroundColor: c.surface,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: Text(
              title,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: c.textPrimary,
              ),
            ),
            content: Text(
              message,
              style: TextStyle(
                fontSize: 14.5,
                height: 1.4,
                color: c.textSecondary,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                style: TextButton.styleFrom(
                  foregroundColor: scheme.primary,
                  minimumSize: const Size(88, 44),
                ),
                child: Text(cancelLabel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(88, 44),
                ),
                child: Text(actionLabel),
              ),
            ],
          );
        },
      ) ??
      false;
}

/// Shared flow for the sprinkler button on all three control screens.
///
/// Stopping is sent immediately. Activating checks the sensor and water level
/// before the confirmation dialog, then re-checks them inside the screen's
/// toggle method in case conditions changed after the dialog opened.
Future<void> handleManualSprinklerAction(
  BuildContext context, {
  required bool isOn,
  required bool sensorOnline,
  required Future<void> Function(bool turnOn) onToggle,
  Duration? dryingElapsed,
  String? Function()? activationError,
  bool Function()? isStillCurrent,
}) async {
  if (isOn) {
    await onToggle(false);
    return;
  }

  if (!sensorOnline) {
    await showSprinklerSensorOfflineDialog(context);
    return;
  }

  final error = activationError?.call();
  if (error != null) {
    await showSprinklerWaterDialog(context, message: error);
    return;
  }

  final confirmed = await confirmManualSprinklerChange(
    context,
    turnOn: true,
    dryingElapsed: dryingElapsed,
  );
  if (!context.mounted || !confirmed) return;
  if (isStillCurrent != null && !isStillCurrent()) return;
  await onToggle(true);
}
