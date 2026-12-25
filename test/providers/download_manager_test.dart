import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:social_save/core/di/providers.dart';
import 'package:social_save/core/network/connectivity_service.dart';
import 'package:social_save/core/storage/download_path_service.dart';
import 'package:social_save/features/downloader/data/datasources/file_downloader.dart';
import 'package:social_save/features/downloader/presentation/providers/download_manager.dart';
import 'package:social_save/features/downloads/data/datasources/download_history_store.dart';
import 'package:social_save/features/settings/domain/entities/app_settings.dart';
import 'package:social_save/shared/models/download_status.dart';
import 'package:social_save/shared/models/download_ticket.dart';

import '../helpers/fakes.dart';

class _FakePaths extends DownloadPathService {
  _FakePaths(this.directory);

  final Directory directory;

  @override
  Future<File> createTargetFile({
    required String title,
    required String format,
    String? quality,
    required DownloadLocation location,
  }) async {
    return File('${directory.path}/video.mp4');
  }
}

class _RecordingDownloader implements FileDownloader {
  bool fail = false;

  @override
  Future<RemoteFileProbe> probe(
    String url, {
    CancelToken? cancelToken,
    Map<String, String>? extraHeaders,
  }) async {
    return const RemoteFileProbe(supportsResume: true, contentLength: 4);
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
    await file.create(recursive: true);
    onProgress?.call(const DownloadProgress(received: 2, total: 4));
    if (cancelToken.isCancelled) {
      throw DioException(
        requestOptions: RequestOptions(),
        type: DioExceptionType.cancel,
      );
    }
    if (fail) {
      throw const SocketException('offline');
    }
    await file.writeAsBytes([1, 2, 3, 4]);
    onProgress?.call(const DownloadProgress(received: 4, total: 4));
  }
}

Future<DownloadStatus?> _waitStatus(ProviderContainer ref, String id) async {
  DownloadStatus? status;
  for (var i = 0; i < 40; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    status = ref.read(downloadManagerProvider).byId(id)?.status;
    if (status == DownloadStatus.completed ||
        status == DownloadStatus.failed ||
        status == DownloadStatus.cancelled) {
      break;
    }
  }
  return status;
}

