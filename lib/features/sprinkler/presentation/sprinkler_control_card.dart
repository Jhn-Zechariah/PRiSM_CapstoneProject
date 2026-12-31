import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:prism_app/core/theme/app_theme.dart';
import 'package:prism_app/core/widgets/prism_ui.dart';

import 'sprinkler_confirmation.dart';
import 'sprinkler_controller.dart';
import 'sprinkler_formatting.dart';

/// User-facing sprinkler state derived from fresh hardware telemetry.
///
/// [desiredOn] is only the requested/queued state; [hardwareOn] must come from
/// fresh device telemetry. A missing reading is never treated as OFF.
enum SprinklerControlState { off, starting, running, stopping, notResponding }

SprinklerControlState resolveSprinklerControlState({
  required bool desiredOn,
  required bool? hardwareOn,
}) {
  if (hardwareOn == null) return SprinklerControlState.notResponding;
  if (hardwareOn == desiredOn) {
    return hardwareOn
        ? SprinklerControlState.running
        : SprinklerControlState.off;
  }
  return desiredOn
      ? SprinklerControlState.starting
      : SprinklerControlState.stopping;
}

class _SprinklerPresentation {
  const _SprinklerPresentation({
    required this.state,
    required this.label,
    required this.tone,
    required this.detail,
    required this.buttonOn,
  });

  final SprinklerControlState state;
  final String label;
  final StatusTone tone;
  final String detail;
  final bool buttonOn;
}

_SprinklerPresentation _resolveSprinklerPresentation({
  required bool desiredOn,
  required bool? hardwareOn,
  required DateTime? startedAt,
}) {
  final state = resolveSprinklerControlState(
    desiredOn: desiredOn,
    hardwareOn: hardwareOn,
  );
  final (label, tone) = switch (state) {
    SprinklerControlState.off => ('Off', StatusTone.neutral),
    SprinklerControlState.starting => ('Starting', StatusTone.info),
    SprinklerControlState.running => ('Running', StatusTone.success),
    SprinklerControlState.stopping => ('Stopping', StatusTone.warning),
    SprinklerControlState.notResponding => (
      'Not Responding',
      StatusTone.danger,
    ),
  };

  Duration? elapsed;
  if (state == SprinklerControlState.running && startedAt != null) {
    final difference = DateTime.now().difference(startedAt);
    if (!difference.isNegative) elapsed = difference;
  }

  final detail = switch (state) {
    SprinklerControlState.off => 'Sprinkler is off.',
    SprinklerControlState.starting =>
      'Command sent. Waiting for the device to confirm.',
    SprinklerControlState.running =>
      elapsed == null
          ? 'Sprinkler is running.'
          : 'Running · ${formatSprinklerDuration(elapsed)}',
    SprinklerControlState.stopping =>
      'Command sent. Waiting for the device to stop.',
    SprinklerControlState.notResponding => SprinklerMessages.notResponding,
  };

  // The button follows the confirmed hardware state where it is available,
  // so it never offers "Activate" while the sprinkler is still running (for
  // example after a STOP command that the device has not applied yet).
  final buttonOn = switch (state) {
    SprinklerControlState.off => false,
    SprinklerControlState.starting ||
    SprinklerControlState.running ||
    SprinklerControlState.stopping => true,
    SprinklerControlState.notResponding => desiredOn,
  };

  return _SprinklerPresentation(
    state: state,
    label: label,
    tone: tone,
    detail: detail,
    buttonOn: buttonOn,
  );
}

/// Full sprinkler control card.
///
/// Dashboard embeds [SprinklerInlineControl] inside its live reading card.
/// Temperature and Humidity Monitoring place this card below the readings so
/// the sprinkler has its own labelled action area. Status is confirmed from
/// fresh ESP32 telemetry through [controller]; the notifier only supplies the
/// requested state (for example STARTING or STOPPING while waiting for the
/// device to apply a command).
class SprinklerControlCard extends StatefulWidget {
  const SprinklerControlCard({
    super.key,
    required this.controller,
    required this.desiredState,
    required this.onPressed,
    this.loading = false,
    this.activatedAt,
  });

  final SprinklerController? controller;
  final ValueListenable<bool> desiredState;
  final VoidCallback onPressed;
  final bool loading;

  /// Local start time fallback used only when telemetry/logs lack a start time.
  final DateTime? activatedAt;

