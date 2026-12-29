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
}
