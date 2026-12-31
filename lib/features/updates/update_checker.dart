import 'dart:async';
import 'windows_update.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:social_save/core/constants/app_constants.dart';
import 'package:social_save/core/di/providers.dart';
import 'package:social_save/core/network/connectivity_service.dart';
import 'package:social_save/core/platform/plat.dart';
import 'package:social_save/features/chat/chat_prefs.dart';
import 'package:social_save/features/updates/release_version.dart';
import 'package:social_save/features/updates/update_controller.dart';

/// Asks GitHub when the app opens, when it comes back, and about once a minute
/// while it stays open. A force stop is not required for the prompt to show.
class UpdateChecker extends ConsumerStatefulWidget {
  const UpdateChecker({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<UpdateChecker> createState() => _UpdateCheckerState();
}

class _UpdateCheckerState extends ConsumerState<UpdateChecker>
    with WidgetsBindingObserver {
  Timer? _timer;
  String? _later;
  String? _autoFor;
  var _showing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(updateLookEvery, (_) {
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      unawaited(_check());
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _check(force: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_check(force: true));
  }

  Future<void> _check({bool force = false}) async {
    if (!mounted || _showing) return;
    if (Plat.isWindows) {
      await ref.read(windowsUpdateProvider.notifier).check();
      if (!mounted) return;
      final state = ref.read(windowsUpdateProvider);
      if (state.phase == WindowsPhase.ready && _later != state.release?.version) {
        _later = state.release?.version;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text('SocialSave ${state.release!.version} is verified. Open Home to update and restart.'),
        ));
      }
      return;
    }
    await ref.read(updateControllerProvider.notifier).check(force: force);
    final update = ref.read(updateControllerProvider).update;
    if (update == null || !mounted || _showing) return;
    await ChatPrefs.ensure();
    if (!mounted || _showing) return;
    if (ChatPrefs.wifiUpdate && Plat.isAndroid) {
      final access = await ref.read(connectivityServiceProvider).current();
      if (!mounted || _showing) return;
      if (access == NetworkAccess.wifi) {
        if (_autoFor == update.version) return;
        _autoFor = update.version;
        await ref.read(updateControllerProvider.notifier).downloadAndInstall();
        final after = ref.read(updateControllerProvider);
        if (after.message != null && after.message!.startsWith('Could not')) {
          _autoFor = null;
        }
        return;
      }
    }
    if (_later == update.version) return;
    _showing = true;
    final current = AppConstants.appVersion;
    var later = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Update available'),
          content: Text(
            'SocialSave ${update.version} is the latest. You have $current. Download it, then install it on this phone.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Later'),
            ),
            FilledButton(
              onPressed: () {
                later = false;
                Navigator.pop(dialogContext);
                ref.read(updateControllerProvider.notifier).downloadAndInstall();
              },
              child: const Text('Download'),
            ),
          ],
        ),
      );
    } finally {
      _showing = false;
      if (later) _later = update.version;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
