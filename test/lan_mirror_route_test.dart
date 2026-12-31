import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/features/library/lan_mirror.dart';
import 'package:social_save/features/library/nearby_service.dart';

void main() {
  final now = DateTime.utc(2026, 12, 31);
  NearbyDevice route(
    String host, {
    String link = 'wifi',
    int age = 0,
    int port = 47325,
    String kind = 'pc',
  }) => NearbyDevice(
    id: 'same',
    name: 'Desktop',
    kind: kind,
    host: host,
    port: port,
    lastSeen: now.subtract(Duration(seconds: age)),
    link: link,
  );

  test('mirror keeps the reachable PC even when USB outranks Wi-Fi', () {
    final wifi = route('192.168.100.4');
    final usb = route('127.0.0.1', link: 'usb', port: 47326);
    expect(usb.rank, greaterThan(wifi.rank));
    expect(mirrorComputers([usb, wifi], now), [wifi]);
    expect(mirrorComputers([usb], now), isEmpty);
  });

  test('avoid stale, loopback, public and malformed destinations', () {
    expect(
      mirrorComputers([
        route('10.0.0.1', age: 9),
        route('127.0.0.1'),
        route('::1'),
        route('192.168.0.2', port: 0),
        route('192.168.0.5', kind: 'phone'),
        route('example.invalid'),
        route('203.0.113.1'),
      ], now),
      isEmpty,
    );
    final cable = route('192.168.42.1', link: 'cable');
    expect(mirrorComputers([cable], now), [cable]);
  });

  test('a stopped cast cannot stop the next video', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = HttpClient();
    final opened = <MirrorPlay>[];
    LanMirror.onOpen = opened.add;
    addTearDown(() async {
      LanMirror.onOpen = null;
      client.close(force: true);
      await server.close(force: true);
    });
    server.listen((request) async {
      await LanMirror.serve(request, request.uri.pathSegments);
    });
    Future<int> send(String token, {bool stop = false}) async {
      final request = await client.post(
        '127.0.0.1',
        server.port,
        stop ? '/mirror/cmd' : '/mirror',
      );
      request.write(
        jsonEncode({'token': token, 'port': 47325, if (stop) 'action': 'stop'}),
      );
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode;
    }

    const first = 'FirstCastToken1234';
    const second = 'SecondCastToken123';
    expect(await send(first), 200);
    expect(await send(first, stop: true), 200);
    expect(LanMirror.pending?.action, 'stop');
    expect(await send(first, stop: true), 403);
    expect(await send(second), 200);
    expect(LanMirror.pending, isNull);
    expect(await send(first, stop: true), 403);
    expect(opened.last.url, 'http://127.0.0.1:47325/m/$second/video.mp4');
    expect(await send(second, stop: true), 200);
  });
}
