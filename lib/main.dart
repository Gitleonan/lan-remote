import 'dart:async';
import 'dart:io' show Directory, File;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'power_toggle.dart';
import 'update_download.dart';
import 'update_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Full-screen edge-to-edge: the gradient runs under the status and
  // gesture bars; SafeArea keeps controls clear of cutouts.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'CyberRemote',
    ], await rootBundle.loadString('assets/licenses/CyberRemote.txt'));
  });
  runApp(const LanRemote());
}

const control = MethodChannel('lanremote/control');
const events = EventChannel('lanremote/events');
const updateChannel = MethodChannel('lanremote/update');
const accent = Color(0xff76b5ff);

class LanRemote extends StatefulWidget {
  const LanRemote({
    super.key,
    this.updateService = const ReleaseUpdateService(),
    this.apkDownloader,
  });

  final ReleaseUpdateService updateService;
  final ApkDownloader? apkDownloader;

  @override
  State<LanRemote> createState() => _LanRemoteState();
}

class _LanRemoteState extends State<LanRemote> {
  ThemeMode mode = ThemeMode.light;
  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness brightness) {
      final dark = brightness == Brightness.dark;
      final scheme = ColorScheme.fromSeed(
        seedColor: const Color(0xff4779bc),
        brightness: brightness,
        primary: dark ? accent : const Color(0xff276bc3),
        surface: dark ? const Color(0xff22252c) : const Color(0xfff8fafd),
      );
      return ThemeData(
        brightness: brightness,
        colorScheme: scheme,
        useMaterial3: true,
        scaffoldBackgroundColor:
            dark ? const Color(0xff121318) : const Color(0xffe9eff6),
        splashFactory: InkRipple.splashFactory,
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: scheme.surfaceContainerHighest,
          border: OutlineInputBorder(
            borderSide: BorderSide.none,
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      );
    }

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: '遥 · LAN Remote',
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      themeMode: mode,
      home: RemoteHome(
        updateService: widget.updateService,
        apkDownloader: widget.apkDownloader,
        toggleTheme: () {
          final dark = mode != ThemeMode.dark;
          setState(() => mode = dark ? ThemeMode.dark : ThemeMode.light);
          unawaited(
            control.invokeMethod<void>(
                'setTheme', {'dark': dark}).catchError((_) {}),
          );
        },
        onTheme: (dark) {
          final next = dark ? ThemeMode.dark : ThemeMode.light;
          if (mode != next && mounted) setState(() => mode = next);
        },
      ),
    );
  }
}

class RemoteHome extends StatefulWidget {
  const RemoteHome({
    super.key,
    required this.toggleTheme,
    required this.onTheme,
    this.updateService = const ReleaseUpdateService(),
    this.apkDownloader,
  });
  final ReleaseUpdateService updateService;
  final ApkDownloader? apkDownloader;
  final VoidCallback toggleTheme;
  final ValueChanged<bool> onTheme;
  @override
  State<RemoteHome> createState() => _RemoteHomeState();
}

class _RemoteHomeState extends State<RemoteHome> with WidgetsBindingObserver {
  Map<dynamic, dynamic> state = {
    'stage': 'devices',
    'connection': 'disconnected',
    'devices': [],
  };
  late final StreamSubscription<dynamic> subscription;
  final pin = TextEditingController();
  final text = TextEditingController();
  final keyboardFocus = FocusNode();
  Timer? textTimer;
  Timer? updateTimer;
  InstalledVersion? installedVersion;
  AvailableUpdate? availableUpdate;
  bool checkingUpdate = false;
  bool touchMode = true;
  bool vibrate = true;
  bool updatingText = false;
  bool showKeyboard = false;
  bool inputDirty = false;
  String? lastSent;
  int textRevision = -1;
  int focusGeneration = -1;
  int noticeRevision = 0;
  bool submittingText = false;
  bool guideDismissed = false;
  Map<String, dynamic>? notifStatus;
  String stage = 'devices';
  // Optimistic power state right after we send Wake/Sleep, until the TV
  // reports a (possibly different) real SystemStatus.
  TvPower? powerOverride;
  TvPower lastReportedPower = TvPower.unknown;

  TvPower get tvPower =>
      powerOverride ??
      effectiveTvPower(
        reported: state['powerState'],
        lastPowerAction: state['lastPowerAction'],
      );

