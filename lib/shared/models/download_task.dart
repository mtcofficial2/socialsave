import 'package:equatable/equatable.dart';
import 'package:social_save/shared/models/download_status.dart';
import 'package:social_save/shared/models/media_format.dart';
import 'package:social_save/shared/models/media_info.dart';
import 'package:social_save/shared/models/social_platform.dart';

class DownloadTask extends Equatable {
  const DownloadTask({
    required this.id,
    required this.sourceUrl,
    required this.downloadUrl,
    required this.title,
    required this.platform,
    required this.format,
    required this.status,
    this.thumbnailUrl,
    this.author,
    this.durationSeconds,
    this.receivedBytes = 0,
    this.totalBytes,
    this.bytesPerSecond = 0,
    this.localPath,
    this.errorMessage,
    this.supportsResume = false,
    this.createdAt,
    this.jobId,
    this.directUrl,
    this.requestHeaders,
    this.phase,
    this.prepareFraction,
  });

  final String id;
  final String sourceUrl;
  final String downloadUrl;
  final String title;
  final String? thumbnailUrl;
  final String? author;
  final SocialPlatform platform;
  final MediaFormat format;
  final DownloadStatus status;
  final int receivedBytes;
  final int? totalBytes;
  final double bytesPerSecond;
  final String? localPath;
  final String? errorMessage;
  final bool supportsResume;
  final int? durationSeconds;
  final DateTime? createdAt;
  final String? jobId;
  final String? directUrl;
  final Map<String, String>? requestHeaders;

  /// Engine saves (PC and on-phone): 'preparing' or 'merging' while yt-dlp
  /// works, then 'saving' for the local copy. null for plain downloads.
  final String? phase;

  /// Phase-local fraction for conversion or engine diagnostics.
  final double? prepareFraction;

  double? get progressOrNull {
    if (status == DownloadStatus.completed) return 1;
    if (phase == 'merging' || phase == 'askTiktok') return null;
    if (phase == 'shareable') {
      final fraction = prepareFraction;
      return fraction != null && fraction.isFinite ? fraction.clamp(0.0, .99) : null;
    }
    final total = totalBytes;
    if (total == null || total <= 0 || receivedBytes < 0 || receivedBytes > total) return null;
    return (receivedBytes / total).clamp(0.0, .99);
  }

  int? get percent {
    if (status == DownloadStatus.completed) return 100;
    if (progressOrNull == null) return null;
    if (phase == 'shareable') return (progressOrNull! * 100).floor();
    return (receivedBytes * 100 ~/ totalBytes!).clamp(0, 99);
  }

  String get stageLabel {
    if (status != DownloadStatus.running) return status.label;
    return switch (phase) {
      'merging' => 'Merging video and audio',
      'saving' => 'Saving to device',
      'shareable' => 'Preparing for TikTok',
      'askTiktok' => 'Waiting for your choice',
      _ => receivedBytes == 0 && bytesPerSecond <= 0 ? 'Preparing' : 'Downloading',
    };
  }

  double get progress => progressOrNull ?? 0.0;

  Duration? get eta {
    if (!bytesPerSecond.isFinite || bytesPerSecond <= 0 || totalBytes == null || progressOrNull == null) {
      return null;
    }
    final remaining = totalBytes! - receivedBytes;
    if (remaining <= 0) {
      return Duration.zero;
    }
    return Duration(seconds: (remaining / bytesPerSecond).round());
  }

