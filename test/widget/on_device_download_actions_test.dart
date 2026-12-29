import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:social_save/core/di/providers.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/features/downloads/data/datasources/download_history_store.dart';
import 'package:social_save/features/settings/domain/entities/app_settings.dart';
import 'package:social_save/features/settings/presentation/screens/settings_screen.dart';
import 'package:social_save/shared/widgets/empty_state.dart';
import 'package:social_save/shared/widgets/error_banner.dart';
import 'package:social_save/shared/widgets/on_device_download_actions.dart';

import '../helpers/fakes.dart';

Future<void> _loadShotFont() async {
  final file = File('/tmp/toolchains/flutter344/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf');
  if (!file.existsSync()) return;
  final bytes = file.readAsBytesSync();
  final loader = FontLoader('Roboto')..addFont(Future.value(ByteData.view(bytes.buffer)));
  await loader.load();
  final icons = File('/tmp/toolchains/flutter344/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (icons.existsSync()) {
    final iconBytes = icons.readAsBytesSync();
    final iconLoader = FontLoader('MaterialIcons')
      ..addFont(Future.value(ByteData.view(iconBytes.buffer)));
    await iconLoader.load();
  }
}

Future<void> _savePng(WidgetTester tester, Finder finder, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(finder);
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) return;
    final dir = Directory('/opt/cursor/artifacts');
    if (!dir.existsSync()) return;
    File('${dir.path}/$name').writeAsBytesSync(bytes.buffer.asUint8List());
  });
}

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    OnDeviceSettingsFocus.take();
  });

  testWidgets('off-switch refusal shows one settings button and hides no URL', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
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
          builder: (context, state) => Scaffold(
            body: Text('focus=${state.uri.queryParameters['focus']}'),
          ),
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    expect(find.text('Turn on Download on this phone'), findsOneWidget);
    expect(find.text('Download the app'), findsNothing);
    expect(find.text('Open Settings'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('open-on-device-settings')));
    await tester.pumpAndSettle();
    expect(find.text('focus=on-device'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('legacy refusal shows one download button and hides the raw URL', (tester) async {
    const legacy =
        'This Social Save version cannot download videos on the phone. Install the latest APK: ${ErrorMessages.latestAndroidApkUrl}';
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ErrorBanner(message: legacy),
        ),
      ),
    );
    expect(find.text('Download the app'), findsOneWidget);
    expect(find.text('Turn on Download on this phone'), findsNothing);
    expect(find.textContaining(ErrorMessages.latestAndroidApkUrl), findsNothing);
    expect(find.textContaining('https://'), findsNothing);
  });

  testWidgets('this Android build sends the combined refusal to the setting', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ErrorBanner(message: ErrorMessages.onDeviceDownloadsOnly),
        ),
      ),
    );
    expect(find.text('Turn on Download on this phone'), findsOneWidget);
    expect(find.text('Download the app'), findsNothing);
    expect(find.textContaining('https://'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('unsupported phones get no settings or download button', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ErrorBanner(message: ErrorMessages.onDeviceDownloadsUnsupported),
        ),
      ),
    );
    expect(find.text('Download the app'), findsNothing);
    expect(find.text('Turn on Download on this phone'), findsNothing);
  });

  testWidgets('playlist empty state can show the refusal button', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EmptyState(
            icon: Icons.playlist_remove_rounded,
            title: 'Could not open this set',
            message: ErrorMessages.displayOnDeviceRefusal(
              'This Social Save version cannot download videos on the phone. Install the latest APK: ${ErrorMessages.latestAndroidApkUrl}',
            ),
            action: const OnDeviceDownloadActions(
              message:
                  'This Social Save version cannot download videos on the phone. Install the latest APK: ${ErrorMessages.latestAndroidApkUrl}',
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('download-latest-apk')), findsOneWidget);
    expect(find.textContaining('https://'), findsNothing);
  });

  testWidgets('settings focus opens Advanced and lands on the on-device switch', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => Scaffold(
            body: ErrorBanner(message: ErrorMessages.onDeviceDownloadsOff),
          ),
        ),
        GoRoute(
          path: '/settings',
          builder: (context, state) => const SettingsScreen(),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(FakeSettingsRepository()),
          initialSettingsProvider.overrideWithValue(const AppSettings()),
          downloadsRepositoryProvider.overrideWithValue(InMemoryDownloadHistoryStore()),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open-on-device-settings')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('Download on this phone (no server)'), findsOneWidget);
    expect(find.byKey(const ValueKey('phone-engine-switch')), findsOneWidget);
    expect(find.byKey(const ValueKey('phone-engine-highlight')), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('refusal banner and settings landing can be captured', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(_loadShotFont);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: RepaintBoundary(
              key: ValueKey('refusal-shot'),
              child: ErrorBanner(message: ErrorMessages.onDeviceDownloadsOff),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _savePng(tester, find.byKey(const ValueKey('refusal-shot')), 'refusal_button.png');

    final router = GoRouter(
      initialLocation: '/settings?focus=on-device',
      routes: [
        GoRoute(
          path: '/settings',
          builder: (context, state) => const RepaintBoundary(
            key: ValueKey('settings-shot'),
            child: SettingsScreen(),
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(FakeSettingsRepository()),
          initialSettingsProvider.overrideWithValue(const AppSettings()),
          downloadsRepositoryProvider.overrideWithValue(InMemoryDownloadHistoryStore()),
        ],
        child: MaterialApp.router(
          theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Download on this phone (no server)'), findsOneWidget);
    await _savePng(tester, find.byKey(const ValueKey('settings-shot')), 'settings_on_device_switch.png');
    debugDefaultTargetPlatformOverride = null;
  });
}
