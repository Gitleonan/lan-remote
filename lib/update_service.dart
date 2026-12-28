import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Installed package version comes from Android, never a hard-coded UI string.
class InstalledVersion {
  const InstalledVersion(this.name, this.code, this.arm64);

  final String name;
  final int code;
  final bool arm64;
}

class AvailableUpdate {
  const AvailableUpdate({
    required this.version,
    required this.versionCode,
    required this.apkUrl,
    required this.releaseUrl,
    required this.sha256,
    required this.size,
  });

  final String version;
  final int versionCode;
  final Uri apkUrl;
  final Uri releaseUrl;
  final String sha256;
  final int size;
}

enum UpdateFailure { unavailable, invalidRelease, unsupportedDevice }

class UpdateException implements Exception {
  const UpdateException(this.failure);
  final UpdateFailure failure;
}

class UpdateResponse {
  const UpdateResponse(this.status, this.body);
  final int status;
  final String body;
}

/// Injected in tests; production requests are bounded, HTTPS-only, and contain
/// no account token, pairing credentials, device information or usage data.
abstract class UpdateTransport {
  Future<UpdateResponse> get(
    Uri url, {
    required int maxBytes,
    required bool asset,
  });
}

class GithubUpdateTransport implements UpdateTransport {
  const GithubUpdateTransport();

  static const _timeout = Duration(seconds: 7);
  static const _assetHosts = {
    'github.com',
    'release-assets.githubusercontent.com',
    'objects.githubusercontent.com',
    'github-releases.githubusercontent.com',
  };

  @override
  Future<UpdateResponse> get(
    Uri url, {
    required int maxBytes,
    required bool asset,
  }) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      return await _request(client, url, maxBytes, asset).timeout(_timeout);
    } on UpdateException {
      rethrow;
    } catch (_) {
      throw const UpdateException(UpdateFailure.unavailable);
    } finally {
      client.close(force: true);
    }
  }

  Future<UpdateResponse> _request(
    HttpClient client,
    Uri url,
    int maxBytes,
    bool asset,
  ) async {
    var current = url;
    for (var attempt = 0; attempt < 4; attempt++) {
      if (current.scheme != 'https' ||
          current.port != 443 ||
          current.userInfo.isNotEmpty ||
          current.hasFragment ||
          !(asset
              ? _assetHosts.contains(current.host)
              : current.host == 'api.github.com')) {
        throw const UpdateException(UpdateFailure.invalidRelease);
      }
      final req = await client.getUrl(current);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.userAgentHeader, 'LAN-Remote-Update/1');
      if (!asset) {
        req.headers.set(
          HttpHeaders.acceptHeader,
          'application/vnd.github+json',
        );
      }
      final res = await req.close();
      if (const {301, 302, 303, 307, 308}.contains(res.statusCode)) {
        final location = res.headers.value(HttpHeaders.locationHeader);
        if (!asset || location == null) {
          throw const UpdateException(UpdateFailure.invalidRelease);
        }
        await res.drain<void>();
        current = current.resolve(location);
        continue;
      }
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        return UpdateResponse(res.statusCode, '');
      }
      if (res.contentLength > maxBytes) {
        throw const UpdateException(UpdateFailure.invalidRelease);
      }
      final bytes = <int>[];
      await for (final chunk in res) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const UpdateException(UpdateFailure.invalidRelease);
        }
        bytes.addAll(chunk);
      }
      return UpdateResponse(res.statusCode, utf8.decode(bytes));
    }
    throw const UpdateException(UpdateFailure.invalidRelease);
  }
}

class ReleaseUpdateService {
  const ReleaseUpdateService({
    this.repository = const String.fromEnvironment(
      'LAN_REMOTE_UPDATE_REPOSITORY',
      defaultValue: 'Gitleonan/lan-remote',
    ),
    this.transport = const GithubUpdateTransport(),
  });

  /// Build-time selection for forks; never supplied by release metadata.
  final String repository;
  final UpdateTransport transport;
  static final _repoPattern = RegExp(
    r'^[A-Za-z0-9-]+/[A-Za-z0-9][A-Za-z0-9._-]*$',
  );
  static final _versionPattern = RegExp(
    r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$',
  );
  static final _shaPattern = RegExp(r'^[a-f0-9]{64}$');

  static List<int>? _versionParts(String name) {
    if (_versionPattern.firstMatch(name)?.group(0) != name || name.length > 30)
      return null;
    final parts = name.split('.').map(int.tryParse).toList();
    if (parts.any((part) => part == null || part > 2147483647)) return null;
    return parts.cast<int>();
  }

