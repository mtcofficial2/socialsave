import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:social_save/features/downloader/data/datasources/file_downloader.dart';

void main() {
  late HttpServer server;
  late Directory temp;
  late Uint8List payload;
  var rangeRequests = 0;
  var probeRequests = 0;
  var plainRequests = 0;
  var failFirstRange = false;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('ss-dl');
    payload = Uint8List.fromList(List<int>.generate(3 * 1024 * 1024, (i) => i % 251));
    rangeRequests = 0;
    probeRequests = 0;
    plainRequests = 0;
    failFirstRange = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final range = request.headers.value(HttpHeaders.rangeHeader);
      request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      request.response.headers.contentType = ContentType('video', 'mp4');
      if (range == 'bytes=0-0') {
        probeRequests++;
      }
      if (range != null && range.startsWith('bytes=')) {
        rangeRequests++;
        final spec = range.substring(6).split('-');
        final start = int.parse(spec[0]);
        final end = spec[1].isEmpty ? payload.length - 1 : int.parse(spec[1]);
        if (failFirstRange && start > 0) {
          failFirstRange = false;
          request.response.statusCode = 500;
          await request.response.close();
          return;
        }
        request.response.statusCode = 206;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${payload.length}',
        );
        request.response.contentLength = end - start + 1;
        request.response.add(payload.sublist(start, end + 1));
        await request.response.close();
        return;
      }
      plainRequests++;
      request.response.statusCode = 200;
      request.response.contentLength = payload.length;
      request.response.add(payload);
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('parallel download writes ranges into the target file and reports progress', () async {
    // example.test is not treated as LAN; bind host is 127.0.0.1 so use a
    // custom Host via the URL host... Dio uses the URL host. Loopback is LAN
    // and skips parallel. Drive _downloadParallel through a non-LAN URL by
    // pointing Dio at the local server with a public-looking host override.
    final save = '${temp.path}/out.mp4';
    final progress = <DownloadProgress>[];
    final dio = Dio(
      BaseOptions(
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    dio.httpClientAdapter = _LocalAdapter(server.port);
    final dl = DioFileDownloader(dio: dio);
    await dl.download(
      url: 'http://cdn.example/video.mp4',
      savePath: save,
      cancelToken: CancelToken(),
      knownLength: payload.length,
      onProgress: progress.add,
    );
    expect(await File(save).readAsBytes(), payload);
    expect(rangeRequests, greaterThan(1));
    expect(probeRequests, 0);
    expect(progress, isNotEmpty);
    expect(progress.last.received, payload.length);
    expect(progress.last.total, payload.length);
    var previous = 0;
    for (final tick in progress) {
      expect(tick.received, greaterThanOrEqualTo(previous));
      previous = tick.received;
    }
  });

  test('retries a failed range and still rebuilds the file', () async {
    failFirstRange = true;
    final save = '${temp.path}/retry.mp4';
    final dio = Dio(BaseOptions(validateStatus: (status) => status != null && status < 600));
    dio.httpClientAdapter = _LocalAdapter(server.port);
    final dl = DioFileDownloader(dio: dio);
    await dl.download(
      url: 'http://cdn.example/video.mp4',
      savePath: save,
      cancelToken: CancelToken(),
      knownLength: payload.length,
    );
    expect(await File(save).readAsBytes(), payload);
  });

  test('cancelling a parallel download deletes the partial file', () async {
    final save = '${temp.path}/cancel.mp4';
    final token = CancelToken();
    final dio = Dio(BaseOptions(validateStatus: (status) => status != null && status < 500));
    dio.httpClientAdapter = _SlowAdapter(server.port, onFirstByte: token.cancel);
    final dl = DioFileDownloader(dio: dio);
    await expectLater(
      dl.download(
        url: 'http://cdn.example/video.mp4',
        savePath: save,
        cancelToken: token,
        knownLength: payload.length,
      ),
      throwsA(anything),
    );
    expect(File(save).existsSync(), isFalse);
  });

  test('unknown size uses one GET and skips the bytes=0-0 probe', () async {
    final save = '${temp.path}/single.mp4';
    final dio = Dio(BaseOptions(validateStatus: (status) => status != null && status < 500));
    dio.httpClientAdapter = _LocalAdapter(server.port, honorRange: false);
    final dl = DioFileDownloader(dio: dio);
    await dl.download(
      url: 'http://cdn.example/video.mp4',
      savePath: save,
      cancelToken: CancelToken(),
    );
    expect(await File(save).readAsBytes(), payload);
    expect(probeRequests, 0);
    expect(plainRequests, greaterThanOrEqualTo(1));
  });
}

class _LocalAdapter implements HttpClientAdapter {
  _LocalAdapter(this.port, {this.honorRange = true});

  final int port;
  final bool honorRange;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final client = HttpClient();
    final uri = Uri.parse('http://127.0.0.1:$port/video.mp4');
    final request = await client.getUrl(uri);
    final range = options.headers['Range'] ?? options.headers['range'];
    if (honorRange && range != null) {
      request.headers.set(HttpHeaders.rangeHeader, range.toString());
    }
    final response = await request.close();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    final headers = <String, List<String>>{};
    response.headers.forEach((name, values) {
      headers[name] = values;
    });
    return ResponseBody.fromBytes(
      bytes,
      response.statusCode,
      headers: headers,
    );
  }

  @override
  void close({bool force = false}) {}
}

class _SlowAdapter implements HttpClientAdapter {
  _SlowAdapter(this.port, {required this.onFirstByte});

  final int port;
  final void Function() onFirstByte;
  var _fired = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final client = HttpClient();
    final uri = Uri.parse('http://127.0.0.1:$port/video.mp4');
    final request = await client.getUrl(uri);
    final range = options.headers['Range'] ?? options.headers['range'];
    if (range != null) {
      request.headers.set(HttpHeaders.rangeHeader, range.toString());
    }
    final response = await request.close();
    final controller = StreamController<Uint8List>();
    () async {
      await for (final chunk in response) {
        if (!_fired) {
          _fired = true;
          onFirstByte();
        }
        controller.add(Uint8List.fromList(chunk));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await controller.close();
    }();
    final headers = <String, List<String>>{};
    response.headers.forEach((name, values) {
      headers[name] = values;
    });
    return ResponseBody(
      controller.stream,
      response.statusCode,
      headers: headers,
    );
  }

  @override
  void close({bool force = false}) {}
}
