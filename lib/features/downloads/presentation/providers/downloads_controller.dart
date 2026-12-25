import 'package:social_save/web/web_pages.dart';
import 'package:social_save/web/web_saver.dart';
import 'package:flutter/services.dart';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:social_save/core/di/providers.dart';
import 'package:social_save/core/errors/exceptions.dart';
import 'package:social_save/features/downloads/domain/entities/download_record.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

final downloadsControllerProvider =
    AsyncNotifierProvider<DownloadsController, List<DownloadRecord>>(
  DownloadsController.new,
);

class DownloadsController extends AsyncNotifier<List<DownloadRecord>> {
  @override
  Future<List<DownloadRecord>> build() {
    return ref.read(downloadsRepositoryProvider).getAll();
  }

  Future<void> refresh() async {
    state = const AsyncLoading<List<DownloadRecord>>().copyWithPrevious(state);
    state = await AsyncValue.guard(
      () => ref.read(downloadsRepositoryProvider).getAll(),
    );
  }

  Future<void> delete(String id, {required bool deleteFile}) async {
    await ref.read(downloadsRepositoryProvider).delete(
          id,
          deleteFile: deleteFile,
        );
    await refresh();
  }

  Future<void> clear({required bool deleteFiles}) async {
    await ref.read(downloadsRepositoryProvider).clear(deleteFiles: deleteFiles);
    await refresh();
  }

  Future<void> open(DownloadRecord record) async {
    if (kIsWeb) return;
    final path = record.localPath;
    if (path == null || path.isEmpty || !await File(path).exists()) {
      throw const AppException(
        code: AppErrorCode.removedVideo,
        message: 'The file is no longer on this device.',
      );
    }
  }

  Future<void> share(DownloadRecord record) async {
    if (kIsWeb) {
      // Web Share API with the stored file (or the link); else copy the link.
      final ok = await webShare(
        title: record.title,
        url: record.sourceUrl,
        fileKey: record.id,
        fileName: '${record.title}.${(record.format ?? 'mp4').toLowerCase()}',
      );
      if (!ok) {
        await Clipboard.setData(ClipboardData(text: record.sourceUrl));
        webToast('Link copied. Paste it anywhere to share.');
      }
      return;
    }
    final path = record.localPath;
    if (path == null || !await File(path).exists()) {
      throw const AppException(
        code: AppErrorCode.removedVideo,
        message: 'The file is no longer on this device.',
      );
    }
    await SharePlus.instance.share(
      ShareParams(files: [XFile(path)], text: record.title),
    );
  }

  Future<void> shareOrThrow(DownloadRecord record) => share(record);
}


