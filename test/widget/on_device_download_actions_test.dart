import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/shared/widgets/error_banner.dart';

void main() {
  testWidgets('off-switch refusal offers Open Settings', (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(
            body: ErrorBanner(message: ErrorMessages.onDeviceDownloadsOff),
          ),
        ),
        GoRoute(
          path: '/settings',
          builder: (context, state) => const Scaffold(body: Text('Settings page')),
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    expect(find.text('Open Settings'), findsOneWidget);
    expect(find.text('Download latest APK'), findsNothing);
    await tester.tap(find.text('Open Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Settings page'), findsOneWidget);
  });

  testWidgets('legacy refusal offers the latest APK download', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ErrorBanner(message: ErrorMessages.onDeviceDownloadsOnly),
        ),
      ),
    );
    expect(find.text('Download latest APK'), findsOneWidget);
    expect(find.textContaining(ErrorMessages.latestAndroidApkUrl), findsOneWidget);
  });

  testWidgets('unsupported phones are not sent to the APK', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ErrorBanner(message: ErrorMessages.onDeviceDownloadsUnsupported),
        ),
      ),
    );
    expect(find.text('Download latest APK'), findsNothing);
    expect(find.text('Open Settings'), findsNothing);
  });
}
