import 'package:flutter/material.dart';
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

  testWidgets(
    'Discovery, pairing and remote screen render from native events',
    (tester) async {
      await tester.pumpWidget(const LanRemote());
      await tester.pump();
      expect(find.text('发现设备'), findsOneWidget);
      expect(calls.any((c) => c.method == 'scan'), isTrue);
      await emit(tester, {
        'stage': 'devices',
        'connection': 'disconnected',
        'scanning': false,
        'devices': [
          {
            'name': 'Living Room',
            'host': '192.168.1.21',
            'port': 49153,
            'paired': false,
          },
        ],
      });
      expect(find.text('Living Room'), findsOneWidget);
      await tester.tap(find.text('Living Room'));
      await tester.pump();
      expect(
        calls.any(
          (c) => c.method == 'select' && c.arguments['name'] == 'Living Room',
        ),
        isTrue,
      );
      await emit(tester, {
        'stage': 'pairing',
        'pinReady': true,
        'activeName': 'Living Room',
        'connection': 'disconnected',
      });
      expect(find.text('配对 Living Room'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '1234');
      await tester.tap(find.text('完成配对'));
      await tester.pump();
      expect(
        calls.any((c) => c.method == 'pin' && c.arguments['pin'] == '1234'),
        isTrue,
      );
      await emit(tester, {
        'stage': 'remote',
        'activeName': 'Living Room',
        'connection': 'connected',
        'keyboard': 'Unfocused',
        'apps': [],
      });
      expect(find.text('触控板'), findsOneWidget);
      await tester.tap(find.byTooltip('方向'));
      await tester.pump();
      expect(find.text('OK'), findsOneWidget);
    },
  );

  testWidgets('Focused TV keyboard sends confirmed Unicode text', (
    tester,
  ) async {
    await tester.pumpWidget(const LanRemote());
    await tester.pump();
    await emit(tester, {
      'stage': 'remote',
      'activeName': 'Living Room',
      'connection': 'connected',
      'keyboard': 'Focused',
      'text': '',
      'textRevision': 1,
      'apps': [],
    });
    await tester.pump();
    expect(find.text('电视文字输入'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '你好🙂');
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      calls.any((c) => c.method == 'text' && c.arguments['text'] == '你好🙂'),
      isTrue,
    );
  });
  testWidgets('Phone viewport: tap, swipe, long press and reconnect controls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const LanRemote());
    await tester.pump();
    await emit(tester, {
      'stage': 'remote',
      'connection': 'connected',
      'activeName': 'Living Room',
      'keyboard': 'Unfocused',
      'apps': [],
    });
    final surface = find.byType(TouchSurface);
    expect(surface, findsOneWidget);
    await tester.tap(surface);
    await tester.pump();
    expect(calls.any((c) => c.method == 'tap'), isTrue);
    calls.clear();
    final gesture = await tester.startGesture(tester.getCenter(surface));
    await tester.pump(const Duration(milliseconds: 25));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump(const Duration(milliseconds: 30));
    await gesture.moveBy(const Offset(35, 0));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.up();
    await tester.pump();
    final phases = calls
        .where((c) => c.method == 'touch')
        .map((c) => c.arguments['phase'])
        .toList();
    expect(phases.first, 'Press');
    expect(phases, contains('Hold'));
    expect(phases.last, 'Release');
    await tester.ensureVisible(find.byTooltip('主屏'));
    await tester.longPress(find.byTooltip('主屏'));
    await tester.pump();
    expect(
      calls.any(
        (c) =>
            c.method == 'key' &&
            c.arguments['key'] == 'Home' &&
            c.arguments['hold'] == true,
      ),
      isTrue,
    );
    await tester.ensureVisible(find.text('音量 +'));
    await tester.tap(find.text('音量 +'));
    await tester.pump();
    expect(
      calls.any((c) => c.method == 'key' && c.arguments['key'] == 'VolumeUp'),
      isTrue,
    );
    await emit(tester, {
      'stage': 'remote',
      'connection': 'disconnected',
      'activeName': 'Living Room',
      'message': '无法连接 Apple TV',
      'keyboard': 'Unknown',
      'apps': [],
    });
    await tester.ensureVisible(find.text('重新连接'));
    await tester.tap(find.text('重新连接'));
    await tester.pump();
    expect(calls.any((c) => c.method == 'reconnect'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Chinese IME composing text is not sent until committed', (
    tester,
  ) async {
    await tester.pumpWidget(const LanRemote());
    await tester.pump();
    await emit(tester, {
      'stage': 'remote',
      'connection': 'connected',
      'activeName': 'Living Room',
      'keyboard': 'Focused',
      'text': '',
      'textRevision': 1,
      'apps': [],
    });
    await tester.pump();
    await tester.showKeyboard(find.byType(TextField));
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(calls.any((c) => c.method == 'text'), isFalse);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '你',
        selection: TextSelection.collapsed(offset: 1),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      calls.any((c) => c.method == 'text' && c.arguments['text'] == '你'),
      isTrue,
    );
  });

  testWidgets('TV submit sends RTI return and never a HID select', (
    tester,
  ) async {
    await tester.pumpWidget(const LanRemote());
    await tester.pump();
    await emit(tester, {
      'stage': 'remote',
      'connection': 'connected',
      'activeName': 'Living Room',
      'keyboard': 'Focused',
      'text': '',
      'textRevision': 1,
      'focusGeneration': 1,
      'apps': [],
    });
    await tester.enterText(find.byType(TextField), '搜索');
    await tester.tap(find.text('提交'));
    await tester.pump();
    expect(
      calls.any((c) => c.method == 'submitText' && c.arguments['text'] == '搜索'),
      isTrue,
    );
    expect(
      calls.any(
        (c) =>
            c.method == 'tap' ||
            (c.method == 'key' && c.arguments['key'] == 'Select'),
      ),
      isFalse,
    );
    await emit(tester, {
      'stage': 'remote',
      'connection': 'connected',
      'activeName': 'Living Room',
      'keyboard': 'Focused',
      'text': '',
      'textRevision': 2,
      'focusGeneration': 2,
      'apps': [],
    });
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Small phone restores saved remote and supports light/dark UI', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const LanRemote());
    await tester.pump();
    expect(
      calls.any((c) => c.method == 'scan' && c.arguments['auto'] == true),
      isTrue,
    );
    await emit(tester, {
      'stage': 'remote',
      'activeName': 'Living Room',
      'connection': 'connecting',
      'keyboard': 'Unknown',
      'apps': [],
    });
    expect(find.text('正在连接'), findsOneWidget);
    await emit(tester, {
      'stage': 'remote',
      'activeName': 'Living Room',
      'connection': 'connected',
      'keyboard': 'Unfocused',
      'apps': [],
    });
    expect(
      Theme.of(tester.element(find.byType(TouchSurface))).brightness,
      Brightness.light,
    );
    await tester.ensureVisible(find.byTooltip('切换主题'));
    await tester.tap(find.byTooltip('切换主题'));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(TouchSurface))).brightness,
      Brightness.dark,
    );
    expect(calls.any((c) => c.method == 'setTheme'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Remote toolbar sends media keys and opens apps with icons',
      (tester) async {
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
      'apps': [
        {'id': 'com.apple.TVSettings', 'name': '设置'},
        {'id': 'com.apple.TVMusic', 'name': '音乐'},
        {'id': 'com.apple.TVPhotos', 'name': '照片'},
      ]
    });
    for (final entry in [
      ('静音', 'mute'),
      ('快退 10 秒', 'skip'),
      ('快进 10 秒', 'skip')
    ]) {
      await tester.tap(find.byTooltip(entry.$1));
      await tester.pump();
      expect(calls.any((c) => c.method == entry.$2), isTrue);
    }
    await tester.tap(find.byTooltip('电视应用'));
    await tester.pumpAndSettle();
    expect(find.text('设置'), findsOneWidget);
    expect(
        find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.label == '设置 图标'),
        findsOneWidget);
    expect(
        find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.label == '音乐 图标'),
        findsOneWidget);
    expect(
        find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.label == '照片 图标'),
        findsOneWidget);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(
        calls.any((c) =>
            c.method == 'launch' &&
            c.arguments['id'] == 'com.apple.TVSettings'),
        isTrue);
    expect(tester.takeException(), isNull);
  });
}
