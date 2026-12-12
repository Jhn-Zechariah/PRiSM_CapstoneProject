import 'package:material_ui/material_ui.dart';

Future<bool> confirmManualSprinklerChange(
  BuildContext context, {
  required bool turnOn,
  Duration? dryingElapsed,
}) async {
  final drying = turnOn && dryingElapsed != null;
  final action = switch ((turnOn, drying)) {
    (false, _) => 'Deactivate',
    (true, false) => 'Activate',
    (true, true) => 'Start anyway',
  };
  final String message;
  if (drying) {
    final minutes = dryingElapsed.inMinutes;
    final timeAgo = switch (minutes) {
      0 => 'less than a minute ago',
      1 => 'about 1 minute ago',
      _ => 'about $minutes minutes ago',
    };
    message = 'The sprinkler stopped $timeAgo. The pigs may still be wet.';
  } else {
    message = turnOn
        ? 'Are you sure you want to turn the sprinkler on?'
        : 'Are you sure you want to turn the sprinkler off?';
  }

  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            turnOn
                ? (drying ? 'Start Sprinkler Again?' : 'Activate Sprinkler?')
                : 'Deactivate Sprinkler?',
          ),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: turnOn ? Colors.green : const Color(0xFFD32F2F),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: Text(action, style: const TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ) ??
      false;
}
