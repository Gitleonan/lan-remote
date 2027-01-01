import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_remote/update_download.dart';
import 'package:lan_remote/update_service.dart';

AvailableUpdate updateFor(List<int> bytes, {String? sha, int? size}) {
  return AvailableUpdate(
    version: '0.4.1',
    versionCode: 5,
    apkUrl: Uri.https(
      'github.com',
      '/Gitleonan/lan-remote/releases/download/v0.4.1/'
          'LAN-Remote-v0.4.1-arm64.apk',
    ),
    releaseUrl: Uri.https(
      'github.com',
      '/Gitleonan/lan-remote/releases/tag/v0.4.1',
    ),
    sha256: sha ?? (Sha256()..add(bytes)).digestHex(),
    size: size ?? bytes.length,
  );
}

void main() {
  group('Sha256', () {
    test('matches FIPS 180-4 vectors, including chunked input', () {
      expect(
        Sha256().digestHex(),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        (Sha256()..add(utf8.encode('abc'))).digestHex(),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      final chunked = Sha256();
      final message = utf8.encode(
        'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
      );
      for (var i = 0; i < message.length; i += 7) {
        chunked.add(message.sublist(i, (i + 7).clamp(0, message.length)));
      }
      expect(
        chunked.digestHex(),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
      final million = Sha256();
      final block = List<int>.filled(1000, 0x61);
      for (var i = 0; i < 1000; i++) {
        million.add(block);
      }
      expect(
        million.digestHex(),
        'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
      );
    });
  });

  group('UpdateCheckThrottle', () {
    const throttle = UpdateCheckThrottle();
    const hour = 60 * 60 * 1000;

    test('first check and stale checks run, fresh checks are skipped', () {
      expect(
        throttle.shouldCheck(lastCheckMs: null, nowMs: 100 * hour),
        isTrue,
      );
      expect(throttle.shouldCheck(lastCheckMs: 0, nowMs: 100 * hour), isTrue);
      expect(
        throttle.shouldCheck(lastCheckMs: 100 * hour, nowMs: 105 * hour),
        isFalse,
      );
      expect(
        throttle.shouldCheck(lastCheckMs: 100 * hour, nowMs: 106 * hour),
        isTrue,
      );
      // Clock moved backwards: do not suppress checks forever.
      expect(
        throttle.shouldCheck(lastCheckMs: 100 * hour, nowMs: 90 * hour),
        isTrue,
      );
    });
  });

  group('GithubApkDownloader', () {
    late Directory dir;
    final payload = utf8.encode('fake-apk-bytes-for-verification');

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('lan_remote_update_test');
    });
    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    GithubApkDownloader downloaderReturning(List<List<int>> chunks) {
      return GithubApkDownloader(
        opener: (_) async => Stream.fromIterable(chunks),
      );
    }

    test('verified download lands as the final APK with progress', () async {
      final progress = <double>[];
      final file =
          await downloaderReturning([
            payload.sublist(0, 10),
            payload.sublist(10),
          ]).download(
            updateFor(payload),
            dir,
            onProgress: (received, total) => progress.add(received / total),
          );
      expect(file.path, endsWith('LAN-Remote-v0.4.1-arm64.apk'));
      expect(await file.readAsBytes(), payload);
      expect(progress.last, 1.0);
      expect(await File('${file.path}.part').exists(), isFalse);
    });

    test('hash mismatch deletes the file and refuses install', () async {
      final badSha = (Sha256()..add(utf8.encode('other'))).digestHex();
      await expectLater(
        downloaderReturning([payload])
            .download(updateFor(payload, sha: badSha), dir),
        throwsA(
          isA<UpdateDownloadException>().having(
            (e) => e.failure,
            'failure',
            UpdateDownloadFailure.hashMismatch,
          ),
        ),
      );
      expect(await dir.list().toList(), isEmpty);
    });

    test('short and oversized downloads are rejected and deleted', () async {
      for (final size in [payload.length + 1, payload.length - 1]) {
        await expectLater(
          downloaderReturning([payload])
              .download(updateFor(payload, size: size), dir),
          throwsA(
            isA<UpdateDownloadException>().having(
              (e) => e.failure,
              'failure',
              UpdateDownloadFailure.sizeMismatch,
            ),
          ),
        );
        expect(await dir.list().toList(), isEmpty);
      }
    });

    test('cancellation deletes the partial file', () async {
      final token = UpdateCancelToken();
      final downloader = GithubApkDownloader(
        opener: (_) async =>
            Stream.fromIterable([payload.sublist(0, 5), payload.sublist(5)]),
      );
      await expectLater(
        downloader.download(
          updateFor(payload),
          dir,
          cancelToken: token,
          onProgress: (received, total) => token.cancel(),
        ),
        throwsA(
          isA<UpdateDownloadException>().having(
            (e) => e.failure,
            'failure',
            UpdateDownloadFailure.cancelled,
          ),
        ),
      );
      expect(await dir.list().toList(), isEmpty);
    });

    test('network failure is reported, nothing left behind', () async {
      final downloader = GithubApkDownloader(
        opener: (_) async => throw const SocketException('offline'),
      );
      await expectLater(
        downloader.download(updateFor(payload), dir),
        throwsA(
          isA<UpdateDownloadException>().having(
            (e) => e.failure,
            'failure',
            UpdateDownloadFailure.network,
          ),
        ),
      );
      expect(await dir.list().toList(), isEmpty);
    });
  });
}
