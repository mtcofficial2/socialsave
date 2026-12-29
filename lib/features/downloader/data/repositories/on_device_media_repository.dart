import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/core/errors/exceptions.dart';
import 'package:social_save/features/downloader/domain/repositories/media_repository.dart';
import 'package:social_save/shared/models/download_ticket.dart';
import 'package:social_save/shared/models/media_info.dart';
import 'package:social_save/shared/models/platform_catalog.dart';
import 'package:social_save/shared/models/playlist_entry.dart';

/// Web and other platforms that cannot run the phone or Windows engine.
/// Chat, pairing, and summaries still use [hosted]. Video analyze and
/// download never go to the Render API.
class OnDeviceMediaRepository implements MediaRepository {
  OnDeviceMediaRepository({required this.hosted});

  final MediaRepository hosted;

  Never _refuse() {
    throw const AppException(
      code: AppErrorCode.platformUnavailable,
      message: ErrorMessages.onDeviceDownloadsOnly,
    );
  }

  @override
  Future<MediaInfo> analyze(String url, {bool refresh = false}) async => _refuse();

  @override
  Future<DownloadTicket> requestDownload({
    required String url,
    required String formatId,
  }) async =>
      _refuse();

  @override
  Future<DownloadJobStatus> getJobStatus(String jobId) async => _refuse();

  @override
  Future<List<PlatformCapability>> getPlatforms() => hosted.getPlatforms();

  @override
  Future<List<PlaylistEntry>> playlist(String url) async => _refuse();

  @override
  Future<PlaylistPage> playlistPage(String url) async => _refuse();

  @override
  Future<String> summarize({
    required String title,
    String? author,
    String? sourceUrl,
  }) =>
      hosted.summarize(title: title, author: author, sourceUrl: sourceUrl);

  @override
  Future<String> createPair(List<Map<String, String>> items) =>
      hosted.createPair(items);
}
