import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:social_save/core/config/env_config.dart';
import 'package:social_save/features/downloader/data/datasources/byte_ranges.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/core/errors/exceptions.dart';
import 'package:social_save/core/diagnostics/quiet_log.dart';

class DownloadProgress {
  const DownloadProgress({
    required this.received,
    required this.total,
  });

  final int received;
  final int? total;
}

class RemoteFileProbe {
  const RemoteFileProbe({
    required this.supportsResume,
    this.contentLength,
    this.contentType,
  });

  final bool supportsResume;
  final int? contentLength;
  final String? contentType;
}

abstract class FileDownloader {
  Future<RemoteFileProbe> probe(
    String url, {
    CancelToken? cancelToken,
    Map<String, String>? extraHeaders,
  });

  Future<void> download({
    required String url,
    required String savePath,
    required CancelToken cancelToken,
    int startByte = 0,
    Map<String, String>? extraHeaders,
    int? knownLength,
    void Function(DownloadProgress progress)? onProgress,
  });
}

/// The on-phone engine leaves the finished file in the app cache and reports
/// a `file://` URL; move it into place instead of fetching it over HTTP.
class LocalAwareFileDownloader implements FileDownloader {
  LocalAwareFileDownloader(this._remote);

  final FileDownloader _remote;

  static bool isLocal(String url) => url.startsWith('file://');

  @override
  Future<RemoteFileProbe> probe(String url, {CancelToken? cancelToken, Map<String, String>? extraHeaders}) async {
    if (!isLocal(url)) return _remote.probe(url, cancelToken: cancelToken, extraHeaders: extraHeaders);
    final file = File(Uri.parse(url).toFilePath());
    return RemoteFileProbe(supportsResume: false, contentLength: await file.length());
  }

  @override
  Future<void> download({
    required String url,
    required String savePath,
    required CancelToken cancelToken,
    int startByte = 0,
    Map<String, String>? extraHeaders,
    int? knownLength,
    void Function(DownloadProgress progress)? onProgress,
  }) async {
    if (!isLocal(url)) {
      return _remote.download(url: url, savePath: savePath, cancelToken: cancelToken,
          startByte: startByte, extraHeaders: extraHeaders, knownLength: knownLength, onProgress: onProgress);
    }
    final source = File(Uri.parse(url).toFilePath());
    if (!await source.exists()) {
      throw const AppException(code: AppErrorCode.downloadInterrupted, message: ErrorMessages.downloadInterrupted);
    }
    final total = await source.length();
    final target = File(savePath);
    await target.parent.create(recursive: true);
    if (await target.exists()) await target.delete();
    try {
      await source.rename(savePath);
      onProgress?.call(DownloadProgress(received: total, total: total));
    } on FileSystemException {
      // Different storage volume: copy with progress.
      final sink = target.openWrite();
      var done = 0;
      try {
        await for (final chunk in source.openRead()) {
          if (cancelToken.isCancelled) throw DioException.requestCancelled(requestOptions: RequestOptions(path: url), reason: 'cancelled');
          sink.add(chunk);
          done += chunk.length;
          onProgress?.call(DownloadProgress(received: done, total: total));
        }
      } finally {
        await sink.close();
      }
      await source.delete();
    }
    try {
      await source.parent.delete(recursive: true);
    } catch (e) { logQuiet('file_downloader', e); }
  }
}

class DioFileDownloader implements FileDownloader {
  DioFileDownloader({Dio? dio}) : _dio = dio ?? _createDio();

  final Dio _dio;

