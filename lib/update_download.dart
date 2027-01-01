import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'update_service.dart';

/// Pure-Dart SHA-256 (FIPS 180-4). The project intentionally has no crypto
/// dependency; this is only used to verify a downloaded update APK against
/// the already-validated release manifest before installation is offered.
class Sha256 {
  Sha256() {
    _state.setAll(0, _initial);
  }

  static const _initial = [
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ];
  static const _k = [
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  final _state = Uint32List(8);
  final _block = Uint8List(64);
  int _blockLength = 0;
  int _totalLength = 0;
  bool _finished = false;

  void add(List<int> data) {
    if (_finished) throw StateError('Sha256 already finished');
    _totalLength += data.length;
    var offset = 0;
    if (_blockLength > 0) {
      final take = data.length < 64 - _blockLength
          ? data.length
          : 64 - _blockLength;
      _block.setRange(_blockLength, _blockLength + take, data);
      _blockLength += take;
      offset += take;
      if (_blockLength == 64) {
        _compress(_block, 0);
        _blockLength = 0;
      }
    }
    while (offset + 64 <= data.length) {
      _compress(data, offset);
      offset += 64;
    }
    if (offset < data.length) {
      _block.setRange(0, data.length - offset, data, offset);
      _blockLength = data.length - offset;
    }
  }

  /// Lowercase hex digest. May only be called once.
  String digestHex() {
    if (_finished) throw StateError('Sha256 already finished');
    _finished = true;
    final bitLength = _totalLength * 8;
    final padding = <int>[0x80];
    while ((_totalLength + padding.length) % 64 != 56) {
      padding.add(0);
    }
    for (var shift = 56; shift >= 0; shift -= 8) {
      padding.add((bitLength >> shift) & 0xff);
    }
    // Feed padding without touching _totalLength bookkeeping again.
    var offset = 0;
    while (offset < padding.length) {
      final take = padding.length - offset < 64 - _blockLength
          ? padding.length - offset
          : 64 - _blockLength;
      _block.setRange(_blockLength, _blockLength + take, padding, offset);
      _blockLength += take;
      offset += take;
      if (_blockLength == 64) {
        _compress(_block, 0);
        _blockLength = 0;
      }
    }
    return _state.map((word) => word.toRadixString(16).padLeft(8, '0')).join();
  }

  void _compress(List<int> data, int offset) {
    final w = Uint32List(64);
    for (var i = 0; i < 16; i++) {
      final j = offset + i * 4;
      w[i] =
          (data[j] << 24) |
          (data[j + 1] << 16) |
          (data[j + 2] << 8) |
          data[j + 3];
    }
    int rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xffffffff;
    for (var i = 16; i < 64; i++) {
      final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }
    var a = _state[0], b = _state[1], c = _state[2], d = _state[3];
    var e = _state[4], f = _state[5], g = _state[6], h = _state[7];
    for (var i = 0; i < 64; i++) {
      final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final ch = (e & f) ^ (~e & g);
      final temp1 = (h + s1 + ch + _k[i] + w[i]) & 0xffffffff;
      final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xffffffff;
      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }
    _state[0] = (_state[0] + a) & 0xffffffff;
    _state[1] = (_state[1] + b) & 0xffffffff;
    _state[2] = (_state[2] + c) & 0xffffffff;
    _state[3] = (_state[3] + d) & 0xffffffff;
    _state[4] = (_state[4] + e) & 0xffffffff;
    _state[5] = (_state[5] + f) & 0xffffffff;
    _state[6] = (_state[6] + g) & 0xffffffff;
    _state[7] = (_state[7] + h) & 0xffffffff;
  }
}

/// Startup update checks run at most once per [interval]; manual checks from
/// the About page always run. Pure logic so it is unit-testable.
class UpdateCheckThrottle {
  const UpdateCheckThrottle({this.interval = const Duration(hours: 6)});

  final Duration interval;

  bool shouldCheck({required int? lastCheckMs, required int nowMs}) {
    if (lastCheckMs == null || lastCheckMs <= 0) return true;
    // A clock moved backwards must not suppress checks forever.
    if (nowMs < lastCheckMs) return true;
    return nowMs - lastCheckMs >= interval.inMilliseconds;
  }
}

enum UpdateDownloadFailure {
  network,
  cancelled,
  sizeMismatch,
  hashMismatch,
  invalidSource,
}

class UpdateDownloadException implements Exception {
  const UpdateDownloadException(this.failure);
  final UpdateDownloadFailure failure;
}

class UpdateCancelToken {
  bool _cancelled = false;
  bool get cancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// Opens a byte stream for [url]. Injected in tests; production uses the
/// HTTPS host allowlist in [GithubApkDownloader].
typedef ApkStreamOpener = Future<Stream<List<int>>> Function(Uri url);

abstract class ApkDownloader {
  /// Downloads [update] into [directory], verifying exact size and SHA-256
  /// from the validated manifest. On any mismatch or cancellation the
  /// partial file is deleted and [UpdateDownloadException] is thrown; a
  /// returned file is the only thing that may be handed to the installer.
  Future<File> download(
    AvailableUpdate update,
    Directory directory, {
    void Function(int received, int total)? onProgress,
    UpdateCancelToken? cancelToken,
  });
}

class GithubApkDownloader implements ApkDownloader {
  GithubApkDownloader({ApkStreamOpener? opener}) : _opener = opener;

