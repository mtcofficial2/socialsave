import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/core/engine/phone_engine.dart';
import 'package:social_save/features/downloader/data/repositories/on_device_media_repository.dart';
import 'package:social_save/core/errors/exceptions.dart';

import '../helpers/fakes.dart';

void main() {
  test('analyze refresh flag is accepted by repositories that refuse hosted downloads', () async {
    final repo = OnDeviceMediaRepository(hosted: MockMediaRepository());
    expect(
      () => repo.analyze('https://example.com/video.mp4', refresh: true),
      throwsA(isA<AppException>()),
    );
  });

  test('cached yt-dlp JSON still becomes the same preview formats', () {
    final media = PhoneEngine.parseInfo({
      'title': 'Me at the zoo',
      'webpage_url': 'https://www.youtube.com/watch?v=jNQXAC9IVRw',
      'duration': 19,
      'formats': [
        {
          'format_id': '18',
          'vcodec': 'avc1',
          'acodec': 'mp4a',
          'height': 360,
          'width': 480,
          'tbr': 500,
        },
      ],
    }, 'https://youtu.be/jNQXAC9IVRw');
    expect(media.title, 'Me at the zoo');
    expect(media.formats.map((f) => f.id), containsAll(['original', '360p', 'auto']));
  });

  test('a 1080x1920 Short is offered as 1080p, not 2160p', () {
    final media = PhoneEngine.parseInfo({
      'title': 'Short',
      'webpage_url': 'https://www.youtube.com/shorts/bCb0TGkGGaM',
      'formats': [
        {
          'format_id': '137',
          'vcodec': 'avc1',
          'acodec': 'none',
          'height': 1920,
          'width': 1080,
          'tbr': 2500,
        },
      ],
    }, 'https://www.youtube.com/shorts/bCb0TGkGGaM');
    expect(media.formats.map((f) => f.id), contains('1080p'));
    expect(media.formats.map((f) => f.id), isNot(contains('2160p')));
    final picked = media.formats.firstWhere((f) => f.id == '1080p');
    expect(picked.displayQuality, '1080p');
  });
}
