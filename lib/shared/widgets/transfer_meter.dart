import 'package:flutter/material.dart';
import 'package:social_save/core/utils/formatters.dart';
import 'package:social_save/shared/models/download_status.dart';
import 'package:social_save/shared/models/download_task.dart';

/// The bar and its label consume the same immutable reading, without tweening.
class TransferMeter extends StatelessWidget {
  const TransferMeter({super.key, required this.task, this.detailed = false, this.ring = false});
  final DownloadTask task;
  final bool detailed, ring;

  @override
  Widget build(BuildContext context) {
    const fmt = Formatters();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final running = task.status == DownloadStatus.running;
    final saved = task.status == DownloadStatus.completed;
    final value = task.progressOrNull;
    final percent = task.percent;
    final converting = task.phase == 'shareable' || task.phase == 'askTiktok';
    final bytes = task.receivedBytes;
    final total = task.totalBytes;
    final eta = task.eta;
    final accent = saved
        ? colors.tertiary
        : running
        ? colors.primary
        : colors.onSurfaceVariant;
    final metrics = <String>[
      if (!converting && (bytes > 0 || total != null))
        if (total != null && total > 0 && bytes <= total && !saved)
          '${fmt.bytes(bytes)} of ${fmt.bytes(total)}'
        else
          fmt.bytes(bytes),
      if (running && !converting && task.bytesPerSecond > 0) fmt.speed(task.bytesPerSecond),
      if (running && !converting && eta != null && eta.inSeconds > 0) '${fmt.eta(eta)} left',
    ];
    return LayoutBuilder(
      builder: (context, box) {
        if (ring) {
          final diameter = box.maxWidth.clamp(0.0, 108.0).toDouble();
          return Column(
            children: [
              SizedBox.square(
                dimension: diameter,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      child: CircularProgressIndicator(
                        value: value ?? (running && !MediaQuery.disableAnimationsOf(context) ? null : 0.0),
                        semanticsLabel: task.stageLabel,
                        semanticsValue: percent == null ? 'Progress unavailable' : '$percent%',
                        color: accent,
                        strokeWidth: 7,
                        strokeCap: StrokeCap.round,
                        backgroundColor: colors.surfaceContainerHighest,
                      ),
                    ),
                    if (saved)
                      Icon(Icons.check_rounded, size: 40, color: accent)
                    else if (percent != null)
                      Padding(
                        padding: const EdgeInsets.all(10),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '$percent%',
                            style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(task.stageLabel, textAlign: TextAlign.center, style: theme.textTheme.titleSmall),
              for (final m in metrics) Text(m, textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
            ],
          );
        }
        final tiny = box.maxWidth < 260;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(task.stageLabel, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                if (percent != null)
                  Text(
                    '$percent%',
                    style: TextStyle(
                      fontSize: detailed && !tiny ? 32 : 18,
                      height: 1.2,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -.5,
                      color: accent,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: LinearProgressIndicator(
                value: value ?? (running && !MediaQuery.disableAnimationsOf(context) ? null : 0.0),
                minHeight: detailed ? 10 : 7,
                color: accent,
                backgroundColor: colors.surfaceContainerHighest,
                semanticsLabel: task.stageLabel,
                semanticsValue: percent == null ? 'Progress unavailable' : '$percent%',
              ),
            ),
            if (metrics.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 16,
                runSpacing: 6,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  for (final m in metrics)
                    Text(
                      m,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Keeps full-size controls usable on narrow windows and with large fonts.
class AdaptiveActions extends StatelessWidget {
  const AdaptiveActions({super.key, required this.first, required this.second});
  final Widget first, second;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (box.maxWidth < MediaQuery.textScalerOf(context).scale(14) * 300 / 14) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [first, const SizedBox(height: 8), second],
        );
      }
      return Row(
        children: [
          Expanded(child: first),
          const SizedBox(width: 12),
          Expanded(child: second),
        ],
      );
    },
  );
}
