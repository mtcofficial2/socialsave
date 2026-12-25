import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:social_save/core/config/build_flags.dart';
import 'package:social_save/core/engine/phone_engine.dart';
import 'package:social_save/core/utils/file_utils.dart';
import 'package:social_save/core/engine/local_engine.dart';
import 'package:social_save/core/constants/app_constants.dart';
import 'package:social_save/core/diagnostics/plain_log.dart';
import 'package:social_save/core/platform/media_events.dart';
import 'package:social_save/core/platform/plat.dart';
import 'package:social_save/core/platform/phone_body.dart';
import 'package:social_save/core/platform/phone_power.dart';
import 'package:social_save/core/di/providers.dart';
import 'package:social_save/features/downloader/data/repositories/routing_media_repository.dart';
import 'package:social_save/core/storage/download_path_service.dart';
import 'package:social_save/core/storage/media_store_service.dart';
import 'package:social_save/core/errors/error_mapper.dart';
import 'package:social_save/features/chat/chat_api.dart';
import 'package:social_save/features/downloads/domain/entities/download_record.dart';
import 'package:social_save/features/library/library_catalog.dart';
import 'package:social_save/shared/models/social_platform.dart';
import 'package:social_save/features/downloads/presentation/providers/downloads_controller.dart';
import 'package:social_save/features/settings/presentation/providers/settings_controller.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/core/errors/exceptions.dart';
import 'package:social_save/core/network/connectivity_service.dart';
import 'package:social_save/features/settings/domain/entities/app_settings.dart';
import 'package:social_save/shared/models/download_status.dart';
import 'package:social_save/shared/models/download_task.dart';
import 'package:social_save/shared/models/download_ticket.dart';
import 'package:social_save/shared/models/media_format.dart';
import 'package:social_save/shared/models/media_info.dart';
import 'package:social_save/web/web_saver.dart';
import 'package:social_save/core/config/hosted_api.dart';
import 'package:uuid/uuid.dart';
import 'package:social_save/core/diagnostics/quiet_log.dart';

final downloadManagerProvider =
    NotifierProvider<DownloadManager, DownloadManagerState>(DownloadManager.new);

/// The app UI registers this. The round bubble answers first when it is showing.
typedef InAppTiktokAsk = Future<bool> Function(String title);

InAppTiktokAsk? inAppTiktokAsk;

/// Asked when Download is tapped for a video: true = TikTok-ready, false = just download.
Future<bool?> Function(String title)? inAppTiktokChoice;

/// Opens the live prep progress on screen; returns its close call (null: no screen).
void Function()? Function()? inAppPrepProgress;

/// Tasks the user asked to make TikTok-ready (capped pick plus prep).
final Set<String> _tiktokTasks = <String>{};

class DownloadManagerState {
  const DownloadManagerState({this.tasks = const {}});

  final Map<String, DownloadTask> tasks;

  List<DownloadTask> get active {
    final items = tasks.values.where((task) => task.status.isActive).toList();
    items.sort((a, b) {
      final aDate = a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bDate = b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bDate.compareTo(aDate);
    });
    return items;
  }

  DownloadTask? get current {
    for (final task in tasks.values) {
      if (task.status == DownloadStatus.running) {
        return task;
      }
    }
    return active.isEmpty ? null : active.first;
  }

  DownloadTask? byId(String id) => tasks[id];

  DownloadManagerState copyWithTask(DownloadTask task) {
    return DownloadManagerState(tasks: {...tasks, task.id: task});
  }
}

class DownloadManager extends Notifier<DownloadManagerState> {
  final Map<String, CancelToken> _tokens = {};
  final Map<String, _SpeedTracker> _speeds = {};
  final Map<String, StreamSubscription<NetworkAccess>> _wifiWaits = {};
  final Set<String> _powerHolds = {};
  StreamSubscription<PhoneSnapshot>? _phoneSub;
  final ErrorMapper _errorMapper = const ErrorMapper();
  final Uuid _uuid = const Uuid();
  var _restored = false;
  var _alive = true;
  DateTime? _lastSignal;

  @override
  DownloadManagerState build() {
    LocalEngine.busyCheck = () => stateOrNull?.active.isNotEmpty ?? false;
    MediaEvents.on('downloadAction', (args) async {
      if (args is! Map) return;
      final action = '${args['action']}';
      final id = '${args['id']}';
      if (action == 'pause') await pause(id);
      if (action == 'cancel') await cancel(id);
      if (action == 'resume') await resume(id);
    });
    if (!kIsWeb) PhoneBody.ensure();
    _phoneSub = PhoneBody.snapshots.stream.listen((_) {
      unawaited(_applyPower());
    });
    ref.onDispose(() {
      _alive = false;
      MediaEvents.off('downloadAction');
      unawaited(_phoneSub?.cancel());
      for (final sub in _wifiWaits.values) {
        unawaited(sub.cancel());
      }
      unawaited(_stopSignal());
    });
    Future<void>(() async {
      if (!_alive) return;
      await _restore();
      if (!_alive) return;
      await _applyPower();
    });
    return const DownloadManagerState();
  }

