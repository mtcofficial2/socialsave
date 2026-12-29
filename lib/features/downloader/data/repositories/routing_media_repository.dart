import 'package:social_save/core/engine/phone_engine.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/core/errors/exceptions.dart';
import 'package:social_save/core/utils/url_validator.dart';
import 'package:social_save/features/downloader/domain/repositories/media_repository.dart';
import 'package:social_save/shared/models/download_ticket.dart';
import 'package:social_save/shared/models/media_info.dart';
import 'package:social_save/shared/models/platform_catalog.dart';
import 'package:social_save/shared/models/playlist_entry.dart';

/// Android: analyze, playlist, and save always run on the on-phone engine.
/// The hosted Render API no longer prepares videos. A 32-bit phone that
/// cannot run the engine gets a clear message instead of a server download.
class RoutingMediaRepository implements MediaRepository {
  RoutingMediaRepository({required this.hosted, required UrlValidator urlValidator})
      : _urlValidator = urlValidator;

  final MediaRepository hosted;
  final UrlValidator _urlValidator;

  String _valid(String url) {
    final result = _urlValidator.validate(url);
    if (!result.isValid || result.normalized == null) {
      throw AppException(
        code: AppErrorCode.invalidUrl,
        message: result.reason ?? ErrorMessages.invalidUrl,
      );
    }
    return result.normalized.toString();
  }

  Future<void> _requirePhoneEngine() async {
    if (!await PhoneEngine.canRunOnThisPhone()) {
      throw const AppException(
        code: AppErrorCode.platformUnavailable,
        message: ErrorMessages.onDeviceDownloadsUnsupported,
      );
    }
    // Honor the Settings switch locally. Hosted video downloads stay off.
    if (!await PhoneEngine.isEnabled()) {
      throw const AppException(
        code: AppErrorCode.platformUnavailable,
        message: ErrorMessages.onDeviceDownloadsOff,
      );
    }
  }

  @override
  Future<MediaInfo> analyze(String url, {bool refresh = false}) async {
    await _requirePhoneEngine();
    return PhoneEngine.analyze(_valid(url), refresh: refresh);
  }

  @override
  Future<DownloadTicket> requestDownload({required String url, required String formatId}) async {
    await _requirePhoneEngine();
    return PhoneEngine.start(url: _valid(url), formatId: formatId);
  }

  @override
  Future<DownloadJobStatus> getJobStatus(String jobId) {
    if (jobId.startsWith(PhoneEngine.jobPrefix)) return PhoneEngine.job(jobId);
    throw const AppException(
      code: AppErrorCode.platformUnavailable,
      message: ErrorMessages.onDeviceDownloadsOff,
    );
  }

  @override
  Future<List<PlatformCapability>> getPlatforms() => hosted.getPlatforms();

  @override
  Future<List<PlaylistEntry>> playlist(String url) async {
    return (await playlistPage(url)).items;
  }

  @override
  Future<PlaylistPage> playlistPage(String url) async {
    await _requirePhoneEngine();
    return PhoneEngine.playlistPage(_valid(url));
  }

  @override
  Future<String> summarize({required String title, String? author, String? sourceUrl}) =>
      hosted.summarize(title: title, author: author, sourceUrl: sourceUrl);

  @override
  Future<String> createPair(List<Map<String, String>> items) => hosted.createPair(items);
}

/// True when a TikTok-ready save should try the on-phone engine while the
/// Settings switch stays off. The switch-on path is decided separately.
bool tiktokPhoneFastPath({
  required String formatId,
  required bool supported,
  required bool gaveUp,
  required bool serverOnce,
}) {
  return formatId.endsWith('+tt') && supported && !gaveUp && !serverOnce;
}

/// Format id for the hosted API. That API has no TikTok-ready flag.
/// Yes on Auto, Best, or Original asks for the 1080p H.264 file the
/// in-app rewrite already makes. An explicit height stays that height.
/// A download without `+tt` is unchanged, so Best and Original stay uncapped.
String hostedFormatId(String id) {
  const mark = '+tt';
  if (!id.endsWith(mark)) return id;
  switch (id.substring(0, id.length - mark.length)) {
    case '':
    case 'auto':
    case 'best':
    case 'original':
    case 'default':
      return '1080p';
    default:
      return id.substring(0, id.length - mark.length);
  }
}
