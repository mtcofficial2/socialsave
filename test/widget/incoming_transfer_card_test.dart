import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/core/theme/app_colors.dart';
import 'package:social_save/features/chat/chat_alerts.dart';
import 'package:social_save/features/library/nearby_service.dart';
import 'package:social_save/features/library/nearby_ui.dart';
import 'package:social_save/features/library/session_ui.dart';
import 'package:social_save/shared/widgets/app_floating_overlay.dart';

/// Same slot as [SocialSaveApp]: floating controls live in MaterialApp.builder,
/// outside the navigator that owns the route Overlay.
Widget _builderApp({
  required Widget overlayChild,
  required VoidCallback onPageTap,
}) {
  return MaterialApp(
    theme: ThemeData(useMaterial3: true, colorScheme: AppColors.darkScheme()),
    builder: (context, child) {
      return Stack(
        fit: StackFit.expand,
        children: [
          if (child != null) Positioned.fill(child: child),
          Positioned.fill(child: overlayChild),
        ],
      );
    },
    home: Scaffold(
      body: Align(
        alignment: Alignment.topCenter,
        child: TextButton(
          onPressed: onPageTap,
          child: const Text('Preview action'),
        ),
      ),
    ),
  );
}

Widget _appOverlayStack() {
  return const AppFloatingOverlay(
    child: Stack(
      fit: StackFit.expand,
      children: [
        NearbyIncomingCard(),
        SessionPill(),
        Positioned(top: 0, left: 0, right: 0, child: ChatOutgoingBar()),
      ],
    ),
  );
}

void main() {
  tearDown(() => NearbyService.incoming.value = null);

  test('app builder mounts the floating controls inside AppFloatingOverlay', () {
    final app = File('lib/app.dart').readAsStringSync();
    final overlayAt = app.indexOf('AppFloatingOverlay(');
    expect(overlayAt, greaterThan(0));
    final overlayBlock = app.substring(overlayAt);
    expect(overlayBlock, contains('NearbyIncomingCard()'));
    expect(overlayBlock, contains('SessionPill()'));
    expect(overlayBlock, contains('ChatAlertHost()'));
    expect(overlayBlock, contains('_ReturnReminderHost()'));
    expect(overlayBlock, contains('ChatOutgoingBar()'));
  });

  testWidgets(
    'incoming card in MaterialApp.builder throws without an Overlay',
    (tester) async {
      NearbyService.incoming.value = const IncomingProgress(
        fromName: 'Phone',
        fileName: 'clip.mp4',
        received: 100,
        total: 100,
        done: true,
      );

      final errors = <String>[];
      final previous = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details.exceptionAsString());
      };
      addTearDown(() => FlutterError.onError = previous);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: AppColors.darkScheme(),
          ),
          builder: (context, child) {
            return Stack(
              fit: StackFit.expand,
              children: [
                ?child,
                const NearbyIncomingCard(),
              ],
            );
          },
          home: const Scaffold(body: Text('Preview')),
        ),
      );
      await tester.pump();
      FlutterError.onError = previous;
      while (tester.takeException() != null) {}

      expect(errors.join('\n'), contains('No Overlay widget found'));
      expect(find.byType(ErrorWidget), findsOneWidget);
    },
  );

  testWidgets(
    'builder overlay keeps the incoming card short and leaves the page tappable',
    (tester) async {
      tester.view.physicalSize = const Size(1232, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var pageTaps = 0;
      NearbyService.incoming.value = const IncomingProgress(
        fromName: 'Phone',
        fileName: 'clip.mp4',
        received: 20,
        total: 100,
      );

      await tester.pumpWidget(
        _builderApp(
          overlayChild: _appOverlayStack(),
          onPageTap: () => pageTaps++,
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.textContaining('Receiving from Phone'), findsOneWidget);
      expect(find.byKey(const ValueKey('incoming-cancel')), findsOneWidget);

      final card = tester.getRect(
        find.ancestor(
          of: find.textContaining('Receiving from Phone'),
          matching: find.byType(Material),
        ).first,
      );
      expect(card.width, lessThanOrEqualTo(520));
      expect(card.height, lessThan(160));
      expect(card.bottom, closeTo(720 - 96, 1));
      expect(card.center.dx, closeTo(1232 / 2, 1));

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(
        tester.getCenter(find.byKey(const ValueKey('incoming-cancel'))),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(find.text('Cancel'), findsOneWidget);

      await tester.tap(find.text('Preview action'));
      await tester.pump();
      expect(pageTaps, 1);

      await tester.tap(find.byKey(const ValueKey('incoming-cancel')));
      await tester.pump();

      expect(NearbyService.incoming.value, isNull);
      expect(find.textContaining('Receiving from Phone'), findsNothing);
      expect(find.byType(ErrorWidget), findsNothing);
    },
  );

  testWidgets('finished incoming card Close tooltip builds in the builder overlay', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1232, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    NearbyService.incoming.value = const IncomingProgress(
      fromName: 'Phone',
      fileName: 'clip.mp4',
      received: 100,
      total: 100,
      done: true,
    );

    await tester.pumpWidget(
      _builderApp(overlayChild: _appOverlayStack(), onPageTap: () {}),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Close'), findsOneWidget);
    expect(find.byType(ErrorWidget), findsNothing);

    final card = tester.getRect(find.byType(Material).last);
    expect(card.height, lessThan(160));
    expect(card.width, lessThanOrEqualTo(520));
  });
}