  Future<DownloadTask> enqueue({
    required MediaInfo media,
    required MediaFormat format,
    bool start = true,
    bool askExport = true,
    bool preferBubble = false,
  }) async {
    final settings = ref.read(settingsControllerProvider);
    await _assertNetwork(settings);
    final saved = await _savedCopy(media.sourceUrl, format.quality, format.format);
    if (saved != null) {
      throw AppException(
        code: AppErrorCode.unknown,
        message: ErrorMessages.alreadySaved,
        cause: saved,
      );
    }

    // The browser asks no storage permission; it saves to its Downloads.
    final allowed = kIsWeb ||
        await ref
            .read(permissionServiceProvider)
            .ensureDownloadPermissions(settings.downloadLocation);
    if (!allowed) {
      throw const AppException(
        code: AppErrorCode.permissionDenied,
        message: ErrorMessages.permissionDenied,
      );
    }

    if (!media.canDownload) {
      throw AppException(
        code: AppErrorCode.downloadNotPermitted,
        message: media.downloadRestrictedReason ??
            ErrorMessages.downloadNotPermitted,
      );
    }

    // A bubble download asks on the bubble. The in-app dialog is behind
    // whatever app the person is using, and waiting on it leaves the
    // bubble spinning before the download has started.
    // Unpack the on-phone engine while the question is on screen, so a
    // TikTok-ready yes does not wait for Python. The switch stays off.
    if (askExport && Plat.isAndroid && _videoFormat(format.id)) {
      unawaited(PhoneEngine.warmForTikTok());
    }
    final tiktok = askExport &&
        Plat.isAndroid &&
        _videoFormat(format.id) &&
        await (preferBubble ? _askTiktok(media.title) : _chooseTiktok(media.title));
    final ticket = await ref.read(mediaRepositoryProvider).requestDownload(
          url: media.sourceUrl,
          formatId: tiktok ? '${format.id}+tt' : format.id,
        );

    final id = _uuid.v4();
    if (tiktok) _tiktokTasks.add(id);
    var task = DownloadTask.fromMedia(
      id: id,
      media: media,
      format: format,
      downloadUrl: ticket.downloadUrl,
      totalBytes: ticket.filesize ?? format.filesize,
      jobId: ticket.jobId,
      directUrl: ticket.directUrl,
      requestHeaders: ticket.requestHeaders,
    );

    if (kIsWeb) {
      // No file to prepare: the browser saves it when the download finishes.
      state = state.copyWithTask(task);
      if (start) {
        unawaited(this.start(id));
      } else {
        await _persist();
      }
      unawaited(_noteQueued(media.sourceUrl));
      return state.byId(id) ?? task;
    }

    File target;
    try {
      target = await ref.read(downloadPathServiceProvider).createTargetFile(
            title: media.title,
            format: format.format,
            quality: format.quality,
            location: settings.downloadLocation,
          );
    } catch (_) {
      target = await ref.read(downloadPathServiceProvider).createTargetFile(
            title: media.title,
            format: format.format,
            quality: format.quality,
            location: DownloadLocation.appStorage,
          );
    }
    task = task.copyWith(localPath: target.path);
    state = state.copyWithTask(task);

    if (start && settings.autoStartDownloads) {
      final power = _powerReason(settings);
      if (await _wifiBlocked(settings)) {
        await _parkForWifi(task);
      } else if (power != null) {
        await _holdForPower(task, power);
      } else {
        unawaited(this.start(id));
      }
    } else {
      await _persist();
    }
    unawaited(_noteQueued(media.sourceUrl));
    unawaited(ChatApi().reportInstall(download: true));
    return state.byId(id) ?? task;
  }

  /// A queued download is no longer "watch later", and the other device's
  /// title for the same post is replaced by this device's file.
  Future<void> _noteQueued(String url) async {
    try {
      await ref.read(libraryCatalogProvider.notifier).removeLater(url);
    } catch (e) { logQuiet('download_manager', e); }
    try {
      final records = await ref.read(downloadsRepositoryProvider).getAll();
      for (final record in records) {
        if (record.id.startsWith('sync:') && record.sourceUrl == url) {
          await ref.read(downloadsRepositoryProvider).delete(record.id);
        }
      }
      ref.invalidate(downloadsControllerProvider);
    } catch (e) { logQuiet('download_manager', e); }
  }

