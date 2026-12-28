import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_remote/update_service.dart';

const repository = 'Gitleonan/lan-remote';
const tag = 'v0.3.0';
const apkName = 'LAN-Remote-$tag-arm64.apk';
const apkSize = 20123456;
const checksum =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const installed = InstalledVersion('0.2.0', 2, true);
const download = 'https://github.com/$repository/releases/download/$tag';
final latest = Uri.https(
  'api.github.com',
  '/repos/$repository/releases/latest',
);

Map<String, dynamic> releaseFixture() => {
  'tag_name': tag,
  'draft': false,
  'prerelease': false,
  'assets': [
    {
      'name': 'update.json',
      'state': 'uploaded',
      'browser_download_url': '$download/update.json',
      'size': 500,
    },
    {
      'name': apkName,
      'state': 'uploaded',
      'browser_download_url': '$download/$apkName',
      'size': apkSize,
      'digest': 'sha256:$checksum',
    },
  ],
};

Map<String, dynamic> metadataFixture() => {
  'schemaVersion': 1,
  'version': '0.3.0',
  'versionCode': 3,
  'tag': tag,
  'assets': {
    'arm64': {
      'name': apkName,
      'sha256': checksum,
      'size': apkSize,
      'url': '$download/$apkName',
    },
  },
};

class FixtureTransport implements UpdateTransport {
  FixtureTransport({
    Map<String, dynamic>? release,
    Map<String, dynamic>? manifest,
    this.apiStatus = 200,
    this.assetStatus = 200,
    this.fail = false,
  }) : release = release ?? releaseFixture(),
       manifest = manifest ?? metadataFixture();

  final Map<String, dynamic> release;
  final Map<String, dynamic> manifest;
  final int apiStatus;
  final int assetStatus;
  final bool fail;
  final calls = <Uri>[];

  @override
  Future<UpdateResponse> get(
    Uri url, {
    required int maxBytes,
    required bool asset,
  }) async {
    calls.add(url);
    if (fail) throw const UpdateException(UpdateFailure.unavailable);
    if (!asset) {
      expect(url, latest);
      expect(maxBytes, 512 * 1024);
      return UpdateResponse(apiStatus, jsonEncode(release));
    }
    expect(url.toString(), '$download/update.json');
    expect(maxBytes, 32 * 1024);
    return UpdateResponse(assetStatus, jsonEncode(manifest));
  }
}

Matcher failure(UpdateFailure failure) => throwsA(
  isA<UpdateException>().having((e) => e.failure, 'failure', failure),
);

