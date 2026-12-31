import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/features/updates/windows_release.dart';

void main() {
  test(
    'live GitHub download smoke check without execution',
    () async {
      final dir = await Directory.systemTemp.createTemp('ss-download-test-');
      addTearDown(() async {
        await dir.delete(recursive: true);
      });
      final item = (await checkWindowsRelease('1.0.139'))!;
      final progress = <int>[];
      final file = await fetchWindowsRelease(
        item,
        CancelToken(),
        progress.add,
        () {},
        directory: dir,
      );
      expect(progress.last, item.size);
      expect(progress.length, greaterThan(1));
      expect(await item.matches(file), isTrue);
      // ignore: avoid_print
      print(
        'Verified ${item.version} in ${progress.length} chunks, ${item.size} bytes',
      );
    },
    skip: !const bool.fromEnvironment('SOCIALSAVE_LIVE_UPDATE_TEST'),
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