  static Dio _createDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(minutes: 30),
        sendTimeout: const Duration(seconds: 20),
        followRedirects: true,
        maxRedirects: 5,
        persistentConnection: true,
        validateStatus: (status) =>
            status != null && status >= 200 && status < 400,
        headers: {
          'Accept': '*/*',
          'Accept-Encoding': 'identity',
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0.0.0 Mobile Safari/537.36',
        },
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.maxConnectionsPerHost = 16;
        client.idleTimeout = const Duration(seconds: 15);
        client.autoUncompress = false;
        client.connectionTimeout = const Duration(seconds: 12);
        return client;
      },
    );
    return dio;
  }

  static const _allowedMime = {
    'video/mp4',
    'video/webm',
    'video/quicktime',
    'video/x-m4v',
    'video/x-matroska',
    'video/mpeg',
    'audio/mp4',
    'audio/mpeg',
    'application/octet-stream',
  };

  @override
  Future<RemoteFileProbe> probe(
    String url, {
    CancelToken? cancelToken,
    Map<String, String>? extraHeaders,
  }) async {
    try {
      final response = await _dio.get<void>(
        url,
        cancelToken: cancelToken,
        options: Options(
          followRedirects: true,
          headers: {
            if (extraHeaders != null) ...extraHeaders,
            'Range': 'bytes=0-0',
          },
          receiveTimeout: const Duration(seconds: 8),
        ),
      );
      final headers = response.headers;
      final total = _totalFromContentRange(headers.value('content-range')) ??
          int.tryParse(headers.value('content-length') ?? '');
      return RemoteFileProbe(
        supportsResume: response.statusCode == 206,
        contentLength: total,
        contentType: headers.value('content-type'),
      );
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) rethrow;
      return const RemoteFileProbe(supportsResume: false);
    }
  }

  int? _totalFromContentRange(String? header) {
    if (header == null) return null;
    final match = RegExp(r'bytes\s+\d+-\d+/(\d+)').firstMatch(header);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  @override
  Future<void> download({
    required String url,
    required String savePath,
    required CancelToken cancelToken,
    int startByte = 0,
    Map<String, String>? extraHeaders,
    int? knownLength,
    void Function(DownloadProgress progress)? onProgress,
  }) async {
    final file = File(savePath);
    await file.parent.create(recursive: true);
    if (startByte == 0 && !_isLan(url)) {
      final length = knownLength;
      if (length != null && length >= 2 * 1024 * 1024) {
        try {
          await _downloadParallel(
            url: url,
            file: file,
            length: length,
            cancelToken: cancelToken,
            extraHeaders: extraHeaders,
            onProgress: onProgress,
          );
          return;
        } catch (error) {
          if (cancelToken.isCancelled) rethrow;
          if (await file.exists()) {
            try {
              await file.delete();
            } catch (_) {}
          }
          // Range requests were refused or the size was stale: one stream.
        }
      } else if (length == null) {
        final discovery = CancelToken();
        unawaited(cancelToken.whenCancel.then((_) {
          if (!discovery.isCancelled) discovery.cancel();
        }));
        final opened = await _openGet(
          url: url,
          cancelToken: discovery,
          extraHeaders: extraHeaders,
        );
        final discovered = _lengthFromHeaders(opened.headers);
        if (discovered != null && discovered >= 2 * 1024 * 1024) {
          if (!discovery.isCancelled) discovery.cancel('parallel');
          try {
            await _downloadParallel(
              url: url,
              file: file,
              length: discovered,
              cancelToken: cancelToken,
              extraHeaders: extraHeaders,
              onProgress: onProgress,
            );
            return;
          } catch (error) {
            if (cancelToken.isCancelled) rethrow;
            if (await file.exists()) {
              try {
                await file.delete();
              } catch (_) {}
            }
          }
        } else {
          await _downloadSingleFromResponse(
            url: url,
            file: file,
            cancelToken: cancelToken,
            startByte: 0,
            response: opened,
            onProgress: onProgress,
          );
          return;
        }
      }
    }
    await _downloadSingle(
      url: url,
      file: file,
      cancelToken: cancelToken,
      startByte: startByte,
      extraHeaders: extraHeaders,
      onProgress: onProgress,
    );
  }

  Future<Response<ResponseBody>> _openGet({
    required String url,
    required CancelToken cancelToken,
    Map<String, String>? extraHeaders,
    String? range,
  }) {
    return _dio.get<ResponseBody>(
      url,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: true,
        maxRedirects: 5,
        headers: {
          if (extraHeaders != null) ...extraHeaders,
          if (range != null) 'Range': range,
        },
      ),
    );
  }

  int? _lengthFromHeaders(Headers headers) {
    return _totalFromContentRange(headers.value('content-range')) ??
        int.tryParse(headers.value('content-length') ?? '');
  }

  Future<void> _downloadParallel({
    required String url,
    required File file,
    required int length,
    required CancelToken cancelToken,
    Map<String, String>? extraHeaders,
    void Function(DownloadProgress progress)? onProgress,
  }) async {
    final ranges = planByteRanges(length, 8);
    final received = List<int>.filled(ranges.length, 0);
    var lastEmit = DateTime.fromMillisecondsSinceEpoch(0);
    final prep = await file.open(mode: FileMode.write);
    try {
      await prep.truncate(length);
    } finally {
      await prep.close();
    }
    try {
      await Future.wait(<Future<void>>[
        for (var part = 0; part < ranges.length; part++)
          () async {
            final range = ranges[part];
            Object? lastError;
            for (var attempt = 0; attempt < 3; attempt++) {
              try {
                await _downloadOneRange(
                  url: url,
                  file: file,
                  range: range,
                  cancelToken: cancelToken,
                  extraHeaders: extraHeaders,
                  onBytes: (count) {
                    received[part] = count;
                    final now = DateTime.now();
                    if (now.difference(lastEmit) < const Duration(milliseconds: 120)) {
                      return;
                    }
                    lastEmit = now;
                    var sum = 0;
                    for (final value in received) {
                      sum += value;
                    }
                    onProgress?.call(DownloadProgress(received: sum, total: length));
                  },
                );
                received[part] = range.length;
                return;
              } catch (error) {
                lastError = error;
                if (cancelToken.isCancelled) rethrow;
                received[part] = 0;
              }
            }
            throw lastError ??
                const AppException(
                  code: AppErrorCode.serverError,
                  message: ErrorMessages.serverError,
                );
          }(),
      ]);
    } catch (error) {
      if (await file.exists()) {
        try {
          await file.delete();
        } catch (_) {}
      }
      rethrow;
    }
    var sum = 0;
    for (final value in received) {
      sum += value;
    }
    onProgress?.call(DownloadProgress(received: sum, total: length));
  }

  Future<void> _downloadOneRange({
    required String url,
    required File file,
    required ByteRange range,
    required CancelToken cancelToken,
    Map<String, String>? extraHeaders,
    required void Function(int count) onBytes,
  }) async {
    final response = await _openGet(
      url: url,
      cancelToken: cancelToken,
      extraHeaders: extraHeaders,
      range: range.header,
    );
    final status = response.statusCode ?? 0;
    if (status != 206) {
      throw const AppException(
        code: AppErrorCode.serverError,
        message: ErrorMessages.serverError,
      );
    }
    final declared = contentRangeTotal(
      response.headers.value('content-range'),
      range.start,
      range.end,
    );
    if (response.headers.value('content-range') != null && declared == null) {
      throw const AppException(
        code: AppErrorCode.serverError,
        message: ErrorMessages.serverError,
      );
    }
    _assertAllowedType(response.headers.value('content-type'));
    final raf = await file.open(mode: FileMode.append);
    var count = 0;
    final pending = BytesBuilder(copy: false);
    try {
      await raf.setPosition(range.start);
      await for (final piece in response.data!.stream) {
        if (cancelToken.isCancelled) {
          throw const AppException(
            code: AppErrorCode.downloadInterrupted,
            message: ErrorMessages.downloadInterrupted,
          );
        }
        pending.add(piece);
        count += piece.length;
        if (count > range.length) {
          throw const AppException(
            code: AppErrorCode.serverError,
            message: ErrorMessages.serverError,
          );
        }
        if (pending.length >= 1024 * 1024) {
          await raf.writeFrom(pending.takeBytes());
        }
        onBytes(count);
      }
      if (pending.length > 0) {
        await raf.writeFrom(pending.takeBytes());
      }
    } finally {
      await raf.close();
    }
    if (count != range.length) {
      throw const AppException(
        code: AppErrorCode.serverError,
        message: ErrorMessages.serverError,
      );
    }
  }

  Future<void> _downloadSingle({
    required String url,
    required File file,
    required CancelToken cancelToken,
    required int startByte,
    Map<String, String>? extraHeaders,
    void Function(DownloadProgress progress)? onProgress,
  }) async {
    final response = await _openGet(
      url: url,
      cancelToken: cancelToken,
      extraHeaders: extraHeaders,
      range: startByte > 0 ? 'bytes=$startByte-' : null,
    );
    await _downloadSingleFromResponse(
      url: url,
      file: file,
      cancelToken: cancelToken,
      startByte: startByte,
      response: response,
      onProgress: onProgress,
    );
  }

  Future<void> _downloadSingleFromResponse({
    required String url,
    required File file,
    required CancelToken cancelToken,
    required int startByte,
    required Response<ResponseBody> response,
    void Function(DownloadProgress progress)? onProgress,
  }) async {
    final contentType = response.headers.value('content-type');
    _assertAllowedType(contentType);

    final status = response.statusCode ?? 200;
    final resumeAccepted = startByte > 0 && status == 206;
    final writeOffset = resumeAccepted ? startByte : 0;
    if (startByte > 0 && !resumeAccepted && await file.exists()) {
      await file.delete();
    }

    final contentLength = int.tryParse(
          response.headers.value('content-length') ?? '',
        ) ??
        _totalFromContentRange(response.headers.value('content-range'));
    final total = contentLength == null
        ? null
        : (resumeAccepted ? writeOffset + contentLength : contentLength);

    if (total != null && total > EnvConfig.maxDownloadBytes) {
      throw const AppException(
        code: AppErrorCode.fileTooLarge,
        message: ErrorMessages.fileTooLarge,
      );
    }

    final raf = await file.open(
      mode: writeOffset > 0 ? FileMode.append : FileMode.write,
    );
    var received = writeOffset;
    var lastEmit = DateTime.fromMillisecondsSinceEpoch(0);
    final pending = BytesBuilder(copy: false);
    try {
      await for (final chunk in response.data!.stream) {
        if (cancelToken.isCancelled) {
          throw const AppException(
            code: AppErrorCode.downloadInterrupted,
            message: ErrorMessages.downloadInterrupted,
          );
        }
        pending.add(chunk);
        received += chunk.length;
        if (pending.length >= 1024 * 1024) {
          await raf.writeFrom(pending.takeBytes());
        }
        if (received > EnvConfig.maxDownloadBytes) {
          throw const AppException(
            code: AppErrorCode.fileTooLarge,
            message: ErrorMessages.fileTooLarge,
          );
        }
        final now = DateTime.now();
        if (now.difference(lastEmit) >= const Duration(milliseconds: 120)) {
          lastEmit = now;
          onProgress?.call(DownloadProgress(received: received, total: total));
        }
      }
      if (pending.length > 0) {
        await raf.writeFrom(pending.takeBytes());
      }
      onProgress?.call(DownloadProgress(received: received, total: total));
    } on PathAccessException {
      throw const AppException(
        code: AppErrorCode.permissionDenied,
        message: ErrorMessages.permissionDenied,
      );
    } on FileSystemException {
      throw const AppException(
        code: AppErrorCode.insufficientStorage,
        message: ErrorMessages.insufficientStorage,
      );
    } finally {
      await raf.close();
    }
  }

  bool _isLan(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host == 'localhost' || host == '127.0.0.1') return true;
    if (host.startsWith('192.168.') || host.startsWith('10.')) return true;
    if (!host.startsWith('172.')) return false;
    final second = int.tryParse(host.split('.')[1]) ?? -1;
    return second >= 16 && second <= 31;
  }

  void _assertAllowedType(String? contentType) {
    if (contentType == null || contentType.isEmpty) {
      return;
    }
    final mime = contentType.split(';').first.trim().toLowerCase();
    if (mime.startsWith('text/html') || mime.startsWith('application/json')) {
      throw const AppException(
        code: AppErrorCode.unsupportedFormat,
        message: ErrorMessages.unsupportedFormat,
      );
    }
    if (mime.startsWith('video/') ||
        mime.startsWith('audio/') ||
        _allowedMime.contains(mime)) {
      return;
    }
    throw const AppException(
      code: AppErrorCode.unsupportedFormat,
      message: ErrorMessages.unsupportedFormat,
    );
  }
}
