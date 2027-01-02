import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_remote/main.dart';
import 'package:lan_remote/power_toggle.dart';

void main() {
  group('power toggle logic', () {
    test('unknown while connected sends Sleep', () {
      expect(nextPowerKey(TvPower.unknown), 'Sleep');
      expect(nextPowerKey(TvPower.awake), 'Sleep');
      expect(nextPowerKey(TvPower.asleep), 'Wake');
    });

    test('real reported state wins over last-action inference', () {
      expect(
        effectiveTvPower(reported: 'asleep', lastPowerAction: 'Wake'),
        TvPower.asleep,
      );
      expect(
        effectiveTvPower(reported: 'awake', lastPowerAction: 'Sleep'),
        TvPower.awake,
      );
    });

    test('falls back to persisted last action, then unknown', () {
      expect(
        effectiveTvPower(reported: 'unknown', lastPowerAction: 'Sleep'),
        TvPower.asleep,
      );
      expect(
        effectiveTvPower(reported: null, lastPowerAction: 'Wake'),
        TvPower.awake,
      );
      expect(effectiveTvPower(), TvPower.unknown);
      expect(effectiveTvPower(lastPowerAction: 'garbage'), TvPower.unknown);
    });
  });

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

  Map<String, dynamic> remoteState({String? powerState, String? last}) => {
        'stage': 'remote',
        'connection': 'connected',
        'activeName': '客厅',
        'keyboard': 'Unfocused',
        'apps': [],
        'muted': false,
        'touchMode': true,
        'powerState': powerState,
        'lastPowerAction': last,
      };

  Future<void> openRemote(
    WidgetTester tester, {
    String? powerState,
    String? last,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const LanRemote());
    await tester.pump();
    await emit(tester, remoteState(powerState: powerState, last: last));
  }

  List<String> sentKeys() => calls
      .where((c) => c.method == 'key')
      .map((c) => c.arguments['key'] as String)
      .toList();

  testWidgets('single tap toggles Sleep then Wake without a menu',
      (tester) async {
    await openRemote(tester);
    await tester.tap(find.byTooltip('使 Apple TV 睡眠（长按选择）'));
    await tester.pump();
    expect(sentKeys(), ['Sleep']);
    expect(find.text('唤醒 Apple TV'), findsNothing); // no menu
    // Optimistic state flips the button to "wake" with a moon badge.
    expect(find.byTooltip('唤醒 Apple TV（长按选择）'), findsOneWidget);
    expect(find.byIcon(Icons.bedtime_rounded), findsOneWidget);
    await tester.tap(find.byTooltip('唤醒 Apple TV（长按选择）'));
    await tester.pump();
    expect(sentKeys(), ['Sleep', 'Wake']);
  });

  testWidgets('persisted last Sleep makes first tap Wake', (tester) async {
    await openRemote(tester, last: 'Sleep');
    await tester.tap(find.byTooltip('唤醒 Apple TV（长按选择）'));
    await tester.pump();
    expect(sentKeys(), ['Wake']);
  });

  testWidgets('reported asleep state makes first tap Wake', (tester) async {
    await openRemote(tester, powerState: 'asleep', last: 'Wake');
    await tester.tap(find.byTooltip('唤醒 Apple TV（长按选择）'));
    await tester.pump();
    expect(sentKeys(), ['Wake']);
  });

  testWidgets('long press still offers explicit Wake/Sleep choice',
      (tester) async {
    await openRemote(tester);
    await tester.longPress(find.byTooltip('使 Apple TV 睡眠（长按选择）'));
    await tester.pumpAndSettle();
    expect(find.text('唤醒 Apple TV'), findsOneWidget);
    expect(find.text('使 Apple TV 睡眠'), findsOneWidget);
    await tester.tap(find.text('唤醒 Apple TV'));
    await tester.pump();
    expect(sentKeys(), ['Wake']);
  });
}
