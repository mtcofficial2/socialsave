import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/core/platform/plat.dart';
import 'package:social_save/core/utils/open_link.dart';

/// Buttons for the hosted/on-device download refusal. Released clients only
/// show the server text; this new client can open Settings or the APK.
class OnDeviceDownloadActions extends StatelessWidget {
  const OnDeviceDownloadActions({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    if (!ErrorMessages.isOnDeviceDownloadRefusal(message)) {
      return const SizedBox.shrink();
    }
    final unsupported = message == ErrorMessages.onDeviceDownloadsUnsupported;
    final showSettings = !unsupported &&
        (message == ErrorMessages.onDeviceDownloadsOff ||
            message.contains('Download on this phone') ||
            Plat.isAndroid);
    final showApk = !unsupported &&
        (message.contains(ErrorMessages.latestAndroidApkUrl) ||
            message.contains('install the latest APK') ||
            message.contains('update Social Save'));
    if (!showSettings && !showApk) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          if (showSettings)
            TextButton(
              key: const ValueKey('open-on-device-settings'),
              onPressed: () => GoRouter.maybeOf(context)?.go('/settings'),
              child: const Text('Open Settings'),
            ),
          if (showApk)
            TextButton(
              key: const ValueKey('download-latest-apk'),
              onPressed: () => openWebLink(ErrorMessages.latestAndroidApkUrl),
              child: const Text('Download latest APK'),
            ),
        ],
      ),
    );
  }
}
