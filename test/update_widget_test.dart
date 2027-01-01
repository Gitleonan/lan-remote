import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_remote/main.dart';
import 'package:lan_remote/update_download.dart';
import 'package:lan_remote/update_service.dart';

import 'update_service_test.dart' show FixtureTransport;

class FakeDownloader implements ApkDownloader {
  final downloaded = <AvailableUpdate>[];

  @override
  Future<File> download(
    AvailableUpdate update,
    Directory directory, {
    void Function(int received, int total)? onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    downloaded.add(update);
    onProgress?.call(update.size, update.size);
    // No real file IO: widget tests run in a fake-async zone.
    return File('${directory.path}/LAN-Remote-v${update.version}-arm64.apk');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const eventChannel = MethodChannel('lanremote/events');
  final remoteCalls = <MethodCall>[];
  final updateCalls = <MethodCall>[];
  var installResults = <String>['started'];
  var lastCheckMs = 0;

  setUp(() {
    remoteCalls.clear();
    updateCalls.clear();
    installResults = ['started'];
    lastCheckMs = 0;
    messenger.setMockMethodCallHandler(eventChannel, (_) async => null);
    messenger.setMockMethodCallHandler(control, (call) async {
      remoteCalls.add(call);
      return true;
    });
    messenger.setMockMethodCallHandler(updateChannel, (call) async {
      updateCalls.add(call);
      switch (call.method) {
        case 'version':
          return {'name': '0.2.0', 'code': 2, 'arm64': true};
        case 'lastUpdateCheck':
          return lastCheckMs;
        case 'updateDir':
          return Directory.systemTemp.path;
        case 'installApk':
          return installResults.isEmpty
              ? 'started'
              : installResults.removeAt(0);
        default:
          return true;
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(eventChannel, null);
    messenger.setMockMethodCallHandler(control, null);
    messenger.setMockMethodCallHandler(updateChannel, null);
  });

  testWidgets(
    'startup checks in background, update downloads in-app then installs',
    (tester) async {
      final transport = FixtureTransport();
      final downloader = FakeDownloader();
      await tester.pumpWidget(
        LanRemote(
          updateService: ReleaseUpdateService(transport: transport),
          apkDownloader: downloader,
        ),
      );
      await tester.pump();
      expect(find.text('发现设备'), findsOneWidget);
      expect(remoteCalls.any((c) => c.method == 'scan'), isTrue);
      expect(transport.calls, isEmpty);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(transport.calls.length, 2);
      expect(find.byTooltip('发现新版本'), findsOneWidget);
      expect(downloader.downloaded, isEmpty);
      await tester.tap(find.byTooltip('发现新版本'));
      await tester.pumpAndSettle();
      expect(find.text('查看更新'), findsOneWidget);
      await tester.tap(find.text('查看更新'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 0.3.0'), findsWidgets);
      await tester.tap(find.text('下载更新'));
      await tester.pumpAndSettle();
      expect(downloader.downloaded.single.version, '0.3.0');
      final installs =
          updateCalls.where((c) => c.method == 'installApk').toList();
      expect(installs.length, 1);
      expect(
        installs.single.arguments['path'],
        endsWith('LAN-Remote-v0.3.0-arm64.apk'),
      );
      // Dialog closed once the system installer was handed the file.
      expect(find.text('下载更新'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'offline lookup does not block remote controls or report update',
    (tester) async {
      final transport = FixtureTransport(fail: true);
      await tester.pumpWidget(
        LanRemote(updateService: ReleaseUpdateService(transport: transport)),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('发现设备'), findsOneWidget);
      expect(find.byTooltip('关于'), findsOneWidget);
      expect(remoteCalls.any((c) => c.method == 'scan'), isTrue);
      expect(updateCalls.where((c) => c.method == 'installApk'), isEmpty);
      await tester.tap(find.byTooltip('关于'));
      await tester.pumpAndSettle();
      expect(find.text('版本 0.2.0'), findsOneWidget);
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('暂时无法访问 GitHub 或尚未发布版本，请稍后重试'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'unknown-source permission guides to settings then continues install',
    (tester) async {
      installResults = ['needsPermission', 'started'];
      final downloader = FakeDownloader();
      await tester.pumpWidget(
        LanRemote(
          updateService: ReleaseUpdateService(transport: FixtureTransport()),
          apkDownloader: downloader,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('发现新版本'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载更新'));
      await tester.pumpAndSettle();
      expect(find.textContaining('允许本应用安装未知来源应用'), findsOneWidget);
      await tester.tap(find.text('去开启'));
      await tester.pumpAndSettle();
      expect(
        updateCalls.where((c) => c.method == 'openInstallSettings').length,
        1,
      );
      await tester.tap(find.text('继续安装'));
      await tester.pumpAndSettle();
      expect(updateCalls.where((c) => c.method == 'installApk').length, 2);
      expect(find.text('继续安装'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'startup check is throttled within six hours of the last check',
    (tester) async {
      lastCheckMs = DateTime.now().millisecondsSinceEpoch;
      final transport = FixtureTransport();
      await tester.pumpWidget(
        LanRemote(updateService: ReleaseUpdateService(transport: transport)),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(transport.calls, isEmpty);
      expect(find.byTooltip('关于'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