  @override
  State<SprinklerControlCard> createState() => _SprinklerControlCardState();
}

class _SprinklerControlCardState extends State<SprinklerControlCard> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: widget.desiredState,
      builder: (context, desiredOn, _) {
        final controller = widget.controller;
        if (controller == null) {
          return _buildCard(context, desiredOn, null);
        }
        return ListenableBuilder(
          listenable: controller,
          builder: (context, _) => _buildCard(context, desiredOn, controller),
        );
      },
    );
  }

  Widget _buildCard(
    BuildContext context,
    bool desiredOn,
    SprinklerController? controller,
  ) {
    final c = context.prism;
    final telemetry = controller?.freshTelemetry;
    final started =
        telemetry?.startedAt?.toLocal() ??
        controller?.activeRun?.startedAt?.toLocal() ??
        widget.activatedAt;
    final presentation = _resolveSprinklerPresentation(
      desiredOn: desiredOn,
      hardwareOn: telemetry?.isRunning,
      startedAt: started,
    );
    final state = presentation.state;
    final label = presentation.label;
    final tone = presentation.tone;
    final detail = presentation.detail;
    final buttonOn = presentation.buttonOn;
    final actionLabel = widget.loading
        ? 'Sending...'
        : (buttonOn ? 'Stop Sprinkler' : 'Activate Sprinkler');
    final actionHint = widget.loading
        ? 'Sending your command'
        : (buttonOn
              ? 'Sprinkler is active. Tap to stop it.'
              : 'Asks you to confirm before activating the sprinkler');

    final fg = c.toneFg(tone);
    final bg = c.toneBg(tone);
    final detailColor = state == SprinklerControlState.notResponding
        ? fg
        : (state == SprinklerControlState.running
              ? c.textPrimary
              : c.textSecondary);
    final showNotice =
        state == SprinklerControlState.starting ||
        state == SprinklerControlState.stopping ||
        state == SprinklerControlState.notResponding;

    final actionButton = _SprinklerActionButton(
      buttonOn: buttonOn,
      loading: widget.loading,
      actionLabel: actionLabel,
      actionHint: actionHint,
      onPressed: widget.onPressed,
    );

    final detailText = Text(
      detail,
      style: PrismText.bodySmall.copyWith(
        color: detailColor,
        fontWeight: state == SprinklerControlState.running
            ? FontWeight.w600
            : FontWeight.w500,
      ),
    );

    final detailBlock = ExcludeSemantics(
      child: showNotice
          ? Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: fg.withValues(alpha: 0.22)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      state == SprinklerControlState.notResponding
                          ? Icons.error_outline_rounded
                          : Icons.info_outline_rounded,
                      size: 16,
                      color: fg,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(child: detailText),
                ],
              ),
            )
          : detailText,
    );

    final iconBadge = Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(Symbols.shower, size: 20, color: fg),
    );

    final titleAndStatus = Semantics(
      container: true,
      excludeSemantics: true,
      label: 'Sprinkler status: $label. $detail',
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          Text(
            'Sprinkler',
            style: PrismText.cardTitle.copyWith(color: c.textPrimary),
          ),
          StatusPill(label: label, tone: tone, dense: true),
        ],
      ),
    );

    return Semantics(
      container: true,
      child: PrismCard(
        padding: const EdgeInsets.all(14),
        accent: fg,
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < 560) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      iconBadge,
                      const SizedBox(width: 10),
                      Expanded(child: titleAndStatus),
                    ],
                  ),
                  const SizedBox(height: 10),
                  detailBlock,
                  const SizedBox(height: 12),
                  actionButton,
                ],
              );
            }

            return Row(
              children: [
                iconBadge,
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      titleAndStatus,
                      const SizedBox(height: 6),
                      detailBlock,
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(width: 200, child: actionButton),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Red "Activate" / green "Stop" action (or the fuller labels used by the
/// shared card) with a spinner while a command is being sent.
class _SprinklerActionButton extends StatelessWidget {
  const _SprinklerActionButton({
    required this.buttonOn,
    required this.loading,
    required this.actionLabel,
    required this.actionHint,
    required this.onPressed,
    this.compact = false,
  });

  final bool buttonOn;
  final bool loading;
  final String actionLabel;
  final String actionHint;
  final VoidCallback onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.prism;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final actionFg = isDark ? const Color(0xFF0B1A2B) : Colors.white;
    final buttonBg = buttonOn ? c.success : c.danger;
    final buttonHeight = compact ? 48.0 : 50.0;
    final spinnerSize = compact ? 16.0 : 18.0;
    final iconSize = compact ? 17.0 : 20.0;

    final button = SizedBox(
      width: double.infinity,
      height: buttonHeight,
      child: FilledButton(
        onPressed: loading ? null : onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: buttonBg,
          foregroundColor: actionFg,
          disabledBackgroundColor: c.surfaceAlt,
          disabledForegroundColor: c.textSecondary,
          elevation: 0,
          padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 16),
          minimumSize: Size(0, buttonHeight),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(compact ? 10 : 12),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.max,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (loading)
              SizedBox(
                width: spinnerSize,
                height: spinnerSize,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: c.textSecondary,
                ),
              )
            else
              Icon(
                buttonOn ? Icons.stop_circle : Icons.shower,
                size: iconSize,
                color: actionFg,
              ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                actionLabel,
                textAlign: TextAlign.center,
                maxLines: compact ? 1 : 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compact ? 14.5 : 15,
                  fontWeight: FontWeight.w700,
                  height: 1.1,
                  letterSpacing: 0.1,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Tooltip(message: actionHint, child: button);
  }
}

/// Compact sprinkler button used inside the Dashboard status card so the
/// control stays on the right side of the reading, below the date. Transient
/// notices appear directly below the button instead of covering readings.
class SprinklerInlineControl extends StatefulWidget {
  const SprinklerInlineControl({
    super.key,
    required this.controller,
    required this.desiredState,
    required this.onPressed,
    this.loading = false,
    this.activatedAt,
    this.maxWidth = 128,
  });

  final SprinklerController? controller;
  final ValueListenable<bool> desiredState;
  final VoidCallback onPressed;
  final bool loading;
  final DateTime? activatedAt;
  final double maxWidth;

  @override
  State<SprinklerInlineControl> createState() => _SprinklerInlineControlState();
}

class _SprinklerInlineControlState extends State<SprinklerInlineControl> {
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: widget.desiredState,
      builder: (context, desiredOn, _) {
        final controller = widget.controller;
        if (controller == null) {
          return _buildControl(context, desiredOn, null);
        }
        return ListenableBuilder(
          listenable: controller,
          builder: (context, _) =>
              _buildControl(context, desiredOn, controller),
        );
      },
    );
  }

  Widget _buildControl(
    BuildContext context,
    bool desiredOn,
    SprinklerController? controller,
  ) {
    final c = context.prism;
    final telemetry = controller?.freshTelemetry;
    final started =
        telemetry?.startedAt?.toLocal() ??
        controller?.activeRun?.startedAt?.toLocal() ??
        widget.activatedAt;
    final presentation = _resolveSprinklerPresentation(
      desiredOn: desiredOn,
      hardwareOn: telemetry?.isRunning,
      startedAt: started,
    );
    final state = presentation.state;
    final buttonOn = presentation.buttonOn;
    final actionLabel = widget.loading
        ? 'Sending...'
        : (buttonOn ? 'Stop' : 'Activate');
    final actionHint = widget.loading
        ? 'Sending your command'
        : (buttonOn
              ? 'Sprinkler is active. Tap to stop it.'
              : 'Asks you to confirm before activating the sprinkler');
    final fg = c.toneFg(presentation.tone);
    final bg = c.toneBg(presentation.tone);
    final showNotice =
        state == SprinklerControlState.starting ||
        state == SprinklerControlState.stopping ||
        state == SprinklerControlState.notResponding;
    final notice = switch (state) {
      SprinklerControlState.starting => 'Starting…',
      SprinklerControlState.stopping => 'Stopping…',
      SprinklerControlState.notResponding => 'Sprinkler not responding',
      _ => '',
    };

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: widget.maxWidth),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SprinklerActionButton(
            buttonOn: buttonOn,
            loading: widget.loading,
            actionLabel: actionLabel,
            actionHint: actionHint,
            onPressed: widget.onPressed,
            compact: true,
          ),
          if (showNotice) ...[
            const SizedBox(height: 6),
            Tooltip(
              message: presentation.detail,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: fg.withValues(alpha: 0.22)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      state == SprinklerControlState.notResponding
                          ? Icons.error_outline_rounded
                          : Icons.info_outline_rounded,
                      size: 13,
                      color: fg,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        notice,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          height: 1.2,
                          color: fg,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