  /// Null means the published version is not newer. Both SemVer and Android's
  /// monotonic version code must increase for actionable update detection.
  Future<AvailableUpdate?> check(InstalledVersion installed) async {
    if (!installed.arm64) {
      throw const UpdateException(UpdateFailure.unsupportedDevice);
    }
    final current = _versionParts(installed.name);
    if (current == null ||
        installed.code <= 0 ||
        _repoPattern.firstMatch(repository)?.group(0) != repository) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    final api = Uri.https(
      'api.github.com',
      '/repos/$repository/releases/latest',
    );
    final response = await transport.get(
      api,
      maxBytes: 512 * 1024,
      asset: false,
    );
    // GitHub also returns 404 for inaccessible/private repositories. Do not
    // misreport this as the latest installed version or ask for a user token.
    if (response.status != HttpStatus.ok) {
      throw const UpdateException(UpdateFailure.unavailable);
    }

    try {
      final release = jsonDecode(response.body) as Map<String, dynamic>;
      final tag = release['tag_name'];
      if (tag is! String ||
          !tag.startsWith('v') ||
          release['draft'] != false ||
          release['prerelease'] != false) {
        throw const UpdateException(UpdateFailure.invalidRelease);
      }
      final name = tag.substring(1);
      final proposed = _versionParts(name);
      if (proposed == null) {
        throw const UpdateException(UpdateFailure.invalidRelease);
      }
      var cmp = 0;
      for (var i = 0; i < 3; i++) {
        cmp = proposed[i].compareTo(current[i]);
        if (cmp != 0) break;
      }
      if (cmp <= 0) return null;

      final assets = release['assets'] as List<dynamic>;
      final manifestAsset = _asset(assets, 'update.json');
      final apkName = 'LAN-Remote-$tag-arm64.apk';
      final apkAsset = _asset(assets, apkName);
      final manifestUrl = _assetUrl(manifestAsset, tag, 'update.json');
      final apkUrl = _assetUrl(apkAsset, tag, apkName);
      final manifestSize = manifestAsset['size'];
      final apkSize = apkAsset['size'];
      if (manifestSize is! int ||
          manifestSize <= 0 ||
          manifestSize > 32 * 1024 ||
          apkSize is! int ||
          apkSize <= 0 ||
          apkSize > 250 * 1024 * 1024) {
        throw const UpdateException(UpdateFailure.invalidRelease);
      }
      final metadata = await transport.get(
        manifestUrl,
        maxBytes: 32 * 1024,
        asset: true,
      );
      if (metadata.status != HttpStatus.ok) {
        throw const UpdateException(UpdateFailure.unavailable);
      }
      final manifest = jsonDecode(metadata.body) as Map<String, dynamic>;
      final code = manifest['versionCode'];
      final arm64 =
          (manifest['assets'] as Map<String, dynamic>)['arm64']
              as Map<String, dynamic>;
      final sha256 = arm64['sha256'];
      if (manifest['schemaVersion'] != 1 ||
          manifest['version'] != name ||
          manifest['tag'] != tag ||
          code is! int ||
          code <= installed.code ||
          code > 2100000000 ||
          arm64['name'] != apkName ||
          arm64['size'] != apkSize ||
          sha256 is! String ||
          _shaPattern.firstMatch(sha256)?.group(0) != sha256 ||
          !_matchesAssetUrl(arm64['url'], tag, apkName)) {
        throw const UpdateException(UpdateFailure.invalidRelease);
      }
      // GitHub now exposes a server-computed SHA256 digest for some assets.
      // Check it when provided; a missing digest is supported by older servers.
      final digest = apkAsset['digest'];
      if (digest != null && digest != 'sha256:$sha256') {
        throw const UpdateException(UpdateFailure.invalidRelease);
      }
      return AvailableUpdate(
        version: name,
        versionCode: code,
        apkUrl: apkUrl,
        releaseUrl: Uri.https('github.com', '/$repository/releases/tag/$tag'),
        sha256: sha256,
        size: apkSize,
      );
    } on UpdateException {
      rethrow;
    } catch (_) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
  }

  Map<String, dynamic> _asset(List<dynamic> assets, String name) {
    final matches = assets
        .whereType<Map<String, dynamic>>()
        .where((a) => a['name'] == name)
        .toList();
    if (matches.length != 1 || matches.single['state'] != 'uploaded') {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    return matches.single;
  }

  Uri _assetUrl(Map<String, dynamic> asset, String tag, String name) {
    if (!_matchesAssetUrl(asset['browser_download_url'], tag, name)) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    // Reconstruct URL rather than following an arbitrary server-supplied link.
    return Uri.https('github.com', '/$repository/releases/download/$tag/$name');
  }

  bool _matchesAssetUrl(dynamic value, String tag, String name) {
    if (value is! String) return false;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'github.com' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return false;
    }
    final segments = uri.pathSegments;
    return segments.length == 6 &&
        '${segments[0]}/${segments[1]}'.toLowerCase() ==
            repository.toLowerCase() &&
        segments[2] == 'releases' &&
        segments[3] == 'download' &&
        segments[4] == tag &&
        segments[5] == name;
  }
}
