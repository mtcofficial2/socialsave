import 'package:social_save/shared/models/download_ticket.dart';
import 'package:social_save/shared/models/media_info.dart';
import 'package:social_save/shared/models/platform_catalog.dart';
import 'package:social_save/shared/models/playlist_entry.dart';

abstract class MediaRepository {
  /// [refresh] skips a recent on-device lookup so Retry can fetch again.
  Future<MediaInfo> analyze(String url, {bool refresh = false});

  Future<DownloadTicket> requestDownload({
    required String url,
    required String formatId,
  });

  Future<DownloadJobStatus> getJobStatus(String jobId);

  Future<List<PlatformCapability>> getPlatforms();

  Future<List<PlaylistEntry>> playlist(String url);

  Future<PlaylistPage> playlistPage(String url);

  Future<String> summarize({
    required String title,
    String? author,
    String? sourceUrl,
  });

  Future<String> createPair(List<Map<String, String>> items);
}
