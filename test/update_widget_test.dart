import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_remote/main.dart';
import 'package:lan_remote/update_service.dart';

import 'update_service_test.dart' show FixtureTransport, repository, tag;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const eventChannel = MethodChannel('lanremote/events');
  final remoteCalls = <MethodCall>[];
  final updateCalls = <MethodCall>[];

  setUp(() {
    remoteCalls.clear();
    updateCalls.clear();
    messenger.setMockMethodCallHandler(eventChannel, (_) async => null);
    messenger.setMockMethodCallHandler(control, (call) async {
      remoteCalls.add(call);
      return true;
    });
    messenger.setMockMethodCallHandler(updateChannel, (call) async {
      updateCalls.add(call);
      if (call.method == 'version') {
        return {'name': '0.2.0', 'code': 2, 'arm64': true};
      }
      return call.method == 'openRelease' || call.method == 'openApk';
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(eventChannel, null);
    messenger.setMockMethodCallHandler(control, null);
    messenger.setMockMethodCallHandler(updateChannel, null);
  });

  testWidgets(
    'startup checks in background, update uses explicit direct APK tap',
    (tester) async {
      final transport = FixtureTransport();
      await tester.pumpWidget(
        LanRemote(updateService: ReleaseUpdateService(transport: transport)),
      );
      await tester.pump();
      expect(find.text('发现设备'), findsOneWidget);
      expect(remoteCalls.any((c) => c.method == 'scan'), isTrue);
      expect(transport.calls, isEmpty);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(transport.calls.length, 2);
      expect(find.byTooltip('发现新版本'), findsOneWidget);
      expect(updateCalls.where((c) => c.method == 'openApk'), isEmpty);
      await tester.tap(find.byTooltip('发现新版本'));
      await tester.pumpAndSettle();
      expect(find.text('查看更新'), findsOneWidget);
      await tester.tap(find.text('查看更新'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 0.3.0'), findsWidgets);
      await tester.tap(find.text('下载 APK'));
      await tester.pumpAndSettle();
      final opens = updateCalls.where((c) => c.method == 'openApk').toList();
      expect(opens.length, 1);
      expect(
        opens.single.arguments['url'],
        'https://github.com/$repository/releases/download/$tag/LAN-Remote-$tag-arm64.apk',
      );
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
      expect(updateCalls.where((c) => c.method == 'openApk'), isEmpty);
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
}
