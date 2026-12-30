import 'package:flutter/material.dart';
import 'package:social_save/shared/widgets/transfer_meter.dart';
import 'package:social_save/shared/widgets/brand_header.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/shared/models/download_status.dart';
import 'package:social_save/shared/models/download_task.dart';
import 'package:social_save/shared/models/media_format.dart';
import 'package:social_save/shared/models/social_platform.dart';

DownloadTask _task({
  DownloadStatus status = DownloadStatus.running,
  int receivedBytes = 0,
  int? totalBytes,
  String? phase,
  double? prepareFraction,
}) {
  return DownloadTask(
    id: 't1',
    sourceUrl: 'https://example.com/v',
    downloadUrl: 'https://example.com/f',
    title: 'Clip',
    platform: SocialPlatform.direct,
    format: const MediaFormat(id: 'original', quality: 'original', format: 'mp4'),
    status: status,
    receivedBytes: receivedBytes,
    totalBytes: totalBytes,
    phase: phase,
    prepareFraction: prepareFraction,
  );
}

void main() {
  testWidgets('compact ring uses measured bytes and has no false merge percentage', (tester) async {
    for (final phase in ['preparing', 'merging']) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 152,
              child: TransferMeter(
                task: _task(receivedBytes: 42, totalBytes: 100, phase: phase, prepareFraction: .96),
                ring: true,
              ),
            ),
          ),
        ),
      );
      expect(
        tester.widget<CircularProgressIndicator>(find.byType(CircularProgressIndicator)).value,
        phase == 'merging' ? null : .42,
      );
      expect(find.text('42%'), phase == 'merging' ? findsNothing : findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
  for (final width in [176, 240, 320, 390, 768, 1280]) {
    testWidgets('meter, controls and navigation at $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), width <= 240 ? width.toDouble() : 720);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      int selected = -1;
      for (final scale in [1.0, 2.0]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: scale == 1 ? ThemeData.light() : ThemeData.dark(),
            home: MediaQuery(
              data: MediaQueryData(size: tester.view.physicalSize, textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                bottomNavigationBar: StitchNavBar(index: 0, downloadBadge: 1, onSelect: (i) => selected = i),
                body: ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    TransferMeter(
                      detailed: true,
                      task: _task(receivedBytes: 500, totalBytes: 10000, prepareFraction: .96),
                    ),
                    AdaptiveActions(
                      first: FilledButton(onPressed: () {}, child: const Text('Pause')),
                      second: OutlinedButton(onPressed: () {}, child: const Text('Cancel')),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.text('5%'), findsOneWidget);
        expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, .05);
        if (width < 410) {
          await tester.tap(find.byTooltip('Downloads'));
          expect(selected, 2);
        }
      }
    });
  }
  testWidgets('unknown and merge stay indeterminate until completion', (tester) async {
    for (final task in [
      _task(receivedBytes: 400),
      _task(receivedBytes: 400, totalBytes: 400, phase: 'merging'),
      _task(status: DownloadStatus.completed),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: TransferMeter(task: task)),
        ),
      );
      final done = task.status == DownloadStatus.completed;
      expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, done ? 1.0 : null);
      expect(find.text('100%'), done ? findsOneWidget : findsNothing);
    }
  });
}