void main() {
  test(
    'stable newer release and manifest agree, no remote APK download',
    () async {
      final transport = FixtureTransport();
      final update = await ReleaseUpdateService(transport: transport)
          .check(installed);
      expect(update, isNotNull);
      expect(update!.version, '0.3.0');
      expect(update.versionCode, 3);
      expect(update.sha256, checksum);
      expect(update.size, apkSize);
      expect(update.apkUrl.toString(), '$download/$apkName');
      expect(
        update.releaseUrl.toString(),
        'https://github.com/$repository/releases/tag/$tag',
      );
      expect(transport.calls.length, 2);
    },
  );

  test('same or older release does not request manifest', () async {
    for (final oldTag in ['v0.2.0', 'v0.1.9']) {
      final transport = FixtureTransport(
        release: releaseFixture()..['tag_name'] = oldTag,
      );
      expect(
        await ReleaseUpdateService(transport: transport).check(installed),
        isNull,
      );
      expect(transport.calls.length, 1);
    }
  });

  test('tag version comparison is numeric, not lexicographic', () async {
    final transport = FixtureTransport();
    expect(
      await ReleaseUpdateService(transport: transport)
          .check(const InstalledVersion('0.10.0', 10, true)),
      isNull,
    );
  });

  test('draft, prerelease and nonstable tags rejected', () async {
    final bad = [
      releaseFixture()..['draft'] = true,
      releaseFixture()..['prerelease'] = true,
      releaseFixture()..['tag_name'] = 'v0.3.0-beta.1',
      releaseFixture()..['tag_name'] = 'v0.03.0',
      releaseFixture()..['tag_name'] = 'v0.3.0\n',
    ];
    for (final release in bad) {
      await expectLater(
        ReleaseUpdateService(transport: FixtureTransport(release: release))
            .check(installed),
        failure(UpdateFailure.invalidRelease),
      );
    }
  });

  test('Android version code must strictly increase', () async {
    for (final code in [1, 2, -1, 0, '3']) {
      final metadata = metadataFixture()..['versionCode'] = code;
      await expectLater(
        ReleaseUpdateService(transport: FixtureTransport(manifest: metadata))
            .check(installed),
        failure(UpdateFailure.invalidRelease),
      );
    }
  });

  test('manifest verifies version, schema, tag and architecture', () async {
    final bad = [
      metadataFixture()..['version'] = '0.3.1',
      metadataFixture()..['tag'] = 'v9.9.9',
      metadataFixture()..['schemaVersion'] = 2,
      metadataFixture()..['assets'] = <String, dynamic>{},
    ];
    for (final manifest in bad) {
      await expectLater(
        ReleaseUpdateService(transport: FixtureTransport(manifest: manifest))
            .check(installed),
        failure(UpdateFailure.invalidRelease),
      );
    }
  });

  test('wrong repo/host and mismatched release URL rejected before manifest fetch', () async {
    for (final url in [
      'https://malicious.example/update.json',
      'https://github.com/other/lan-remote/releases/download/$tag/update.json',
      'http://github.com/$repository/releases/download/$tag/update.json',
      '$download/update.json?redirect=evil',
      '$download/update.json#evil',
      '$download/other.json',
    ]) {
      final release = releaseFixture();
      release['assets'][0]['browser_download_url'] = url;
      final transport = FixtureTransport(release: release);
      await expectLater(
        ReleaseUpdateService(transport: transport).check(installed),
        failure(UpdateFailure.invalidRelease),
      );
      expect(transport.calls.length, 1);
    }
  });

  test(
    'bad checksum, mismatched APK URL/size/name or server digest rejected',
    () async {
      final changes = [
        {'sha256': 'bad'},
        {'sha256': ''.padRight(64, 'a')},
        {'size': 1},
        {'url': 'https://example.org/evil.apk'},
        {'name': 'evil.apk'},
      ];
      for (final change in changes) {
        final metadata = metadataFixture();
        (metadata['assets']['arm64'] as Map<String, dynamic>).addAll(change);
        await expectLater(
          ReleaseUpdateService(transport: FixtureTransport(manifest: metadata))
              .check(installed),
          failure(UpdateFailure.invalidRelease),
        );
      }
    },
  );

  test('missing and duplicate assets rejected', () async {
    final missing = releaseFixture()..['assets'] = [];
    final duplicate = releaseFixture();
    duplicate['assets'].add(duplicate['assets'][0]);
    for (final release in [missing, duplicate]) {
      await expectLater(
        ReleaseUpdateService(transport: FixtureTransport(release: release))
            .check(installed),
        failure(UpdateFailure.invalidRelease),
      );
    }
  });

  test(
    'offline, auth failure, private repository and rate limit handled',
    () async {
      for (final status in [401, 403, 404, 429, 500]) {
        await expectLater(
          ReleaseUpdateService(transport: FixtureTransport(apiStatus: status))
              .check(installed),
          failure(UpdateFailure.unavailable),
        );
      }
      await expectLater(
        ReleaseUpdateService(transport: FixtureTransport(assetStatus: 404))
            .check(installed),
        failure(UpdateFailure.unavailable),
      );
      await expectLater(
        ReleaseUpdateService(transport: FixtureTransport(fail: true))
            .check(installed),
        failure(UpdateFailure.unavailable),
      );
    },
  );

  test(
    'unknown installed metadata and x64 device do not touch network',
    () async {
      final transport = FixtureTransport();
      final service = ReleaseUpdateService(transport: transport);
      await expectLater(
        service.check(const InstalledVersion('unknown', 2, true)),
        failure(UpdateFailure.invalidRelease),
      );
      await expectLater(
        service.check(const InstalledVersion('0.2.0', 0, true)),
        failure(UpdateFailure.invalidRelease),
      );
      await expectLater(
        service.check(const InstalledVersion('0.2.0', 2, false)),
        failure(UpdateFailure.unsupportedDevice),
      );
      expect(transport.calls, isEmpty);
    },
  );
}