  final ApkStreamOpener? _opener;

  /// Same release-asset hosts the update check already trusts.
  static const assetHosts = GithubUpdateTransport.assetHosts;
  static const _connectTimeout = Duration(seconds: 15);
  static const _idleTimeout = Duration(seconds: 30);

  @override
  Future<File> download(
    AvailableUpdate update,
    Directory directory, {
    void Function(int received, int total)? onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    if (update.size <= 0 || update.size > 250 * 1024 * 1024) {
      throw const UpdateDownloadException(UpdateDownloadFailure.invalidSource);
    }
    await directory.create(recursive: true);
    final file = File(
      '${directory.path}/LAN-Remote-v${update.version}-arm64.apk',
    );
    final partial = File('${file.path}.part');
    for (final stale in [file, partial]) {
      if (await stale.exists()) await stale.delete();
    }
    final hash = Sha256();
    var received = 0;
    IOSink? sink;
    try {
      final stream = await (_opener ?? _openHttps)(update.apkUrl);
      sink = partial.openWrite();
      await for (final chunk in stream.timeout(_idleTimeout)) {
        if (cancelToken?.cancelled ?? false) {
          throw const UpdateDownloadException(UpdateDownloadFailure.cancelled);
        }
        received += chunk.length;
        if (received > update.size) {
          throw const UpdateDownloadException(
            UpdateDownloadFailure.sizeMismatch,
          );
        }
        hash.add(chunk);
        sink.add(chunk);
        onProgress?.call(received, update.size);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (cancelToken?.cancelled ?? false) {
        throw const UpdateDownloadException(UpdateDownloadFailure.cancelled);
      }
      if (received != update.size) {
        throw const UpdateDownloadException(UpdateDownloadFailure.sizeMismatch);
      }
      if (hash.digestHex() != update.sha256) {
        throw const UpdateDownloadException(UpdateDownloadFailure.hashMismatch);
      }
      return await partial.rename(file.path);
    } on UpdateDownloadException {
      await _discard(sink, partial);
      rethrow;
    } catch (_) {
      await _discard(sink, partial);
      throw const UpdateDownloadException(UpdateDownloadFailure.network);
    }
  }

  Future<void> _discard(IOSink? sink, File partial) async {
    try {
      await sink?.close();
    } catch (_) {}
    try {
      if (await partial.exists()) await partial.delete();
    } catch (_) {}
  }

  /// HTTPS only, allowlisted hosts, redirects re-validated per hop, no
  /// credentials or device data in headers. Mirrors GithubUpdateTransport.
  Future<Stream<List<int>>> _openHttps(Uri url) async {
    final client = HttpClient()..connectionTimeout = _connectTimeout;
    var current = url;
    try {
      for (var attempt = 0; attempt < 4; attempt++) {
        if (current.scheme != 'https' ||
            current.port != 443 ||
            current.userInfo.isNotEmpty ||
            current.hasFragment ||
            !assetHosts.contains(current.host)) {
          throw const UpdateDownloadException(
            UpdateDownloadFailure.invalidSource,
          );
        }
        final req = await client.getUrl(current).timeout(_connectTimeout);
        req.followRedirects = false;
        req.headers.set(HttpHeaders.userAgentHeader, 'LAN-Remote-Update/1');
        final res = await req.close().timeout(_connectTimeout);
        if (const {301, 302, 303, 307, 308}.contains(res.statusCode)) {
          final location = res.headers.value(HttpHeaders.locationHeader);
          await res.drain<void>();
          if (location == null) {
            throw const UpdateDownloadException(
              UpdateDownloadFailure.invalidSource,
            );
          }
          current = current.resolve(location);
          continue;
        }
        if (res.statusCode != HttpStatus.ok) {
          await res.drain<void>();
          throw const UpdateDownloadException(UpdateDownloadFailure.network);
        }
        // Close the client once the body is fully consumed or errors.
        return res.transform(
          StreamTransformer<List<int>, List<int>>.fromHandlers(
            handleData: (data, sink) => sink.add(data),
            handleError: (error, stack, sink) {
              client.close(force: true);
              sink.addError(error, stack);
            },
            handleDone: (sink) {
              client.close(force: true);
              sink.close();
            },
          ),
        );
      }
      throw const UpdateDownloadException(UpdateDownloadFailure.invalidSource);
    } on UpdateDownloadException {
      client.close(force: true);
      rethrow;
    } catch (_) {
      client.close(force: true);
      throw const UpdateDownloadException(UpdateDownloadFailure.network);
    }
  }
}