  Future<void> start(String id) async {
    final existing = state.byId(id);
    if (existing == null) {
      return;
    }
    final settings = ref.read(settingsControllerProvider);
    await _assertNetwork(settings);
    if (await _wifiBlocked(settings)) {
      await _parkForWifi(existing);
      return;
    }
    final power = _powerReason(settings);
    if (power != null) {
      await _holdForPower(existing, power);
      return;
    }
    _powerHolds.remove(id);
    await _wifiWaits.remove(id)?.cancel();
    if (kIsWeb) {
      await _startWeb(id, existing);
      return;
    }

    final token = CancelToken();
    _tokens[id] = token;
    _speeds[id] = _SpeedTracker();

    var task = existing.copyWith(
      status: DownloadStatus.running,
      clearError: true,
    );
    state = state.copyWithTask(task);
    PlainLog.note('Started saving "${existing.title}".');

    final downloader = ref.read(fileDownloaderProvider);
    try {
      if (task.downloadUrl.isEmpty &&
          (task.jobId ?? '').isEmpty &&
          (task.directUrl ?? '').isEmpty) {
        // A retry of an on-phone save (or "Try with server"): prepare again.
        final fresh = await ref.read(mediaRepositoryProvider).requestDownload(
              url: task.sourceUrl,
              formatId: _fid(task),
            );
        task = task.copyWith(
          jobId: fresh.jobId ?? '',
          downloadUrl: fresh.isReady ? fresh.downloadUrl : '',
          directUrl: fresh.directUrl,
          totalBytes: fresh.filesize ?? task.totalBytes,
        );
        state = state.copyWithTask(task);
      }
      if (task.downloadUrl.isEmpty && (task.jobId ?? '').isNotEmpty) {
        final waited = await _waitLettingPhoneFallBack(task);
        final ready = waited.ticket;
        final latest = state.byId(task.id) ?? task;
        // A phone-engine file is already on the device, so the bar finishes
        // that copy. A server fallback is a normal download and starts again.
        final engineDone = waited.fellBack ? null : latest.prepareFraction;
        final localPrepare = !waited.fellBack &&
            (kLocalEngine || ((latest.jobId ?? '').startsWith(PhoneEngine.jobPrefix)));
        final serverPrepared = !waited.fellBack && !localPrepare && engineDone != null;
        task = latest.copyWith(
          downloadUrl: ready.downloadUrl,
          jobId: waited.fellBack ? (ready.jobId ?? '') : (ready.jobId ?? latest.jobId),
          directUrl: ready.directUrl ?? latest.directUrl,
          requestHeaders: waited.fellBack ? (ready.requestHeaders ?? latest.requestHeaders) : latest.requestHeaders,
          totalBytes: ready.filesize ?? latest.totalBytes,
          clearPhase: engineDone == null,
          phase: engineDone == null ? null : 'saving',
          prepareFraction: engineDone == null
              ? null
              : (localPrepare ? 0.99 : (serverPrepared ? (engineDone < 0.9 ? 0.9 : engineDone) : 0.99)),
          receivedBytes: engineDone == null ? (waited.fellBack ? 0 : null) : 0,
          bytesPerSecond: 0,
        );
        state = state.copyWithTask(task);
      }
      if (task.downloadUrl.isEmpty && (task.directUrl == null || task.directUrl!.isEmpty)) {
        throw const AppException(
          code: AppErrorCode.serverError,
          message: ErrorMessages.serverError,
        );
      }
      Object? lastError;
      var downloaded = false;
      for (final url in _candidateUrls(task)) {
        final attempt = CancelToken();
        unawaited(token.whenCancel.then((_) {
          if (!attempt.isCancelled) attempt.cancel();
        }));
        var gotBytes = false;
        final grace = HostedApi.matches(url)
            ? const Duration(seconds: 90)
            : const Duration(seconds: 25);
        final watchdog = Timer(grace, () {
          if (!gotBytes && !attempt.isCancelled) {
            attempt.cancel('slow-start');
          }
        });
        try {
          final startByte = await _existingBytes(task.localPath);
          await downloader.download(
            url: url,
            savePath: task.localPath!,
            cancelToken: attempt,
            startByte: startByte,
            extraHeaders: task.requestHeaders,
            knownLength: task.totalBytes,
            onProgress: (progress) {
              if (progress.received > startByte) {
                gotBytes = true;
                watchdog.cancel();
              }
              final current = state.byId(id);
              if (current == null || current.status != DownloadStatus.running) {
                return;
              }
              final tracker = _speeds[id] ?? _SpeedTracker();
              tracker.record(progress.received);
              final next = current.copyWith(
                receivedBytes: progress.received,
                totalBytes: progress.total ?? current.totalBytes,
                bytesPerSecond: tracker.bytesPerSecond,
                downloadUrl: url,
              );
              state = state.copyWithTask(next);
              unawaited(_signal(next));
            },
          );
          downloaded = true;
          break;
        } catch (error) {
          lastError = error;
          if (token.isCancelled) rethrow;
        } finally {
          watchdog.cancel();
        }
      }
      if (!downloaded) {
        if (token.isCancelled) {
          return;
        }
        throw _mapAttemptError(lastError);
      }

      final loaded = state.byId(id);
      if (loaded == null) {
        return;
      }
      // Keep a non-null task. Reassigning the promoted `loaded` value
      // makes Dart treat it as nullable again.
      DownloadTask readyTask = loaded;
      var savedPath = loaded.localPath;
      if (Plat.isAndroid && savedPath != null && _tiktokVideo(savedPath)) {
        var needs = false;
        try {
          needs = await MediaStoreService().needsTiktokWork(savedPath);
        } catch (e) { logQuiet('download_manager', e); }
        if (needs && !token.isCancelled) {
          // Only when the user chose "Yes, TikTok-ready" at Download.
          final yes = _tiktokTasks.contains(readyTask.id);
          if (token.isCancelled) return;
          if (yes) {
            final working = readyTask.copyWith(
              phase: 'shareable',
              prepareFraction: 0.92,
              bytesPerSecond: 0,
            );
            state = state.copyWithTask(working);
            await _signal(working);
            final closePrep = inAppPrepProgress?.call();
            final prepPoll = Timer.periodic(const Duration(milliseconds: 250), (_) async {
              try {
                final prep = await MediaStoreService().uploadPrepProgress();
                final fraction = (prep['fraction'] as num?)?.toDouble() ?? -1;
                final current = state.byId(id);
                if (current == null || current.status != DownloadStatus.running) return;
                if (fraction < 0) {
                  if (current.prepareFraction != null) {
                    state = state.copyWithTask(
                      current.copyWith(phase: 'shareable', clearPrepareFraction: true),
                    );
                  }
                  return;
                }
                final mapped = 0.92 + 0.07 * fraction.clamp(0.0, 1.0);
                if (mapped > (current.prepareFraction ?? 0)) {
                  final next = current.copyWith(phase: 'shareable', prepareFraction: mapped);
                  state = state.copyWithTask(next);
                  unawaited(_signal(next));
                }
              } catch (e) { logQuiet('download_manager', e); }
            });
            try {
              final ready = await MediaStoreService().makeUploadReady(savedPath);
              if (ready != null && ready.isNotEmpty) {
                savedPath = ready;
                readyTask = readyTask.copyWith(localPath: ready);
              }
            } catch (e) { logQuiet('download_manager', e); }
            prepPoll.cancel();
            closePrep?.call();
          }
        }
      }
      final finished = readyTask.copyWith(
        status: DownloadStatus.completed,
        receivedBytes: readyTask.totalBytes ?? readyTask.receivedBytes,
        bytesPerSecond: 0,
        clearPhase: true,
      );
      await ref.read(downloadsRepositoryProvider).upsert(
            DownloadRecord.fromTask(finished),
          );
      // Recent downloads and the Library list read the history; refresh it.
      ref.invalidate(downloadsControllerProvider);
      state = state.copyWithTask(finished);
      PlainLog.note('Saved "${readyTask.title}".');
      await _persist();
      await _signalActive();
      final doneSettings = ref.read(settingsControllerProvider);
      if (doneSettings.hapticAlerts) {
        unawaited(PhoneBody.vibrate(saved: true));
      }
      final candidate = savedPath;
      if (candidate != null && await File(candidate).exists()) {
        final String publishPath = candidate;
        unawaited(() async {
          try {
            final published = await MediaStoreService().publishToDownloads(
              sourcePath: publishPath,
              fileName: p.basename(publishPath),
              mimeType: switch (p.extension(publishPath).toLowerCase()) {
                '.webm' => 'video/webm',
                '.mp3' => 'audio/mpeg',
                '.m4a' => 'audio/mp4',
                _ => 'video/mp4',
              },
            );
            final tree = ref.read(settingsControllerProvider).saveTreeUri;
            if (tree != null && tree.isNotEmpty) {
              await PhoneBody.copyIntoFolder(
                treeUri: tree,
                path: publishPath,
                name: p.basename(publishPath),
              );
            }
            final kept = (published != null && published.isNotEmpty && !published.startsWith('content:'))
                ? published
                : publishPath;
            if (published == null || published.isEmpty) {
              await MediaStoreService().scanFile(publishPath);
            } else if (!published.startsWith('content:') && published != publishPath) {
              final latest = state.byId(id);
              if (latest != null) {
                final updated = latest.copyWith(localPath: published);
                state = state.copyWithTask(updated);
                await ref.read(downloadsRepositoryProvider).upsert(
                      DownloadRecord.fromTask(updated),
                    );
              }
            }
            await _fileSaved(finished, kept);
          } catch (e) { logQuiet('download_manager', e); }
        }());
      }
      final settings = ref.read(settingsControllerProvider);
      if (settings.notificationsEnabled) {
        await ref.read(notificationServiceProvider).showDownloadComplete(
              id: finished.id,
              title: finished.title,
            );
      }
    } on DioException catch (error) {
      if (token.isCancelled) {
        return;
      }
      await _fail(id, _errorMapper.fromDio(error));
    } catch (error) {
      if (token.isCancelled) {
        return;
      }
      await _fail(id, _errorMapper.fromObject(error));
    } finally {
      _tokens.remove(id);
    }
  }