class DownloadTaskSnapshot {
  DownloadTaskSnapshot(this.fraction, this.received, this.speed);
  final double? fraction;
  final int received;
  final double speed;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    registerFallbackValue(NetworkAccess.wifi);
  });

  late Directory temp;
  late MockMediaRepository media;
  late _RecordingDownloader downloader;
  late InMemoryDownloadHistoryStore history;
  late FakeSettingsRepository settingsRepo;
  late MockNotificationService notifications;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('socialsave');
    media = MockMediaRepository();
    downloader = _RecordingDownloader();
    history = InMemoryDownloadHistoryStore();
    settingsRepo = FakeSettingsRepository();
    notifications = MockNotificationService();
    when(
      () => media.requestDownload(
        url: any(named: 'url'),
        formatId: any(named: 'formatId'),
      ),
    ).thenAnswer((_) async => sampleTicket());
    when(
      () => notifications.showDownloadComplete(
        id: any(named: 'id'),
        title: any(named: 'title'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => notifications.showDownloadFailed(
        id: any(named: 'id'),
        title: any(named: 'title'),
      ),
    ).thenAnswer((_) async {});
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  ProviderContainer buildContainer({
    MockConnectivityService? connectivity,
    AppSettings settings = const AppSettings(),
  }) {
    final net = connectivity ?? MockConnectivityService();
    if (connectivity == null) {
      when(() => net.current()).thenAnswer((_) async => NetworkAccess.wifi);
      when(
        () => net.canDownload(
          access: any(named: 'access'),
          wifiOnly: any(named: 'wifiOnly'),
        ),
      ).thenReturn(true);
    }
    return ProviderContainer(
      overrides: [
        mediaRepositoryProvider.overrideWithValue(media),
        downloadsRepositoryProvider.overrideWithValue(history),
        fileDownloaderProvider.overrideWithValue(downloader),
        downloadPathServiceProvider.overrideWithValue(_FakePaths(temp)),
        connectivityServiceProvider.overrideWithValue(net),
        permissionServiceProvider.overrideWithValue(const FakePermissionService()),
        notificationServiceProvider.overrideWithValue(notifications),
        settingsRepositoryProvider.overrideWithValue(settingsRepo),
        initialSettingsProvider.overrideWithValue(settings),
      ],
    );
  }

  test('completes a download and writes history', () async {
    final ref = buildContainer();
    addTearDown(ref.dispose);
    final task = await ref.read(downloadManagerProvider.notifier).enqueue(
          media: sampleMedia(),
          format: sampleMedia().formats.first,
        );
    expect(await _waitStatus(ref, task.id), DownloadStatus.completed);
    expect(await history.getAll(), isNotEmpty);
  });

  test('cancel marks the task cancelled', () async {
    final ref = buildContainer();
    addTearDown(ref.dispose);
    final manager = ref.read(downloadManagerProvider.notifier);
    final task = await manager.enqueue(
      media: sampleMedia(),
      format: sampleMedia().formats.first,
      start: false,
    );
    await manager.cancel(task.id);
    expect(
      ref.read(downloadManagerProvider).byId(task.id)?.status,
      DownloadStatus.cancelled,
    );
  });

  test('retry restarts a failed download', () async {
    downloader.fail = true;
    final ref = buildContainer();
    addTearDown(ref.dispose);
    final manager = ref.read(downloadManagerProvider.notifier);
    final task = await manager.enqueue(
      media: sampleMedia(),
      format: sampleMedia().formats.first,
    );
    expect(await _waitStatus(ref, task.id), DownloadStatus.failed);
    downloader.fail = false;
    await manager.retry(task.id);
    expect(await _waitStatus(ref, task.id), DownloadStatus.completed);
  });

  test('server prepare copies job progress onto the task', () async {
    when(
      () => media.requestDownload(
        url: any(named: 'url'),
        formatId: any(named: 'formatId'),
      ),
    ).thenAnswer(
      (_) async => const DownloadTicket(
        downloadUrl: '',
        jobId: 'job-1',
        state: DownloadJobState.processing,
      ),
    );
    var polls = 0;
    when(() => media.getJobStatus('job-1')).thenAnswer((_) async {
      polls++;
      if (polls < 3) {
        return const DownloadJobStatus(
          id: 'job-1',
          state: DownloadJobState.processing,
          progress: 0.4,
          downloadedBytes: 40,
          totalBytes: 100,
          speed: 2048,
          phase: 'downloading',
        );
      }
      return const DownloadJobStatus(
        id: 'job-1',
        state: DownloadJobState.ready,
        downloadUrl: 'https://example.com/files/abc',
        filesize: 4,
      );
    });
    final ref = buildContainer();
    addTearDown(ref.dispose);
    final task = await ref.read(downloadManagerProvider.notifier).enqueue(
          media: sampleMedia(),
          format: sampleMedia().formats.first,
        );
    DownloadTaskSnapshot? seen;
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final current = ref.read(downloadManagerProvider).byId(task.id);
      if (current?.phase == 'preparing' && (current?.prepareFraction ?? 0) >= 0.4) {
        seen = DownloadTaskSnapshot(current!.prepareFraction, current.receivedBytes, current.bytesPerSecond);
        break;
      }
    }
    expect(seen, isNotNull);
    expect(seen!.fraction, 0.4);
    expect(seen.received, 40);
    expect(seen.speed, 2048);
    expect(await _waitStatus(ref, task.id), DownloadStatus.completed);
  });

  test('offline blocks downloads', () async {
    final connectivity = MockConnectivityService();
    when(() => connectivity.current()).thenAnswer((_) async => NetworkAccess.offline);
    when(
      () => connectivity.canDownload(
        access: any(named: 'access'),
        wifiOnly: any(named: 'wifiOnly'),
      ),
    ).thenReturn(false);
    final ref = buildContainer(
      connectivity: connectivity,
      settings: const AppSettings(wifiOnly: true),
    );
    addTearDown(ref.dispose);
    expect(
      () => ref.read(downloadManagerProvider.notifier).enqueue(
            media: sampleMedia(),
            format: sampleMedia().formats.first,
          ),
      throwsA(isA<Exception>()),
    );
  });
}
