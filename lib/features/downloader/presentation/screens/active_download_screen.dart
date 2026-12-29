import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:social_save/core/config/build_flags.dart';
import 'package:social_save/core/engine/phone_engine.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/shared/widgets/page_layout.dart';
import 'package:social_save/core/di/providers.dart';
import 'package:social_save/core/theme/app_colors.dart';
import 'package:social_save/features/downloader/presentation/providers/download_manager.dart';
import 'package:social_save/features/downloads/presentation/providers/downloads_controller.dart';
import 'package:social_save/features/player/open_player.dart';
import 'package:social_save/shared/models/download_status.dart';
import 'package:social_save/shared/models/download_task.dart';
import 'package:social_save/shared/widgets/brand_header.dart';
import 'package:social_save/shared/widgets/glass.dart';
import 'package:social_save/core/utils/formatters.dart';
import 'package:social_save/shared/widgets/platform_logo.dart';
import 'package:social_save/shared/widgets/video_thumbnail.dart';
import 'package:social_save/core/theme/app_tokens.dart';
import 'package:social_save/shared/widgets/on_device_download_actions.dart';

class ActiveDownloadScreen extends ConsumerWidget {
  const ActiveDownloadScreen({super.key, required this.taskId});

  final String taskId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final task = ref.watch(
      downloadManagerProvider.select((state) => state.byId(taskId)),
    );
    if (task == null) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              const BrandHeader(showBack: true, title: 'Downloading'),
              const Expanded(child: Center(child: Text('This download is no longer active.'))),
            ],
          ),
        ),
      );
    }

    final formatters = ref.watch(formattersProvider);
    final manager = ref.read(downloadManagerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final queued = ref.watch(
      downloadManagerProvider.select(
        (state) => state.active.where((item) => item.id != task.id).toList(),
      ),
    );
    final known = task.progressOrNull;
    final pct = known == null ? null : (known * 100).round();

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: pagePadding(context),
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(Icons.keyboard_arrow_down_rounded),
                ),
                Expanded(
                  child: Text(
                    'Downloading',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.3,
                        ),
                  ),
                ),
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            GlassCard(
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  Container(
                    height: 4,
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          AppColors.secondaryContainer,
                          AppColors.primary,
                          AppColors.secondary,
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    child: Column(
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 80,
                              height: 80,
                              child: Stack(
                                children: [
                                  VideoThumbnail(
                                    url: task.thumbnailUrl,
                                    height: 80,
                                    borderRadius: 12,
                                  ),
                                  Positioned(
                                    left: 6,
                                    bottom: 6,
                                    child: PlatformLogo(platform: task.platform, size: 18),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: AppSpacing.md),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 6,
                                    children: [
                                      _pill(context, task.format.displayQuality),
                                      _pill(context, task.format.format.toUpperCase()),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    task.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (task.author != null)
                                    Text(
                                      '@${task.author}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        Row(
                          children: [
                            Text(
                              pct == null ? '…' : '$pct%',
                              style: TextStyle(
                                fontSize: 34,
                                fontWeight: FontWeight.w800,
                                color: scheme.primary,
                                letterSpacing: -1,
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: Text(
                                '${formatters.bytes(task.receivedBytes)} / ${formatters.bytes(task.totalBytes)}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(99),
                          // Glides between updates instead of stepping.
                          child: known == null
                              ? LinearProgressIndicator(
                                  minHeight: 10,
                                  backgroundColor: scheme.surfaceContainerHigh,
                                  color: scheme.primary,
                                )
                              : TweenAnimationBuilder<double>(
                                  tween: Tween<double>(end: known),
                                  duration: const Duration(milliseconds: 450),
                                  curve: Curves.easeOut,
                                  builder: (context, value, _) => LinearProgressIndicator(
                                    value: value,
                                    minHeight: 10,
                                    backgroundColor: scheme.surfaceContainerHigh,
                                    color: scheme.primary,
                                  ),
                                ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            _speedLine(task, formatters),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        // 1.0.37: a finished save shows Share / Play only; the
                        // greyed-out Pause and Cancel stayed on screen before.
                        if (task.status != DownloadStatus.completed) ...[
                        const SizedBox(height: AppSpacing.lg),
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 52,
                                child: FilledButton.tonalIcon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: scheme.surfaceContainer,
                                    foregroundColor: scheme.primary,
                                  ),
                                  onPressed: task.status.canPause
                                      ? () => manager.pause(task.id)
                                      : task.status.canResume
                                          ? () => manager.resume(task.id)
                                          : null,
                                  icon: Icon(
                                    task.status.canResume
                                        ? Icons.play_arrow_rounded
                                        : Icons.pause_rounded,
                                  ),
                                  label: Text(task.status.canResume ? 'Resume' : 'Pause'),
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.md),
                            Expanded(
                              child: SizedBox(
                                height: 52,
                                child: FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: scheme.errorContainer,
                                    foregroundColor: scheme.onErrorContainer,
                                  ),
                                  onPressed: task.status.canCancel
                                      ? () {
                                          manager.cancel(task.id);
                                          Navigator.maybePop(context);
                                        }
                                      : null,
                                  icon: const Icon(Icons.close_rounded),
                                  label: const Text('Cancel'),
                                ),
                              ),
                            ),
                          ],
                        ),
                        ],
                        if (task.status == DownloadStatus.failed &&
                            task.errorMessage != null) ...[
                          const SizedBox(height: AppSpacing.md),
                          _FailureCard(
                            message: task.errorMessage!,
                            onRetry: () => manager.retry(task.id),
                            onTryServer: null,
                          ),
                        ],
                        if (task.status == DownloadStatus.completed) ...[
                          const SizedBox(height: AppSpacing.md),
                          _CompletedRow(task: task),
                          if (kIsWeb && (task.errorMessage ?? '').isNotEmpty) ...[
                            const SizedBox(height: AppSpacing.sm),
                            Text(
                              task.errorMessage!,
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (queued.isNotEmpty) ...[
              const SizedBox(height: 20),
              Row(
                children: [
                  const Text(
                    'Next in Queue',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  CircleAvatar(
                    radius: 10,
                    backgroundColor: scheme.surfaceContainer,
                    child: Text('${queued.length}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              ...queued.map(
                (item) => GlassCard(
                  child: ListTile(
                    leading: SizedBox(
                      width: 56,
                      height: 56,
                      child: VideoThumbnail(
                        url: item.thumbnailUrl,
                        height: 56,
                        borderRadius: 12,
                      ),
                    ),
                    title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      '${item.format.displayQuality} • ${formatters.bytes(item.totalBytes)}',
                    ),
                    trailing: const Icon(Icons.drag_handle),
                    onTap: () => context.push('/progress/${item.id}'),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _pill(BuildContext context, String label) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: AppRadii.pillAll,
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: scheme.primary,
        ),
      ),
    );
  }
}

String _speedLine(DownloadTask task, Formatters formatters) {
  final preparing = task.status == DownloadStatus.queued ||
      (task.status == DownloadStatus.running &&
          task.receivedBytes == 0 &&
          task.bytesPerSecond <= 0);
  if (task.status == DownloadStatus.completed) {
    return kIsWeb ? 'Saved to your browser\'s Downloads' : 'Saved';
  }
  if (task.status == DownloadStatus.running && task.phase == 'merging') {
    return 'Merging video and sound…';
  }
  if (task.phase == 'askTiktok') {
    return 'Make this one work on TikTok?';
  }
  if (task.phase == 'shareable') {
    return 'Making a file TikTok can open…';
  }
  if (task.status == DownloadStatus.running && task.phase == 'saving') {
    return 'Saving the file…';
  }
  final onPhone = task.jobId?.startsWith(PhoneEngine.jobPrefix) ?? false;
  if (onPhone && (preparing || (task.status == DownloadStatus.running && task.bytesPerSecond <= 0))) {
    return 'Downloading on this phone (no server)';
  }
  if (preparing) {
    // 1.0.37: Android said "Preparing on your computer" while the server
    // prepared the video.
    if (kIsWeb) return 'Preparing the video';
    if (kLocalEngine) return 'Preparing on this PC';
    return 'Preparing on the SocialSave server';
  }
  if (kLocalEngine && task.status == DownloadStatus.running && task.bytesPerSecond <= 0) {
    return 'Downloading and merging on this PC';
  }
  if (task.status == DownloadStatus.paused) return 'Paused';
  if (task.status == DownloadStatus.waitingWifi) return 'Waiting for Wi-Fi';
  if (task.status == DownloadStatus.waitingPower) {
    final reason = task.errorMessage;
    if (reason != null && reason.isNotEmpty) return reason;
    return 'Waiting for the phone';
  }
  if (task.bytesPerSecond <= 0) return 'Starting the save…';
  return '${formatters.speed(task.bytesPerSecond)} · about ${formatters.eta(task.eta)} left';
}

String _failureTitle(String message) {
  final lower = message.toLowerCase();
  if (lower.contains('asleep') || lower.contains('same wi-fi')) {
    return 'Computer is not reachable';
  }
  if (lower.contains('no longer available') || lower.contains('removed')) {
    return 'This video was removed';
  }
  // 1.0.44: not every refusal is "private" (YouTube's bot check said that).
  if (lower.contains('bot check') || lower.contains('not a bot')) {
    return 'YouTube wants a bot check';
  }
  if (lower.contains('members only') || lower.contains('members-only')) {
    return 'Members-only video';
  }
  if (lower.contains('age-restricted')) return 'Age-restricted video';
  if (lower.contains('not available in your country')) {
    return 'Not available in your country';
  }
  if (lower.contains('not allow')) return 'Download not allowed';
  if (lower.contains('private') || lower.contains('login')) {
    return 'This video is private';
  }
  if (lower.contains('offline')) return 'No connection';
  if (lower.contains('too long') || lower.contains('timed out')) {
    return 'This took too long';
  }
  if (lower.contains('not enough storage') ||
      lower.contains('no space left') ||
      lower.contains('not enough space')) {
    return 'Not enough space';
  }
  return 'Could not save this video';
}

class _FailureCard extends StatelessWidget {
  const _FailureCard({required this.message, required this.onRetry, this.onTryServer});

  final String message;
  final VoidCallback onRetry;

  /// On-phone engine failed: run this save on the server instead (explicit).
  final VoidCallback? onTryServer;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _failureTitle(message),
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: scheme.onErrorContainer,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            ErrorMessages.isOnDeviceDownloadRefusal(message)
                ? ErrorMessages.displayOnDeviceRefusal(PhoneEngine.display(message))
                : PhoneEngine.display(message),
            style: TextStyle(
              fontSize: 13,
              height: 1.35,
              color: scheme.onErrorContainer,
            ),
          ),
          OnDeviceDownloadActions(message: message),
          const SizedBox(height: 10),
          if (PhoneEngine.isBotCheck(message)) ...[
            SizedBox(
              width: double.infinity,
              height: 44,
              child: FilledButton.icon(
                key: const ValueKey('youtube-sign-in'),
                onPressed: PhoneEngine.signInYouTube,
                icon: const Icon(Icons.login_rounded),
                label: const Text('Sign in to YouTube'),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          SizedBox(
            width: double.infinity,
            height: 44,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry'),
            ),
          ),
          if (onTryServer != null && !PhoneEngine.isBotCheck(message)) ...[
            const SizedBox(height: AppSpacing.sm),
            SizedBox(
              width: double.infinity,
              height: 44,
              child: OutlinedButton.icon(
                key: const ValueKey('try-with-server'),
                style: OutlinedButton.styleFrom(foregroundColor: scheme.onErrorContainer),
                onPressed: onTryServer,
                icon: const Icon(Icons.cloud_outlined),
                label: const Text('Try with server'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CompletedRow extends ConsumerWidget {
  const _CompletedRow({required this.task});

  final DownloadTask task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.read(downloadsControllerProvider.notifier);
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () async {
              final records = await ref.read(downloadsRepositoryProvider).getAll();
              final record = records.where((item) => item.id == task.id).firstOrNull;
              if (record != null) await history.share(record);
            },
            icon: const Icon(Icons.ios_share),
            label: const Text('Share'),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: FilledButton.icon(
            onPressed: () async {
              final records = await ref.read(downloadsRepositoryProvider).getAll();
              final record = records.where((item) => item.id == task.id).firstOrNull;
              if (record != null && context.mounted) {
                await openInAppPlayer(context, record);
              }
            },
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text('Play'),
          ),
        ),
      ],
    );
  }
}
