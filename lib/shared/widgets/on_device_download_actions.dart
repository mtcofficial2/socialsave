import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/core/platform/plat.dart';
import 'package:social_save/core/utils/open_link.dart';
import 'package:social_save/shared/routing/app_router.dart';

/// Asks Settings to open Advanced and land on the on-device download switch.
class OnDeviceSettingsFocus {
  OnDeviceSettingsFocus._();

  static final ValueNotifier<int> ticks = ValueNotifier<int>(0);
  static bool _pending = false;

  static void request() {
    _pending = true;
    ticks.value++;
  }

  static bool take() {
    final pending = _pending;
    _pending = false;
    return pending;
  }
}

enum OnDeviceRefusalAction { none, settings, download }

/// One action for a hosted/on-device download refusal.
OnDeviceRefusalAction onDeviceRefusalAction(String message) {
  if (!ErrorMessages.isOnDeviceDownloadRefusal(message)) {
    return OnDeviceRefusalAction.none;
  }
  if (message == ErrorMessages.onDeviceDownloadsUnsupported) {
    return OnDeviceRefusalAction.none;
  }
  final wantsApk = message.contains(ErrorMessages.latestAndroidApkUrl) ||
      message.contains('install the latest APK') ||
      message.contains('cannot download videos on the phone') ||
      message.contains('update Social Save');
  final wantsSettings = message == ErrorMessages.onDeviceDownloadsOff ||
      message.contains('Download on this phone');
  // This Android build has the switch, so send the person there even when
  // the server text also names the APK for older clients.
  if (Plat.isAndroid && (wantsSettings || message == ErrorMessages.onDeviceDownloadsOnly)) {
    return OnDeviceRefusalAction.settings;
  }
  if (wantsApk || message == ErrorMessages.onDeviceDownloadsOnly) {
    return OnDeviceRefusalAction.download;
  }
  if (wantsSettings) return OnDeviceRefusalAction.settings;
  return OnDeviceRefusalAction.none;
}

void openOnDeviceSettings(BuildContext context) {
  OnDeviceSettingsFocus.request();
  final router = GoRouter.maybeOf(context);
  if (router != null) {
    router.go('/settings?focus=on-device');
    return;
  }
  appRouter.go('/settings?focus=on-device');
}

/// Prominent button for the hosted/on-device download refusal.
class OnDeviceDownloadActions extends StatelessWidget {
  const OnDeviceDownloadActions({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final action = onDeviceRefusalAction(message);
    if (action == OnDeviceRefusalAction.none) return const SizedBox.shrink();
    final settings = action == OnDeviceRefusalAction.settings;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: SizedBox(
        width: double.infinity,
        height: 44,
        child: FilledButton.icon(
          key: ValueKey(settings ? 'open-on-device-settings' : 'download-latest-apk'),
          onPressed: settings
              ? () => openOnDeviceSettings(context)
              : () => openWebLink(ErrorMessages.latestAndroidReleasePage),
          icon: Icon(settings ? Icons.settings_rounded : Icons.download_rounded),
          label: Text(settings ? 'Turn on Download on this phone' : 'Download the app'),
        ),
      ),
    );
  }
}
