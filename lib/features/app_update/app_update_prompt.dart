import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app_update_service.dart';

class AppUpdatePrompt extends StatefulWidget {
  const AppUpdatePrompt({
    super.key,
    required this.navigatorKey,
    required this.startupReady,
    required this.child,
    this.updates,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final Future<void> startupReady;
  final Widget child;
  final AppUpdateService? updates;

  @override
  State<AppUpdatePrompt> createState() => _AppUpdatePromptState();
}

class _AppUpdatePromptState extends State<AppUpdatePrompt>
    with WidgetsBindingObserver {
  late final _updates = widget.updates ?? AppUpdateService();
  bool _checking = false;
  int? _dismissedBuild;

  @override
  void initState() {
    super.initState();
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        !_updates.isConfigured) {
      return;
    }

    unawaited(_startAfterSplash());
  }

  Future<void> _startAfterSplash() async {
    await widget.startupReady;
    if (!mounted) return;
    WidgetsBinding.instance.addObserver(this);
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      await _check();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_check());
  }

  Future<void> _check() async {
    if (_checking) return;
    _checking = true;
    try {
      final release = await _updates.checkForUpdate();
      if (!mounted || release == null || release.versionCode == _dismissedBuild) {
        return;
      }
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }

      final navigationContext =
          widget.navigatorKey.currentState?.overlay?.context;
      if (navigationContext == null || !navigationContext.mounted) return;

      final handedOff = await showDialog<bool>(
        context: navigationContext,
        barrierDismissible: false,
        builder: (_) => _UpdateDialog(release: release, updates: _updates),
      );
      if (handedOff != true) _dismissedBuild = release.versionCode;
    } catch (error) {
      debugPrint('PRiSM update check failed (${error.runtimeType}).');
    } finally {
      _checking = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.release, required this.updates});

  final AppUpdateRelease release;
  final AppUpdateService updates;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  static const _installer = MethodChannel('com.codeVibers.prism_app/update');

  bool _working = false;
  double? _progress;
  String? _fileName;
  String? _error;

  Future<void> _download() async {
    if (_working) return;
    setState(() {
      _working = true;
      _progress = null;
      _error = null;
    });

    try {
      final name = await widget.updates.download(
        widget.release,
        onProgress: (progress) {
          if (mounted) setState(() => _progress = progress);
        },
      );
      if (!mounted) return;
      _fileName = name;
      await _install(name);
    } on AppUpdateDownloadException catch (error) {
      debugPrint('PRiSM update download failed: ${error.message}');
      if (mounted) setState(() => _error = error.message);
    } on TimeoutException {
      const message = 'The update download timed out. Try again on a stable connection.';
      debugPrint('PRiSM update download timed out.');
      if (mounted) setState(() => _error = message);
    } catch (error) {
      debugPrint('PRiSM update download failed (${error.runtimeType}).');
      if (mounted) {
        setState(() {
          _error = 'The update could not be downloaded or verified. Try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _install(String fileName) async {
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await _installer.invokeMethod<void>('installUpdate', {
        'fileName': fileName,
        'versionCode': widget.release.versionCode,
      });
      if (mounted) Navigator.of(context).pop(true);
    } on MissingPluginException {
      if (mounted) {
        setState(() {
          _error = 'The Android installer is unavailable in this build.';
        });
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          switch (error.code) {
            case 'INSTALL_PERMISSION_REQUIRED':
              _error = 'Allow installs from PRiSM in Android Settings, then '
                  'return here and tap Retry installation.';
            case 'INVALID_UPDATE':
              _fileName = null;
              _error = 'The APK is missing or does not match this update. '
                  'Download it again.';
            default:
              _error = 'Could not open the Android installer. Try again.';
          }
        });
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final fileName = _fileName;
    final downloading = _working && fileName == null;
    final progress = _progress;
    final notes = widget.release.notes.trim();

    return PopScope(
      canPop: !_working,
      child: AlertDialog(
        title: Text(
          downloading
              ? 'Downloading update'
              : fileName == null
              ? 'Update available'
              : 'Update ready',
        ),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (downloading) ...[
              LinearProgressIndicator(value: progress),
              const SizedBox(height: 12),
              Text(
                progress == null
                    ? 'Downloading PRiSM…'
                    : '${(progress * 100).round()}%',
              ),
            ] else if (fileName == null) ...[
              Text('Version ${widget.release.versionName}'),
              if (notes.isNotEmpty) ...[const SizedBox(height: 8), Text(notes)],
            ] else if (_working)
              const Text('Opening Android installer…'),
            if (_error case final message?) ...[
              const SizedBox(height: 12),
              Text(
                message,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
        actions: [
          if (!_working) ...[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Later'),
            ),
            FilledButton(
              onPressed: fileName == null ? _download : () => _install(fileName),
              child: Text(
                fileName != null
                    ? 'Retry installation'
                    : _error == null
                    ? 'Download and update'
                    : 'Retry download',
              ),
            ),
          ],
        ],
      ),
    );
  }
}
