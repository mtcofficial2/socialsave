import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/core/engine/phone_engine.dart';
import 'package:social_save/core/errors/error_mapper.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/core/errors/exceptions.dart';
import 'package:social_save/features/downloader/data/repositories/on_device_media_repository.dart';

import '../helpers/fakes.dart';

void main() {
  test('hosted download shutdown message is shown from the API envelope', () {
    const mapper = ErrorMapper();
    final error = mapper.fromStatus(410, {
      'success': false,
      'error': {
        'code': 'platform_unavailable',
        'message': ErrorMessages.onDeviceDownloadsOnly,
      },
    });
    expect(error.code, AppErrorCode.platformUnavailable);
    expect(error.message, ErrorMessages.onDeviceDownloadsOnly);
  });

  test('web and other hosts refuse analyze without calling Render', () async {
    final repo = OnDeviceMediaRepository(hosted: MockMediaRepository());
    expect(
      () => repo.analyze('https://example.com/video.mp4'),
      throwsA(
        isA<AppException>().having(
          (e) => e.message,
          'message',
          ErrorMessages.onDeviceDownloadsOnly,
        ),
      ),
    );
    expect(ErrorMessages.onDeviceDownloadsOnly, contains(ErrorMessages.latestAndroidApkUrl));
    expect(ErrorMessages.onDeviceDownloadsOff, contains('Open Settings'));
    expect(ErrorMessages.onDeviceDownloadsUnsupported, isNot(contains(ErrorMessages.latestAndroidApkUrl)));
  });

  test('phone playlist JSON becomes public watch links', () {
    final page = PhoneEngine.parsePlaylist('''
{"_type":"playlist","title":"Mix","channel":"Ada","entries":[
  {"title":"One","url":"https://example.com/1","duration":12},
  {"title":"Skip","url":"not-a-link"}
]}
''', 'https://example.com/list');
    expect(page.items, hasLength(1));
    expect(page.items.first.url, 'https://example.com/1');
    expect(page.name, 'Ada');
  });
}