  DownloadTask copyWith({
    DownloadStatus? status,
    int? receivedBytes,
    int? totalBytes,
    double? bytesPerSecond,
    String? localPath,
    String? errorMessage,
    bool? supportsResume,
    String? downloadUrl,
    String? jobId,
    String? directUrl,
    Map<String, String>? requestHeaders,
    String? phase,
    double? prepareFraction,
    bool clearTotal = false,
    bool clearError = false,
    bool clearPhase = false,
    bool clearPrepareFraction = false,
  }) {
    return DownloadTask(
      id: id,
      sourceUrl: sourceUrl,
      downloadUrl: downloadUrl ?? this.downloadUrl,
      title: title,
      thumbnailUrl: thumbnailUrl,
      author: author,
      platform: platform,
      format: format,
      status: status ?? this.status,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: clearTotal ? null : totalBytes ?? this.totalBytes,
      bytesPerSecond: bytesPerSecond ?? this.bytesPerSecond,
      localPath: localPath ?? this.localPath,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      supportsResume: supportsResume ?? this.supportsResume,
      durationSeconds: durationSeconds,
      createdAt: createdAt,
      jobId: jobId ?? this.jobId,
      directUrl: directUrl ?? this.directUrl,
      requestHeaders: requestHeaders ?? this.requestHeaders,
      phase: clearPhase ? null : (phase ?? this.phase),
      prepareFraction: clearPhase || clearPrepareFraction ? null : (prepareFraction ?? this.prepareFraction),
    );
  }

  factory DownloadTask.fromMedia({
    required String id,
    required MediaInfo media,
    required MediaFormat format,
    required String downloadUrl,
    int? totalBytes,
    String? jobId,
    String? directUrl,
    Map<String, String>? requestHeaders,
  }) {
    return DownloadTask(
      id: id,
      sourceUrl: media.sourceUrl,
      downloadUrl: downloadUrl,
      jobId: jobId,
      directUrl: directUrl,
      requestHeaders: requestHeaders,
      title: media.title,
      thumbnailUrl: media.thumbnailUrl,
      author: media.author,
      platform: media.platform,
      format: format,
      status: DownloadStatus.queued,
      totalBytes: totalBytes ?? format.filesize,
      durationSeconds: media.durationSeconds,
      createdAt: DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'sourceUrl': sourceUrl,
      'downloadUrl': downloadUrl,
      'title': title,
      'thumbnailUrl': thumbnailUrl,
      'author': author,
      'platform': platform.id,
      'format': format.toJson(),
      'status': status.name,
      'receivedBytes': receivedBytes,
      'totalBytes': totalBytes,
      'localPath': localPath,
      'errorMessage': errorMessage,
      'supportsResume': supportsResume,
      'durationSeconds': durationSeconds,
      'createdAt': createdAt?.toIso8601String(),
      'jobId': jobId,
      'directUrl': directUrl,
      'requestHeaders': requestHeaders,
    };
  }

  factory DownloadTask.fromJson(Map<String, dynamic> json) {
    final headers = json['requestHeaders'];
    return DownloadTask(
      id: json['id'] as String? ?? '',
      sourceUrl: json['sourceUrl'] as String? ?? '',
      downloadUrl: json['downloadUrl'] as String? ?? '',
      title: json['title'] as String? ?? 'Video',
      thumbnailUrl: json['thumbnailUrl'] as String?,
      author: json['author'] as String?,
      platform: SocialPlatform.fromId(json['platform'] as String?),
      format: MediaFormat.fromJson(json['format'] is Map ? Map<String, dynamic>.from(json['format'] as Map) : const {}),
      status: DownloadStatus.fromName(json['status'] as String?),
      receivedBytes: json['receivedBytes'] as int? ?? 0,
      totalBytes: json['totalBytes'] as int?,
      localPath: json['localPath'] as String?,
      errorMessage: json['errorMessage'] as String?,
      supportsResume: json['supportsResume'] as bool? ?? false,
      durationSeconds: json['durationSeconds'] as int?,
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
      jobId: json['jobId'] as String?,
      directUrl: json['directUrl'] as String?,
      requestHeaders: headers is Map ? headers.map((key, value) => MapEntry('$key', '$value')) : null,
    );
  }

  @override
  List<Object?> get props => [
    id,
    sourceUrl,
    downloadUrl,
    title,
    thumbnailUrl,
    author,
    platform,
    format,
    status,
    receivedBytes,
    totalBytes,
    bytesPerSecond,
    localPath,
    errorMessage,
    supportsResume,
    durationSeconds,
    createdAt,
    jobId,
    directUrl,
    requestHeaders,
    jobId,
    phase,
    prepareFraction,
  ];
}
