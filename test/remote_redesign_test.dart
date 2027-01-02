import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_remote/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const eventChannel = 'lanremote/events';
  const codec = StandardMethodCodec();
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(control, (call) async {
      calls.add(call);
      if (call.method == 'notificationStatus') {
        return <String, dynamic>{
          'granted': true,
          'enabled': true,
          'xiaomi': true,
          'focusProtocol': 3,
          'focusGranted': true,
          'batteryUnrestricted': true,
        };
      }
      return true;
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel(eventChannel),
      (_) async => null,
    );
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(control, null);
    messenger.setMockMethodCallHandler(const MethodChannel(eventChannel), null);
  });

  Future<void> emit(WidgetTester tester, Map<String, dynamic> data) async {
    await messenger.handlePlatformMessage(
      eventChannel,
      codec.encodeSuccessEnvelope(data),
      (_) {},
    );
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> openRemote(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const LanRemote());
    await tester.pump();
    await emit(tester, {
      'stage': 'remote',
      'connection': 'connected',
      'activeName': '客厅',
      'keyboard': 'Unfocused',
      'apps': [],
      'muted': false,
      'touchMode': true,
    });
  }

  testWidgets('Direction ring: four sectors and OK send keys', (tester) async {
    await openRemote(tester);
    expect(find.text('触控板'), findsOneWidget);
    await tester.tap(find.byTooltip('方向'));
    await tester.pump();
    expect(find.text('OK'), findsOneWidget);
    // Mode choice is persisted through the native channel.
    expect(
      calls.any(
        (c) => c.method == 'setTouchMode' && c.arguments['touch'] == false,
      ),
      isTrue,
    );
    for (final entry in [
      ('上', 'Up'),
      ('下', 'Down'),
      ('左', 'Left'),
      ('右', 'Right'),
    ]) {
      calls.clear();
      await tester.tap(find.byTooltip(entry.$1));
      await tester.pump();
      expect(
        calls.any(
          (c) => c.method == 'key' && c.arguments['key'] == entry.$2,
        ),
        isTrue,
        reason: '${entry.$1} should send ${entry.$2}',
      );
    }
    calls.clear();
    await tester.tap(find.text('OK'));
    await tester.pump();
    expect(calls.any((c) => c.method == 'tap'), isTrue);
    // Toggle back to the touchpad.
    await tester.tap(find.byTooltip('触控'));
    await tester.pump();
    expect(find.text('触控板'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Mute lives inside the volume capsule', (tester) async {
    await openRemote(tester);
    await tester.ensureVisible(find.text('静音'));
    await tester.pump();
    final mute = tester.getCenter(find.text('静音'));
    final down = tester.getCenter(find.text('音量 −'));
    final up = tester.getCenter(find.text('音量 +'));
    // Same capsule row, mute on the left of volume -/+.
    expect((mute.dy - down.dy).abs(), lessThan(4));
    expect((mute.dy - up.dy).abs(), lessThan(4));
    expect(mute.dx, lessThan(down.dx));
    expect(down.dx, lessThan(up.dx));
    // And below the three main round buttons, not in the top bar.
    final back = tester.getCenter(find.text('返回'));
    expect(mute.dy, greaterThan(back.dy));
    calls.clear();
    await tester.tap(find.byTooltip('静音'));
    await tester.pump();
    expect(calls.any((c) => c.method == 'mute'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Bottom tool row: keyboard, app, sleep, about', (tester) async {
    await openRemote(tester);
    await tester.ensureVisible(find.text('睡眠'));
    await tester.pump();
    for (final label in ['键盘', 'App', '睡眠', '关于']) {
      expect(find.text(label), findsWidgets);
    }
    calls.clear();
    await tester.tap(find.byTooltip('睡眠'));
    await tester.pump();
    expect(
      calls.any((c) => c.method == 'key' && c.arguments['key'] == 'Sleep'),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });
}
