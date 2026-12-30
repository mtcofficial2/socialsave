import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/core/theme/app_colors.dart';
import 'package:social_save/features/library/nearby_service.dart';
import 'package:social_save/features/library/nearby_ui.dart';

void main() {
  tearDown(() => NearbyService.incoming.value = null);

  testWidgets('incoming transfer card stays a short bar and can be cancelled', (tester) async {
    tester.view.physicalSize = const Size(1232, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    NearbyService.incoming.value = const IncomingProgress(
      fromName: 'Phone',
      fileName: 'clip.mp4',
      received: 20,
      total: 100,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true, colorScheme: AppColors.darkScheme()),
        home: const Stack(
          fit: StackFit.expand,
          children: [
            SizedBox.expand(),
            NearbyIncomingCard(),
          ],
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Receiving from Phone'), findsOneWidget);
    expect(find.byKey(const ValueKey('incoming-cancel')), findsOneWidget);

    final card = tester.getSize(find.byType(Material).last);
    expect(card.width, lessThanOrEqualTo(520));
    expect(card.height, lessThan(160));

    await tester.tap(find.byKey(const ValueKey('incoming-cancel')));
    await tester.pump();

    expect(NearbyService.incoming.value, isNull);
    expect(find.textContaining('Receiving from Phone'), findsNothing);
  });
}