  /// Web build: fetch the file in the browser, hand it to the browser's
  /// Downloads, and keep a blob URL so it can be played in this tab.
  Future<void> _startWeb(String id, DownloadTask existing) async {
    final token = CancelToken();
    _tokens[id] = token;
    _speeds[id] = _SpeedTracker();
    var task = existing.copyWith(
      status: DownloadStatus.running,
      receivedBytes: 0,
      clearError: true,
    );
    state = state.copyWithTask(task);
    try {
      if (task.downloadUrl.isEmpty) {
        final ready = await _webReadyTicket(task, () => token.isCancelled);
        if (token.isCancelled) return;
        task = task.copyWith(
          downloadUrl: ready.downloadUrl,
          jobId: ready.jobId ?? '',
          directUrl: ready.directUrl ?? task.directUrl,
          totalBytes: ready.filesize ?? task.totalBytes,
        );
        state = state.copyWithTask(task);
      }
      final urls = _candidateUrls(task).toList();
      if (urls.isEmpty) {
        throw const AppException(
          code: AppErrorCode.serverError,
          message: ErrorMessages.serverError,
        );
      }
      final result = await webFetchAndSave(
        urls: urls,
        fileName: _webFileName(task),
        storeKey: id,
        cancelled: token.whenCancel.then((_) {}),
        onProgress: (received, total) {
          final current = state.byId(id);
          if (current == null || current.status != DownloadStatus.running) return;
          final tracker = _speeds[id] ?? _SpeedTracker();
          tracker.record(received);
          state = state.copyWithTask(
            current.copyWith(
              receivedBytes: received,
              totalBytes: total ?? current.totalBytes,
              bytesPerSecond: tracker.bytesPerSecond,
            ),
          );
        },
      );
      if (token.isCancelled) return;
      final completed = state.byId(id);
      if (completed == null) return;
      final note = !result.fetched
          ? 'Your browser is downloading this video. Check its Downloads.'
          : (result.stored
              ? null
              : 'Saved to your Downloads. This browser had no room to keep a copy for the Library.');
      final finished = completed.copyWith(
        status: DownloadStatus.completed,
        localPath: result.url,
        receivedBytes: completed.totalBytes ?? completed.receivedBytes,
        bytesPerSecond: 0,
        errorMessage: note,
        clearError: note == null,
      );
      await ref.read(downloadsRepositoryProvider).upsert(
            DownloadRecord.fromTask(finished),
          );
      // Recent downloads and the Library list read the history; refresh it.
      ref.invalidate(downloadsControllerProvider);
      state = state.copyWithTask(finished);
      PlainLog.note('Saved "${completed.title}".');
      await _persist();
    } catch (error) {
      if (token.isCancelled) return;
      await _fail(
        id,
        error is AppException ? error : _errorMapper.fromObject(error),
      );
    } finally {
      _tokens.remove(id);
    }
  }

  /// Web: waits for the server's prepared file. When the job is gone or
  /// failed (or this is a retry), asks the server to prepare it again once.
  Future<DownloadTicket> _webReadyTicket(
    DownloadTask task,
    bool Function() cancelled,
  ) async {
    final jobId = task.jobId ?? '';
    Object? firstError;
    if (jobId.isNotEmpty) {
      try {
        return await _waitIfNeeded(
          DownloadTicket(
            downloadUrl: '',
            jobId: jobId,
            state: DownloadJobState.processing,
          ),
          taskId: task.id,
        );
      } catch (error) {
        firstError = error;
        // A real refusal (private, removed, too large) will not change on a
        // second try; a storage hiccup or an expired job may.
        if (error is AppException &&
            error.code != AppErrorCode.timeout &&
            !error.message.toLowerCase().contains('stored') &&
            !error.message.toLowerCase().contains('try again')) {
          rethrow;
        }
      }
    }
    if (cancelled()) {
      throw firstError ?? const AppException(code: AppErrorCode.unknown, message: 'Download cancelled.');
    }
    final fresh = await ref.read(mediaRepositoryProvider).requestDownload(
          url: task.sourceUrl,
          formatId: _fid(task),
        );
    final current = state.byId(task.id);
    if (current != null && fresh.jobId != null) {
      state = state.copyWithTask(current.copyWith(jobId: fresh.jobId));
    }
    return _waitIfNeeded(fresh, taskId: task.id);
  }

