import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/shared/models/download_status.dart';
import 'package:social_save/shared/models/download_task.dart';
import 'package:social_save/shared/models/media_format.dart';
import 'package:social_save/shared/models/social_platform.dart';

DownloadTask _task({
  DownloadStatus status = DownloadStatus.running,
  int receivedBytes = 0,
  int? totalBytes,
  String? phase,
  double? prepareFraction,
}) {
  return DownloadTask(
    id: 't1',
    sourceUrl: 'https://example.com/v',
    downloadUrl: 'https://example.com/f',
    title: 'Clip',
    platform: SocialPlatform.direct,
    format: const MediaFormat(id: 'original', quality: 'original', format: 'mp4'),
    status: status,
    receivedBytes: receivedBytes,
    totalBytes: totalBytes,
    phase: phase,
    prepareFraction: prepareFraction,
  );
}

void main() {
  test('byte progress uses received over total', () {
    final task = _task(receivedBytes: 25, totalBytes: 100);
    expect(task.progressOrNull, 0.25);
    expect(task.progress, 0.25);
  });

  test('unknown total is indeterminate instead of sitting at 0%', () {
    final task = _task(receivedBytes: 4096, totalBytes: null);
    expect(task.progressOrNull, isNull);
    expect(task.progress, 0);
  });

  test('server prepare fraction drives the bar before the file transfer', () {
    final task = _task(
      receivedBytes: 50,
      totalBytes: 100,
      phase: 'preparing',
      prepareFraction: 0.42,
    );
    expect(task.progressOrNull, 0.42);
  });

  test('merge is indeterminate so the bar does not invent a finish', () {
    final task = _task(
      receivedBytes: 100,
      totalBytes: 100,
      phase: 'merging',
      prepareFraction: 0.96,
    );
    expect(task.progressOrNull, isNull);
  });

  test('saving maps the remaining slice onto the file copy', () {
    final task = _task(
      receivedBytes: 50,
      totalBytes: 100,
      phase: 'saving',
      prepareFraction: 0.9,
    );
    expect(task.progressOrNull, closeTo(0.95, 0.0001));
  });

  test('TikTok conversion stays below 100% while work is still running', () {
    final converting = _task(
      receivedBytes: 100,
      totalBytes: 100,
      phase: 'shareable',
      prepareFraction: 0.94,
    );
    expect(converting.progressOrNull, 0.94);
    expect(converting.progress, lessThan(1));

    final unknown = _task(
      receivedBytes: 100,
      totalBytes: 100,
      phase: 'shareable',
    );
    expect(unknown.progressOrNull, isNull);
  });

  test('completed tasks report 100%', () {
    final task = _task(
      status: DownloadStatus.completed,
      receivedBytes: 100,
      totalBytes: 100,
    );
    expect(task.progressOrNull, 1);
  });
}