  bool get connected => state['connection'] == 'connected';
  bool get tvFocused => connected && state['keyboard'] == 'Focused';
  ColorScheme get colors => Theme.of(context).colorScheme;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    text.addListener(textChanged);
    subscription = events.receiveBroadcastStream().listen(
      (event) {
        if (mounted && event is Map) applyState(event);
      },
      onError: (_) {
        if (mounted) setState(() => state['message'] = '连接服务不可用，请重新打开应用');
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        invoke('scan', {'auto': true});
        unawaited(refreshNotifStatus());
        unawaited(prepareUpdateCheck());
      }
    });
  }

  Future<InstalledVersion?> readInstalledVersion() async {
    try {
      final data = await updateChannel.invokeMapMethod<String, dynamic>(
        'version',
      );
      if (data == null ||
          data['name'] is! String ||
          data['code'] is! int ||
          data['arm64'] is! bool) return null;
      return InstalledVersion(
        data['name'] as String,
        data['code'] as int,
        data['arm64'] as bool,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> prepareUpdateCheck() async {
    final version = await readInstalledVersion();
    if (!mounted || version == null) return;
    setState(() => installedVersion = version);
    if (version.arm64) {
      // Background lookup is best-effort, after LAN discovery begins, and
      // throttled to once per 6 hours. It never blocks remote controls,
      // opens a browser, or shows a modal on startup; failures stay silent.
      int? lastCheckMs;
      try {
        final value = await updateChannel.invokeMethod<dynamic>(
          'lastUpdateCheck',
        );
        if (value is num && value > 0) lastCheckMs = value.toInt();
      } catch (_) {}
      if (!mounted) return;
      const throttle = UpdateCheckThrottle();
      if (!throttle.shouldCheck(
        lastCheckMs: lastCheckMs,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      )) {
        return;
      }
      updateTimer = Timer(const Duration(seconds: 3), () {
        unawaited(checkUpdate(manual: false));
      });
    }
  }

  Future<void> checkUpdate({required bool manual}) async {
    if (checkingUpdate) {
      if (manual) notice('正在检查更新，请稍候');
      return;
    }
    updateTimer?.cancel();
    checkingUpdate = true;
    if (manual) notice('正在检查 GitHub 最新版本…');
    // Record every attempt so startup checks stay throttled even offline.
    unawaited(
      updateChannel.invokeMethod<dynamic>('recordUpdateCheck', {
        'atMs': DateTime.now().millisecondsSinceEpoch,
      }).catchError((_) => null),
    );
    try {
      final installed = installedVersion ?? await readInstalledVersion();
      if (!mounted) return;
      if (installed == null) {
        if (manual) notice('无法读取本机版本，请稍后重试');
        return;
      }
      installedVersion = installed;
      final update = await widget.updateService.check(installed);
      if (!mounted) return;
      final isNewNotice =
          update != null && availableUpdate?.version != update.version;
      setState(() => availableUpdate = update);
      if (manual) {
        if (update == null) {
          notice('当前已是最新版本');
        } else {
          await showUpdate(update);
        }
      } else if (update != null &&
          isNewNotice &&
          stage == 'devices' &&
          ModalRoute.of(context)?.isCurrent == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('发现新版本 ${update.version}'),
            duration: const Duration(seconds: 5),
            action: SnackBarAction(
              label: '查看',
              onPressed: () => showUpdate(update),
            ),
          ),
        );
      }
    } on UpdateException catch (error) {
      if (manual && mounted) {
        switch (error.failure) {
          case UpdateFailure.unavailable:
            notice('暂时无法访问 GitHub 或尚未发布版本，请稍后重试');
            break;
          case UpdateFailure.invalidRelease:
            notice('发布版本信息验证失败，请稍后重试');
            break;
          case UpdateFailure.unsupportedDevice:
            notice('当前设备不支持 ARM64 自动更新');
            break;
        }
      }
    } catch (_) {
      if (manual && mounted) notice('网络不可用，稍后再试');
    } finally {
      checkingUpdate = false;
    }
  }

  Future<void> showUpdate(AvailableUpdate update) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => UpdateDialog(
        update: update,
        installedName: installedVersion?.name,
        downloader: widget.apkDownloader ?? GithubApkDownloader(),
        onOpenRelease: () => openReleasePage(update),
      ),
    );
  }

  Future<void> openReleasePage(AvailableUpdate update) async {
    try {
      final opened = await updateChannel.invokeMethod<bool>('openRelease', {
        'url': update.releaseUrl.toString(),
      });
      if (opened != true && mounted) notice('无法打开浏览器，请稍后重试');
    } catch (_) {
      if (mounted) notice('无法打开浏览器，请稍后重试');
    }
  }

  Future<void> showAppAbout() async {
    final update = availableUpdate;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('遥控 · LAN Remote'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('版本 ${installedVersion?.name ?? '未知'}'),
            const SizedBox(height: 12),
            const Text('基于开源 CyberRemote 协议，局域网直连。非 Apple 官方产品。'),
            if (update != null) ...[
              const SizedBox(height: 8),
              Text(
                '已发现新版本 ${update.version}',
                style: TextStyle(color: Theme.of(ctx).colorScheme.primary),
              ),
            ],
            const SizedBox(height: 8),
            const Text('版本检查仅访问 GitHub，不会上传配对或使用数据。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'license'),
            child: const Text('开源许可'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'close'),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'check'),
            child: const Text('检查更新'),
          ),
          if (update != null)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'update'),
              child: const Text('查看更新'),
            ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'license') {
      showLicensePage(
        context: context,
        applicationName: '遥控 · LAN Remote',
        applicationVersion: installedVersion?.name,
      );
    } else if (action == 'check') {
      unawaited(checkUpdate(manual: true));
    } else if (action == 'update' && update != null) {
      unawaited(showUpdate(update));
    }
  }

  IconButton aboutButton({bool compact = false}) => IconButton(
        tooltip: availableUpdate == null ? '关于' : '发现新版本',
        onPressed: showAppAbout,
        visualDensity: compact ? VisualDensity.compact : null,
        icon: Badge(
          isLabelVisible: availableUpdate != null,
          child: Icon(Icons.info_outline, size: compact ? 19 : 24),
        ),
      );

  Future<bool> invoke(
    String method, [
    Map<String, dynamic>? args,
    bool notifyError = true,
  ]) async {
    try {
      final ok = await control.invokeMethod<dynamic>(method, args);
      if (ok == false && notifyError && mounted) {
        notice('电视未连接或正在处理，请稍后重试');
      }
      return ok != false;
    } on PlatformException {
      if (notifyError && mounted) notice('操作失败，请重新连接');
      return false;
    } on MissingPluginException {
      if (notifyError && mounted) notice('原生遥控服务未启动');
      return false;
    }
  }

  void notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  void applyState(Map<dynamic, dynamic> next) {
    final wasFocused = tvFocused;
    final previousFocus = focusGeneration;
    final newFocus =
        (next['focusGeneration'] as num?)?.toInt() ?? previousFocus;
    focusGeneration = newFocus;
    final oldStage = stage;
    final newStage = next['stage']?.toString() ?? 'devices';
    setState(() {
      state = next;
      stage = newStage;
      if (oldStage != newStage && newStage != 'remote') {
        showKeyboard = false;
        inputDirty = false;
      }
    });
    final reportedPower = parseTvPower(next['powerState']);
    if (reportedPower != TvPower.unknown &&
        reportedPower != lastReportedPower) {
      lastReportedPower = reportedPower;
      powerOverride = null;
    }
    if (next['darkTheme'] is bool) widget.onTheme(next['darkTheme'] as bool);
    if (next['touchMode'] is bool && next['touchMode'] != touchMode) {
      setState(() => touchMode = next['touchMode'] as bool);
    }
    final newNotice = (next['noticeRevision'] as num?)?.toInt() ?? 0;
    if (newNotice != noticeRevision && next['notice'] != null) {
      noticeRevision = newNotice;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) notice(next['notice'].toString());
      });
    }
    if (tvFocused) {
      if (!wasFocused || previousFocus != newFocus) {
        textTimer?.cancel();
        textRevision = -1;
        inputDirty = false;
        lastSent = null;
        submittingText = false;
        setState(() => showKeyboard = true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && tvFocused && showKeyboard)
            keyboardFocus.requestFocus();
        });
      }
      final rev = (next['textRevision'] as num?)?.toInt() ?? 0;
      if (rev != textRevision && !inputDirty) {
        textRevision = rev;
        final body = next['text']?.toString() ?? '';
        updatingText = true;
        text.value = TextEditingValue(
          text: body,
          selection: TextSelection.collapsed(offset: body.length),
        );
        lastSent = body;
        updatingText = false;
      }
    } else if (wasFocused || oldStage != newStage) {
      textTimer?.cancel();
      updatingText = true;
      text.clear();
      updatingText = false;
      inputDirty = false;
      lastSent = null;
      submittingText = false;
      keyboardFocus.unfocus();
      if (showKeyboard) setState(() => showKeyboard = false);
    }
  }

  void textChanged() {
    if (updatingText || !tvFocused) return;
    final composing = text.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      textTimer?.cancel();
      return;
    }
    inputDirty = true;
    textTimer?.cancel();
    textTimer = Timer(const Duration(milliseconds: 180), () => flushText());
  }

  Future<bool> flushText() async {
    textTimer?.cancel();
    if (!tvFocused || !inputDirty) return true;
    final composing = text.value.composing;
    if (composing.isValid && !composing.isCollapsed) return false;
    final value = text.text;
    if (value == lastSent) return true;
    if (await invoke('text', {'text': value}, false)) {
      lastSent = value;
      return true;
    }
    return false;
  }

  Future<void> submitText() async {
    if (!tvFocused || submittingText) return;
    final activeComposition = text.value.composing;
    if (activeComposition.isValid && !activeComposition.isCollapsed) {
      notice('请先选中输入法的中文候选词，再提交');
      return;
    }
    final generation = focusGeneration;
    textTimer?.cancel();
    setState(() => submittingText = true);
    haptic();
    final value = text.text;
    final replace = inputDirty && value != lastSent;
    final ok = await invoke('submitText', {'text': value, 'replace': replace});
    if (!mounted) return;
    setState(() => submittingText = false);
    if (ok && generation == focusGeneration) {
      lastSent = value;
      keyboardFocus.unfocus();
      setState(() => showKeyboard = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returning from system settings: re-check notification/island switches.
    if (state == AppLifecycleState.resumed) {
      unawaited(refreshNotifStatus());
    }
  }

  Future<void> refreshNotifStatus() async {
    try {
      final data = await control.invokeMapMethod<String, dynamic>(
        'notificationStatus',
      );
      if (mounted && data != null) setState(() => notifStatus = data);
    } catch (_) {}
  }

  bool get needsGuide {
    final n = notifStatus;
    if (n == null || guideDismissed) return false;
    return n['granted'] != true ||
        n['enabled'] != true ||
        n['batteryUnrestricted'] != true ||
        (n['xiaomi'] == true && n['focusGranted'] != true);
  }

  Widget guideBanner() {
    final n = notifStatus!;
    final xiaomi = n['xiaomi'] == true;
    return _GlassSurface(
      radius: 24,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.notifications_active_outlined,
                  size: 19, color: colors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  xiaomi ? '开启超级岛与后台保活' : '开启后台保活通知',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                tooltip: '关闭引导',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => setState(() => guideDismissed = true),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            xiaomi
                ? '允许通知后，切到后台时超级岛会显示「电视 · 已连接」，点岛即可回到遥控。'
                    '若岛不显示，到本应用的通知设置里打开「焦点通知 / 超级岛」开关；'
                    '再把省电策略设为「无限制」，后台连接才不会被系统断开。'
                : '允许通知并把省电策略设为「无限制」后，切到后台连接会保持，'
                    '通知栏显示状态，点按即可回到遥控。',
            style: TextStyle(fontSize: 12.5, color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              if (n['granted'] != true || n['enabled'] != true)
                FilledButton.tonal(
                  onPressed: () async {
                    haptic();
                    await invoke('openNotificationSettings', null, false);
                  },
                  child: const Text('开通知权限'),
                ),
              if (xiaomi && n['focusGranted'] != true)
                FilledButton.tonal(
                  onPressed: () async {
                    haptic();
                    await invoke('openNotificationSettings', null, false);
                  },
                  child: const Text('开超级岛权限'),
                ),
              if (n['batteryUnrestricted'] != true)
                FilledButton.tonal(
                  onPressed: () async {
                    haptic();
                    await invoke('openBatterySettings', null, false);
                  },
                  child: const Text('省电设为无限制'),
                ),
              TextButton(
                onPressed: () async {
                  haptic();
                  await refreshNotifStatus();
                },
                child: const Text('已设置，刷新状态'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void openKeyboard() {
    if (!connected) return;
    if (!tvFocused) {
      notice('请先在电视上选择搜索框或输入框');
      return;
    }
    setState(() => showKeyboard = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && tvFocused) keyboardFocus.requestFocus();
    });
  }

  void haptic() {
    if (vibrate) HapticFeedback.selectionClick();
  }

  Future<void> key(String name, {bool hold = false}) async {
    if (!connected) return;
    haptic();
    if (tvFocused && !await flushText()) return;
    await invoke('key', {'key': name, 'hold': hold});
  }

  Future<void> tap() async {
    if (!connected) return;
    haptic();
    if (tvFocused && !await flushText()) return;
    await invoke('tap');
  }

  Future<void> selectDevice(String name) async {
    pin.clear();
    await invoke('select', {'name': name});
  }

  void manual() {
    final host = TextEditingController();
    final port = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('手动连接'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '自动发现失败时，可填写 Apple TV 当前的 Companion 地址与端口。端口可能随重启变化。',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: host,
              decoration: const InputDecoration(labelText: 'IP 地址'),
              keyboardType: TextInputType.url,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: port,
              decoration: const InputDecoration(labelText: '端口'),
              keyboardType: TextInputType.number,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final p = int.tryParse(port.text);
              if (host.text.trim().isEmpty || p == null || p < 1 || p > 65535)
                return;
              final h = host.text.trim();
              Navigator.pop(ctx);
              pin.clear();
              invoke('manual', {'host': h, 'port': p});
            },
            child: const Text('连接'),
          ),
        ],
      ),
    ).whenComplete(() {
      host.dispose();
      port.dispose();
    });
  }

  void forget(String name) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('解除配对？'),
        content: Text('删除手机保存的 ${name} 配对信息，下一次需要重新输入电视验证码。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              invoke('forget', {'name': name});
            },
            child: const Text('解除'),
          ),
        ],
      ),
    );
  }

  /// Send Wake/Sleep and remember it optimistically; the native side also
  /// persists it as the last power action for inference after a restart.
  void sendPower(String keyName) {
    if (!connected) return;
    setState(() => powerOverride = powerAfterKey(keyName));
    key(keyName);
    notice(keyName == 'Wake' ? '已发送唤醒' : '已发送睡眠');
  }

  /// Single tap toggles: asleep -> Wake, awake/unknown -> Sleep.
  void powerTap() {
    if (!connected) return;
    sendPower(nextPowerKey(tvPower));
  }

  /// Long press keeps the explicit choice as a fallback when the inferred
  /// state does not match the TV (e.g. someone used the physical remote).
  void powerMenu() {
    if (!connected) return;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.power_settings_new),
              title: const Text('唤醒 Apple TV'),
              onTap: () {
                Navigator.pop(ctx);
                sendPower('Wake');
              },
            ),
            ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: const Text('使 Apple TV 睡眠'),
              onTap: () {
                Navigator.pop(ctx);
                sendPower('Sleep');
              },
            ),
          ],
        ),
      ),
    );
  }

  void appList() async {
    if (!connected) return;
    await invoke('loadApps');
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => _AppSheet(
        initial: state,
        launch: (id) {
          invoke('launch', {'id': id});
          Navigator.pop(ctx);
        },
      ),
    );
  }

  Widget label(String label, [String? detail]) => Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: colors.onSurfaceVariant,
              letterSpacing: 1.1,
            ),
          ),
          if (detail != null) ...[
            const Spacer(),
            Text(
              detail,
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ],
        ],
      );

  Widget card(
    Widget child, {
    EdgeInsetsGeometry padding = const EdgeInsets.all(16),
  }) =>
      _GlassSurface(radius: 24, padding: padding, child: child);

  Widget iconButton(
    IconData icon,
    String label,
    VoidCallback? onTap, {
    VoidCallback? onLongPress,
    bool highlighted = false,
  }) =>
      Material(
        color:
            highlighted ? colors.primaryContainer : colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Semantics(
            button: true,
            label: label,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    color: onTap == null
                        ? colors.onSurface.withValues(alpha: .35)
                        : colors.onSurface,
                    size: 25,
                  ),
                  const SizedBox(height: 5),
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    style:
                        TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  Widget statusPill(String title, bool online) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: (online ? colors.primary : colors.onSurfaceVariant).withValues(
            alpha: .1,
          ),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 4,
              backgroundColor:
                  online ? colors.primary : colors.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Text(
              title,
              style: TextStyle(
                color: online ? colors.primary : colors.onSurfaceVariant,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );

  Widget devicePage() {
    final list = (state['devices'] as List?) ?? [];
    final scanning = state['scanning'] == true;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 15, 20, 28),
      children: [
        Text(
          '发现设备',
          style: Theme.of(context)
              .textTheme
              .headlineMedium
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Text(
          '与 Apple TV 连接同一个家庭网络。',
          style: TextStyle(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 22),
        card(
          Column(
            children: [
              Container(
                width: 66,
                height: 66,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Icon(
                  Icons.tv_rounded,
                  size: 34,
                  color: colors.onPrimaryContainer,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                scanning
                    ? '正在寻找 Apple TV'
                    : list.isEmpty
                        ? '附近暂无设备'
                        : '选择要控制的电视',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 17,
                ),
              ),
              const SizedBox(height: 8),
              if (scanning)
                const LinearProgressIndicator()
              else
                Text(
                  '确保电视已开机，路由器未隔离设备',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: scanning ? null : () => invoke('scan'),
                icon: const Icon(Icons.wifi_find_rounded),
                label: const Text('重新搜索'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        label('可用设备', '${list.length} 台'),
        const SizedBox(height: 10),
        for (final d in list.whereType<Map>())
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: card(
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor: colors.primaryContainer,
                  child: const Icon(Icons.tv_outlined),
                ),
                title: Text(d['name']?.toString() ?? 'Apple TV'),
                subtitle: Text(
                  d['paired'] == true
                      ? '已配对 · ${d['host']}'
                      : '${d['host']} · 待配对',
                ),
                trailing: d['paired'] == true
                    ? IconButton(
                        icon: const Icon(Icons.more_vert),
                        tooltip: '解除配对',
                        onPressed: () => forget(d['name'].toString()),
                      )
                    : const Icon(Icons.chevron_right),
                onTap: () => selectDevice(d['name'].toString()),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            ),
          ),
        if (state['message'] != null)
          Text(
            state['message'].toString(),
            style: TextStyle(color: colors.error),
          ),
        OutlinedButton.icon(
          onPressed: manual,
          icon: const Icon(Icons.link),
          label: const Text('手动输入地址'),
        ),
        const SizedBox(height: 14),
        Text(
          '本地直连 · 无云端中转 · 配对信息只保存在手机',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget pairingPage() {
    final ready = state['pinReady'] == true;
    final error = state['message']?.toString();
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 28),
        Icon(Icons.phonelink_lock_outlined, color: colors.primary, size: 54),
        const SizedBox(height: 20),
        Text(
          '配对 ${state['activeName'] ?? 'Apple TV'}',
          textAlign: TextAlign.center,
          style: Theme.of(context)
              .textTheme
              .headlineSmall
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        Text(
          ready ? '请输入电视屏幕上的 4 位验证码。' : error ?? '正在建立配对连接…',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: error != null ? colors.error : colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        if (ready) ...[
          TextField(
            controller: pin,
            autofocus: true,
            textAlign: TextAlign.center,
            maxLength: 4,
            style: const TextStyle(
              fontSize: 30,
              letterSpacing: 16,
              fontWeight: FontWeight.w700,
            ),
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              hintText: '0000',
              counterText: '',
            ),
            onSubmitted: (_) {
              if (pin.text.length == 4) invoke('pin', {'pin': pin.text});
            },
          ),
          const SizedBox(height: 14),
          FilledButton(
            onPressed: () {
              if (pin.text.length == 4) invoke('pin', {'pin': pin.text});
            },
            child: const Text('完成配对'),
          ),
        ] else if (error != null)
          FilledButton(
            onPressed: () {
              pin.clear();
              invoke('retryPair');
            },
            child: const Text('重新配对'),
          )
        else
          const Center(child: CircularProgressIndicator()),
        const SizedBox(height: 10),
        TextButton(
          onPressed: () => invoke('leave'),
          child: const Text('返回设备列表'),
        ),
      ],
    );
  }

  Widget miniKeys() => Row(
        children: [
          Expanded(
            child: iconButton(
              Icons.keyboard_arrow_left,
              '左',
              connected ? () => key('Left') : null,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: iconButton(
              Icons.keyboard_arrow_up,
              '上',
              connected ? () => key('Up') : null,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: iconButton(
              Icons.keyboard_arrow_down,
              '下',
              connected ? () => key('Down') : null,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: iconButton(
              Icons.keyboard_arrow_right,
              '右',
              connected ? () => key('Right') : null,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: iconButton(
              Icons.keyboard_return_rounded,
              '提交',
              connected ? submitText : null,
              highlighted: true,
            ),
          ),
        ],
      );

  Widget keyboardPanel() => card(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.keyboard, size: 19, color: colors.primary),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '电视文字输入',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.keyboard_hide_outlined),
                  tooltip: '隐藏键盘',
                  onPressed: () {
                    keyboardFocus.unfocus();
                    setState(() => showKeyboard = false);
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: text,
              focusNode: keyboardFocus,
              enabled: tvFocused,
              autocorrect: false,
              enableSuggestions: true,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                hintText: '直接在手机输入中文…',
                prefixIcon: Icon(Icons.edit_outlined),
              ),
              onSubmitted: (_) => submitText(),
            ),
            const SizedBox(height: 10),
            miniKeys(),
            const SizedBox(height: 8),
            Text(
              '提交键发送电视的回车/下一项，不再模拟遥控器确认。',
              style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
            ),
          ],
        ),
      );

  Widget remotePage() {
    final status = state['connection']?.toString();
    final compact = MediaQuery.viewInsetsOf(context).bottom > 100;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return LayoutBuilder(
      builder: (context, constraints) {
        final touchHeight = (MediaQuery.sizeOf(context).height * .44).clamp(
          260.0,
          430.0,
        );
        final diameter = (constraints.maxWidth * .21).clamp(68.0, 86.0);
        return ListView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: _GlassSurface(
                    radius: 32,
                    padding: EdgeInsets.zero,
                    child: _Pressable(
                      onTap: () {
                        haptic();
                        invoke('leave');
                      },
                      borderRadius: BorderRadius.circular(32),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.tv_rounded,
                              color: colors.onSurface,
                              size: 21,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    state['activeName']?.toString() ??
                                        'Apple TV',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 16,
                                      color: colors.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: connected
                                              ? const Color(0xff30b768)
                                              : colors.onSurfaceVariant
                                                  .withValues(alpha: .6),
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Expanded(
                                        child: Text(
                                          connected
                                              ? '已连接'
                                              : status == 'connecting'
                                                  ? '正在连接'
                                                  : '未连接',
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: colors.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 18,
                              color: colors.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                _SoftControl(
                  diameter: 54,
                  icon: Icons.power_settings_new_rounded,
                  // Moon badge + dimmed icon while the TV is (believed)
                  // asleep, so the next tap clearly means "wake".
                  badgeIcon:
                      tvPower == TvPower.asleep ? Icons.bedtime_rounded : null,
                  dimmed: tvPower == TvPower.asleep,
                  tooltip: tvPower == TvPower.asleep
                      ? '唤醒 Apple TV（长按选择）'
                      : '使 Apple TV 睡眠（长按选择）',
                  onTap: connected
                      ? () {
                          haptic();
                          powerTap();
                        }
                      : null,
                  onHold: connected
                      ? () {
                          haptic();
                          powerMenu();
                        }
                      : null,
                ),
              ],
            ),
            if (needsGuide) ...[
              const SizedBox(height: 13),
              guideBanner(),
            ],
            if (!connected) ...[
              const SizedBox(height: 13),
              _GlassSurface(
                child: Column(
                  children: [
                    Text(
                      state['message']?.toString() ?? '正在建立加密连接…',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (status == 'connecting')
                      const LinearProgressIndicator()
                    else
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          TextButton.icon(
                            onPressed: () => invoke('leave'),
                            icon: const Icon(Icons.tv),
                            label: const Text('设备'),
                          ),
                          FilledButton.icon(
                            onPressed: () => invoke('reconnect'),
                            icon: const Icon(Icons.refresh),
                            label: const Text('重新连接'),
                          ),
                        ],
                      ),
                    if (status != 'connecting')
                      TextButton(
                        onPressed: () {
                          final name = state['activeName']?.toString();
                          if (name != null) forget(name);
                        },
                        child: const Text('解除配对后重新连接'),
                      ),
                  ],
                ),
              ),
            ],
            if (showKeyboard && tvFocused) ...[
              const SizedBox(height: 14),
              keyboardPanel(),
            ],
            if (!(compact && showKeyboard)) ...[
              const SizedBox(height: 16),
              _GlassSurface(
                radius: 38,
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                child: Column(
                  children: [
                    SizedBox(
                      height: touchHeight - 58,
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: touchMode
                                ? TouchSurface(
                                    enabled: connected,
                                    onTap: tap,
                                    onHold: () => key('Select', hold: true),
                                    send: (phase, x, y) => invoke(
                                        'touch',
                                        {
                                          'phase': phase,
                                          'x': x,
                                          'y': y,
                                        },
                                        false),
                                  )
                                : _DirectionPad(
                                    enabled: connected,
                                    onKey: key,
                                    onTap: tap,
                                  ),
                          ),
                          Positioned(
                            top: 2,
                            right: 2,
                            child: _ToolIcon(
                              icon: touchMode
                                  ? Icons.control_camera_outlined
                                  : Icons.touch_app_outlined,
                              tooltip: touchMode ? '方向' : '触控',
                              onTap: () {
                                haptic();
                                setState(() => touchMode = !touchMode);
                                invoke(
                                  'setTouchMode',
                                  {'touch': touchMode},
                                  false,
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      height: 1,
                      margin: const EdgeInsets.symmetric(horizontal: 15),
                      color: colors.outlineVariant.withValues(alpha: .55),
                    ),
                    SizedBox(
                      height: 54,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          _ToolIcon(
                            icon: Icons.replay_10_rounded,
                            tooltip: '快退 10 秒',
                            onTap: connected
                                ? () {
                                    haptic();
                                    invoke('skip', {'seconds': -10});
                                  }
                                : null,
                          ),
                          _ToolIcon(
                            icon: Icons.keyboard_alt_outlined,
                            tooltip: '键盘',
                            onTap: connected
                                ? () {
                                    haptic();
                                    openKeyboard();
                                  }
                                : null,
                          ),
                          _ToolIcon(
                            icon: Icons.apps_rounded,
                            tooltip: '电视应用',
                            onTap: connected
                                ? () {
                                    haptic();
                                    appList();
                                  }
                                : null,
                          ),
                          _ToolIcon(
                            icon: Icons.forward_10_rounded,
                            tooltip: '快进 10 秒',
                            onTap: connected
                                ? () {
                                    haptic();
                                    invoke('skip', {'seconds': 10});
                                  }
                                : null,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _RemoteButton(
                    diameter: diameter,
                    icon: Icons.chevron_left_rounded,
                    label: '返回',
                    onTap: connected ? () => key('Menu') : null,
                    onLongPress:
                        connected ? () => key('Menu', hold: true) : null,
                    emphasis: true,
                  ),
                  _RemoteButton(
                    diameter: diameter,
                    icon: Icons.tv_rounded,
                    label: '主屏',
                    onTap: connected ? () => key('Home') : null,
                    onLongPress:
                        connected ? () => key('Home', hold: true) : null,
                  ),
                  _RemoteButton(
                    diameter: diameter,
                    icon: Icons.play_arrow_rounded,
                    label: '播放/暂停',
                    onTap: connected ? () => key('PlayPause') : null,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _GlassSurface(
                radius: 28,
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                child: Row(
                  children: [
                    Expanded(
                      child: _VolumeControl(
                        icon: state['muted'] == true
                            ? Icons.volume_off_rounded
                            : Icons.volume_mute_rounded,
                        label: '静音',
                        tooltip: '静音',
                        active: state['muted'] == true,
                        onTap: connected
                            ? () {
                                haptic();
                                invoke('mute');
                              }
                            : null,
                      ),
                    ),
                    Container(
                      height: 28,
                      width: 1,
                      color: colors.outlineVariant.withValues(alpha: .65),
                    ),
                    Expanded(
                      child: _VolumeControl(
                        icon: Icons.volume_down_rounded,
                        label: '音量 −',
                        onTap: connected ? () => key('VolumeDown') : null,
                        onHold: connected
                            ? () => key('VolumeDown', hold: true)
                            : null,
                      ),
                    ),
                    Container(
                      height: 28,
                      width: 1,
                      color: colors.outlineVariant.withValues(alpha: .65),
                    ),
                    Expanded(
                      child: _VolumeControl(
                        icon: Icons.volume_up_rounded,
                        label: '音量 +',
                        onTap: connected ? () => key('VolumeUp') : null,
                        onHold: connected
                            ? () => key('VolumeUp', hold: true)
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _ToolIcon(
                    icon: Icons.keyboard_alt_outlined,
                    tooltip: '键盘',
                    label: '键盘',
                    onTap: connected
                        ? () {
                            haptic();
                            openKeyboard();
                          }
                        : null,
                  ),
                  _ToolIcon(
                    icon: Icons.apps_rounded,
                    tooltip: '打开电视应用',
                    label: 'App',
                    onTap: connected
                        ? () {
                            haptic();
                            appList();
                          }
                        : null,
                  ),
                  _ToolIcon(
                    icon: Icons.bedtime_outlined,
                    tooltip: '睡眠',
                    label: '睡眠',
                    onTap: connected ? () => sendPower('Sleep') : null,
                  ),
                  _ToolIcon(
                    icon: Icons.info_outline,
                    tooltip: availableUpdate == null ? '关于' : '发现新版本',
                    label: '关于',
                    badge: availableUpdate != null,
                    onTap: () {
                      haptic();
                      showAppAbout();
                    },
                  ),
                  _ToolIcon(
                    icon: dark
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    tooltip: '切换主题',
                    label: '主题',
                    onTap: () {
                      haptic();
                      widget.toggleTheme();
                    },
                  ),
                  _ToolIcon(
                    icon: vibrate ? Icons.vibration : Icons.mobile_off,
                    tooltip: vibrate ? '关闭触感' : '开启触感',
                    label: '触感',
                    onTap: () {
                      setState(() => vibrate = !vibrate);
                      haptic();
                    },
                  ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDevice = stage == 'devices';
    final darkTheme = Theme.of(context).brightness == Brightness.dark;
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        statusBarIconBrightness: darkTheme ? Brightness.light : Brightness.dark,
        systemNavigationBarIconBrightness:
            darkTheme ? Brightness.light : Brightness.dark,
      ),
    );
    return Scaffold(
      appBar: stage == 'remote'
          ? null
          : AppBar(
              backgroundColor: Colors.transparent,
              automaticallyImplyLeading: false,
              elevation: 0,
              leading: isDevice
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.chevron_left),
                      tooltip: '设备列表',
                      onPressed: () => invoke('leave'),
                    ),
              title: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [colors.primaryContainer, colors.surface],
                      ),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(
                      Icons.settings_remote_rounded,
                      size: 19,
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(width: 9),
                  const Text(
                    '遥控',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 19),
                  ),
                ],
              ),
              actions: [
                IconButton(
                  icon: Icon(vibrate ? Icons.vibration : Icons.mobile_off),
                  tooltip: vibrate ? '关闭触感' : '开启触感',
                  onPressed: () => setState(() => vibrate = !vibrate),
                ),
                IconButton(
                  icon: Icon(
                    Theme.of(context).brightness == Brightness.dark
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                  ),
                  tooltip: '切换主题',
                  onPressed: widget.toggleTheme,
                ),
                aboutButton(),
                const SizedBox(width: 6),
              ],
            ),
      extendBodyBehindAppBar: false,
      body: Stack(
        children: [
          const Positioned.fill(child: _AmbientBackground()),
          SafeArea(
            child: stage == 'pairing'
                ? pairingPage()
                : stage == 'remote'
                    ? remotePage()
                    : devicePage(),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    subscription.cancel();
    textTimer?.cancel();
    updateTimer?.cancel();
    pin.dispose();
    text.dispose();
    keyboardFocus.dispose();
    super.dispose();
  }
}

class TouchSurface extends StatefulWidget {
  const TouchSurface({
    super.key,
    required this.enabled,
    required this.onTap,
    required this.onHold,
    required this.send,
  });
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback onHold;
  final Future<bool> Function(String, int, int) send;
  @override
  State<TouchSurface> createState() => _TouchSurfaceState();
}

class _TouchSurfaceState extends State<TouchSurface> {
  Offset? start;
  Offset last = Offset.zero;
  Size size = Size.zero;
  int? pointer;
  bool dragging = false;
  bool held = false;
  bool pressing = false;
  Timer? longPress;
  final watch = Stopwatch();
  int lastEmission = 0;
  void emit(String phase, Offset position) {
    final x =
        ((position.dx / math.max(size.width, 1)) * 1000).clamp(0, 1000).round();
    final y = ((position.dy / math.max(size.height, 1)) * 1000)
        .clamp(0, 1000)
        .round();
    unawaited(widget.send(phase, x, y));
  }

  void down(PointerDownEvent e) {
    if (!widget.enabled || pointer != null) return;
    pointer = e.pointer;
    start = e.localPosition;
    last = e.localPosition;
    dragging = false;
    held = false;
    watch.reset();
    watch.start();
    lastEmission = 0;
    setState(() => pressing = true);
    longPress = Timer(const Duration(milliseconds: 550), () {
      if (!dragging && pointer != null) {
        held = true;
        widget.onHold();
      }
    });
  }

  void move(PointerMoveEvent e) {
    if (e.pointer != pointer || start == null || held) return;
    last = e.localPosition;
    if (!dragging && (last - start!).distance >= 7) {
      longPress?.cancel();
      dragging = true;
      emit('Press', start!);
      // Always deliver the first movement, even for sub-16ms fast swipes.
      // Throttle subsequent moves only; Press and Release alone may drop a drag.
      lastEmission = watch.elapsedMilliseconds;
      emit('Hold', last);
      return;
    }
    final now = watch.elapsedMilliseconds;
    if (dragging && now - lastEmission >= 16) {
      lastEmission = now;
      emit('Hold', last);
    }
  }

  void end(PointerEvent e, bool cancelled) {
    if (e.pointer != pointer) return;
    longPress?.cancel();
    watch.stop();
    if (dragging)
      emit('Release', cancelled ? last : e.localPosition);
    else if (!held && !cancelled) widget.onTap();
    pointer = null;
    start = null;
    dragging = false;
    held = false;
    if (mounted) setState(() => pressing = false);
  }

  @override
  void didUpdateWidget(TouchSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled) {
      longPress?.cancel();
      pointer = null;
      start = null;
      dragging = false;
      pressing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (ctx, constraints) {
        size = Size(constraints.maxWidth, constraints.maxHeight);
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: down,
          onPointerMove: move,
          onPointerUp: (e) => end(e, false),
          onPointerCancel: (e) => end(e, true),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: pressing
                    ? [
                        scheme.primaryContainer.withValues(alpha: .5),
                        scheme.surface.withValues(alpha: .65),
                      ]
                    : [
                        scheme.surface.withValues(alpha: .64),
                        scheme.surfaceContainerHigh.withValues(alpha: .45),
                      ],
              ),
              border: Border.all(
                color: pressing
                    ? scheme.primary.withValues(alpha: .7)
                    : scheme.outlineVariant.withValues(alpha: .3),
              ),
              borderRadius: BorderRadius.circular(30),
            ),
            child: Stack(
              children: [
                Positioned(
                  top: 16,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      height: 4,
                      width: 38,
                      decoration: BoxDecoration(
                        color: scheme.onSurfaceVariant.withValues(alpha: .13),
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.touch_app_outlined,
                        color: scheme.onSurfaceVariant.withValues(alpha: .35),
                        size: 29,
                      ),
                      const SizedBox(height: 9),
                      Text(
                        '触控板',
                        style: TextStyle(
                          color: scheme.onSurfaceVariant.withValues(alpha: .65),
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '滑动 · 点击 · 长按',
                        style: TextStyle(
                          color: scheme.onSurfaceVariant.withValues(alpha: .52),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    longPress?.cancel();
    super.dispose();
  }
}

/// Press feedback wrapper: quick scale-down + fade on touch, spring back on
/// release. Haptics are fired by the caller's handler so each control can
/// pick its own intensity.
class _Pressable extends StatefulWidget {
  const _Pressable({
    required this.child,
    this.onTap,
    this.onLongPress,
    this.borderRadius,
  });
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final BorderRadius? borderRadius;
  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool pressed = false;
  void setPressed(bool value) {
    if (pressed != value && mounted) setState(() => pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => setPressed(true) : null,
      onTapUp: enabled ? (_) => setPressed(false) : null,
      onTapCancel: enabled ? () => setPressed(false) : null,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: pressed ? .92 : 1,
        duration: const Duration(milliseconds: 90),
        curve: Curves.easeOut,
        child: AnimatedOpacity(
          opacity: pressed ? .82 : 1,
          duration: const Duration(milliseconds: 90),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Direction mode: a full-width circular clickpad like a physical Siri
/// Remote — four large ring sectors plus a raised center OK button. Each
/// sector and OK press independently (scale + highlight + haptic via onKey).
class _DirectionPad extends StatelessWidget {
  const _DirectionPad({
    required this.enabled,
    required this.onKey,
    required this.onTap,
  });
  final bool enabled;
  final Future<void> Function(String, {bool hold}) onKey;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size =
            math.min(constraints.maxWidth - 12, constraints.maxHeight - 8);
        final okSize = size * .40;
        Widget sector(
            IconData icon, String name, String label, Alignment align) {
          return Align(
            alignment: align,
            child: Tooltip(
              message: label,
              child: Semantics(
                button: true,
                label: label,
                enabled: enabled,
                child: _Pressable(
                  onTap: enabled ? () => onKey(name) : null,
                  onLongPress: enabled ? () => onKey(name, hold: true) : null,
                  child: SizedBox(
                    width: size * .34,
                    height: size * .34,
                    child: Icon(
                      icon,
                      size: size * .13,
                      color: enabled
                          ? scheme.onSurface
                          : scheme.onSurface.withValues(alpha: .3),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        return Center(
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: dark
                    ? [
                        Colors.white.withValues(alpha: .16),
                        Colors.white.withValues(alpha: .06),
                      ]
                    : [
                        Colors.white.withValues(alpha: .72),
                        Colors.white.withValues(alpha: .38),
                      ],
              ),
              border: Border.all(
                color: dark
                    ? Colors.white.withValues(alpha: .25)
                    : Colors.white.withValues(alpha: .85),
                width: 1.4,
              ),
              boxShadow: [
                BoxShadow(
                  color: (dark ? Colors.black : const Color(0xff8397ad))
                      .withValues(alpha: dark ? .35 : .22),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
                BoxShadow(
                  color: Colors.white.withValues(alpha: dark ? .05 : .8),
                  blurRadius: 12,
                  offset: const Offset(-6, -6),
                ),
              ],
            ),
            child: Stack(
              children: [
                sector(Icons.keyboard_arrow_up_rounded, 'Up', '上',
                    Alignment.topCenter),
                sector(Icons.keyboard_arrow_down_rounded, 'Down', '下',
                    Alignment.bottomCenter),
                sector(Icons.keyboard_arrow_left_rounded, 'Left', '左',
                    Alignment.centerLeft),
                sector(Icons.keyboard_arrow_right_rounded, 'Right', '右',
                    Alignment.centerRight),
                Center(
                  child: Tooltip(
                    message: '确定',
                    child: Semantics(
                      button: true,
                      label: '确定',
                      enabled: enabled,
                      child: _Pressable(
                        onTap: enabled ? onTap : null,
                        onLongPress:
                            enabled ? () => onKey('Select', hold: true) : null,
                        child: Container(
                          width: okSize,
                          height: okSize,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0xff5b8def), Color(0xff3b6fd4)],
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xff3b6fd4)
                                    .withValues(alpha: .45),
                                blurRadius: 18,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: const Center(
                            child: Text(
                              'OK',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _AppSheet extends StatelessWidget {
  const _AppSheet({required this.initial, required this.launch});
  final Map initial;
  final void Function(String) launch;
  @override
  Widget build(BuildContext context) {
    // Poll only native state while sheet is open, not the Apple TV.
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .63,
        child: _AppListContent(initial: initial, launch: launch),
      ),
    );
  }
}

class _AppListContent extends StatefulWidget {
  const _AppListContent({required this.initial, required this.launch});
  final Map initial;
  final void Function(String) launch;
  @override
  State<_AppListContent> createState() => _AppListContentState();
}

class _AppListContentState extends State<_AppListContent> {
  late Map current;
  Timer? timer;
  @override
  void initState() {
    super.initState();
    current = widget.initial;
    timer = Timer.periodic(const Duration(milliseconds: 300), (_) async {
      try {
        final value = await control.invokeMethod<dynamic>('state');
        if (mounted && value is Map) setState(() => current = value);
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = (current['apps'] as List?) ?? [];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '电视应用',
                  style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.refresh),
                onPressed: () => control.invokeMethod('loadApps'),
              ),
            ],
          ),
        ),
        if (current['appLoading'] == true) const LinearProgressIndicator(),
        Expanded(
          child: items.isEmpty
              ? const Center(child: Text('暂无应用，点击刷新重试'))
              : GridView.builder(
                  padding: const EdgeInsets.all(16),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: .91,
                  ),
                  itemCount: items.length,
                  itemBuilder: (ctx, i) {
                    final item = items[i] as Map;
                    final name = item['name']?.toString() ?? 'App';
                    return InkWell(
                      onTap: () => widget.launch(item['id'].toString()),
                      borderRadius: BorderRadius.circular(20),
                      child: Container(
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _AppIcon(
                              bundleId: item['id']?.toString() ?? '',
                              name: name,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// The interface is inspired by iPhone's touch remote layout rather than
/// using its brand assets. All gradients and glyphs are drawn locally.

/// Pure solid-color gradient background (light by default, dark optional).
/// Frosted-glass surfaces float above it; no decorative blobs or patterns.
class _AmbientBackground extends StatelessWidget {
  const _AmbientBackground();
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xff1b2340), Color(0xff27356e), Color(0xff16203c)]
              : const [Color(0xffdfe9f7), Color(0xffeef3fb), Color(0xfff7fafd)],
        ),
      ),
    );
  }
}

class _GlassSurface extends StatelessWidget {
  const _GlassSurface({
    required this.child,
    this.radius = 26,
    this.padding = const EdgeInsets.all(14),
  });
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: (dark ? Colors.black : const Color(0xff8397ad)).withValues(
              alpha: dark ? .20 : .17,
            ),
            blurRadius: 19,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: dark
                    ? [
                        Colors.white.withValues(alpha: .14),
                        Colors.white.withValues(alpha: .07),
                      ]
                    : [
                        Colors.white.withValues(alpha: .58),
                        Colors.white.withValues(alpha: .34),
                      ],
              ),
              border: Border.all(
                color: dark
                    ? Colors.white.withValues(alpha: .22)
                    : Colors.white.withValues(alpha: .75),
                width: 1.2,
              ),
              borderRadius: BorderRadius.circular(radius),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Round frosted-glass control with press scale/highlight feedback.
class _SoftControl extends StatelessWidget {
  const _SoftControl({
    required this.diameter,
    required this.icon,
    required this.tooltip,
    this.onTap,
    this.onHold,
    this.emphasis = false,
    this.badgeIcon,
    this.dimmed = false,
  });
  final double diameter;
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final VoidCallback? onHold;
  final bool emphasis;
  final IconData? badgeIcon;
  final bool dimmed;
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        enabled: enabled,
        child: _Pressable(
          onTap: onTap,
          onLongPress: onHold,
          child: ClipOval(
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
              child: Container(
                width: diameter,
                height: diameter,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: dark
                        ? [
                            Colors.white
                                .withValues(alpha: emphasis ? .22 : .16),
                            Colors.white.withValues(alpha: .07),
                          ]
                        : [
                            Colors.white
                                .withValues(alpha: emphasis ? .78 : .62),
                            Colors.white.withValues(alpha: .36),
                          ],
                  ),
                  border: Border.all(
                    color: dark
                        ? Colors.white.withValues(alpha: .24)
                        : Colors.white.withValues(alpha: .8),
                    width: 1.2,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: (dark ? Colors.black : const Color(0xff94a3b8))
                          .withValues(alpha: dark ? .35 : .24),
                      blurRadius: 14,
                      offset: const Offset(3, 6),
                    ),
                  ],
                ),
                child: Stack(
                  alignment: Alignment.center,
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      icon,
                      size: diameter * .43,
                      color: !enabled
                          ? scheme.onSurface.withValues(alpha: .3)
                          : dimmed
                              ? scheme.onSurface.withValues(alpha: .45)
                              : scheme.onSurface,
                    ),
                    if (badgeIcon != null)
                      Positioned(
                        right: -diameter * .16,
                        bottom: -diameter * .1,
                        child: Icon(
                          badgeIcon,
                          size: diameter * .3,
                          color: scheme.primary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RemoteButton extends StatelessWidget {
  const _RemoteButton({
    required this.diameter,
    required this.icon,
    required this.label,
    this.onTap,
    this.onLongPress,
    this.emphasis = false,
  });
  final double diameter;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool emphasis;
  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SoftControl(
            diameter: diameter,
            icon: icon,
            tooltip: label,
            onTap: onTap,
            onHold: onLongPress,
            emphasis: emphasis,
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );
}

class _ToolIcon extends StatelessWidget {
  const _ToolIcon({
    required this.icon,
    required this.tooltip,
    this.onTap,
    this.label,
    this.badge = false,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final String? label;
  final bool badge;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final color = enabled
        ? scheme.onSurfaceVariant
        : scheme.onSurfaceVariant.withValues(alpha: .35);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        enabled: enabled,
        child: _Pressable(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Badge(
                  isLabelVisible: badge,
                  child: Icon(icon, size: 24, color: color),
                ),
                if (label != null) ...[
                  const SizedBox(height: 3),
                  Text(label!, style: TextStyle(fontSize: 11, color: color)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _VolumeControl extends StatelessWidget {
  const _VolumeControl({
    required this.icon,
    required this.label,
    this.onTap,
    this.onHold,
    this.tooltip,
    this.active = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onHold;
  final String? tooltip;
  final bool active;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = onTap == null
        ? Theme.of(context).disabledColor
        : active
            ? scheme.primary
            : scheme.onSurface;
    final child = _Pressable(
      onTap: onTap,
      onLongPress: onHold,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 13),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 23, color: color),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
    if (tooltip == null) return child;
    return Tooltip(
      message: tooltip!,
      child: Semantics(button: true, label: tooltip, child: child),
    );
  }
}

class _AppIcon extends StatelessWidget {
  const _AppIcon({required this.bundleId, required this.name});
  final String bundleId, name;
  @override
  Widget build(BuildContext context) {
    final id = bundleId.toLowerCase();
    final title = name.toLowerCase();
    bool has(String s) => id.contains(s) || title.contains(s);
    IconData icon = Icons.apps_rounded;
    List<Color> colors = const [Color(0xff7c91ab), Color(0xff4b617e)];
    bool photos = false;
    String? word;
    if (has('setting') || has('设置')) {
      icon = Icons.settings_rounded;
      colors = const [Color(0xffa6aab2), Color(0xff5f666f)];
    } else if (has('appstore') || has('app store')) {
      icon = Icons.architecture_rounded;
      colors = const [Color(0xff6fd4fd), Color(0xff0675e3)];
    } else if (has('photos') || has('照片')) {
      photos = true;
      colors = const [Colors.white, Color(0xffedf2f7)];
    } else if (has('music') || has('音乐')) {
      icon = Icons.music_note_rounded;
      colors = const [Color(0xffff879b), Color(0xffed2868)];
    } else if (has('podcast') || has('播客')) {
      icon = Icons.podcasts_rounded;
      colors = const [Color(0xffd789ff), Color(0xff8547d9)];
    } else if (has('facetime')) {
      icon = Icons.videocam_rounded;
      colors = const [Color(0xff72eb94), Color(0xff1cae4b)];
    } else if (has('fitness') || has('健身')) {
      icon = Icons.directions_run_rounded;
      colors = const [Color(0xff667b38), Color(0xff253216)];
    } else if (has('search') || has('搜索')) {
      icon = Icons.search_rounded;
      colors = const [Color(0xffb8c0cd), Color(0xff6f788b)];
    } else if (has('computer') || has('homesharing') || has('电脑')) {
      icon = Icons.desktop_windows_rounded;
      colors = const [Color(0xff77c8fa), Color(0xff227bc4)];
    } else if (has('arcade') || has('game') || has('游戏')) {
      icon = Icons.sports_esports_rounded;
      colors = const [Color(0xffffb0b3), Color(0xffe95378)];
    } else if (has('movie') || has('电影')) {
      icon = Icons.movie_rounded;
      colors = const [Color(0xff90d8fa), Color(0xff1675c3)];
    } else if (has('homekit') || title == 'home' || title == '家庭') {
      icon = Icons.home_rounded;
      colors = const [Color(0xffffc376), Color(0xffef8f36)];
    } else if (has('youtube')) {
      icon = Icons.play_arrow_rounded;
      colors = const [Color(0xffff5555), Color(0xffd81523)];
    } else if (has('netflix')) {
      word = 'N';
      colors = const [Color(0xff29292e), Color(0xff08080b)];
    } else if (has('infuse')) {
      icon = Icons.play_arrow_rounded;
      colors = const [Color(0xffffc56a), Color(0xfff28c22)];
    } else if (has('plex')) {
      icon = Icons.chevron_right_rounded;
      colors = const [Color(0xff55545a), Color(0xff17171b)];
    } else if (has('disney')) {
      word = 'D+';
      colors = const [Color(0xff0d78cb), Color(0xff162253)];
    } else if (has('primevideo') || has('prime video')) {
      icon = Icons.play_arrow_rounded;
      colors = const [Color(0xff5cd3ff), Color(0xff1265ac)];
    } else if (id.startsWith('com.apple.') && (has('tv') || has('watchlist')) ||
        title == 'tv' ||
        title == 'apple tv') {
      word = 'tv';
      colors = const [Color(0xff4d5159), Color(0xff17181d)];
    } else if (!id.startsWith('com.apple.')) {
      word = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    }
    return Semantics(
      label: '${name} 图标',
      child: Container(
        width: 55,
        height: 55,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(15),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: colors,
          ),
          boxShadow: [
            BoxShadow(
              color: colors.last.withValues(alpha: .23),
              blurRadius: 8,
              offset: const Offset(0, 4),
            ),
          ],
          border: Border.all(color: Colors.white.withValues(alpha: .26)),
        ),
        child: Center(
          child: photos
              ? SizedBox(
                  width: 36,
                  height: 36,
                  child: CustomPaint(painter: _PhotoPetals()),
                )
              : word != null
                  ? Text(
                      word,
                      style: TextStyle(
                        color: has('netflix')
                            ? const Color(0xffe84150)
                            : Colors.white,
                        fontSize: word.length > 1 ? 21 : 28,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -1,
                      ),
                    )
                  : Icon(icon, size: 30, color: Colors.white),
        ),
      ),
    );
  }
}

class _PhotoPetals extends CustomPainter {
  @override
  void paint(Canvas c, Size s) {
    final center = s.center(Offset.zero);
    final palette = [
      Colors.pinkAccent,
      Colors.redAccent,
      Colors.orangeAccent,
      Colors.amber,
      Colors.lightGreen,
      Colors.cyan,
      Colors.lightBlue,
      Colors.deepPurpleAccent,
    ];
    for (var i = 0; i < 8; i++) {
      c.save();
      c.translate(center.dx, center.dy);
      c.rotate(i * math.pi / 4);
      c.drawOval(
        Rect.fromCenter(
          center: Offset(0, -s.height * .19),
          width: s.width * .30,
          height: s.height * .52,
        ),
        Paint()..color = palette[i].withValues(alpha: .78),
      );
      c.restore();
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

enum _UpdatePhase { idle, downloading, needsPermission, installing, error }

/// In-app update flow: download inside the app, verify size + SHA-256
/// against the validated manifest, then hand the file to the Android
/// system installer. The user always confirms the actual install; nothing
/// is installed silently.
class UpdateDialog extends StatefulWidget {
  const UpdateDialog({
    super.key,
    required this.update,
    required this.installedName,
    required this.downloader,
    required this.onOpenRelease,
  });

  final AvailableUpdate update;
  final String? installedName;
  final ApkDownloader downloader;
  final VoidCallback onOpenRelease;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  _UpdatePhase phase = _UpdatePhase.idle;
  double progress = 0;
  String? errorText;
  File? downloadedFile;
  UpdateCancelToken? cancelToken;

  String get _sizeText =>
      '${(widget.update.size / (1024 * 1024)).toStringAsFixed(1)} MB';

  Future<void> _download() async {
    setState(() {
      phase = _UpdatePhase.downloading;
      progress = 0;
      errorText = null;
    });
    cancelToken = UpdateCancelToken();
    try {
      final dirPath = await updateChannel.invokeMethod<String>('updateDir');
      if (dirPath == null || dirPath.isEmpty) {
        throw const UpdateDownloadException(UpdateDownloadFailure.network);
      }
      final file = await widget.downloader.download(
        widget.update,
        Directory(dirPath),
        cancelToken: cancelToken,
        onProgress: (received, total) {
          if (mounted && total > 0) {
            setState(() => progress = received / total);
          }
        },
      );
      downloadedFile = file;
      if (!mounted) return;
      await _install();
    } on UpdateDownloadException catch (error) {
      if (!mounted) return;
      setState(() {
        phase = _UpdatePhase.error;
        errorText = switch (error.failure) {
          UpdateDownloadFailure.cancelled => '已取消下载',
          UpdateDownloadFailure.sizeMismatch ||
          UpdateDownloadFailure.hashMismatch =>
            '下载文件校验失败，已删除，请重新下载',
          UpdateDownloadFailure.invalidSource => '更新来源验证失败，请稍后重试',
          UpdateDownloadFailure.network => '下载失败，请检查网络后重试',
        };
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        phase = _UpdatePhase.error;
        errorText = '下载失败，请检查网络后重试';
      });
    }
  }

  Future<void> _install() async {
    final file = downloadedFile;
    if (file == null) return;
    setState(() => phase = _UpdatePhase.installing);
    String? result;
    try {
      result = await updateChannel.invokeMethod<String>('installApk', {
        'path': file.path,
      });
    } catch (_) {
      result = null;
    }
    if (!mounted) return;
    switch (result) {
      case 'started':
        Navigator.pop(context);
      case 'needsPermission':
        setState(() => phase = _UpdatePhase.needsPermission);
      default:
        setState(() {
          phase = _UpdatePhase.error;
          errorText = '无法调起系统安装器，请稍后重试或手动下载安装';
        });
    }
  }

  Future<void> _openInstallSettings() async {
    try {
      await updateChannel.invokeMethod<bool>('openInstallSettings');
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final update = widget.update;
    return AlertDialog(
      title: Text('发现新版本 ${update.version}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('当前版本：${widget.installedName ?? '未知'}'),
          const SizedBox(height: 8),
          Text('ARM64 APK · $_sizeText'),
          const SizedBox(height: 12),
          ...switch (phase) {
            _UpdatePhase.idle => [
                const Text('在应用内下载并校验文件完整性，校验通过后由 Android 系统确认安装，不会静默安装。'),
              ],
            _UpdatePhase.downloading => [
                LinearProgressIndicator(value: progress > 0 ? progress : null),
                const SizedBox(height: 8),
                Text(
                    '正在下载… ${(progress * 100).toStringAsFixed(0)}%（$_sizeText）'),
              ],
            _UpdatePhase.needsPermission => [
                const Text('下载完成且校验通过。还差一步：请允许本应用安装未知来源应用，开启后回到这里点「继续安装」。'),
              ],
            _UpdatePhase.installing => [
                const Row(
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    SizedBox(width: 12),
                    Text('正在调起系统安装器…'),
                  ],
                ),
              ],
            _UpdatePhase.error => [
                Text(
                  errorText ?? '更新失败，请稍后重试',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
          },
        ],
      ),
      actions: switch (phase) {
        _UpdatePhase.idle => [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('稍后'),
            ),
            TextButton(
              onPressed: widget.onOpenRelease,
              child: const Text('发布说明'),
            ),
            FilledButton.icon(
              onPressed: _download,
              icon: const Icon(Icons.download_outlined),
              label: const Text('下载更新'),
            ),
          ],
        _UpdatePhase.downloading => [
            TextButton(
              onPressed: () => cancelToken?.cancel(),
              child: const Text('取消下载'),
            ),
          ],
        _UpdatePhase.needsPermission => [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('稍后'),
            ),
            TextButton(
                onPressed: _openInstallSettings, child: const Text('去开启')),
            FilledButton(onPressed: _install, child: const Text('继续安装')),
          ],
        _UpdatePhase.installing => const [],
        _UpdatePhase.error => [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
            FilledButton(onPressed: _download, child: const Text('重新下载')),
          ],
      },
    );
  }
}
