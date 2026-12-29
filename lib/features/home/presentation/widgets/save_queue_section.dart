import 'package:flutter/material.dart';
import 'package:social_save/shared/widgets/glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:social_save/features/home/presentation/providers/home_controller.dart';
import 'package:social_save/features/home/presentation/providers/save_queue.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/core/theme/app_tokens.dart';
import 'package:social_save/shared/widgets/on_device_download_actions.dart';

class SaveQueueSection extends ConsumerWidget {
  const SaveQueueSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(saveQueueProvider);
    final url = ref.watch(homeControllerProvider.select((state) => state.url));
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          onPressed: url.trim().isEmpty
              ? null
              : () {
                  final n = ref.read(saveQueueProvider.notifier).addBrought(url);
                  if (n == 0) ref.read(saveQueueProvider.notifier).add(url);
                },
          icon: const Icon(Icons.playlist_add_rounded),
          label: const Text('Add to queue'),
        ),
        if (items.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          Text(
            'Queue',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.sm),
          ...items.map((item) {
            final label = switch (item.phase) {
              SavePhase.waiting => 'Waiting',
              SavePhase.saving => 'Saving',
              SavePhase.done => 'Done',
              SavePhase.failed => 'Failed',
            };
            final detail = item.detail ?? item.url;
            final refusal = item.phase == SavePhase.failed &&
                ErrorMessages.isOnDeviceDownloadRefusal(detail);
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GlassCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListTile(
                      title: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        refusal ? ErrorMessages.displayOnDeviceRefusal(detail) : detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Text(
                        label,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: item.phase == SavePhase.failed
                              ? scheme.error
                              : scheme.primary,
                        ),
                      ),
                    ),
                    if (refusal)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: OnDeviceDownloadActions(message: detail),
                      ),
                  ],
                ),
              ),
            );
          }),
        ],
      ],
    );
  }
}
