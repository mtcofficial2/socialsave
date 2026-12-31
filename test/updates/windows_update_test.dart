import 'dart:io';
import 'package:social_save/features/updates/update_checker.dart';
import 'package:social_save/features/updates/update_card.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/features/updates/windows_release.dart';
import 'package:social_save/features/updates/windows_update.dart';

const path =
    'https://github.com/mtcofficial2/socialsave/releases/download/v1.0.142/SocialSave-Setup-1.0.142.exe';
final asset = {
  'name': 'SocialSave-Setup-1.0.142.exe',
  'state': 'uploaded',
  'browser_download_url': path,
  'size': 4,
  'digest': 'sha256:${sha256.convert([1, 2, 3, 4])}',
};
final data = <String, dynamic>{
  'tag_name': 'v1.0.142',
  'draft': false,
  'prerelease': false,
  'assets': [
    {'name': 'SocialSave.apk'},
    {'name': 'socialsave-engine.exe'},
    asset,
  ],
};
final release = WindowsRelease.select(data, '1.0.141')!;

class PreviewUpdater extends WindowsUpdater {
  @override
  WindowsUpdateState build() => const WindowsUpdateState(WindowsPhase.idle);
  void show(WindowsUpdateState next) => state = next;
  int checks = 0;
  @override
  Future<void> check({bool retry = false}) async {
    checks++;
    show(
      WindowsUpdateState(WindowsPhase.downloading, release: release, bytes: 1),
    );
  }
}

void main() {
  test('selects only the exact stable Windows setup for a newer release', () {
    expect(release.url, path);
    for (final v in ['1.0.142', '1.0.143']) {
      expect(WindowsRelease.select(data, v), isNull);
    }
    for (final override in [
      {'draft': true},
      {'prerelease': true},
      {'tag_name': 'v1.0.142-beta'},
      {
        'assets': [asset, asset],
      },
      {
        'assets': [
          {'name': 'socialsave-engine.exe'},
        ],
      },
    ]) {
      expect(WindowsRelease.select({...data, ...override}, '1.0.141'), isNull);
    }
  });
  test('fails closed on invalid hashes, size, origin or asset state', () {
    for (final change in [
      {'digest': null},
      {'digest': 'sha256:invalid'},
      {'size': 0},
      {'size': 2000000000},
      {'browser_download_url': path.replaceFirst('github.com', 'example.com')},
      {'state': 'starter'},
    ]) {
      expect(
        () => WindowsRelease.select({
          ...data,
          'assets': [
            {...asset, ...change},
          ],
        }, '1.0.141'),
        throwsFormatException,
      );
    }
  });
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('ss-update-test-');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  Future<File> save(Stream<List<int>> stream, {void Function(int)? progress}) =>
      release.download(dir, () async => stream, progress ?? (_) {}, () {});
  test('reports actual bytes and reuses only verified cache', () async {
    final bytes = <int>[];
    final f = await save(
      Stream.fromIterable([
        [1],
        [2, 3],
        [4],
      ]),
      progress: bytes.add,
    );
    expect(bytes, [1, 3, 4]);
    expect((await save(const Stream.empty())).path, f.path);
    await f.writeAsBytes([9, 9, 9, 9]);
    expect(
      await release.matches(await save(Stream.value([1, 2, 3, 4]))),
      isTrue,
    );
  });
  test(
    'truncated, oversized, corrupt and interrupted streams leave no installer',
    () async {
      for (final input in [
        [1, 2],
        [1, 2, 3, 4, 5],
        [1, 2, 3, 5],
      ]) {
        await expectLater(save(Stream.value(input)), throwsFormatException);
        expect(dir.listSync(), isEmpty);
      }
      await expectLater(
        save(Stream.error(const SocketException('offline'))),
        throwsA(isA<SocketException>()),
      );
      expect(dir.listSync(), isEmpty);
    },
  );
  test(
    'launch requires recheck and shutdown follows successful handoff only',
    () async {
      final f = await save(Stream.value([1, 2, 3, 4]));
      final events = <String>[];
      Future<void> quit() async {
        events.add('quit');
      }

      Future<void> fake(String exe, List<String> args) async {
        expect(exe, f.absolute.path);
        expect(args, ['/SILENT', '/NORESTART', '/SOCIALSAVEUPDATE=1']);
        events.add('launch');
      }

      await expectLater(
        release.install(f, (_, _) async {
          throw const ProcessException('test', []);
        }, quit),
        throwsA(isA<ProcessException>()),
      );
      expect(events, isEmpty);
      await release.install(f, fake, quit);
      expect(events, ['launch', 'quit']);
      await f.writeAsBytes([4, 3, 2, 1]);
      await expectLater(release.install(f, fake, quit), throwsFormatException);
      expect(events, ['launch', 'quit']);
    },
  );
  testWidgets(
    'Windows checks at launch and displays progress on Home',
    (tester) async {
      final preview = PreviewUpdater();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [windowsUpdateProvider.overrideWith(() => preview)],
          child: const MaterialApp(
            home: Scaffold(body: UpdateChecker(child: UpdateCard())),
          ),
        ),
      );
      await tester.pump();
      expect(preview.checks, 1);
      expect(find.text('Downloading update · 25%'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(find.text('Update download cancelled.'), findsOneWidget);
      await tester.tap(find.text('Retry download'));
      await tester.pump();
      expect(preview.checks, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
  testWidgets('only verified downloads show Update and Restart', (
    tester,
  ) async {
    final preview = PreviewUpdater();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [windowsUpdateProvider.overrideWith(() => preview)],
        child: const MaterialApp(home: Scaffold(body: WindowsUpdateCard())),
      ),
    );
    preview.show(
      WindowsUpdateState(WindowsPhase.downloading, release: release, bytes: 2),
    );
    await tester.pump();
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      .5,
    );
    expect(find.text('Update and Restart'), findsNothing);
    preview.show(WindowsUpdateState(WindowsPhase.verifying, release: release));
    await tester.pump();
    expect(find.text('Update and Restart'), findsNothing);
    preview.show(WindowsUpdateState(WindowsPhase.ready, release: release));
    await tester.pump();
    expect(find.text('Update and Restart'), findsOneWidget);
  });
}