  String _webFileName(DownloadTask task) {
    var base = task.title.replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]+'), ' ').trim();
    if (base.isEmpty) base = 'SocialSave video';
    if (base.length > 80) base = base.substring(0, 80).trim();
    final ext = task.format.format.trim().toLowerCase();
    return '$base.${ext.isEmpty ? 'mp4' : ext}';
  }

  AppException _mapAttemptError(Object? error) {
    if (error is AppException) {
      if (error.code == AppErrorCode.downloadInterrupted) {
        return const AppException(
          code: AppErrorCode.timeout,
          message:
              'The download did not start in time. Check the link and try again.',
        );
      }
      return error;
    }
    if (error is DioException &&
        (CancelToken.isCancel(error) || error.type == DioExceptionType.cancel)) {
      return const AppException(
        code: AppErrorCode.timeout,
        message:
            'The download did not start in time. Check the link and try again.',
      );
    }
    return _errorMapper.fromObject(error ?? 'Download failed.');
  }

  Iterable<String> _candidateUrls(DownloadTask task) {
    final urls = <String>[];
    void add(String? value) {
      if (value == null || value.isEmpty || urls.contains(value)) return;
      urls.add(value);
    }

    if (_isUsableDirect(task.directUrl)) add(task.directUrl);
    add(task.downloadUrl);
    return urls;
  }

  bool _isUsableDirect(String? url) {
    if (url == null || url.isEmpty) return false;
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;
    if (HostedApi.matches(host) ||
        host == 'localhost' ||
        host == '127.0.0.1' ||
        host.endsWith('.localhost')) {
      return false;
    }
    return true;
  }

  Future<void> pause(String id) async {
    final task = state.byId(id);
    if (task == null || !task.status.canPause) {
      return;
    }
    _powerHolds.remove(id);
    _tokens[id]?.cancel('paused');
    final paused = task.copyWith(status: DownloadStatus.paused, bytesPerSecond: 0);
    state = state.copyWithTask(paused);
    await _persist();
    await _signal(paused);
  }

  Future<void> resume(String id) async {
    final task = state.byId(id);
    if (task == null || !task.status.canResume) {
      return;
    }
    await start(id);
  }

  Future<void> cancel(String id, {bool deletePartial = true}) async {
    final task = state.byId(id);
    if (task == null) {
      return;
    }
    await _wifiWaits.remove(id)?.cancel();
    _tokens[id]?.cancel('cancelled');
    try {
      await MediaStoreService().cancelUploadPrep();
    } catch (e) { logQuiet('download_manager', e); }
    if (deletePartial) {
      await _deletePartial(task.localPath);
    }
    state = state.copyWithTask(
      task.copyWith(
        status: DownloadStatus.cancelled,
        bytesPerSecond: 0,
        errorMessage: 'Download cancelled.',
      ),
    );
    await _persist();
    await _signalActive();
  }

  Future<void> retry(String id) async {
    final task = state.byId(id);
    if (task == null || !task.status.canRetry) {
      return;
    }
    final why = (task.errorMessage ?? '').toLowerCase();
    final ticketDead = why.contains('expired') || why.contains('403') || why.contains('404') || why.contains('not found');
    final reusable = !kIsWeb &&
        !ticketDead &&
        task.downloadUrl.isNotEmpty &&
        task.localPath != null &&
        !(task.jobId?.startsWith(PhoneEngine.jobPrefix) ?? false) &&
        !PhoneEngine.serverFor.contains(task.sourceUrl);
    if (!reusable && !kIsWeb) await _deletePartial(task.localPath);
    state = state.copyWithTask(
      task.copyWith(
        status: DownloadStatus.queued,
        receivedBytes: reusable ? null : 0,
        bytesPerSecond: 0,
        clearError: true,
        clearPhase: true,
        downloadUrl: reusable ? null : '',
        jobId: reusable ? null : '',
        directUrl: reusable ? null : '',
      ),
    );
    await start(id);
  }

  /// Waits for the ticket. A TikTok-ready save that used the phone engine
  /// while the Settings switch is off, and that engine then fails, is asked
  /// of the server once. The switch-on path still fails so "Try with server"
  /// stays an explicit choice. YouTube's bot check is not sent to the server.
  Future<({DownloadTicket ticket, bool fellBack})> _waitLettingPhoneFallBack(DownloadTask task) async {
    final first = DownloadTicket(
      downloadUrl: '',
      jobId: task.jobId,
      state: DownloadJobState.processing,
    );
    try {
      return (ticket: await _waitIfNeeded(first, taskId: task.id), fellBack: false);
    } catch (error) {
      if (!await _shouldLeavePhone(error, task)) rethrow;
      final job = task.jobId ?? '';
      if (job.startsWith(PhoneEngine.jobPrefix)) {
        unawaited(PhoneEngine.cancel(job));
        unawaited(PhoneEngine.cleanup(job));
      }
      PhoneEngine.noteFastGaveUp(task.sourceUrl);
      final current = state.byId(task.id);
      if (current != null && current.status == DownloadStatus.running) {
        final reset = current.copyWith(
          jobId: '',
          downloadUrl: '',
          phase: 'preparing',
          prepareFraction: 0.02,
          receivedBytes: 0,
          bytesPerSecond: 0,
          clearError: true,
        );
        state = state.copyWithTask(reset);
        unawaited(_signal(reset));
      }
      final hosted = await ref.read(hostedMediaRepositoryProvider).requestDownload(
            url: task.sourceUrl,
            formatId: hostedFormatId(_fid(task)),
          );
      final still = state.byId(task.id);
      if ((_tokens[task.id]?.isCancelled ?? false) ||
          still == null ||
          still.status != DownloadStatus.running) {
        throw const AppException(code: AppErrorCode.unknown, message: 'Download cancelled.');
      }
      if (hosted.isReady && hosted.downloadUrl.isNotEmpty) {
        return (ticket: hosted, fellBack: true);
      }
      if ((hosted.jobId ?? '').isEmpty) {
        throw const AppException(
          code: AppErrorCode.serverError,
          message: ErrorMessages.serverError,
        );
      }
      return (ticket: await _waitIfNeeded(hosted, taskId: task.id), fellBack: true);
    }
  }

  Future<bool> _shouldLeavePhone(Object error, DownloadTask task) async {
    if (kIsWeb) return false;
    final job = task.jobId ?? '';
    if (!job.startsWith(PhoneEngine.jobPrefix)) return false;
    if (!_tiktokTasks.contains(task.id)) return false;
    if (await PhoneEngine.isEnabled()) return false;
    if (_tokens[task.id]?.isCancelled ?? false) return false;
    final live = state.byId(task.id);
    if (live == null || live.status != DownloadStatus.running) return false;
    final message = error is AppException ? error.message : '$error';
    final lower = message.toLowerCase();
    if (lower.contains('cancelled') || lower.contains('canceled')) return false;
    if (PhoneEngine.isBotCheck(message)) return false;
    return true;
  }

  Future<DownloadTicket> _waitIfNeeded(DownloadTicket ticket, {String? taskId}) async {
    if ((kLocalEngine || (ticket.jobId?.startsWith(PhoneEngine.jobPrefix) ?? false)) &&
        ticket.jobId != null &&
        !ticket.isReady) {
      return _waitForLocalJob(ticket.jobId!, taskId);
    }
    if (ticket.isReady || ticket.jobId == null) {
      if (!ticket.isReady) {
        throw const AppException(
          code: AppErrorCode.serverError,
          message: ErrorMessages.serverError,
        );
      }
      return ticket;
    }
    final repository = ref.read(mediaRepositoryProvider);
    var lastProgress = 0.0;
    // Same wall clock as the old 2 s × 120 loop, with live prepare progress.
    for (var i = 0; i < 480; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (taskId != null) {
        final task = state.byId(taskId);
        if (task == null || !task.status.isActive || task.status == DownloadStatus.paused) {
          throw const AppException(code: AppErrorCode.unknown, message: 'Download cancelled.');
        }
      }
      final status = await repository.getJobStatus(ticket.jobId!);
      if (status.state == DownloadJobState.ready &&
          (status.downloadUrl ?? '').isNotEmpty) {
        return DownloadTicket(
          downloadUrl: status.downloadUrl!,
          jobId: status.id,
          state: DownloadJobState.ready,
          filesize: status.filesize,
          directUrl: status.directUrl,
        );
      }
      if (status.state == DownloadJobState.failed) {
        throw AppException(
          code: AppErrorCode.serverError,
          message: status.errorMessage ?? ErrorMessages.serverError,
        );
      }
      lastProgress = _applyJobProgress(taskId, status, lastProgress);
    }
    throw const AppException(
      code: AppErrorCode.timeout,
      message: ErrorMessages.timeout,
    );
  }

  /// Desktop engine: the "prepare" step is the whole YouTube download and
  /// merge on this PC, so a fixed 4-minute limit failed long 1080p/4K saves.
  /// Waits while the engine keeps making progress (15 min stall limit),
  /// shows that progress on the task, and stops on pause or cancel.
  Future<DownloadTicket> _waitForLocalJob(String jobId, String? taskId) async {
    final repository = ref.read(mediaRepositoryProvider);
    final started = DateTime.now();
    var lastProgress = 0.0;
    var lastReceived = 0;
    var lastChange = DateTime.now();
    while (DateTime.now().difference(started) < const Duration(hours: 12)) {
      // The engine is on this device: poll often so the bar moves in small steps.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (taskId != null) {
        final task = state.byId(taskId);
        if (task == null || !task.status.isActive || task.status == DownloadStatus.paused) {
          if (jobId.startsWith(PhoneEngine.jobPrefix)) unawaited(PhoneEngine.cancel(jobId));
          throw const AppException(code: AppErrorCode.unknown, message: 'Download cancelled.');
        }
      }
      final status = await repository.getJobStatus(jobId);
      if (status.state == DownloadJobState.ready && (status.downloadUrl ?? '').isNotEmpty) {
        return DownloadTicket(
          downloadUrl: status.downloadUrl!,
          jobId: status.id,
          state: DownloadJobState.ready,
          filesize: status.filesize,
          directUrl: status.directUrl,
        );
      }
      if (status.state == DownloadJobState.failed) {
        throw AppException(
          code: AppErrorCode.serverError,
          message: status.errorMessage ?? ErrorMessages.serverError,
        );
      }
      // 1.0.38: one smooth bar. The engine folds the video, the audio and
      // the merge into one 0..0.99 value, with real bytes and speed. Before,
      // the bar only moved when the size was known in advance (often not, for
      // TikTok and merged YouTube), then jumped to 100% at the end.
      final progress = (status.progress ?? 0).clamp(0.0, 0.99).toDouble();
      final received = status.downloadedBytes ?? 0;
      if (progress > lastProgress + 0.0005 || received > lastReceived) {
        lastChange = DateTime.now();
      } else if (DateTime.now().difference(lastChange) > const Duration(minutes: 15)) {
        break;
      }
      if (progress > lastProgress) lastProgress = progress;
      if (received > lastReceived) lastReceived = received;
      _applyJobProgress(taskId, status, lastProgress);
    }
    throw const AppException(code: AppErrorCode.timeout, message: ErrorMessages.timeout);
  }

  /// Copies server or engine prepare progress onto the task so the bar moves
  /// before the final file transfer. Returns the monotonic prepare fraction.
  double _applyJobProgress(String? taskId, DownloadJobStatus status, double lastProgress) {
    final progress = (status.progress ?? 0).clamp(0.0, 0.99).toDouble();
    final held = progress > lastProgress ? progress : lastProgress;
    final task = taskId == null ? null : state.byId(taskId);
    if (task == null || task.status != DownloadStatus.running) return held;
    final received = status.downloadedBytes ?? 0;
    final known = task.totalBytes ?? task.format.filesize ?? status.filesize;
    final engineTotal = status.totalBytes ?? 0;
    final total = engineTotal > 0 ? engineTotal : known;
    final bytes = received > 0
        ? received
        : (total != null && total > 0 ? (held * total).round() : task.receivedBytes);
    final next = task.copyWith(
      phase: status.phase == 'merging' ? 'merging' : 'preparing',
      prepareFraction: held,
      receivedBytes: bytes,
      totalBytes: (total != null && total > 0) ? total : null,
      bytesPerSecond: status.phase == 'merging' ? 0 : (status.speed ?? task.bytesPerSecond),
    );
    if (next != task) {
      state = state.copyWithTask(next);
      unawaited(_signal(next));
    }
    return held;
  }

  Future<void> _fail(String id, AppException error) async {
    try {
      final task = state.byId(id);
      if (task == null || task.status == DownloadStatus.completed) {
        return;
      }
      final failed = task.copyWith(
        status: DownloadStatus.failed,
        bytesPerSecond: 0,
        errorMessage: error.message,
      );
      state = state.copyWithTask(failed);
      final why = error.message.trim();
      PlainLog.note(why.isEmpty ? 'A download did not finish.' : 'A download did not finish. $why');
      final settings = ref.read(settingsControllerProvider);
      if (settings.hapticAlerts) {
        unawaited(PhoneBody.vibrate(saved: false));
      }
      if (settings.notificationsEnabled) {
        await ref.read(notificationServiceProvider).showDownloadFailed(
              id: failed.id,
              title: failed.title,
            );
      }
      await _persist();
      await _signalActive();
    } catch (e) { logQuiet('download_manager', e); }
  }

  Future<void> _assertNetwork(AppSettings settings) async {
    final connectivity = ref.read(connectivityServiceProvider);
    final access = await connectivity.current();
    if (access == NetworkAccess.offline) {
      throw const AppException(
        code: AppErrorCode.networkUnavailable,
        message: ErrorMessages.networkUnavailable,
      );
    }
  }

  Future<bool> _wifiBlocked(AppSettings settings) async {
    // Web: the browser cannot tell Wi-Fi from mobile data reliably.
    if (kIsWeb) return false;
    final connectivity = ref.read(connectivityServiceProvider);
    final access = await connectivity.current();
    return !connectivity.canDownload(access: access, wifiOnly: settings.wifiOnly);
  }

  String? _powerReason(AppSettings settings) {
    final snap = PhoneBody.latest;
    return powerHoldReason(
      onlyWhileCharging: settings.onlyWhileCharging,
      pauseBelowBattery: settings.pauseBelowBattery,
      pocketPause: settings.pocketPause,
      known: snap.known,
      battery: snap.battery,
      charging: snap.charging,
      pocket: snap.pocket,
    );
  }

  Future<void> _holdForPower(DownloadTask task, String reason) async {
    _powerHolds.add(task.id);
    _tokens[task.id]?.cancel('power');
    final waiting = task.copyWith(
      status: DownloadStatus.waitingPower,
      bytesPerSecond: 0,
      errorMessage: reason,
    );
    state = state.copyWithTask(waiting);
    await _persist();
    await _signal(waiting);
  }

  Future<void> _applyPower() async {
    if (!_alive) return;
    final settings = ref.read(settingsControllerProvider);
    final reason = _powerReason(settings);
    for (final task in state.tasks.values.toList()) {
      if (reason != null && task.status == DownloadStatus.running) {
        final latest = state.byId(task.id) ?? task;
        if (latest.status == DownloadStatus.running) {
          await _holdForPower(latest, reason);
        }
      } else if (reason == null &&
          task.status == DownloadStatus.waitingPower &&
          _powerHolds.contains(task.id) &&
          !_tokens.containsKey(task.id)) {
        if (!await _wifiBlocked(settings)) {
          unawaited(start(task.id));
        }
      }
    }
  }

  Future<void> _parkForWifi(DownloadTask task) async {
    final waiting = task.copyWith(
      status: DownloadStatus.waitingWifi,
      bytesPerSecond: 0,
      errorMessage: 'Waiting for Wi-Fi.',
    );
    state = state.copyWithTask(waiting);
    await _armWifi(task.id);
    await _persist();
    await _signal(waiting);
  }

  Future<void> _armWifi(String id) async {
    await _wifiWaits.remove(id)?.cancel();
    _wifiWaits[id] = ref.read(connectivityServiceProvider).onChange.listen((access) {
      final settings = ref.read(settingsControllerProvider);
      final allowed = ref.read(connectivityServiceProvider).canDownload(
            access: access,
            wifiOnly: settings.wifiOnly,
          );
      final task = state.byId(id);
      if (allowed && task != null && task.status == DownloadStatus.waitingWifi) {
        unawaited(start(id));
      }
    });
  }

  Future<DownloadRecord?> _savedCopy(String url, String quality, String format) async {
    if (kIsWeb) return null;
    // Same quality but another type (audio M4A vs MP3) is a different file.
    final ext = '.${const FileUtils().extensionFor(format)}';
    final records = await ref.read(downloadsRepositoryProvider).getAll();
    for (final record in records) {
      if (record.status != DownloadStatus.completed) continue;
      if (record.sourceUrl != url) continue;
      if ((record.quality ?? '').toLowerCase() != quality.toLowerCase()) continue;
      final path = record.localPath;
      if (path == null || !await File(path).exists()) continue;
      if (p.extension(path).toLowerCase() != ext) continue;
      return record;
    }
    return null;
  }

  Future<void> _fileSaved(DownloadTask task, String path) async {
    try {
      final id = await MediaStoreService().mediaIdForPath(path);
      if (id != null) {
        final key = 'device:$id';
        final catalog = ref.read(libraryCatalogProvider.notifier);
        await catalog.addToCollection(task.platform.displayName, key);
        final author = task.author?.trim() ?? '';
        if (author.isNotEmpty && author.toLowerCase() != task.platform.displayName.toLowerCase()) {
          await catalog.addToCollection(author, key);
        }
      }
    } catch (e) { logQuiet('download_manager', e); }
    if (task.platform == SocialPlatform.youtube || task.platform == SocialPlatform.tiktok) {
      try {
        await PhoneEngine.saveCaptions(url: task.sourceUrl, beside: path);
      } catch (e) { logQuiet('download_manager', e); }
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final active = state.tasks.values.where((task) => task.status.isActive).toList();
      final failed = state.tasks.values.where((task) => task.status == DownloadStatus.failed).toList()
        ..sort((a, b) {
          final aDate = a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
          final bDate = b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
          return bDate.compareTo(aDate);
        });
      final keep = [...active, ...failed.take(40)];
      await prefs.setString(
        'socialsave_active_downloads',
        jsonEncode(keep.map((task) => task.toJson()).toList()),
      );
      await prefs.setBool('socialsave_resume_pending', active.isNotEmpty);
    } catch (e) { logQuiet('download_manager', e); }
  }

  Future<void> _restore() async {
    if (_restored || !_alive) return;
    _restored = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!_alive) return;
      final raw = prefs.getString('socialsave_active_downloads');
      if (raw == null || raw.isEmpty) return;
      final data = jsonDecode(raw);
      if (data is! List || !_alive) return;
      for (final item in data) {
        if (!_alive) return;
        if (item is! Map) continue;
        final task = DownloadTask.fromJson(Map<String, dynamic>.from(item));
        if (task.id.isEmpty) continue;
        if (task.status == DownloadStatus.failed) {
          if (state.byId(task.id) == null) state = state.copyWithTask(task);
          continue;
        }
        if (!task.status.isActive) continue;
        if (state.byId(task.id) != null) continue;
        final resumed = task.status == DownloadStatus.running
            ? task.copyWith(status: DownloadStatus.paused, bytesPerSecond: 0)
            : task;
        state = state.copyWithTask(resumed);
        if (task.status == DownloadStatus.running ||
            task.status == DownloadStatus.waitingWifi ||
            task.status == DownloadStatus.waitingPower) {
          if (task.status == DownloadStatus.waitingPower) {
            _powerHolds.add(resumed.id);
          }
          unawaited(start(resumed.id));
        }
      }
    } catch (e) { logQuiet('download_manager', e); }
  }

  Future<void> _signal(DownloadTask task) async {
    final now = DateTime.now();
    if (task.status == DownloadStatus.running &&
        _lastSignal != null &&
        now.difference(_lastSignal!) < const Duration(seconds: 1)) {
      return;
    }
    _lastSignal = now;
    final settings = ref.read(settingsControllerProvider);
    if (!settings.notificationsEnabled) return;
    final progress = (task.progress * 100).round().clamp(0, 100);
    final text = task.status == DownloadStatus.waitingWifi
        ? 'Waiting for Wi-Fi'
        : task.status == DownloadStatus.waitingPower
            ? (task.errorMessage ?? 'Waiting for the phone')
            : task.status == DownloadStatus.paused
                ? 'Paused'
                : task.phase == 'askTiktok'
                    ? 'Make this one work on TikTok?'
                    : task.phase == 'shareable'
                    ? 'Making a file TikTok can open…'
                    : task.phase == 'merging'
                    ? 'Merging video and sound…'
                    : task.bytesPerSecond <= 0
                    ? 'Starting'
                    : '${(task.bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    try {
      await MediaEvents.channel.invokeMethod<void>('keepAlive', {
        'id': task.id,
        'title': task.title,
        'text': text,
        'progress': progress,
        'paused': task.status != DownloadStatus.running,
      });
    } catch (e) { logQuiet('download_manager', e); }
  }

  Future<void> _signalActive() async {
    DownloadTask? active;
    for (final task in state.tasks.values) {
      if (task.status == DownloadStatus.running ||
          task.status == DownloadStatus.paused ||
          task.status == DownloadStatus.waitingWifi ||
          task.status == DownloadStatus.waitingPower) {
        active = task;
        break;
      }
    }
    if (active == null) {
      await _stopSignal();
      return;
    }
    _lastSignal = null;
    await _signal(active);
  }

  Future<void> _stopSignal() async {
    try {
      await MediaEvents.channel.invokeMethod<void>('stopKeepAlive');
    } catch (e) { logQuiet('download_manager', e); }
  }

  Future<int> _existingBytes(String? path) async {
    if (path == null || kIsWeb) {
      return 0;
    }
    final file = File(path);
    if (await file.exists()) {
      return file.length();
    }
    return 0;
  }

  Future<bool> _askTiktok(String title) async {
    try {
      final onBubble = await MediaStoreService().askTiktokOnBubble(title);
      if (onBubble != null) return onBubble;
    } catch (e) { logQuiet('download_manager', e); }
    final ask = inAppTiktokAsk;
    if (ask == null) return false;
    try {
      return await ask(title);
    } catch (_) {
      return false;
    }
  }

  String _fid(DownloadTask task) =>
      _tiktokTasks.contains(task.id) ? '${task.format.id}+tt' : task.format.id;

  bool _videoFormat(String id) => !id.startsWith('audio') && id != 'preview';

  Future<bool> _chooseTiktok(String title) async {
    final ask = inAppTiktokChoice;
    if (ask != null) {
      try {
        final pick = await ask(title);
        if (pick != null) return pick;
      } catch (e) { logQuiet('download_manager', e); }
    }
    // App not on screen (share sheet, bubble): ask on the bubble.
    return _askTiktok(title);
  }

  bool _tiktokVideo(String path) {
    switch (p.extension(path).toLowerCase()) {
      case '.mp4':
      case '.m4v':
      case '.mov':
      case '.mkv':
      case '.webm':
        return true;
      default:
        return false;
    }
  }

  Future<void> _deletePartial(String? path) async {
    if (path == null || kIsWeb) {
      return;
    }
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }
}

class _SpeedTracker {
  DateTime _lastTick = DateTime.now();
  int _lastBytes = 0;
  double bytesPerSecond = 0;

  void record(int received) {
    final now = DateTime.now();
    final elapsed = now.difference(_lastTick);
    if (elapsed < AppConstants.speedSampleWindow) {
      return;
    }
    final deltaBytes = received - _lastBytes;
    final inst = deltaBytes / (elapsed.inMilliseconds / 1000);
    bytesPerSecond =
        bytesPerSecond == 0 ? inst : bytesPerSecond * 0.7 + inst * 0.3;
    _lastTick = now;
    _lastBytes = received;
  }
}
