import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:social_save/core/constants/app_constants.dart';
import 'package:social_save/features/downloader/presentation/providers/download_manager.dart';
import 'package:social_save/features/library/desktop_tray.dart';
import 'package:social_save/features/library/transfer_meter.dart';
import 'package:social_save/shared/widgets/glass.dart';
import 'windows_release.dart';

enum WindowsPhase {
  idle,
  downloading,
  verifying,
  ready,
  failed,
  paused,
  starting,
}

class WindowsUpdateState {
  const WindowsUpdateState(
    this.phase, {
    this.release,
    this.bytes = 0,
    this.detail = '',
  });
  final WindowsPhase phase;
  final WindowsRelease? release;
  final int bytes;
  final String detail;
}

final windowsUpdateProvider =
    NotifierProvider<WindowsUpdater, WindowsUpdateState>(WindowsUpdater.new);

class WindowsUpdater extends Notifier<WindowsUpdateState> {
  CancelToken? _active;
  DateTime? _last;
  File? _installer;
  String? _pausedVersion;

  @override
  WindowsUpdateState build() {
    ref.onDispose(() => _active?.cancel());
    return const WindowsUpdateState(WindowsPhase.idle);
  }

  Future<void> check({bool retry = false}) async {
    if (_active != null || state.phase == WindowsPhase.starting) return;
    final now = DateTime.now();
    if (!retry &&
        _last != null &&
        now.difference(_last!) < const Duration(minutes: 10)) {
      return;
    }
    final token = _active = CancelToken();
    _last = now;
    if (retry) _pausedVersion = null;
    WindowsRelease? release;
    try {
      release = await checkWindowsRelease(AppConstants.appVersion);
      if (token.isCancelled) return;
      if (release == null) {
        _installer = null;
        state = const WindowsUpdateState(WindowsPhase.idle);
        return;
      }
      final item = release;
      if (_pausedVersion == item.version ||
          (state.phase == WindowsPhase.ready &&
              state.release?.digest == item.digest)) {
        return;
      }
      _installer = null;
      final meter = TransferMeter();
      state = WindowsUpdateState(WindowsPhase.downloading, release: item);
      final file = await fetchWindowsRelease(
        item,
        token,
        (bytes) {
          if (token.isCancelled || !meter.update(bytes, item.size)) return;
          state = WindowsUpdateState(
            WindowsPhase.downloading,
            release: item,
            bytes: bytes,
            detail: meter.label,
          );
        },
        () {
          if (!token.isCancelled) {
            state = WindowsUpdateState(WindowsPhase.verifying, release: item);
          }
        },
      );
      if (token.isCancelled) return;
      _installer = file;
      state = WindowsUpdateState(WindowsPhase.ready, release: item);
    } catch (error) {
      if (token.isCancelled) return;
      if (release == null && error is! FormatException && !retry) return;
      _pausedVersion = release?.version;
      state = WindowsUpdateState(
        WindowsPhase.failed,
        release: release,
        detail: error is FormatException
            ? 'Verification failed. Nothing was installed.'
            : 'Could not download the update. Check your connection and free space.',
      );
    } finally {
      _active = null;
    }
  }

  void cancel() {
    if (state.phase != WindowsPhase.downloading) return;
    _pausedVersion = state.release?.version;
    _active?.cancel();
    state = WindowsUpdateState(WindowsPhase.paused, release: state.release);
  }

  Future<void> restart() async {
    final release = state.release;
    final file = _installer;
    if (release == null ||
        file == null ||
        state.phase != WindowsPhase.ready ||
        _active != null) {
      return;
    }
    state = WindowsUpdateState(WindowsPhase.starting, release: release);
    try {
      await release.install(file, (path, args) async {
        if (ref.read(downloadManagerProvider).active.isNotEmpty) {
          throw StateError('Downloads in progress');
        }
        await Process.start(
          path,
          args,
          mode: ProcessStartMode.detached,
          workingDirectory: file.parent.path,
        );
      }, DesktopTray.instance.quit);
    } on StateError {
      state = WindowsUpdateState(
        WindowsPhase.ready,
        release: release,
        detail: 'Finish or pause your downloads first.',
      );
    } catch (error) {
      _pausedVersion = release.version;
      state = WindowsUpdateState(
        WindowsPhase.failed,
        release: release,
        detail: error is FormatException
            ? 'Installer changed. Download it again.'
            : 'Could not start the installer. Please try again.',
      );
    }
  }
}

class WindowsUpdateCard extends ConsumerWidget {
  const WindowsUpdateCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(windowsUpdateProvider);
    final phase = state.phase;
    if (phase == WindowsPhase.idle) return const SizedBox.shrink();
    final updater = ref.read(windowsUpdateProvider.notifier);
    final item = state.release;
    final fraction = item == null ? 0.0 : state.bytes / item.size;
    final downloading = phase == WindowsPhase.downloading;
    final ready = phase == WindowsPhase.ready;
    final title = item == null
        ? 'Windows update'
        : 'SocialSave ${item.version}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GlassCard(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              if (downloading) ...[
                Text('Downloading update · ${(fraction * 100).floor()}%'),
                const SizedBox(height: 8),
                LinearProgressIndicator(value: fraction),
              ],
              if (phase == WindowsPhase.verifying ||
                  phase == WindowsPhase.starting) ...[
                Text(
                  phase == WindowsPhase.starting
                      ? 'Checking installer and restarting…'
                      : 'Verifying SHA-256…',
                ),
                const SizedBox(height: 8),
                const LinearProgressIndicator(),
              ],
              if (phase == WindowsPhase.paused)
                const Text('Update download cancelled.'),
              if (ready)
                const Text(
                  'Verified. Save your work and finish transfers before restarting. Setup will install SocialSave and reopen it.',
                ),
              if (state.detail.isNotEmpty) Text(state.detail),
              const SizedBox(height: 8),
              if (downloading)
                TextButton(
                  onPressed: updater.cancel,
                  child: const Text('Cancel'),
                ),
              if (phase == WindowsPhase.failed || phase == WindowsPhase.paused)
                FilledButton(
                  onPressed: () => updater.check(retry: true),
                  child: const Text('Retry download'),
                ),
              if (ready)
                FilledButton.icon(
                  onPressed: updater.restart,
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('Update and Restart'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
