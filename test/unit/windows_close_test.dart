import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/core/constants/app_constants.dart';

void main() {
  test('Windows close quits instead of hiding to the tray', () {
    final tray = File('lib/features/library/desktop_tray.dart').readAsStringSync();
    expect(tray, contains('onWindowClose()'));
    expect(tray, contains('unawaited(_quit())'));
    expect(tray, isNot(contains('windowManager.hide()')));
    expect(tray, contains('LocalEngine.shutdown()'));
    expect(tray, contains("MenuItem(key: 'quit', label: 'Quit')"));
  });

  test('a second plain Windows launch focuses the open window', () {
    final main = File('windows/runner/main.cpp').readAsStringSync();
    expect(main, contains('SocialSaveMain'));
    expect(main, contains('FocusExistingInstance'));
    expect(main, contains('--phone-control'));
  });

  test('version is 1.0.136', () {
    expect(AppConstants.appVersion, '1.0.136');
  });
}
