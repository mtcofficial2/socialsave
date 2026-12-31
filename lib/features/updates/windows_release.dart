import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'release_version.dart';

const latestSocialSave =
    'https://api.github.com/repos/mtcofficial2/socialsave/releases/latest';

class WindowsRelease {
  WindowsRelease._(this.version, this.url, this.size, this.digest);
  final String version;
  final String url;
  final int size;
  final String digest;

  static WindowsRelease? select(Map<String, dynamic> data, String current) {
    if (data['draft'] != false || data['prerelease'] != false) return null;
    final tag = data['tag_name'];
    if (tag is! String || !RegExp(r'^v\d+\.\d+\.\d+$').hasMatch(tag)) {
      return null;
    }
    final version = ReleaseVersion.parse(tag);
    final installed = ReleaseVersion.parse(current);
    if (version == null || installed == null || !(version > installed)) {
      return null;
    }
    final name = 'SocialSave-Setup-$version.exe';
    final expected =
        'https://github.com/mtcofficial2/socialsave/releases/download/$tag/$name';
    final files = data['assets'];
    if (files is! List) return null;
    final matches = files.whereType<Map<String, dynamic>>().where(
      (a) => a['name'] == name,
    );
    if (matches.length != 1) return null;
    final asset = matches.single;
    final size = asset['size'];
    final digest = asset['digest'];
    if (asset['state'] != 'uploaded' ||
        asset['browser_download_url'] != expected ||
        size is! int ||
        size <= 0 ||
        size > 1024 * 1024 * 1024 ||
        digest is! String ||
        !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('Invalid Windows release metadata');
    }
    return WindowsRelease._(
      version.toString(),
      expected,
      size,
      digest.substring(7),
    );
  }

  Future<bool> matches(File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != size) {
      return false;
    }
    return (await sha256.bind(file.openRead()).single).toString() == digest;
  }

  Future<File> download(
    Directory cache,
    Future<Stream<List<int>>> Function() open,
    void Function(int bytes) progress,
    void Function() verifying,
  ) async {
    await cache.create(recursive: true);
    final file = File('${cache.path}/SocialSave-Setup.exe');
    if (await matches(file)) return file;
    final dir = await cache.createTemp('partial-');
    final partial = File('${dir.path}/installer.part');
    try {
      final input = await open();
      var count = 0;
      final output = await partial.open(mode: FileMode.write);
      try {
        await for (final chunk in input.timeout(const Duration(seconds: 45))) {
          if (count + chunk.length > size) {
            throw const FormatException('Oversized installer');
          }
          await output.writeFrom(chunk);
          count += chunk.length;
          progress(count);
        }
      } finally {
        await output.close();
      }
      verifying();
      if (count != size || !await matches(partial)) {
        throw const FormatException('Invalid installer');
      }
      return await partial.rename(file.path);
    } finally {
      // Only the temporary directory created for this attempt.
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        /* locked by Windows */
      }
    }
  }

  Future<void> install(
    File file,
    Future<void> Function(String, List<String>) launch,
    Future<void> Function() quit,
  ) async {
    if (!await matches(file)) throw const FormatException('Installer changed');
    await launch(file.absolute.path, const [
      '/SILENT',
      '/NORESTART',
      '/SOCIALSAVEUPDATE=1',
    ]);
    await quit();
  }
}

Future<WindowsRelease?> checkWindowsRelease(String current) async {
  final client = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 15),
      followRedirects: false,
      headers: const {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'SocialSave',
      },
    ),
  );
  try {
    final response = await client.get<Map<String, dynamic>>(latestSocialSave);
    return WindowsRelease.select(response.data!, current);
  } finally {
    client.close(force: true);
  }
}

Future<File> fetchWindowsRelease(
  WindowsRelease release,
  CancelToken cancel,
  void Function(int) progress,
  void Function() verifying, {
  Directory? directory,
}) async {
  final cache =
      directory ??
      Directory('${(await getApplicationCacheDirectory()).path}/updates');
  final client = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 45),
      responseType: ResponseType.stream,
      headers: const {
        'User-Agent': 'SocialSave',
        'Accept-Encoding': 'identity',
      },
    ),
  );
  try {
    return await release.download(
      cache,
      () async {
        final response = await client.get<ResponseBody>(
          release.url,
          cancelToken: cancel,
        );
        if (response.statusCode != 200 || response.realUri.scheme != 'https') {
          throw const FormatException('Invalid download response');
        }
        return response.data!.stream;
      },
      progress,
      verifying,
    );
  } finally {
    client.close(force: true);
  }
}
