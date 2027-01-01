import 'dart:async';
import 'dart:io' show File, Platform;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderRepaintBoundary, SliverConstraints;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:foldable/foldable.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../app_state/boss_key_prefs.dart';
import '../app_state/cast_prefs.dart';
import '../app_state/danmaku_prefs.dart';
import '../app_state/playback_prefs.dart';
import '../app_state/sync_settings.dart';
import '../data/local/watch_store.dart';
import '../data/remote/openhongguo_service.dart';
import '../data/repository/repositories.dart';
import '../models/danmaku_cue.dart';
import '../models/drama.dart';
import '../models/playback.dart';
import '../models/series_detail.dart';
import '../multi_source/source.dart';
import '../player/episode_head_cache.dart';
import '../player/orientation_policy.dart';
import '../player/playback_health.dart';
import '../player/playback_recovery.dart';
import '../player/player_environment.dart';
import '../player/player_stage_layout.dart';
import '../player/screen_rotation.dart';
import '../player/seamless_handoff.dart';
import '../player/sleep_timer.dart';
import '../player/super_resolution.dart';
import '../player/video_output.dart';
import '../download/download_paths.dart';

import '../providers/download_providers.dart';
import '../services/download/download_store.dart';
import '../services/dlna/cast_controller.dart';
import '../services/dlna/cast_queue.dart';
import '../services/dlna/cast_media.dart';
import '../services/dlna/dlna_device.dart';
import '../services/drama_share.dart';
import '../services/screen_brightness_service.dart';
import '../services/system_volume_service.dart';
import '../providers/data_providers.dart';
import '../providers/watch_providers.dart';
import '../theme/app_colors.dart';
import '../widgets/cast_control_sheet.dart';
import '../widgets/cast_device_sheet.dart';
import '../widgets/danmaku_layer.dart';
import '../widgets/danmaku_settings.dart';
import '../widgets/duo_layout.dart';
import '../widgets/episode_comments_sheet.dart';
import '../widgets/episode_ranges.dart';
import '../widgets/fullscreen_clock.dart';
import '../widgets/player_action_rail.dart';
import '../widgets/player_actions_sheet.dart';
import '../widgets/player_info_panel.dart';
import '../widgets/player_rail_band.dart';
import '../widgets/player_sheet_header.dart';
import '../widgets/player_sleep_timer.dart';
import '../widgets/player_stage.dart';
import '../widgets/poster_artwork.dart';
import '../widgets/super_resolution_sheet.dart';

part 'player_cast_part.dart';

/// 打开播放页。
///
/// 返回 true 表示播放页是被「定时关闭」退出的：调用方不应接着恢复自己的播放
///（例如「看剧」信息流内嵌的播放器）。用户手动返回、或该剧未开播而没打开时
/// 返回 false。
Future<bool> openPlayer(
  BuildContext context,
  Drama drama, {
  int episodeNumber = 1,
  bool assumePlayable = false,
  PlayerEnvironment environment = PlayerEnvironment.live,
  String? localEpisodeId,
}) async {
  // 预约中 / 未开播的剧集没有分集，分集接口会返回空结果，SDK 会把它当成
  // 「匿名设备受限」报错（实测多季剧的新一季显示"全0集"）。在这里直接拦住。
  // 看剧流已经实际播放过第一集，可使用 assumePlayable 跳过该兜底。
  // 带 localEpisodeId 的离线播放不查分集接口，跳过该兜底。
  if (!assumePlayable &&
      localEpisodeId == null &&
      !SourceId.isExternal(drama.id) &&
      drama.episodes <= 0) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('该剧暂未开播，敬请期待')));
    return false;
  }
  final bool? closedBySleepTimer = await Navigator.of(context).push<bool>(
    PageRouteBuilder<bool>(
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      pageBuilder:
          (
            BuildContext context,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
          ) {
            return PlayerScreen(
              drama: drama,
              episodeNumber: episodeNumber,
              environment: environment,
              localEpisodeId: localEpisodeId,
            );
          },
      transitionsBuilder:
          (
            BuildContext context,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
            Widget child,
          ) {
            return FadeTransition(opacity: animation, child: child);
          },
    ),
  );
  return closedBySleepTimer ?? false;
}

/// 沉浸式播放页：解析真实播放地址（含加密密钥）后用 media_kit 播放。
///
/// 渲染输出模式按平台选择（[defaultVideoOutputMode]）：Android 用
/// [VideoOutputMode.embed]（MediaCodec 直出 Surface，mpv 的 vo=gpu 在
/// Android 模拟器上无法创建 GL 上下文）；Windows 等桌面平台用
/// [VideoOutputMode.texture]（render API 纹理渲染，vo=gpu 会弹独立
/// 原生窗口）。
///
/// 桌面键盘快捷键（CallbackShortcuts 挂在本页范围，随路由销毁失效）：
/// ↑/PgUp 上一集、↓/PgDn 下一集、空格 播放/暂停、← 快退、
/// → 点按快进 / 长按临时倍速（松手恢复，见 [_handleArrowRight]）、
/// M 静音切换、F 全屏切换（Windows 为窗口全屏）、Esc 全屏中退出全屏、
/// 老板键组合（默认 Ctrl+Alt+B，设置里可改；issue #159：
/// 隐藏/恢复窗口并按偏好自动暂停/续播）。
///
/// 支持多档清晰度切换（dispose 重建整条链路，避免 Surface 复用黑屏）
/// 与倍速调节（切集 / 切清晰度后保持）。
typedef SuperResolutionRuntimeFactory =
    SuperResolutionRuntime Function({
      void Function(String message)? onFallback,
      void Function(String? shaderLabel)? onBackgroundCompileStateChanged,
      void Function(
        String message,
        SuperResolutionMode mode,
        SuperResolutionTier tier,
      )?
      onBackgroundCompileFailed,
    });

class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({
    super.key,
    required this.drama,
    this.episodeNumber = 1,
    this.environment = PlayerEnvironment.live,
    this.localEpisodeId,
    this.superResolutionRuntimeFactory,
    this.castDevicePicker,
    this.castControllerFactory,
  });

  final Drama drama;
  final int episodeNumber;

  /// 下载页冷启动离线播放用的入口：指定这一集的 episodeId，分集列表拉不到
  /// 时按它找本地文件直接播（下一集等在线功能仍不可用，属预期降级）。
  final String? localEpisodeId;

  /// 播放器依赖：时钟与播放器工厂。widget 测试没有 media_kit 的原生库，
  /// 用它注入假播放器和假时钟。
  final PlayerEnvironment environment;

  /// 测试注入超分 runtime（真实环境使用默认 Windows mpv 桥与后台编译后端）。
  @visibleForTesting
  final SuperResolutionRuntimeFactory? superResolutionRuntimeFactory;

  /// 测试注入投屏设备选择器（真实环境弹出 DLNA 扫描/手动添加弹层）。
  @visibleForTesting
  final Future<DlnaDevice?> Function(BuildContext context)? castDevicePicker;

  /// 测试注入投屏控制器（真实环境创建默认 [CastController]）。
  @visibleForTesting
  final CastController Function()? castControllerFactory;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

/// 一个「可见状态 + 空闲超时自动隐藏」槽位。
///
/// 控制层与解锁角标共用同一套计时启停、条件校验和显隐入口，避免维护两份
/// 几乎相同的计时器逻辑；具体状态读写与可隐藏条件由调用方注入。
class _AutoHideSlot {
  _AutoHideSlot({
    required this.readVisible,
    required this.writeVisible,
    required this.canHide,
    required this.delay,
  });

  final bool Function() readVisible;
  final void Function(bool visible) writeVisible;
  final bool Function() canHide;
  final Duration Function() delay;
  Timer? _timer;

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }

  void schedule() {
    cancel();
    if (!canHide()) return;
    _timer = Timer(delay(), () {
      _timer = null;
      if (canHide()) {
        writeVisible(false);
      }
    });
  }

  void show({bool autoHide = true}) {
    if (!readVisible()) {
      writeVisible(true);
    }
    if (autoHide) {
      schedule();
    } else {
      cancel();
    }
  }

  void hideNow() {
    cancel();
    if (readVisible()) {
      writeVisible(false);
    }
  }
}

/// 桌面端 Ping-Pong 双槽复用的空闲待机槽：保留已创建好的 [Player]、
/// [VideoController]（含 D3D11 设备与 `mpv_render_context`）和诊断探针，
/// 切集后只 `stop` 卸载媒体而不销毁 GPU 上下文，供下一集预加载零卡顿复用。
class _StandbyPlayerSlot {
  _StandbyPlayerSlot({
    required this.player,
    required this.controller,
    required this.probe,
    required this.videoKey,
    required this.hadSuperResolution,
    required this.audioSilenceActive,
    required this.ready,
  });

  final Player player;
  final VideoController controller;
  final PlayerProbe? probe;
  final GlobalKey videoKey;
  final bool hadSuperResolution;
  final bool audioSilenceActive;
  final Future<void> ready;
  bool broken = false;
  bool disposed = false;
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with SingleTickerProviderStateMixin {
  // media_kit 依赖原生库；纯 Dart 环境（如 widget 测试）初始化会抛错，
  // 因此构建失败时降级为「仅 UI」而不是崩溃。
  Player? _player;
  VideoController? _controller;

  /// Windows 实时超分：偏好持久化，默认关闭；仅 Windows 显示入口与下发。
  SuperResolutionMode _srMode = SuperResolutionMode.off;
  SuperResolutionTier _srTier = SuperResolutionTier.performance;
  late final SuperResolutionRuntime _srRuntime;
  String? _srCompilingShader;
  bool _disposing = false;

  /// 当前主播放器的诊断探针（未启用诊断时为 null）。
  PlayerProbe? _probe;

  /// 桌面端下一集预加载播放器的诊断探针，随预加载播放器一起释放。
  PlayerProbe? _preloadProbe;

  StreamSubscription<bool>? _completedSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<PlayerLog>? _logSub;

  /// CENC seek 兜底：fatal 日志合并后，从已知进度重新开流。
  ///
  /// 不重建单条外挂音轨：FFmpeg 对带初始 moov 的 CENC 分片 seek 后
  /// 加密索引会错位，重建音轨仍会命中同一缺陷，而且新音轨从 0 追到
  /// 当前进度会先无声再变速。整路重新 open 再 seek 到目标位置可同时
  /// 恢复主视频与外挂音轨，并保持音画同点起播。
  static const Duration _cencRecoverDebounce = Duration(milliseconds: 120);
  static const Duration _cencRecoverWindow = Duration(seconds: 10);
  static const Duration _cencRecoverEndMargin = Duration(seconds: 3);
  static const Duration _cencRecoverSamePosition = Duration(seconds: 1);
  static const Duration _cencSeekTargetTolerance = Duration(seconds: 2);
  static const Duration _cencSeekTargetTimeout = Duration(seconds: 4);
  Timer? _cencRecoverTimer;
  int _cencRecoverGeneration = 0;
  int _cencRecoverRunId = 0;
  bool _cencRecoverInFlight = false;
  bool _cencSuppressLog = false;
  bool _cencPlayIntent = true;
  bool _cencRecoverBlocked = false;
  bool _cencBlockedNotified = false;
  DateTime? _lastDemuxerFatalAt;
  Duration _lastKnownPosition = Duration.zero;
  Duration? _pendingSeekTarget;
  DateTime? _pendingSeekTargetAt;
  DateTime? _lastCencRecoverAt;
  Duration? _lastCencRecoverPosition;
  int? _lastCencRecoverEpisode;

  /// 仅监听当前在线流，避免同一次失败的多条错误重复触发恢复。
  StreamSubscription<String>? _cachedOpenErrorSub;

  // 当前分集解析结果（含全部清晰度档位）与正在播放的流。
  PlaybackBundle? _bundle;
  StreamInfo? _currentStream;

  /// 停滞检测与恢复决策：纯 Dart 对象，每次换集/换档重置。
  final PlaybackHealth _health = PlaybackHealth();
  final PlaybackRecovery _recovery = PlaybackRecovery();

  /// 断流不一定会发出 error，需要独立检查播放进度。
  Timer? _stallTimer;

  /// 当前启动所解析的分集 id（App 侧请求用的 id；bundle 里的 episodeId
  /// 由服务端回填，可能为空）。作废解析缓存时用它。
  String _resolvedEpisodeId = '';

  /// 相邻集预解析缓存：只缓存解析结果，不建第二个 Player。
  ///
  /// Android 的 `vo=mediacodec_embed` 在真机上无法稳定共存两路视频输出，
  /// 双播放器会抢走主画面，表现为「有声音、没画面」（v1.5.0 线上问题）。
  /// 解析额度才是真正贵的一步，缓存 bundle 已足够让切集免二次解析。
  PlaybackBundle? _prefetchedBundle;
  int? _prefetchedEpisode;
  bool _prefetching = false;
  bool _prefetchQueued = false;
  EpisodeHeadCache? _nextHead;
  EpisodeHeadCache? _activeHead;
  bool _headPrefetchAttempted = false;

  /// 桌面端无缝连播：下一集预加载播放器（静音、暂停在首帧）。
  ///
  /// 只在这台机器是桌面、且没有注入假播放器（测试 / 嵌入）时启用：
  /// Android 的 `mediacodec_embed` 不能共存两路 Surface，桌面 texture
  /// 管线则可以，切集时直接换纹理，不用重新 open 当前播放器。
  Player? _preloadPlayer;
  VideoController? _preloadController;
  int? _preloadEpisode;
  PlaybackBundle? _preloadBundle;
  StreamInfo? _preloadStream;
  bool _preloading = false;
  int _preloadGeneration = 0;

  /// 预加载播放器已生效的倍速：提升时若仍与 [_rate] 一致则跳过重复 `setRate`。
  double? _preloadAppliedRate;

  /// Windows 预加载播放器提前挂载完成的超分状态：提升时直接接管，避免
  /// 切集瞬间重建 D3D11 纹理。
  PreloadSuperResolutionState? _preloadSrState;

  /// 超分关闭/运行期回退代次：用于识别 `_preloadNext` 预挂载期间主播放器已
  /// 关闭或回退过超分，避免入槽或换集时复活旧模式。
  int _srPreloadResetEpoch = 0;

  /// 当前预加载播放器是否已完成主动静音预热 / 是否复用了 Ping-Pong 常驻槽 /
  /// 是否开启了 `audio-stream-silence=yes` 维持 WASAPI 热待机。
  bool _preloadWarmed = false;
  bool _preloadReusedSlot = false;
  bool _preloadSilenceActive = false;
  final PreloadAudioWarmupCoordinator _preloadAudioWarmup =
      PreloadAudioWarmupCoordinator();
  int _preloadSilenceArmToken = 0;
  Player? _preloadSilenceFailedPlayer;
  bool _promoteAfterAudioWarmup = false;
  bool _promoteGateAfterAudioWarmup = false;
  int _promoteWaitToken = 0;

  /// 桌面端 Ping-Pong 双槽复用池：存放上一集退下来的空闲播放器，下一集
  /// 预加载直接复用其 `VideoOutput` 与 D3D11 上下文，彻底消除单渲染线程阻塞。
  _StandbyPlayerSlot? _standbySlot;

  /// 提升为主播放器后延迟关闭 `audio-stream-silence` 的计时器、目标实例，以及
  /// 已改回 `no` 但仍在播音、待下次暂停时再 `ao-reload` 释放会话的主播放器。
  Timer? _silenceResetTimer;
  Player? _silenceResetPlayer;
  Player? _mainSilencePendingReloadPlayer;

  /// 本次交接耗时计时（从微抢跑点火或片尾提升起算到切屏落地）。
  Stopwatch? _handoffWatch;

  /// 稳定的视频槽位 Key：提升预加载播放器时直接把 [_preloadVideoKey] 交给
  /// 主位，复用原有 `VideoState`，消除切集卸载重建与 Wakelock 抖动。
  GlobalKey _mainVideoKey = GlobalKey(debugLabel: 'player.video.main');
  GlobalKey _preloadVideoKey = GlobalKey(debugLabel: 'player.video.preload');

  /// 片尾精准微抢跑调度器与首帧推进门控状态机。
  late final SeamlessPreRollScheduler _preRollScheduler =
      SeamlessPreRollScheduler(now: widget.environment.now);
  HandoffGate? _handoffGate;
  bool _preRollIgnited = false;
  bool _handoffCommitting = false;

  /// 切集延迟进度落盘：避免在画面切换当帧连续多次同步刷盘阻塞 UI 线程；
  /// 退页、切后台或再次切集前立即冲刷，不丢进度。
  Timer? _deferredProgressTimer;
  final List<WatchSnapshot> _deferredProgressQueue = <WatchSnapshot>[];

  /// 降级路径冻帧释放监听（首帧推进或短超时即撤掉，不再硬等 200ms）。
  StreamSubscription<Duration>? _freezeReleaseSub;
  Timer? _freezeReleaseTimer;

  /// 预加载失败过的集号：失败后在当前集内不再反复重试。
  int? _preloadFailedEpisode;

  /// 纹理路被提升后出现过黑帧：本场页面内不再尝试纹理预加载（#149 兜底），
  /// 之后切集一律回退到片头暖存 + embed 重新开流。
  bool _texturePreloadDisabled = false;

  /// 黑帧回退重建进行中（单飞）：期间拒绝切清晰度，避免两条重建链并发。
  bool _textureBlackRebuilding = false;

  /// 主视频层的捕获边界：黑帧判定截呈现层（用户真正看到的画面），而不是
  /// `player.screenshot()` 的解码帧——后者在呈现黑屏时仍能截到画面，会漏判。
  final GlobalKey _videoLayerBoundaryKey = GlobalKey();

  /// Windows 和 Android 共用片尾窗口，其余桌面平台保留 8 秒窗口。
  Duration get _preloadLead =>
      _isWindowsPlatform || defaultTargetPlatform == TargetPlatform.android
          ? _nextEpisodeLead
          : const Duration(seconds: 8);
  static const Duration _preloadMinRemaining = Duration(seconds: 1);

  /// 连播过渡兜底：解析挂住 / bytevc2 重试时不能一直“冻结帧 + 无控件”。
  static const Duration _autoAdvanceTimeoutLimit = Duration(seconds: 10);
  Timer? _autoAdvanceTimeout;

  /// 播放进度落盘节流间隔（毫秒）：播放中每 5 秒最多写一次。
  static const int _progressWriteIntervalMs = 5000;
  int _lastProgressWriteAt = 0;
  late final HistoryNotifier _history;
  late final AppLifecycleListener _lifecycle;
  bool _lookingForNextSeason = false;

  /// 用户最近一次选择的清晰度；切集后尽量保持同一档位。
  /// 初始值取自设置页的「默认清晰度」，为空表示自动（按最高可用档选）。
  String _preferredDefinition = preferredDefinitionNotifier.value;

  /// 用户倍速：全局值（上次选的），切集 / 切清晰度后保持，不回落 1.0。
  double _rate = playbackRateNotifier.value;

  /// 清晰度切换进行中（防重入）。
  bool _switchingQuality = false;

  /// 当前渲染输出模式。Android 默认 mediacodec_embed；解码器起不来时
  /// 退回 texture（软解码 + 纹理渲染），见 [_rebuildWithSoftwareDecode]。
  VideoOutputMode _outputMode = defaultVideoOutputMode();

  /// DLNA 投屏会话；null 表示未投屏。
  CastController? _cast;
  bool _castLocalWasPlaying = false;
  bool _castHadOpenErrorSub = false;

  void _rebuildForCast() {
    if (mounted) {
      setState(() {});
    }
  }

  /// 解码兜底进行中（防重入：兜底只对本页做一次）。
  bool _decodeFallbackInFlight = false;

  late int _episode;
  int _episodeCount = 0;
  List<EpisodeInfo> _episodes = const <EpisodeInfo>[];

  /// 选集面板的开合互斥：从点击到面板关闭全程持有，期间的重复点击直接丢弃。
  ///
  /// 打开面板要先取季列表（从首页直接进播放页时详情还没缓存，要等一次请求），
  /// 这段异步窗口里页面没有任何反馈，用户会连点；没有这把锁，每次点击都会在
  /// 请求返回后各开一层弹窗，最后叠成一摞。
  bool _episodesSheetOpen = false;
  bool _commentsSheetOpen = false;

  /// 当前播放的那一季对应的剧；切季时整体替换（进度/收藏都按 seriesId 记账）。
  late Drama _activeDrama = widget.drama;

  /// 当前季的 seriesId：拉分集、解析播放都用它，而不是固定的 widget.drama.id。
  late String _seriesId = widget.drama.id;

  /// 自动连播：与设置页共用同一份全局偏好，任一处改动都落盘并同步。
  bool _autoPlay = autoPlayNotifier.value;

  /// 切换自动连播：本页状态 + 全局偏好一起改，设置页与下次启动都跟着变。
  void _setAutoPlay(bool value) {
    setState(() => _autoPlay = value);
    if (!value) {
      _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
      _resetSilenceOnPreload();
      _cancelNextHead();
    }
    unawaited(saveAutoPlay(value));
  }

  /// 自然播完自动切集中的防重入（动画期间 completed 可能再次触发）。
  bool _autoAdvancing = false;

  /// 连播过渡：本集播完到下一集真正起播之间为 true。
  ///
  /// 片尾 mpv 会先发 playing(false)，旧逻辑把它当成用户暂停而强制唤出
  /// 控制层，于是每次自动连播交界都会弹出标题栏与进度条。过渡期用它压住
  /// 这次误判，并让加载圈与暂停浮标一起让位；下一集起播时结束。
  bool _autoAdvanceTransition = false;

  /// 片尾最后一帧：桌面端自动连播时先盖在画面上，遮住 mpv 重新 open
  /// 导致的瞬间黑屏；截图失败就退回原来的黑帧表现，不影响播放。
  ui.Image? _lastFrame;
  ui.Image? _freezeFrame;
  bool _capturingFrame = false;
  bool _loading = true;
  bool _controlsVisible = true;

  /// 控制栏里的「播放/暂停」按钮。
  ///
  /// 遥控器场景下控制栏一出现就把焦点放在它上面：一来有可见的焦点描边，
  /// 二来方向键能在控制栏内部走位、OK 直接点按，不用再靠"猜"当前在哪。
  final FocusNode _playButtonFocus =
      FocusNode(debugLabel: 'player.playPause');
  bool _muted = false;
  bool _isFullscreen = false;
  static const MethodChannel _miniPlayerChannel =
      MethodChannel('apexduanju/mini_player');
  static const MethodChannel _pictureInPictureChannel =
      MethodChannel('apexduanju/picture_in_picture');

  /// 老板键通道（issue #159）：Windows / macOS 原生注册全局热键并隐藏
  /// 「当前可见窗口」（小窗模式下是小窗 HWND/NSWindow，不是主窗口）；
  /// Linux 无全局热键实现，走应用内快捷键 + window_manager 兜底。
  static const MethodChannel _bossKeyChannel =
      MethodChannel('apexduanju/boss_key');
  bool _bossHidden = false;
  bool _appHidden = false;

  /// 隐藏时由老板键主动暂停过（本地或投屏）：恢复时只续播这种情况，
  /// 用户本来就暂停着的不能被老板键顺手播起来。
  bool _bossPausedByMe = false;
  bool _bossBusy = false;

  /// 原生全局热键注册成功（Windows/macOS）：隐藏/恢复走原生通道，
  /// 它知道小窗在哪；失败或未注册完成的平台回退 window_manager。
  bool _bossNative = false;
  bool _miniPlayer = false;
  /// 小窗模式下已知鼠标移出小窗客户区：用于暂停态也保持收起，并防止
  /// 异步 playing(false) 把控制层重新弹出来。
  bool _miniPointerOutside = false;
  double? _miniSeekPreview;
  bool _windowBusy = false;

  /// 全屏中进的小窗（仅 macOS 有此路径）：macOS 的原生全屏是独立 Space，
  /// 主窗口带全屏没法直接搬视图，原生 enter 里会先退全屏再搬。Dart 的
  /// [_isFullscreen] 全程不变（对齐 Windows「主窗口全程保持全屏」的表现），
  /// 退小窗后按这个标记经 window_manager 补回全屏。
  bool _miniWasFullscreen = false;

  /// macOS 窗口置顶：原生标题栏图钉（见 macos/Runner/MainFlutterWindow.swift
  /// 的 WindowPinManager），状态归原生所有，与 Windows 的 caption 图钉一致。
  /// 窗口被遮挡时 AppKit 会节流渲染导致画面定格、声音停，置顶即持续播放。
  static const MethodChannel _windowPinChannel =
      MethodChannel('apexduanju/window_pin');
  double _volume = 1.0;
  bool _listeningDesktopAudio = false;
  bool _draggingVolumeSlider = false;

  /// iOS 上音量归系统管：[_volume] 镜像系统媒体音量（与实体音量键、控制
  /// 中心同一个值），播放器自身保持满音量，只有静音仍由播放器负责。
  /// 原生通道应答过才置真；通道不可用时保持为假，退回调播放器音量。
  bool _systemVolume = false;

  /// 上一次读到的、听得见的系统音量，见 [_restoreSilentSystemVolume]。只在
  /// 对齐系统音量时记：一路拖到 0 会途经一串趋近 0 的值，在 [_setVolume]
  /// 里记下来的就是几乎没声的音量。
  double? _lastAudibleSystemVolume;
  static const double _unmuteFallbackVolume = 0.5;
  Offset? _pointerStart;
  String? _error;

  /// 已成功 open 的剧集（seriesId / 集号），用于区分「当前集自行恢复播放」
  /// 与「切集失败后旧集仍在后台播放」。
  String? _openedSeriesId;
  int? _openedEpisode;

  /// 进入错误态时的播放位置；仅当前集继续播放且进度推进时自动清除 [_error]。
  Duration? _errorPosition;

  /// 当前集的弹幕与开关。弹幕是锦上添花：拉取失败就当没有，不影响播放。
  List<DanmakuCue> _danmakuCues = const <DanmakuCue>[];
  String _danmakuEpisodeId = '';
  bool _danmakuOn = danmakuEnabledNotifier.value;

  /// 弹幕层用的播放位置（随 position 流更新，层内部再做补间）。
  final ValueNotifier<Duration> _danmakuClock =
      ValueNotifier<Duration>(Duration.zero);

  /// 弹幕层用的播放状态：暂停时弹幕停住，避免脱离进度条继续滚动。
  final ValueNotifier<bool> _danmakuPlaying = ValueNotifier<bool>(false);

  /// 当前视频显示尺寸：把弹幕限制在画面内，竖屏手机不落到黑边/状态栏。
  int _videoWidth = 0;
  int _videoHeight = 0;

  /// Duo 内屏横向的常驻信息面板（剧集信息 + 选集）是否展开。
  bool _episodePanelOpen = true;

  /// 面板里的简介是否展开。放在这里而不是面板内：进出全屏面板会离开树，
  /// 回来时不该又收起来。
  bool _synopsisExpanded = false;

  /// 面板用的季列表：首次出现时请求一次，不能每次 build 新建 future。
  late final Future<List<SeasonInfo>> _panelSeasons = _loadSeasons();

  /// 上一次的窗口形态，用来识别折叠 / 展开（见 [_syncWindowPose]）。
  bool? _wasLargeWindow;
  bool _wasTabletop = false;

  /// 当前这次竖向拖动已作废（见 [_voidActiveTouch]），下次按下时复位。
  bool _dragVoided = false;

  /// 最近一次手指按下的全局纵坐标（PointerDown 时记录）。竖向拖动回调
  /// 触发时已扣掉触摸 slop，不能拿它的 globalPosition 当起笔位置。
  double _pointerDownGlobalDy = 0;
  StreamSubscription<VideoParams>? _videoParamsSub;

  /// 启动序号：每次 [_boot] 自增，异步返回后比对。重试连点 / 切集途中
  /// 会同时存在多次启动，只有最后一次的结果允许改写界面状态，否则先失败的
  /// 旧启动会把已经开播的画面覆盖成错误态（表现为有声音、没画面、还挂着报错）。
  int _bootToken = 0;

  /// 长按画面（移动端）/ 长按 → 键（桌面）：临时切到 [_activeHoldRate]
  /// 倍速，松手恢复用户原倍速。桌面点按 → 照旧快进 5 秒。
  /// 快进/快退由左右滑动与键盘 ←/→ 承担，长按不再做 10 秒步进。
  bool _holdSpeedActive = false;
  static const double _holdRate = 2.0;
  static const double _holdRateHigh = 3.0;

  /// 长按倍速必须比用户当前倍速快，否则用户在 2.5x/3x 下长按反而会变慢。
  /// 3x 以上在共用档位表里取下一档；到顶档（6x）保持原速——但仍占用
  /// 「长按」语义，桌面松手不能补一次点按快进。
  double get _activeHoldRate {
    if (_rate < _holdRate) {
      return _holdRate;
    }
    if (_rate < _holdRateHigh) {
      return _holdRateHigh;
    }
    for (final double rate in kPlaybackRateOptions) {
      if (rate > _rate) {
        return rate;
      }
    }
    return _rate;
  }

  /// 桌面 ←/→ 单次快进/快退的步长。
  static const Duration _keyboardSeekStep = Duration(seconds: 5);

  /// 桌面长按 → 键：按住超过该时长进入临时倍速；松手时不足该时长
  /// 视为「点按」，照旧快进 5 秒（[_keyboardSeekStep]）。
  static const Duration _keyboardHoldThreshold = Duration(milliseconds: 450);

  /// 长按 → 键的判定计时器。← 键与移动端行为不变。
  Timer? _arrowRightHoldTimer;

  /// 桌面 → 键按下/松开的统一判定：点按 = 快进，长按 = 临时倍速。
  /// 只在这里处理 →，CallbackShortcuts 不再挂 →（见 [_shortcutBindings]），
  /// 否则按住期间的自动重复会把快进打成一串。
  bool _handleArrowRight(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return false;
    }
    // 弹层（选集/清晰度/倍速）是独立路由，打开时 → 不归本页管，
    // 与 CallbackShortcuts 的暂停语义保持一致。
    final ModalRoute<Object?>? route = _route;
    if (route == null || !route.isCurrent) {
      // 长按途中被弹层打断：计时取消、倍速复位，KeyUp 也别再补快进。
      _arrowRightHoldTimer?.cancel();
      _arrowRightHoldTimer = null;
      if (_holdSpeedActive) {
        _stopHoldSpeed();
      }
      return false;
    }
    if (event is KeyRepeatEvent) {
      return true; // 长按的系统自动重复，忽略。
    }
    if (event is KeyDownEvent) {
      if (_arrowRightHoldTimer != null) {
        return true; // 已有一轮未结算的按下，忽略。
      }
      _arrowRightHoldTimer = Timer(_keyboardHoldThreshold, () {
        _arrowRightHoldTimer = null;
        _startHoldSpeed();
      });
      return true;
    }
    if (event is KeyUpEvent) {
      _arrowRightHoldTimer?.cancel();
      _arrowRightHoldTimer = null;
      if (_holdSpeedActive) {
        _stopHoldSpeed();
      } else {
        // 按住时长未过阈值：点按语义，快进一步。
        _seekBy(_keyboardSeekStep);
      }
      return true;
    }
    return false;
  }

  /// 左右滑调进度：拖动中持续更新目标位置（整屏宽 = 整集时长），
  /// 松手提交 seek。
  bool _scrubbing = false;
  Duration _scrubTarget = Duration.zero;

  /// 上下滑切集：跟手位移与动画控制器。
  /// [_swipeDirection] 1 = 下一集（从底部进入），-1 = 上一集（从顶部进入）。
  double _swipeDy = 0;
  int _swipeDirection = 0;
  int _swipeToken = 0;
  late final AnimationController _swipeController;
  Animation<double>? _swipeAnimation;

  /// 横屏亮度/音量调节（issue #175）：竖滑在起点半屏决定调亮度还是
  /// 播放器音量，整屏高位移 = 全值域 0..1。松手后 HUD 停留一小段再收。
  bool _adjustDragging = false;
  bool _adjustBrightness = true;
  double _adjustStartValue = 0;
  double _adjustDy = 0;

  /// 起点值是否已就绪：亮度首次拖动要等原生返回，等待期只累积位移。
  bool _adjustStartReady = false;
  double? _adjustShownValue;
  int _adjustToken = 0;
  Timer? _adjustHideTimer;

  /// 最近一次知道的窗口亮度；首次亮度拖动时懒加载（见
  /// [_beginAdjustBrightness]），之后复用避免每次拖动前都等通道往返。
  double? _brightness;
  bool _brightnessTouched = false;

  /// 空格播放/暂停的硬件级兜底：控件点击后焦点会落到按钮上，
  /// CallbackShortcuts 随之失效（空格变成「按下聚焦的按钮」）；
  /// HardwareKeyboard 处理器优先于焦点链，保证任意焦点下空格
  /// 都切播放。仅在播放页路由处于栈顶时接管。
  ModalRoute<Object?>? _route;
  bool _handleKeyEvent(KeyEvent event) {
    // 桌面：→ 键由长按判定独占处理（点按快进 / 长按临时倍速）。
    // 用真正的桌面判定：电视也是 Android，屏幕宽时 _isMobilePlatform 为
    // false，若按「非移动端」当桌面，电视遥控器的 → 会被这里抢去快进。
    if (_isDesktopPlatform && _handleArrowRight(event)) {
      return true;
    }
    // 其余按键只响应按下；KeyUp 不处理——否则按下切一次、松开又切一次，
    // 表现为「短暂切状态然后切回来」。
    if (event is! KeyDownEvent) {
      return false;
    }
    final bool isSpace = event.logicalKey == LogicalKeyboardKey.space;
    final bool isConfirm =
        event.logicalKey == LogicalKeyboardKey.select ||
        event.logicalKey == LogicalKeyboardKey.enter;
    if (!isSpace && !isConfirm) {
      return false;
    }
    final ModalRoute<Object?>? route = _route;
    if (route == null || !route.isCurrent) {
      return false;
    }
    // 控制栏可见时「确定」交给焦点上的控件（默认落在播放/暂停按钮上），
    // 这里不抢，否则又会和按钮的点击各切一次状态。
    //
    // 空格例外：它是键盘快捷键，必须始终由这里消费。手机 compact 布局
    // 底部没有播放/暂停按钮，交给焦点链就再也回不来——暂停后控制层重显，
    // 焦点无处可落，第二次按空格毫无反应（外接键盘上表现为按一下就播不了）。
    //
    // 但焦点确实停在播放/暂停按钮上时，空格必须**放行**给按钮：HardwareKeyboard
    // 的处理器与焦点链的 ActivateIntent 会各切一次（桌面实测两个都触发），
    // 表现为「按空格播一下就停、再按又播一下就停」。按钮在点按时会拿到焦点，
    // 所以这条路径很常见。
    if (isSpace && _playButtonFocus.hasFocus) {
      return false;
    }
    if (!isSpace && _controlsVisible && !_controlsLocked) {
      return false;
    }
    // 必须在这里消费掉（返回 true）：HardwareKeyboard 的处理器跑在焦点链之前，
    // 返回 true 后焦点上的按钮就收不到这次「确定」。之前同时在
    // CallbackShortcuts 里绑了一份，等于一次按键切两次播放状态——于是
    // 看起来就是「按 OK 暂停了，再按回不来」。
    _togglePlay();
    return true;
  }

  /// 鼠标滚轮切集：累计滚动量过阈值触发，带冷却防一格滚多切。
  double _wheelAccum = 0;
  DateTime _lastWheelAt = DateTime.fromMillisecondsSinceEpoch(0);
  void _handleWheelSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || (_isWindowsPlatform && _controlsLocked)) {
      return;
    }
    final DateTime now = DateTime.now();
    _wheelAccum += event.scrollDelta.dy;
    if (_wheelAccum.abs() < 90 ||
        now.difference(_lastWheelAt) < const Duration(milliseconds: 350)) {
      return;
    }
    final int direction = _wheelAccum > 0 ? 1 : -1;
    _wheelAccum = 0;
    _lastWheelAt = now;
    if (direction > 0) {
      _playNext();
    } else {
      _playPrevious();
    }
  }

  /// 控制层自动隐藏延时走用户偏好（issue #181）：手机档默认 2 秒、
  /// 桌面档（含小窗）默认 3 秒，播放设置页与播放页内弹层可改 1/2/3 秒。
  /// 小窗鼠标移出区域时由 _miniPointerOutside 路径立即渐隐，
  /// 不受本延时影响（见 _handleMiniPointerExit）。

  /// 解锁角标自动隐藏延时：桌面端与移动端统一 5 秒。
  static const Duration _unlockAutoHideDelay = Duration(seconds: 5);

  /// 当前按下的指针：按住按钮、拖动滑块期间不自动隐藏控制层/解锁角标。
  final Set<int> _activePointers = <int>{};

  Duration get _controlsAutoHideDuration => Duration(
    seconds: _isMobilePlatform
        ? mobileControlsHideSecondsNotifier.value
        : desktopControlsHideSecondsNotifier.value,
  );

  late final _AutoHideSlot _controlsHide = _AutoHideSlot(
    readVisible: () => _controlsVisible,
    writeVisible: _setControlsVisible,
    canHide: () => _canAutoHideControls,
    delay: () => _controlsAutoHideDuration,
  );

  void _setControlsVisible(bool visible) {
    if (!mounted || _controlsVisible == visible) {
      return;
    }
    setState(() => _controlsVisible = visible);
  }

  /// 当前是否满足控制层自动隐藏前提。
  ///
  /// 只判断状态，不关心计时器是否已经启动。
  bool get _canAutoHideControls =>
      _controlsVisible &&
      !_portraitAlwaysVisible &&
      !_stageLayout.tabletop &&
      _playing &&
      !_scrubbing &&
      _miniSeekPreview == null &&
      _activePointers.isEmpty &&
      _playerRouteCurrent &&
      !_controlsLocked;

  void _cancelControlsHide() => _controlsHide.cancel();

  /// 安排控制层自动隐藏。
  ///
  /// 按偏好档位隐藏（手机默认 2 秒、桌面默认 3 秒，均可调）；
  /// 暂停、按住/拖动、弹层打开等状态不隐藏，见 [_canAutoHideControls]。
  void _scheduleControlsHide() => _controlsHide.schedule();

  void _showControls({bool autoHide = true}) {
    if (_systemVolume) {
      // 底部音量条要显示当前的系统音量。
      unawaited(_syncSystemVolume());
    }
    _controlsHide.show(autoHide: autoHide);
  }

  void _hideControlsNow() => _controlsHide.hideNow();

  /// 片尾暂停的「补弹」计时：media_kit 播完先发 playing(false)，此刻还不能
  /// 确定是播完还是用户暂停。先压 350ms，completed 一到就取消；真不是播完
  /// （例如拖到片尾后手动暂停）再把控制层放出来。
  Timer? _pendingControlsReveal;
  bool _playing = false;

  /// 手动切集（上滑 / 下一集按钮 / 选集面板 / 滚轮 / 快捷键）期间是否保持
  /// 控制层收起。
  ///
  /// 切集时播放器会先发一次 playing(false)，按用户暂停处理会把控制层弹出来。
  /// 切集前控制层本来收起（见 [_playNext]），这一路暂停就不该唤出它；
  /// 切集前可见（用户正在操作）则照常显示。只在开流期间（[_loading]）
  /// 生效：启动失败或起播后都回到「暂停常显」。
  bool _switchKeepsControlsHidden = false;

  bool get _pauseByEpisodeSwitch =>
      _switchKeepsControlsHidden && _loading;

  /// 控制层锁定（防误触）：锁定后所有画面手势与控制层全部禁用，
  /// Windows 窗口和移动端横屏提供入口。
  bool _controlsLocked = false;
  bool _unlockVisible = false;
  bool _playerRouteCurrent = true;

  late final _AutoHideSlot _unlockHide = _AutoHideSlot(
    readVisible: () => _unlockVisible,
    writeVisible: _setUnlockVisible,
    canHide: () => _canAutoHideUnlockBadge,
    delay: () => _unlockAutoHideDelay,
  );

  void _setUnlockVisible(bool visible) {
    if (!mounted || _unlockVisible == visible) {
      return;
    }
    setState(() => _unlockVisible = visible);
  }

  bool get _desktopFullscreen =>
      _isWindowFullscreenPlatform && _isFullscreen && !_miniPlayer;

  /// 当前是否满足解锁角标自动隐藏前提。
  ///
  /// 与控件控制层同一套“活动 + 超时”模型：锁定态下任意用户活动显示并
  /// 重置计时；播放中才按 [_unlockAutoHideDelay] 超时隐藏，暂停时与控制栏
  /// 一样常显；指针静止在角标上不冻结计时，弹层打开/指针按住期间不隐藏。
  bool get _canAutoHideUnlockBadge =>
      _controlsLocked &&
      _unlockVisible &&
      _playing &&
      _activePointers.isEmpty &&
      _playerRouteCurrent;

  void _cancelUnlockHide() => _unlockHide.cancel();
  void _scheduleUnlockHide() => _unlockHide.schedule();

  /// 用户活动时显示/保持解锁角标并重置隐藏计时。
  void _showUnlockBadge({bool autoHide = true}) {
    if (!_controlsLocked) return;
    _unlockHide.show(autoHide: autoHide);
  }

  void _hideUnlockBadgeNow() => _unlockHide.hideNow();

  /// 定时关闭：倒计时到点或本集播完时停止播放并退出，见 [_closeForSleepTimer]。
  late final SleepTimer _sleepTimer = SleepTimer(
    now: widget.environment.now,
    onElapsed: _closeForSleepTimer,
  );

  /// 定时关闭的退页只执行一次（completed 流事件与到点回调可能先后到达）。
  bool _sleepTimerClosing = false;

  /// 当前是否宽幅布局（全屏请求或窗口本身宽于高）。
  /// 不用 MediaQuery.orientationOf：折叠屏内屏可能不遵守声明方向而缩放应用，
  /// 方向与窗口形状对不上时应以形状为准（Apple 的 Duo 适配要求）。
  ///
  /// Duo 内屏不随全屏转向：全屏在那里只是沉浸 + 单画面，排版与手势仍跟
  /// 窗口形状走，否则竖向窗口（内屏竖放、Split View 半屏）会套上横屏的
  /// 整行控件而溢出。
  bool get _isWideLayout {
    final Size size = MediaQuery.sizeOf(context);
    final bool rotatesForFullscreen =
        !(_isDuo && OrientationPolicy.neverLocksOf(context));
    return (_isFullscreen && rotatesForFullscreen) || size.width > size.height;
  }

  /// 全屏按钮图标/文案所依据的全屏态。
  ///
  /// 不能直接用 [_isWideLayout]：Windows 窗口本身就是横的宽窗，它恒为 true，
  /// 于是进/退全屏图标永远不变（桌面用户实际遇到的问题）。Windows 全屏是
  /// 窗口级全屏，只认 [_isFullscreen]；不锁方向的窗口（iPhone Duo 内屏）
  /// 同理。其它平台的全屏靠强制横屏实现，物理旋转后同样是全屏态，
  /// 沿用 [_isWideLayout]。
  bool get _fullscreenIndicator =>
      _isWindowFullscreenPlatform || OrientationPolicy.neverLocksOf(context)
      ? _isFullscreen
      : _isWideLayout;

  bool get _isIosPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// 是否运行在 iPhone Duo 上（见 [isIPhoneDuo]）。
  bool get _isDuo => isIPhoneDuo(context);

  /// 播放页当前的分区方式；只有 iPhone Duo 会离开单画面。
  PlayerStageLayout get _stageLayout {
    final Size window = MediaQuery.sizeOf(context);
    if (!_isIosPlatform) {
      return PlayerStageLayout(window: window);
    }
    final bool folded =
        DuoMediaQuery.statusOf(context) == HingeStatus.partiallyOpen;
    final DuoPose? pose = DuoPose.of(context);
    return PlayerStageLayout.resolve(
      window: window,
      duo: _isDuo,
      partiallyFolded: folded,
      fullscreen: _isFullscreen,
      panelOpen: _episodePanelOpen,
      stripOnLeft: pose?.onLeft ?? false,
      flatPanelFraction: PlayerStageLayout.infoPanelFraction,
      foldRegions: <Rect>[
        for (final ReservedRegion region in DuoMediaQuery.regionsOf(context))
          if (region.kind == ReservedRegionKind.division) region.bounds,
      ],
    );
  }

  /// 画面是否用满整个画面窗格、不给竖栏留边：
  /// - 全屏：沉浸内容铺满整窗（HIG），连竖栏底下；
  /// - 开着信息面板：竖栏归面板那半边，画面窗格里本来就没有它。
  /// 这两种情况操作栏都压在画面上（见 [_railInStrip]）。
  bool _pictureFullBleed(PlayerStageLayout layout) =>
      _isFullscreen || layout.split;

  /// 操作栏是否放在竖栏里：有竖栏、没全屏、竖栏也没被面板盖住。其余
  /// 情况一律压在画面上——全屏时竖栏里不画我们的东西。
  bool _railInStrip(PlayerStageLayout layout) =>
      DuoPose.of(context) != null && !_pictureFullBleed(layout);

  /// 画面在画面窗格里的留边；iOS 之外恒为零。
  ///
  /// 立放时底部让到折痕以上。操作栏在竖栏里时让开竖栏：画面按安全宽度
  /// 适配，不压在状态区和操作栏底下，深色底仍铺满整个窗格。
  EdgeInsets _pictureInsets(PlayerStageLayout layout) {
    final DuoPose? pose = _pictureFullBleed(layout)
        ? null
        : DuoPose.of(context);
    return EdgeInsets.only(
      left: pose != null && pose.onLeft ? pose.stripWidth : 0,
      right: pose != null && !pose.onLeft ? pose.stripWidth : 0,
      bottom: layout.videoBottom,
    );
  }

  /// 画面可用的区域（画面窗格坐标），画面在其中等比居中。
  Rect _pictureArea(PlayerStageLayout layout) =>
      _pictureInsets(layout).deflateRect(Offset.zero & layout.stage);

  /// 折叠 / 展开后的收尾，由 [didChangeDependencies] 驱动。
  void _syncWindowPose() {
    if (!_isIosPlatform) {
      return;
    }
    final bool large = OrientationPolicy.neverLocksOf(context);
    // 铰链状态先交给方向策略，之后的请求才按最新姿态判断。内屏期间的请求
    // 它只记不发（全屏的横屏锁、退出全屏的竖屏锁），合回外屏时由它补发。
    orientationPolicy.sync(
      hinge: DuoMediaQuery.statusOf(context),
      duo: _isDuo,
    );
    if (_wasLargeWindow == false && large) {
      // 手指按在外屏上展开：画面换到了另一块屏，这次触摸不再算数。
      _voidActiveTouch();
    }
    _wasLargeWindow = large;
    final bool tabletop = _stageLayout.tabletop;
    if (_wasTabletop && !tabletop) {
      // 立放期间控件常显、没有计时；放平后恢复自动隐藏。
      _scheduleControlsHide();
    }
    _wasTabletop = tabletop;
  }

  /// 作废仍按着的那次触摸：停掉临时倍速、收回半截滑动，并吞掉随后的
  /// 松手——否则松手时会按展开前的位移切集。
  void _voidActiveTouch() {
    _stopHoldSpeed();
    _pointerStart = null;
    _dragVoided = true;
    if (_adjustDragging) {
      _adjustDragging = false;
      _scheduleAdjustHide();
    }
    if (_swipeDy != 0 && !_swipeController.isAnimating) {
      _swipeToken++;
      _swipeDy = 0;
      _swipeDirection = 0;
    }
  }

  static const List<DeviceOrientation> _landscapeOrientations =
      <DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ];

  /// 窗口是否手机大小：只决定排版疏密（竖屏紧凑控制栏、胶囊右栏、下一集
  /// 面板），不决定有哪些功能。
  ///
  /// 用 [defaultTargetPlatform] 而不是 [Platform.isWindows]：运行时桌面仍然
  /// 走原布局，widget 测试则能直接覆盖移动分支。macOS/Linux 桌面不在
  /// 发版范围，按桌面处理。
  /// 平板（shortestSide ≥ 600）与 Windows 端一致走桌面布局——底部完整
  /// 控制行、下一集面板。
  bool get _isPhoneSizedWindow =>
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) &&
      MediaQuery.sizeOf(context).shortestSide < 600;

  bool get _isAndroidPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 是否按手机的方式交互：上下滑、长按倍速、单双击语义、播放锁、播放
  /// 设置入口、自动隐藏时长。
  ///
  /// 平板不算（没有上下滑手势，走桌面那套）。iPhone Duo 的内屏最短边
  /// 669pt，按尺寸会被当成平板；但它和外屏是同一台手机，HIG 要求功能
  /// 不随姿态增减，所以 Duo 不论哪块屏都算手机。
  bool get _isMobilePlatform => _isPhoneSizedWindow || _isDuo;

  /// 真正的桌面端。
  ///
  /// 不能用 `!_isMobilePlatform` 当作"桌面"：电视也是 Android，但屏幕最短边
  /// ≥600，会掉进"像桌面"的分支——于是第二路预加载播放器（texture 软解）
  /// 和片尾截图这些桌面专属逻辑全在电视上跑起来。前者直接导致两路播放器
  /// 同时出声、CPU 翻倍；后者在 mediacodec_embed 下必然失败，还会每帧重试。
  bool get _isDesktopPlatform =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux;

  /// 移动端全屏态按返回需要先恢复竖屏再退出页面。
  ///
  /// 不拦的话系统直接 pop：详情页先被横屏宽布局渲染一帧，随后系统旋转
  /// 动画 + 竖屏全量重排叠在页面转场上，表现就是「返回卡、闪一下平板样式」。
  ///
  /// 不锁方向的窗口（Duo 内屏）全屏时窗口没转过，无竖屏可等，直接 pop。
  bool get _backNeedsPortraitExit =>
      _isMobilePlatform &&
      !_isWindowFullscreenPlatform &&
      !_miniPlayer &&
      _isFullscreen &&
      !OrientationPolicy.neverLocksOf(context);

  /// 返回前把方向与系统栏恢复成竖屏态，并等系统真正转回竖屏。
  ///
  /// 轮询窗口形状（最多 1.2 秒）：不看系统报告的方向，折叠屏内屏
  /// 方向与形状不一致时也不会傻等满 1.2 秒。转回竖形后再留两帧让
  /// 详情页先完成竖屏布局，pop 时它就是以竖屏姿态接住转场，不再有横屏帧。
  Future<void> _restorePortraitBeforePop() async {
    if (_isFullscreen) {
      _isFullscreen = false;
      if (mounted) {
        setState(() {});
      }
    }
    orientationPolicy.request(<DeviceOrientation>[
      DeviceOrientation.portraitUp,
    ]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    final Stopwatch elapsed = Stopwatch()..start();
    while (elapsed.elapsed < const Duration(milliseconds: 1200)) {
      if (!mounted) {
        return;
      }
      final Size windowSize = MediaQuery.sizeOf(context);
      if (windowSize.height >= windowSize.width) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await Future<void>.delayed(const Duration(milliseconds: 120));
  }

  /// 是否启用第二路预加载实现无缝连播。
  ///
  /// 桌面与 Android 且未注入假播放器：widget 测试没有原生解码器，注入的
  /// 假播放器也不该真的多开一路。Android 第二路按与主播放器同款的 embed
  /// 硬解配置建（见 [preloadOutputModeForPlatform]）；提升后若实际落到
  /// 软解或黑帧，由探针与截图判定回退并关本场门禁（#149+#150）。
  bool get _seamlessPreloadEnabled =>
      seamlessPreloadEnabledForPlatform(defaultTargetPlatform) &&
      !_texturePreloadDisabled &&
      widget.environment.platformPlayerFactory == null &&
      _prefetchEnabled;

  bool get _prefetchEnabled =>
      _kEnablePrefetch && (!_isWindowsPlatform || windowsPreloadEnabled);

  /// 桌面端启用 Ping-Pong 双槽常驻池（Android 仍按原策略每集独立创建销毁，
  /// 避免部分机型 `mediacodec_embed` 复用 Surface 黑屏）。
  bool get _desktopPoolEnabled =>
      kEnableDesktopPlayerPool && _isDesktopPlatform && _seamlessPreloadEnabled;

  void _toggleWindowsPreload() {
    setState(() {
      unawaited(saveWindowsPreload(!windowsPreloadEnabled));
      _disposePreloadPool();
      _clearPrefetch();
      _preloadFailedEpisode = null;
    });
    if (windowsPreloadEnabled && !_loading) {
      unawaited(_prefetchNext());
    }
  }

  /// Windows 窗口和移动端（含竖屏，issue #161）均可锁定控制层。
  bool get _lockAvailable => _isWindowsPlatform || _isMobilePlatform;

  /// 竖屏控制栏常显档（播放设置）：只对手机竖屏生效，横屏/全屏/小窗不掺和。
  bool get _portraitAlwaysVisible =>
      _isMobilePlatform &&
      !_isWideLayout &&
      !_miniPlayer &&
      portraitControlsModeNotifier.value ==
          PortraitControlsMode.alwaysVisible;

  /// 旧手势档：竖屏单击暂停并唤出控制栏（用户可在播放设置改选另两档）。
  bool get _portraitPauseOnSingleTap =>
      portraitControlsModeNotifier.value ==
      PortraitControlsMode.pauseWithControls;

  void _onMouseEnter(PointerEnterEvent event) {
    _miniPointerOutside = false;
    if (!_miniPlayer) {
      return;
    }
    if (_controlsLocked) {
      _showUnlockBadge();
      return;
    }
    _showControls();
  }

  void _onMouseHover(PointerEvent event) {
    _miniPointerOutside = false;
    if (_controlsLocked) {
      _showUnlockBadge();
      return;
    }
    _showControls();
  }

  void _onMouseExit(PointerExitEvent event) {
    _handleMiniPointerExit();
  }

  /// 小窗模式下鼠标移出窗口后立即开始渐隐控制层（暂停态亦然，避免控件
  /// 长期挡住小窗画面）；拖动进度条或按住控件期间延迟到松手后再收起。
  void _handleMiniPointerExit() {
    if (!mounted || !_miniPlayer) {
      return;
    }
    _miniPointerOutside = true;
    if (_miniSeekPreview != null || _activePointers.isNotEmpty) {
      return;
    }
    _pendingControlsReveal?.cancel();
    _pendingControlsReveal = null;
    _hideControlsNow();
  }

  /// 片尾暂停的补弹：先压一小会儿，等 completed 确认是否进入自动连播。
  ///
  /// 若 350ms 内没有进入连播过渡（用户拖到片尾后暂停），说明这次暂停不会
  /// 切集，控制层需要正常出现，否则用户没有入口继续操作。
  void _scheduleControlsReveal() {
    _pendingControlsReveal?.cancel();
    _pendingControlsReveal = Timer(const Duration(milliseconds: 350), () {
      _pendingControlsReveal = null;
      if (!mounted ||
          _playing ||
          _autoAdvanceTransition ||
          _controlsLocked ||
          (_miniPlayer && _miniPointerOutside)) {
        return;
      }
      // 确认不是自动连播而是用户在片尾手动暂停：补落一次当前进度并释放静音流。
      _resetSilenceOnPreload();
      _flushPendingMainSilenceReload(_player);
      _persistProgressSafe();
      _showControls(autoHide: false);
    });
  }

  /// 鼠标单击画面：切换播放状态。
  ///
  /// 桌面鼠标维持桌面语义（单击立即切播放/暂停，不做双击延迟）；
  /// 触屏/触控笔点击走 [_handleScreenTapUp] 的来源分流。
  void _onDesktopTap() {
    _togglePlay();
  }

  /// 触摸/触控笔（含倒置触控笔）属于直接输入，不走桌面鼠标语义。
  bool _isDirectPointerKind(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.touch ||
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;

  /// Windows 触摸会同时合成鼠标事件：记录最近一次直接输入的位置，
  /// 在很短的 [_directInputDedupeWindow] 内同一位置的鼠标点击视为同一批
  /// 合成事件并忽略。窗口不能超过双击判定窗口：Windows 会把鼠标坐标移到
  /// 触摸位置，过宽的时间窗会把随后同位置的真实鼠标点击误吞。一次真实触摸
  /// 只吞掉一次合成鼠标点击。
  static const Duration _directInputDedupeWindow = Duration(milliseconds: 50);
  static const double _directInputDedupeDistance = 24;
  Timer? _directInputDedupeTimer;
  Offset? _lastDirectInputPos;

  void _recordDirectInput(Offset globalPosition) {
    _lastDirectInputPos = globalPosition;
    _directInputDedupeTimer?.cancel();
    _directInputDedupeTimer = Timer(_directInputDedupeWindow, () {
      _directInputDedupeTimer = null;
      _lastDirectInputPos = null;
    });
  }

  bool _isRecentDirectInput(Offset globalPosition) {
    final Offset? pos = _lastDirectInputPos;
    if (pos == null) {
      return false;
    }
    return (globalPosition - pos).distance <= _directInputDedupeDistance;
  }

  void _consumeDirectInputDedupe() {
    _directInputDedupeTimer?.cancel();
    _directInputDedupeTimer = null;
    _lastDirectInputPos = null;
  }

  /// 双击判定窗口。比 Flutter 默认的 300ms 略宽：手速稍慢或设备输入
  /// 有延迟时，300ms 会把一次双击退化成两次单击——横屏表现为控制栏
  /// 「出又收」（看不出切换），竖屏表现为「播了又停」。
  static const Duration _doubleTapWindow = Duration(milliseconds: 320);
  Timer? _pendingTapTimer;
  DateTime? _lastTapAt;
  Offset? _lastTapPos;

  void _cancelPendingTouchTap() {
    _pendingTapTimer?.cancel();
    _pendingTapTimer = null;
    _lastTapAt = null;
    _lastTapPos = null;
  }

  /// 统一的画面点击序列：按 PointerEvent 来源分流。
  ///
  /// - 鼠标：立即切换播放/暂停（桌面语义）；真实鼠标点击会取消尚未落地的
  ///   触摸待定单击，避免触摸单击延迟执行反向覆盖鼠标操作结果；
  /// - 触摸/触控笔：延后 [_doubleTapWindow] 判定单击/双击。桌面触屏、
  ///   Android 平板与移动端横屏复用「单击显隐控制栏、双击切播放」；
  ///   移动端竖屏按播放设置三档（见 [_onScreenSingleTap]）；
  /// - Windows 触摸合成的鼠标事件按位置与时间窗去重，优先真实触摸；
  /// - 锁定态的点击由 `onTapUp` 直接唤出解锁角标，不进入本方法。
  void _handleScreenTapUp(TapUpDetails details) {
    final DateTime now = DateTime.now();
    final bool directInput = _isDirectPointerKind(details.kind);
    if (!directInput && _isRecentDirectInput(details.globalPosition)) {
      // Windows 触摸合成的鼠标点击：交给真实触摸事件处理，避免同一次
      // 点按被触摸和合成鼠标各触发一次。
      _consumeDirectInputDedupe();
      return;
    }
    if (!directInput) {
      _cancelPendingTouchTap();
      _onDesktopTap();
      return;
    }
    _recordDirectInput(details.globalPosition);
    // 竖屏非旧档时与横屏同语义（单击显隐、双击切播放），故并入同一标志。
    final bool touchControlsMode =
        !_isMobilePlatform || _isWideLayout || !_portraitPauseOnSingleTap;
    final bool isDouble =
        _pendingTapTimer != null &&
        _lastTapAt != null &&
        now.difference(_lastTapAt!) < _doubleTapWindow &&
        _lastTapPos != null &&
        (details.localPosition - _lastTapPos!).distance < 96;
    _pendingTapTimer?.cancel();
    if (isDouble) {
      _pendingTapTimer = null;
      _lastTapAt = null;
      _lastTapPos = null;
      _onScreenDoubleTap(touchControlsMode: touchControlsMode);
      return;
    }
    _lastTapAt = now;
    _lastTapPos = details.localPosition;
    _pendingTapTimer = Timer(_doubleTapWindow, () {
      _pendingTapTimer = null;
      _lastTapAt = null;
      _lastTapPos = null;
      _onScreenSingleTap(touchControlsMode: touchControlsMode);
    });
  }

  /// 触摸/触控笔单击语义：
  /// - 桌面触屏、Android 平板与移动端横屏（长视频惯例）：只管唤出/收起
  ///   控制栏；暂停态通用常显，不响应收起；
  /// - 移动端竖屏（播放设置三档，issue #161）：常显——单击切换播放/暂停，
  ///   控制层保持常显（不走双击等待变通，控制层在时单击暂停最直接）；
  ///   单击出现不暂停——显隐切换，不停播（与横屏同走下分支）；
  ///   单击暂停并出现（旧档）——唤出控制栏并切播放状态。
  void _onScreenSingleTap({required bool touchControlsMode}) {
    if (!mounted || _controlsLocked) {
      return;
    }
    if (_portraitAlwaysVisible) {
      _showControls(autoHide: false);
      _togglePlay();
      return;
    }
    if (touchControlsMode) {
      // 立放时控件不挡画面，单击不收起（双击仍切播放）。
      if (!_playing || _stageLayout.tabletop) {
        _showControls(autoHide: false);
        return;
      }
      if (_controlsVisible) {
        _hideControlsNow();
      } else {
        _showControls();
      }
      return;
    }
    _showControls(autoHide: false);
    _togglePlay();
  }

  /// 触摸/触控笔双击语义：桌面触屏、移动端横屏与竖屏非旧档切播放/暂停；
  /// 竖屏旧档双击无动作（单击已负责切播放）。
  void _onScreenDoubleTap({required bool touchControlsMode}) {
    if (!mounted || _controlsLocked) {
      return;
    }
    if (touchControlsMode) {
      _togglePlay();
    }
  }

  /// 切换控制层锁定。锁定时立即收起控制层并取消隐藏计时，同时显示解锁
  /// 角标并按“活动 + 5 秒超时”自动隐藏；解锁时收起角标。
  void _toggleLock() {
    final bool locking = !_controlsLocked;
    setState(() {
      _controlsLocked = locking;
    });
    if (locking) {
      _activePointers.clear();
      _hideControlsNow();
      _showUnlockBadge();
    } else {
      _activePointers.clear();
      _hideUnlockBadgeNow();
      // 解锁后重新展示一次控制栏作为操作反馈；播放中按当前平台超时自动隐藏，
      // 暂停时保持常显。
      _showControls();
    }
  }

  /// 本集是否已经播到片尾。
  ///
  /// media_kit 播完时**先**发 playing(false)、**后**发 completed(true)
  ///（见 test/support/fake_platform_player.dart），所以不能只看
  /// [PlayerState.completed]；位置已经贴到片尾同样按播完处理。
  bool get _atEpisodeEnd {
    final Player? player = _player;
    if (player == null) {
      return false;
    }
    if (player.state.completed) {
      return true;
    }
    final Duration total = player.state.duration;
    return total > Duration.zero &&
        player.state.position >= total - const Duration(milliseconds: 700);
  }

  /// 是否还有下一集可连播。
  bool get _hasNextEpisode =>
      _episodeCount == 0 || _episode < _episodeCount;

  /// 片尾是否真的会连播下一集。
  ///
  /// 关闭自动播放、定时选了「播完本集」、已经是最后一集，这三种情况的
  /// 暂停仍应正常唤出控制层（用户需要操作），只有自动连播要压住。
  bool get _autoAdvanceExpected =>
      _autoPlay && !_sleepTimer.stopsAtEpisodeEnd && _hasNextEpisode;

  /// 片尾前抓一帧，供降级连播过渡遮挡黑帧；已有预加载播放器时直接跳过，
  /// 避免结尾前 1.2s 做 GPU 回读与纯 Dart JPEG 编码抢死全局 `NativePlayer.lock`。
  void _maybeCaptureLastFrame(Duration position) {
    if (!mounted || _player == null) {
      return;
    }
    if (!shouldCaptureLastFrame(
      isDesktop: _isDesktopPlatform,
      hasLastFrame: _lastFrame != null,
      capturingFrame: _capturingFrame,
      autoAdvanceExpected: _autoAdvanceExpected,
      hasPreloadOrPreloading: _preloadReady || _preloading,
      position: position,
      duration: _player!.state.duration,
    )) {
      return;
    }
    unawaited(_captureLastFrame(_player!));
  }

  Future<void> _captureLastFrame(Player player) async {
    final int episode = _episode;
    _capturingFrame = true;
    try {
      final Uint8List? bytes = await player.screenshot(format: 'image/jpeg');
      if (bytes == null || bytes.isEmpty) {
        return;
      }
      final ui.Codec codec = await ui.instantiateImageCodec(bytes);
      final ui.FrameInfo frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted || player != _player || episode != _episode) {
        frame.image.dispose();
        return;
      }
      _lastFrame?.dispose();
      _lastFrame = frame.image;
    } catch (error) {
      // Android 的 mediacodec_embed 或某些流不支持截图：静默退回黑帧。
      debugPrint('[player] 片尾截图失败: $error');
    } finally {
      _capturingFrame = false;
    }
  }

  void _cancelFreezeFrameRelease() {
    _freezeReleaseTimer?.cancel();
    _freezeReleaseTimer = null;
    final StreamSubscription<Duration>? sub = _freezeReleaseSub;
    _freezeReleaseSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
  }

  void _releaseFreezeFrameNow() {
    _cancelFreezeFrameRelease();
    if (!mounted || _freezeFrame == null) {
      return;
    }
    setState(() {
      _freezeFrame?.dispose();
      _freezeFrame = null;
    });
  }

  /// 降级路径新流就绪后等首帧真正推进再撤掉最后一帧（最多 120ms 兜底），
  /// 替代固定死等 200ms，既不闪黑也不拖慢换集。
  void _scheduleFreezeFrameRelease() {
    _cancelFreezeFrameRelease();
    if (_freezeFrame == null) {
      return;
    }
    final Player? player = _player;
    if (player != null) {
      if (player.state.position > Duration.zero) {
        _releaseFreezeFrameNow();
        return;
      }
      _freezeReleaseSub = player.stream.position.listen((Duration pos) {
        if (pos > Duration.zero) {
          _releaseFreezeFrameNow();
        }
      });
    }
    _freezeReleaseTimer = Timer(
      const Duration(milliseconds: 120),
      _releaseFreezeFrameNow,
    );
  }

  /// 播放状态流回调：维护 [_playing] 并驱动控制层自动隐藏。
  void _onPlayingChanged(bool playing) {
    final bool wasPlaying = _playing;
    _playing = playing;
    if (playing) {
      _switchKeepsControlsHidden = false;
      _pendingControlsReveal?.cancel();
      _pendingControlsReveal = null;
      // 开流还没结束（_loading）时先留在过渡态：等 [_boot] 真正就绪再收尾，
      // 否则起播瞬间会闪一下加载圈。
      if (!_loading) {
        _autoAdvanceTransition = false;
        _autoAdvanceTimeout?.cancel();
        _autoAdvanceTimeout = null;
      }
      _scheduleControlsHide();
      // 锁定态恢复播放后，解锁角标同步恢复超时隐藏计时。
      _scheduleUnlockHide();
    } else {
      // 暂停时常显，方便操作面板；但片尾自动连播不是用户暂停，控制层
      // 必须保持收起，否则每次切集都会弹出标题栏和进度条。
      _cancelControlsHide();
      // 暂停态解锁角标同样常显，不继续倒计时隐藏。
      _cancelUnlockHide();
      final bool suppress = shouldSuppressPauseControls(
        autoPlay: _autoPlay,
        sleepTimerStopsAtEpisodeEnd: _sleepTimer.stopsAtEpisodeEnd,
        lastEpisode: _episodeCount > 0 && _episode >= _episodeCount,
        episodeEnded: _atEpisodeEnd,
      );
      if (suppress) {
        _scheduleControlsReveal();
      } else if (_pauseByEpisodeSwitch) {
        // 手动切集引起的暂停：保持收起，新集起播后照常计时隐藏。
        _pendingControlsReveal?.cancel();
        _pendingControlsReveal = null;
      } else {
        _pendingControlsReveal?.cancel();
        _pendingControlsReveal = null;
        if (!_controlsLocked && !(_miniPlayer && _miniPointerOutside)) {
          _showControls(autoHide: false);
        }
      }
    }
    // 播放/暂停切换必须重建：中央暂停浮标的透明度读的是 [_playing]，
    // 上面两个分支都可能不触发 setState——不重建会出现「恢复播放后
    // 图标还挂着，要等控制层自动隐藏那次重建才消失」，暂停时也可能
    // 不出现图标。状态切换频率低（非每帧），重建开销可忽略。
    if (mounted && wasPlaying != playing) {
      setState(() {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncWindowPose();
    _route = ModalRoute.of(context);
    final current = _route?.isCurrent ?? true;
    if (_playerRouteCurrent != current) {
      _playerRouteCurrent = current;
      if (!current) {
        _activePointers.clear();
        _cancelControlsHide();
        _cancelUnlockHide();
      } else if (_controlsLocked) {
        _showUnlockBadge();
      } else if (_desktopFullscreen) {
        _showControls();
      } else {
        _scheduleControlsHide();
      }
    }
  }

  @override
  void initState() {
    super.initState();
    if (_isDesktopPlatform) {
      final DesktopAudioState audio = desktopAudioNotifier.value;
      _volume = audio.volume;
      _muted = audio.muted;
      _listeningDesktopAudio = true;
      desktopAudioNotifier.addListener(_syncDesktopAudioFromGlobal);
    }
    unawaited(_syncSystemVolume());
    _history = ref.read(historyProvider.notifier);
    _lifecycle = AppLifecycleListener(
      onShow: () {
        _appHidden = false;
        if (_controlsLocked) {
          _cancelControlsHide();
          _pendingControlsReveal?.cancel();
          _pendingControlsReveal = null;
          _hideControlsNow();
        } else if (_controlsVisible && _playing) {
          _scheduleControlsHide();
        }
        if (_isFullscreen && !_isWindowFullscreenPlatform && !_miniPlayer) {
          unawaited(_applyFullscreenSystemUi());
        }
      },
      // 息屏 / 最小化：落盘失败只记日志，不能反过来打断应用生命周期回调。
      onHide: () {
        _health.reset();
        _appHidden = true;
        _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
        _resetSilenceOnPreload();
        _resetSilenceOnMain(_silenceResetPlayer ?? _mainSilencePendingReloadPlayer);
        _cancelNextHead();
        unawaited(_flushDeferredProgress());
        _persistProgressSafe();
      },
      // 关窗请求必须等落盘完成，但落盘失败也绝不能取消退出。
      onExitRequested: () async {
        try {
          await _flushDeferredProgress();
          await _persistProgress(force: true);
        } catch (error) {
          debugPrint('[player] 退出前进度落盘失败: $error');
        }
        return ui.AppExitResponse.exit;
      },
    );
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
    _initMiniPlayerChannel();
    _initBossKey();
    _swipeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    )..addListener(_onSwipeTick);
    _episode = widget.episodeNumber;
    _episodeCount = _activeDrama.episodes;
    final SuperResolutionMode storedMode = SuperResolutionMode.fromStorage(
      superResolutionModeNotifier.value,
    );
    _srMode =
        _superResolutionSupported &&
            (storedMode == SuperResolutionMode.off ||
                superResolutionModeSupportedForPlatform(
                  defaultTargetPlatform,
                  storedMode,
                ))
        ? storedMode
        : SuperResolutionMode.off;
    _srTier = _superResolutionSupported
        ? SuperResolutionTier.fromStorage(superResolutionTierNotifier.value)
        : SuperResolutionTier.performance;
    final SuperResolutionRuntimeFactory runtimeFactory =
        widget.superResolutionRuntimeFactory ??
        ({
          void Function(String message)? onFallback,
          void Function(String? shaderLabel)? onBackgroundCompileStateChanged,
          void Function(
            String message,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
          )?
          onBackgroundCompileFailed,
        }) => SuperResolutionRuntime(
          onFallback: onFallback,
          onBackgroundCompileStateChanged: onBackgroundCompileStateChanged,
          onBackgroundCompileFailed: onBackgroundCompileFailed,
        );
    _srRuntime = runtimeFactory(
      onFallback: _onSuperResolutionFallback,
      onBackgroundCompileStateChanged: _onSrBackgroundCompileStateChanged,
      onBackgroundCompileFailed: _onSrBackgroundCompileFailed,
    );
    try {
      _buildPlayer();
      _boot();
    } catch (error) {
      _loading = false;
      _error = '播放器初始化失败';
      _errorPosition = _player?.state.position;
    }
  }

  void _onSrBackgroundCompileStateChanged(String? shaderLabel) {
    if (!mounted || _disposing || _srCompilingShader == shaderLabel) {
      return;
    }
    setState(() => _srCompilingShader = shaderLabel);
  }

  void _onSrBackgroundCompileFailed(
    String message,
    SuperResolutionMode mode,
    SuperResolutionTier tier,
  ) {
    if (!mounted || _disposing) {
      return;
    }
    _setSuperResolutionSelection(mode, tier);
    _clearPreloadSuperResolutionIfNeeded(
      targetMode: mode == SuperResolutionMode.off ? null : mode,
      targetTier: mode == SuperResolutionMode.off ? null : tier,
    );
    _showPlayerSnackBar(message);
  }

  void _setSuperResolutionSelection(
    SuperResolutionMode mode,
    SuperResolutionTier tier,
  ) {
    setState(() {
      _srMode = mode;
      _srTier = tier;
    });
    unawaited(saveSuperResolutionMode(mode.storageValue));
    unawaited(saveSuperResolutionTier(tier.storageValue));
  }

  /// 创建 Player / VideoController 并挂好事件监听。
  ///
  /// 首次进入与「切清晰度销毁重建」共用：mediacodec_embed 下在旧
  /// Player 上直接 open 新流，Surface 复用可能导致 MediaCodec 初始化
  /// 失败黑屏，因此切档走 dispose → 重建 → 重新 open 的完整链路。
  void _buildPlayer({bool expectPlaying = true}) {
    // 重建前先把上一路释放掉：之前直接覆盖 _player / _controller / _probe，
    // 旧的 mpv 实例没人回收，切集几轮之后就是明显的卡顿和内存上涨。
    final Player? previous = _player;
    final PlayerProbe? previousProbe = _probe;
    final PlayerBundle bundle = widget.environment.createPlayer(
      videoOutputConfiguration(_outputMode),
      entry: PlayerEntry.playerScreen,
      role: PlayerRole.main,
      outputMode: _outputMode,
    );
    final Player player = bundle.player;
    _mainVideoKey = GlobalKey(debugLabel: 'player.video.main');
    _player = player;
    _controller = bundle.controller;
    _probe = bundle.probe;
    _openedSeriesId = null;
    _openedEpisode = null;
    _clearCencRecoverGuard();
    _lastKnownPosition = Duration.zero;
    _pendingSeekTarget = null;
    _pendingSeekTargetAt = null;
    _listenCompleted(player);
    _observeProgress(player);
    _listenPlayerLog(player);
    _attachSuperResolution(
      player,
      bundle.controller,
      expectPlaying: expectPlaying,
      allowAutoPause: !_autoAdvanceTransition,
    );
    if (previous != null && !identical(previous, player)) {
      unawaited(previous.stop().catchError((Object _) {}).whenComplete(() {
        unawaited(previous.dispose().catchError((Object _) {}));
      }));
      previousProbe?.release();
    }

    _stallTimer?.cancel();
    _stallTimer = Timer.periodic(const Duration(seconds: 1), _checkForStall);
  }

  /// 自动重开会立即进入 _loading，避免定时器和播放器报错重复触发。
  void _checkForStall(Timer timer) {
    final Player? player = _player;
    final PlaybackBundle? bundle = _bundle;
    final StreamInfo? stream = _currentStream;
    if (!mounted || _loading || _switchingQuality || _sleepTimerClosing ||
        _error != null || _cast != null || player == null || bundle == null ||
        stream == null || stream.url.startsWith('file:')) {
      _health.reset();
      return;
    }
    // 暂停时仍可能在缓冲，不能仅凭 buffering 恢复播放。
    final bool stalled = _health.stalled(
      position: player.state.position,
      playing: player.state.playing && !player.state.completed,
      foreground:
          WidgetsBinding.instance.lifecycleState == ui.AppLifecycleState.resumed,
      now: widget.environment.now(),
    );
    if (!stalled) return;
    unawaited(
      _runRecovery(
        bundle: bundle,
        stream: stream,
        cachedHead: _activeHead != null,
        resumeFrom: player.state.position,
        playWhenReady: true,
      ),
    );
  }

  /// 音轨/解码诊断：mpv 的报错只在日志里，静默失败时表现为「有画面没声音」。
  void _listenPlayerLog(Player player) {
    unawaited(_logSub?.cancel());
    _resetCencRecoverState();
    _logSub = player.stream.log.listen((PlayerLog event) {
      if (!identical(player, _player)) return;
      final bool isError =
          event.level.contains('error') || event.level.contains('fatal');
      if (isError) {
        // 扩展源的原生播放器日志可能包含临时媒体地址。
        if (!_externalSource) {
          debugPrint('[player-audio][${event.level}] ${event.text}');
        }
        _maybeFallbackDecode(event.text);
        if (isCencDemuxerFatalError(event.text) ||
            isCencEncryptionInfoError(event.text)) {
          if (_cencSuppressLog) return;
          if (!_loading && !_switchingQuality) {
            _cencPlayIntent = player.state.playing;
          }
          _lastDemuxerFatalAt = widget.environment.now();
          if (_cencRecoverInFlight) return;
          _rememberCencPosition(player);
          _scheduleCencRecover(player);
        }
      }
    });
  }

  void _resetCencRecoverState() {
    _cencRecoverGeneration++;
    _cencRecoverRunId++;
    _cencRecoverTimer?.cancel();
    _cencRecoverTimer = null;
    _cencRecoverInFlight = false;
    _cencSuppressLog = false;
    _cencPlayIntent = true;
    _cencRecoverBlocked = false;
    _cencBlockedNotified = false;
    _lastDemuxerFatalAt = null;
  }

  void _clearCencRecoverGuard() {
    _lastCencRecoverAt = null;
    _lastCencRecoverPosition = null;
    _lastCencRecoverEpisode = null;
    _cencRecoverBlocked = false;
    _cencBlockedNotified = false;
  }

  void _notifyCencRecoverBlocked() {
    if (_cencBlockedNotified) return;
    _cencBlockedNotified = true;
    _showPlayerSnackBar('该位置连续异常，请拖动进度条重试');
  }

  void _retryCencAfterGuard(Player player) {
    if (!_canRecoverCenc(player)) {
      player.playOrPause();
      return;
    }
    final Duration position = _cencResumePosition(player);
    final Duration total = player.state.duration;
    if (total > Duration.zero && position >= total - _cencRecoverEndMargin) {
      player.playOrPause();
      return;
    }
    _cencPlayIntent = true;
    _clearCencRecoverGuard();
    _startCencRecover(position, widget.environment.now(), playWhenReady: true);
  }

  void _noteCencObservedPosition(Duration position) {
    if (_loading || _switchingQuality) return;
    final Duration? target = _pendingSeekTarget;
    if (target != null) {
      final DateTime? targetAt = _pendingSeekTargetAt;
      final bool expired = targetAt != null &&
          widget.environment.now().difference(targetAt) >=
              _cencSeekTargetTimeout;
      if (!expired &&
          (position - target).abs() > _cencSeekTargetTolerance) {
        return; // 忽略 seek 前的旧进度事件；超时后接受实际落点
      }
      _pendingSeekTarget = null;
      _pendingSeekTargetAt = null;
    }
    _lastKnownPosition = position;
  }

  void _rememberCencPosition(Player player) {
    if (!identical(player, _player)) return;
    if (_loading || _switchingQuality || _pendingSeekTarget != null) return;
    final Duration current = player.state.position;
    if (current > Duration.zero) {
      _lastKnownPosition = current;
    }
  }

  Duration _cencResumePosition(Player player) {
    _rememberCencPosition(player);
    return _lastKnownPosition;
  }

  /// 只在当前播放器已打开当前集、且本集有独立音轨时重新开流；
  /// 用 `_openedEpisode` 代替 `_loading`，避免续播/切档 seek 期间的报错被丢掉。
  bool _canRecoverCenc(Player player) {
    if (!mounted || _disposing || _cast != null || _error != null) {
      return false;
    }
    if (!identical(player, _player) || _openedEpisode != _episode) {
      return false;
    }
    final PlaybackBundle? bundle = _bundle;
    return bundle != null && bundle.hasAudioTrack;
  }

  bool _shouldRecoverCencAt(Duration position, DateTime now) {
    final DateTime? lastAt = _lastCencRecoverAt;
    final Duration? lastPosition = _lastCencRecoverPosition;
    if (_lastCencRecoverEpisode == _episode &&
        lastAt != null &&
        lastPosition != null &&
        (position - lastPosition).abs() <= _cencRecoverSamePosition &&
        now.difference(lastAt) < _cencRecoverWindow) {
      return false; // 同一位置短时间反复失败，不再循环重开
    }
    return true;
  }

  void _scheduleCencRecover(Player player) {
    if (!_canRecoverCenc(player) || _cencRecoverInFlight) return;
    if (_cencRecoverTimer != null) return;
    final int generation = _cencRecoverGeneration;
    _cencRecoverTimer = Timer(_cencRecoverDebounce, () {
      _cencRecoverTimer = null;
      if (generation != _cencRecoverGeneration) return;
      if (_loading || _switchingQuality) {
        _scheduleCencRecover(player);
        return;
      }
      _performCencRecover(player);
    });
  }

  void _performCencRecover(Player player) {
    if (!_canRecoverCenc(player) || _cencRecoverInFlight) return;
    final Duration position = _cencResumePosition(player);
    final Duration total = player.state.duration;
    if (total > Duration.zero && position >= total - _cencRecoverEndMargin) {
      return; // 接近片尾，按自然播完处理
    }
    final DateTime now = widget.environment.now();
    if (!_shouldRecoverCencAt(position, now)) {
      _notifyCencRecoverBlocked();
      return;
    }
    _startCencRecover(
      position,
      now,
      playWhenReady: _cencPlayIntent,
    );
  }

  void _startCencRecover(
    Duration position,
    DateTime now, {
    bool fromCompleted = false,
    bool playWhenReady = true,
  }) {
    final PlaybackBundle? bundle = _bundle;
    final StreamInfo? stream = _currentStream;
    if (bundle == null || stream == null) return;
    _lastCencRecoverEpisode = _episode;
    _lastCencRecoverPosition = position;
    _lastCencRecoverAt = now;
    _lastDemuxerFatalAt = null;
    _cencRecoverBlocked = false;
    _cencBlockedNotified = false;
    _cencRecoverGeneration++;
    final int runId = ++_cencRecoverRunId;
    _cencRecoverTimer?.cancel();
    _cencRecoverTimer = null;
    _cencRecoverInFlight = true;
    _cencSuppressLog = true;
    debugPrint(
      fromCompleted
          ? '[player] CENC seek 异常导致主视频流提前结束，从 ${position.inSeconds}s 重新开流'
          : '[player] CENC seek 异常，从 ${position.inSeconds}s 重新开流',
    );
    _probe?.note('player_recovery', <String, Object>{
      'action': 'cenc_reopen',
      'episode': _resolvedEpisodeId,
    });
    unawaited(
      _boot(
        stream: stream,
        resumeFrom: position,
        playWhenReady: playWhenReady,
        directRetryBundle: bundle,
        fromCencRecovery: true,
        cencRecoverRunId: runId,
      ),
    );
  }

  /// mediacodec_embed 硬解起不来时退回软解码。
  ///
  /// 现象：模拟器（及缺少 HEVC 硬解的低端真机）上 MediaCodec 初始化失败，
  /// mpv 报 `hevc_mediacodec: MediaCodec 0x0 failed to start`，表现为音频
  /// 与字幕正常、画面全黑。此时换到 texture 模式（media_kit 软渲染管线）
  /// 重新开流即可出画。
  void _maybeFallbackDecode(String text) {
    if (_outputMode != VideoOutputMode.embed) {
      return; // 已经是软解码管线，不再重复兜底
    }
    if (_decodeFallbackInFlight || !mounted) {
      return;
    }
    if (!text.contains('mediacodec') || !text.contains('failed to start')) {
      return;
    }
    _decodeFallbackInFlight = true;
    _probe?.note('player_decode_fallback', <String, Object>{
      'to_mode': VideoOutputMode.texture,
    });
    unawaited(_rebuildWithSoftwareDecode());
  }

  /// 用 texture 模式重建播放器，并接着当前进度重开同一流。
  Future<void> _rebuildWithSoftwareDecode() async {
    final Player? player = _player;
    final StreamInfo? stream = _currentStream;
    if (player == null || stream == null) {
      _decodeFallbackInFlight = false;
      return;
    }
    final Duration resume = player.state.position;
    final bool wasPlaying = player.state.playing;
    debugPrint('[player] mediacodec 启动失败，退回软解码渲染');
    try {
      await _completedSub?.cancel();
      _completedSub = null;
      _cancelCachedOpenErrorSub();
      _releaseProbe();
      if (_superResolutionSupported) {
        _srRuntime.cancelBackgroundCompile();
      }
      try {
        await player.dispose();
      } catch (_) {
        // 旧 Player 销毁失败不阻塞重建。
      }
      _player = null;
      _controller = null;
      _outputMode = VideoOutputMode.texture;
      if (mounted) {
        setState(() {});
      }
      _buildPlayer(expectPlaying: wasPlaying);
      _decodeFallbackInFlight = false;
      await _boot(
        stream: stream,
        resumeFrom: resume,
        playWhenReady: wasPlaying,
      );
    } catch (_) {
      _decodeFallbackInFlight = false;
      // 旧探针已在重建前释放；若失败发生在 _buildPlayer() 里，新探针还没挂上，
      // 这时直接走诊断服务，否则这次失败在报告里完全消失。
      final PlayerProbe? probe = _probe;
      if (probe != null) {
        probe.note('player_open_failure', <String, Object>{
          'failure': PlayerOpenFailure.exception,
        });
      } else {
        widget.environment.diagnosticSink?.record(
          'player_open_failure',
          <String, Object>{'failure': PlayerOpenFailure.exception},
        );
      }
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '播放器初始化失败';
          _errorPosition = _player?.state.position;
        });
      }
    }
  }

  /// 释放主播放器的诊断探针：重建 / 切档 / 退页时调用，先于播放器销毁，
  /// 让日志的时间线停在真实释放点上。
  void _releaseProbe() {
    _probe?.release();
    _probe = null;
  }

  @override
  void dispose() {
    _disposing = true;
    if (_listeningDesktopAudio) {
      _listeningDesktopAudio = false;
      desktopAudioNotifier.removeListener(_syncDesktopAudioFromGlobal);
    }
    _srCompilingShader = null;
    _srRuntime.dispose();
    _stallTimer?.cancel();
    // 旋转态兜底复位：正常退页已在 PopScope 里还原，这里兜系统返回 /
    // 其他 pop 路径（dispose 必然晚于页面退场）。
    _resetScreenRotationIfAny();
    // 必须最先释放生命周期监听：后续 _player.dispose() 之后若还有
    // onHide 回调进来，_persistProgress 读到已销毁的 player 会抛。
    _lifecycle.dispose();
    _cancelUnlockHide();
    _pendingTapTimer?.cancel();
    _directInputDedupeTimer?.cancel();
    // macOS 置顶必须在退页时复位，否则退出播放页后窗口永久悬浮。
    _resetWindowPin();
    // 老板键：注销全局热键；若正隐藏着，先把窗口放回来（见 _releaseBossKey）。
    _releaseBossKey();
    if (_miniPlayerSupported) {
      _miniPlayerChannel.setMethodCallHandler(null);
    }
    if (_miniPlayer) {
      unawaited(_miniPlayerChannel.invokeMethod<void>('exit').catchError(
        (Object error) => debugPrint('mini player restore error: $error'),
      ));
    }
    // 全屏态退出时最先恢复窗口/系统形态——必须放在最前且独立保护，
    // 后续进度落盘/播放器销毁若抛错，不能跳过恢复（否则退出播放页后
    // 桌面残留全屏窗口、移动端残留横屏）。
    if (_isFullscreen) {
      _isFullscreen = false;
      if (_isWindowFullscreenPlatform) {
        // 窗口全屏态退出时恢复窗口与标题栏；dispose 不能 await，fire-and-forget。
        unawaited(_restoreWindowsWindow());
      } else {
        orientationPolicy.request(<DeviceOrientation>[
          DeviceOrientation.portraitUp,
        ]);
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
    } else if (_isWindowFullscreenPlatform) {
      // 没进过全屏也兜一次：上一页/异常退出可能留下不可 resize 的状态。
      unawaited(_ensureWindowInteractive());
    }
    // 退出前的最后一次进度落盘（fire-and-forget，不阻塞销毁）。
    unawaited(_flushDeferredProgress());
    _persistProgressSafe();
    // 直接退出页面（没走「结束投屏」）：把投屏侧最后一个已知进度留下，
    // 否则历史停在上一次周期上报的位置。
    final CastController? cast = _cast;
    if (cast != null) {
      _recordCastProgress(CastProgress(
        episode: cast.episode,
        position: cast.position,
        duration: cast.duration,
        completed: false,
      ));
      cast.dispose();
      _cast = null;
    }
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _arrowRightHoldTimer?.cancel();
    _activePointers.clear();
    _cancelControlsHide();
    _pendingControlsReveal?.cancel();
    _autoAdvanceTimeout?.cancel();
    _cancelFreezeFrameRelease();
    _cancelSeamlessHandoff(disposePreloadIfIgnited: false);
    _preRollScheduler.dispose();
    _deferredProgressTimer?.cancel();
    _deferredProgressTimer = null;
    _lastFrame?.dispose();
    _freezeFrame?.dispose();
    _sleepTimer.dispose();
    _swipeController.dispose();
    _adjustHideTimer?.cancel();
    // 亮度改过窗口值：退出播放页后恢复跟随系统，别把暗亮度带到其他页面。
    if (_brightnessTouched) {
      unawaited(ScreenBrightnessService.reset());
    }
    _clearPrefetch();
    unawaited(_activeHead?.close());
    _disposePreloadPool();
    _completedSub?.cancel();
    _positionSub?.cancel();
    _playingSub?.cancel();
    _bufferingSub?.cancel();
    _logSub?.cancel();
    _logSub = null;
    _resetCencRecoverState();
    _cachedOpenErrorSub?.cancel();
    _videoParamsSub?.cancel();
    _danmakuPlaying.dispose();
    _danmakuClock.dispose();
    _cancelFocusRetry();
    _pageFocus.dispose();
    _playButtonFocus.dispose();
    // 探针先于播放器释放：日志的时间线停在真正释放的这一路。
    _probe?.release();
    _probe = null;
    // 先同步发出停止命令（立即静音），再销毁；media_kit 的 dispose 是
    // 异步释放 native 资源，直接 dispose 偶尔会残留音频线程出声。
    try {
      _player?.stop();
    } catch (_) {}
    _player?.dispose();
    super.dispose();
  }

  /// 挂「本集播完」监听；切集 / 提升预加载播放器时复用。
  void _listenCompleted(Player player) {
    _completedSub?.cancel();
    _completedSub = player.stream.completed.listen((bool done) {
      // 开流中 / 切档中不重复响应，避免 completed 连发时连跳两集。
      if (done && mounted && !_loading && !_switchingQuality) {
        if (_maybeRecoverFromCencCompletion(player)) return;
        _onStreamCompleted();
      }
    });
  }

  /// CENC seek 异常会让主视频 demuxer 提前 EOF，mpv 发出 completed；
  /// 这不是自然播完，不能按片尾连播/暂停处理，要从最后进度重新开流。
  bool _maybeRecoverFromCencCompletion(Player player) {
    if (_switchingQuality || !_canRecoverCenc(player)) {
      return false;
    }
    final DateTime now = widget.environment.now();
    final DateTime? fatalAt = _lastDemuxerFatalAt;
    if (fatalAt == null || now.difference(fatalAt) > _cencRecoverWindow) {
      return false;
    }
    final Duration resume = _cencResumePosition(player);
    final Duration total = player.state.duration;
    if (total > Duration.zero && resume >= total - _cencRecoverEndMargin) {
      return false; // 接近片尾，按自然播完处理
    }
    if (_cencRecoverInFlight) {
      return true;
    }
    if (!_shouldRecoverCencAt(resume, now)) {
      _cencRecoverBlocked = true;
      _notifyCencRecoverBlocked();
      return true; // 确认是 CENC/fatal 导致的提前 EOF，不能按自然播完处理
    }
    _startCencRecover(
      resume,
      now,
      fromCompleted: true,
      playWhenReady: _cencPlayIntent,
    );
    return true;
  }

  /// 监听 position 流做节流写入（每 5 秒一次），并捕获暂停节点。
  ///
  /// 切清晰度销毁重建 Player 时由 [_buildPlayer] 重新挂载，旧订阅先取消。
  void _observeProgress(Player player) {
    _positionSub?.cancel();
    _playingSub?.cancel();
    _bufferingSub?.cancel();
    _danmakuClock.value = player.state.position;
    _positionSub = player.stream.position.listen((Duration position) {
      if (!identical(player, _player)) return;
      _danmakuClock.value = position;
      if (position > Duration.zero || _pendingSeekTarget == Duration.zero) {
        _noteCencObservedPosition(position);
      }
      _maybeClearRecoveredError(player, position);
      _persistProgress();
      _maybeCaptureLastFrame(position);
      _maybePreloadNext(position);
      _maybePrefetchAndroidHead(player, position);
      _maybeArmPreloadAudioSilence(player, position);
      _maybeSchedulePreRoll(player, position);
    });
    _bufferingSub = player.stream.buffering.listen((bool buffering) {
      if (buffering) {
        if (!isSeamlessHandoffPending(
          preRollIgnited: _preRollIgnited,
          handoffCommitting: _handoffCommitting,
          promoteAfterAudioWarmup: _promoteAfterAudioWarmup,
        )) {
          _preRollScheduler.cancel();
          _resetSilenceOnPreload();
        }
      } else {
        _maybeArmPreloadAudioSilence(player, player.state.position);
      }
    });
    // 弹幕层与播放状态同步：暂停即冻结，恢复后按真实进度继续。
    _danmakuPlaying.value = player.state.playing;
    _playingSub = player.stream.playing.listen((bool playing) {
      _danmakuPlaying.value = playing;
      if (!playing) {
        // 片尾自动连播引起的暂停交由切集流程统一合批落盘，且不得在 EOF
        // `playing(false)` 先于 `completed(true)` 到达时提前拆掉预加载静音流。
        final bool suppressPausePersist =
            _autoAdvanceTransition ||
            shouldSuppressPauseControls(
              autoPlay: _autoPlay,
              sleepTimerStopsAtEpisodeEnd: _sleepTimer.stopsAtEpisodeEnd,
              lastEpisode: _episodeCount > 0 && _episode >= _episodeCount,
              episodeEnded: _atEpisodeEnd,
            );
        if (!isSeamlessHandoffPending(
          preRollIgnited: _preRollIgnited,
          handoffCommitting: _handoffCommitting,
          promoteAfterAudioWarmup: _promoteAfterAudioWarmup,
        )) {
          _preRollScheduler.cancel();
          if (!suppressPausePersist) {
            _resetSilenceOnPreload();
          }
        }
        if (!suppressPausePersist) {
          _flushPendingMainSilenceReload(player);
          _persistProgress(force: true);
        }
      }
      _onPlayingChanged(playing);
    });
    // 视频尺寸：弹幕层据此收进画面区域（手机竖屏上下黑边不放弹幕）。
    _videoParamsSub?.cancel();
    _videoSizeFromParams(player.state.videoParams, notify: false);
    _videoParamsSub = player.stream.videoParams.listen(_videoSizeFromParams);
  }

  /// 当前集已在播放且进度向前推进时，说明底层流已从网络抖动中自行恢复，
  /// 清除残留的错误遮罩，并复位停滞检测与恢复配额。
  void _maybeClearRecoveredError(Player player, Duration position) {
    if (_error == null || _loading || !mounted) {
      return;
    }
    if (_openedSeriesId != _seriesId || _openedEpisode != _episode) {
      return;
    }
    if (!player.state.playing || player.state.completed) {
      return;
    }
    if (position <= Duration.zero || position == _errorPosition) {
      return;
    }
    _errorPosition = null;
    _health.reset();
    _recovery.reset();
    setState(() {
      _error = null;
    });
  }

  /// 优先取 display 宽高，再按旋转角度换算为画面实际显示的方向。
  void _videoSizeFromParams(VideoParams params, {bool notify = true}) {
    int width = params.dw ?? 0;
    int height = params.dh ?? 0;
    if (width <= 0 || height <= 0) {
      width = params.w ?? 0;
      height = params.h ?? 0;
    }
    if ((params.rotate ?? 0) % 180 != 0) {
      final int swap = width;
      width = height;
      height = swap;
    }
    // 换流时 media_kit 会先发空尺寸，避免沿用上一集的方向。
    if (!mounted || (width == _videoWidth && height == _videoHeight)) {
      return;
    }
    if (_miniPlayer && width > 0 && height > 0) {
      // 先同步比例再换向，原生换向时即用新比例钳制窗口。
      unawaited(_syncMiniPlayerAspectRatio(width / height));
      if (_videoWidth <= 0 ||
          _videoHeight <= 0 ||
          (height > width) != (_videoHeight > _videoWidth)) {
        unawaited(
          _miniPlayerChannel
              .invokeMethod<void>('setOrientation', height > width)
              .catchError((Object error) {
                debugPrint('mini player resize error: $error');
              }),
        );
      }
    }
    if (notify) {
      setState(() {
        _videoWidth = width;
        _videoHeight = height;
      });
    } else {
      _videoWidth = width;
      _videoHeight = height;
    }
  }

  /// 延迟合批落盘：把切集瞬间的多次写盘挪出画面切换当帧，避免 Windows
  /// `AtomicPreferencesStore` 在切集帧同步 fsync 阻塞 UI。
  void _scheduleDeferredProgress(List<WatchSnapshot> snapshots) {
    if (snapshots.isEmpty) {
      return;
    }
    _deferredProgressQueue.addAll(snapshots);
    _deferredProgressTimer?.cancel();
    _deferredProgressTimer = Timer(
      kDeferredProgressFlushDelay,
      () => unawaited(_flushDeferredProgress()),
    );
  }

  /// 立即冲刷尚未落盘的切集进度快照（退页、切后台或再次切集前调用）。
  Future<void> _flushDeferredProgress() async {
    _deferredProgressTimer?.cancel();
    _deferredProgressTimer = null;
    if (_deferredProgressQueue.isEmpty) {
      return;
    }
    final List<WatchSnapshot> batch = List<WatchSnapshot>.of(
      _deferredProgressQueue,
    );
    _deferredProgressQueue.clear();
    for (final WatchSnapshot snapshot in batch) {
      try {
        await _history.upsertWatchProgress(snapshot);
      } catch (error) {
        debugPrint('[player] 延迟进度落盘失败: $error');
      }
    }
  }

  /// 关键节点（息屏 / 退出 / 销毁）的强制落盘：吞掉异常只记日志。
  ///
  /// [_persistProgress] 是 async 的，直接 `try { ... } catch` 捕不到任何
  /// 东西——异常装在返回的 Future 里。这些调用点又都在不能失败的位置
  /// （销毁、生命周期回调、退出请求），所以统一在这里收口。
  void _persistProgressSafe() {
    unawaited(
      _persistProgress(force: true).catchError((Object error) {
        debugPrint('[player] 进度落盘失败: $error');
      }),
    );
  }

  /// 写入观看进度：seriesId / 集号 / 集标题 / 已播秒数 / 总秒数。
  ///
  /// [force] 为 true 时跳过节流（暂停 / 切集 / 切清晰度 / 退出等关键
  /// 节点）；尚未解析出有效时长且未开播时不写，避免覆盖已有进度。
  /// 开流中（[_loading]）与错误页（[_error]）一律不写：此时 position /
  /// duration 都不可信，写了反而会把已有进度冲成 0。
  Future<void> _persistProgress({bool force = false}) async {
    final Player? player = _player;
    if (player == null || _loading || _error != null) {
      return;
    }
    final int now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - _lastProgressWriteAt < _progressWriteIntervalMs) {
      return;
    }
    final int positionSeconds = player.state.position.inSeconds;
    final int durationSeconds = player.state.duration.inSeconds;
    if (_cast != null) {
      // 投屏会话存在期间（含已播完 / 出错），进度以电视侧上报为准；
      // 本地播放器停在投屏前那一刻，拿它的位置写历史会把记录冲回去。
      return;
    }
    if (positionSeconds <= 0 && (!force || durationSeconds <= 0)) {
      return;
    }
    _lastProgressWriteAt = positionSeconds > 0 ? now : 0;
    await _history.upsertWatchProgress(
      snapshotFromDrama(
        _activeDrama,
        episodeNumber: _episode,
        episodeTitle: _titleForEpisode(_episode),
        progressSeconds: positionSeconds,
        durationSeconds: durationSeconds,
      ),
    );
  }

  /// 新流的时长：已经有就直接用，否则等播放器报出第一个非零时长。
  /// 拿不到（超时 / 出错）返回零，调用方按「时长未知」处理。
  Future<Duration> _durationWhenLoaded(Player player) async {
    if (player.state.duration > Duration.zero) {
      return player.state.duration;
    }
    try {
      return await player.stream.duration
          .firstWhere((Duration value) => value > Duration.zero)
          .timeout(const Duration(seconds: 6));
    } catch (_) {
      return Duration.zero;
    }
  }

  /// 拉取分集 → resolve → 设密钥 → open 的完整启动链路。
  ///
  /// [stream] 指定要播放的清晰度档位（切清晰度时传入）；
  /// [resumeFrom] 打开后回跳的进度（切清晰度时保持原位置）；
  /// [playWhenReady] 为 false 时打开后保持暂停；
  /// [isQualitySwitch] 标记本次启动来自切档，失败时走专属兜底。
  Future<void> _boot({
    StreamInfo? stream,
    Duration resumeFrom = Duration.zero,
    bool playWhenReady = true,
    bool isQualitySwitch = false,
    bool androidAutoAdvance = false,
    PlaybackBundle? directRetryBundle,
    PlaybackRecoveryAction? recoveryAction,
    bool fromCencRecovery = false,
    int? cencRecoverRunId,
  }) async {
    void finishCencRecoveryRun() {
      if (cencRecoverRunId != null && cencRecoverRunId == _cencRecoverRunId) {
        _cencRecoverInFlight = false;
        _cencSuppressLog = false;
      }
    }

    final Player? player = _player;
    if (player == null) {
      finishCencRecoveryRun();
      return;
    }
    _lastKnownPosition = resumeFrom;
    _pendingSeekTarget = resumeFrom > Duration.zero ? resumeFrom : null;
    _pendingSeekTargetAt = resumeFrom > Duration.zero
        ? widget.environment.now()
        : null;
    if (!fromCencRecovery) {
      _clearCencRecoverGuard();
      _resetCencRecoverState();
    }
    final bool reusingPlayer = _openedEpisode != null;
    if (_superResolutionSupported && reusingPlayer) {
      // 开新流前先作废旧流的后台编译，避免旧结果在 open/seek 窗口内落到新流。
      _srRuntime.cancelBackgroundCompile();
    }
    if (_cast != null) {
      unawaited(_stopCast(resumeLocal: false));
    }
    // 换集 / 换档后，上一集抓的片尾帧、微抢跑状态与预加载失败标记都不再有效。
    _resetSilenceOnMain(
      _silenceResetPlayer ?? _mainSilencePendingReloadPlayer,
      clearPendingIfStopped: true,
    );
    _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
    _preRollScheduler.reset();
    _cancelFreezeFrameRelease();
    unawaited(_flushDeferredProgress());
    _lastFrame?.dispose();
    _lastFrame = null;
    _preloadFailedEpisode = null;
    final int token = ++_bootToken;
    // 自动重开沿用本集的重试次数，只有新启动才重新获得恢复机会。
    if (recoveryAction == null && directRetryBundle == null) {
      _recovery.reset();
    }
    _health.reset();
    final EpisodeHeadCache? warmedHead = androidAutoAdvance ? _nextHead : null;
    if (warmedHead != null) _nextHead = null;
    _cancelNextHead();
    _headPrefetchAttempted = false;
    final EpisodeHeadCache? previousHead = _activeHead;
    // 取到本次要播的分集之前为空：这期间若走切档失败兜底，不作废上一集的缓存。
    _resolvedEpisodeId = '';
    _castHadOpenErrorSub = false;
    _cancelCachedOpenErrorSub();
    // 本次是否复用了相邻集预解析结果（失败时丢弃缓存重试一次）。
    bool usedCachedBundle = false;
    bool superseded() =>
        !mounted || token != _bootToken || !identical(player, _player);
    setState(() {
      _loading = true;
      _error = null;
      _errorPosition = null;
      _miniSeekPreview = null;
    });
    try {
      final PlaybackRepository repo = ref.read(playbackRepositoryProvider);
      List<EpisodeInfo> episodes;
      if (fromCencRecovery && _episodes.isNotEmpty) {
        episodes = _episodes;
      } else if ((androidAutoAdvance || recoveryAction != null) &&
          _episodeByNumber(_episode)?.playable == true) {
        episodes = _episodes;
      } else {
        try {
          episodes = await repo.episodes(_seriesId);
        } catch (_) {
          // 离线兜底：下载页带着 localEpisodeId 冷启动时，分集列表拉不到，
          // 用占位分集直接走本地文件；确实没有本地文件则按原样报错。
          final PlaybackBundle? local =
              _localBundleIfDownloaded(_seriesId, widget.localEpisodeId ?? '');
          if (widget.localEpisodeId == null || local == null) {
            rethrow;
          }
          episodes = <EpisodeInfo>[
            EpisodeInfo(
              id: widget.localEpisodeId!,
              seriesId: _seriesId,
              number: _episode,
              title: '',
              playable: true,
            ),
          ];
        }
      }
      if (superseded()) {
        return; // 已有更新的启动在跑，旧结果丢弃。
      }
      _episodes = episodes;
      if (episodes.isNotEmpty) {
        _episodeCount = episodes.length;
      }
      EpisodeInfo? episode;
      for (final EpisodeInfo item in episodes) {
        if (item.number == _episode) {
          episode = item;
          break;
        }
      }
      episode ??= episodes.isNotEmpty ? episodes.first : null;
      if (episode == null) {
        throw StateError('没有可用分集');
      }
      _episode = episode.number;
      _resolvedEpisodeId = episode.id;

      // 优先复用相邻集预解析结果：解析额度是限量的，切集不再重复请求；
      // 与预加载路径保持一致，复用前按 30 秒安全余量校验新鲜度，过期则
      // 作废并重解析，避免先拿失效签名地址开一次流再走恢复链。
      PlaybackBundle? cached = directRetryBundle;
      if (cached == null &&
          stream == null &&
          _prefetchedEpisode == episode.number) {
        final PlaybackBundle? prefetched = _prefetchedBundle;
        _clearPrefetch();
        if (_isBundleFresh(prefetched)) {
          cached = prefetched;
        } else if (prefetched != null) {
          repo.invalidate(episode.id);
        }
      }
      usedCachedBundle = cached != null && recoveryAction == null;
      // 预取到的若是全坏流地址（bytevc2），没被缓存也没必要拿它开流，
      // 交给前台解析去争取恢复机会。
      if (cached != null && !cached.hasPlayableStream) {
        cached = null;
        usedCachedBundle = false;
      }
      // 已下载的集直接放本地文件：不消耗解析额度，断网也能播（连 resolve
      // 都省掉——resolve 本身要联网，离线时会抛）。
      final PlaybackBundle? localBundle =
          _localBundleIfDownloaded(_seriesId, episode.id);
      final PlaybackBundle bundle = localBundle ??
          (cached ?? await repo.resolveForPlayback(episode.id));
      if (superseded()) {
        return; // 页面已退出或已被更新的启动取代：不再 open，避免覆盖现场。
      }
      _bundle = bundle;
      if (fromCencRecovery) {
        _lastDemuxerFatalAt = null;
        _cencRecoverGeneration++;
        _cencRecoverTimer?.cancel();
        _cencRecoverTimer = null;
      } else {
        _resetCencRecoverState();
      }
      // 备用地址和请求头属于同一条流，不能重新解析或从同名档位拼接。
      final bool reuseStream = identical(bundle, directRetryBundle);
      final StreamInfo chosen = reuseStream && stream != null
          ? stream
          : _pickStream(bundle, stream);
      final bool isLocalFile = chosen.url.startsWith('file:');
      final bool useBackup = reuseStream && !isLocalFile &&
          recoveryAction == PlaybackRecoveryAction.backup;
      final String playUrl = useBackup ? chosen.backupUrl : chosen.url;
      final Uri? cachedUri = directRetryBundle == null &&
              chosen.httpHeaders == null &&
              warmedHead?.source.toString() == chosen.url
          ? warmedHead?.playableUri
          : null;
      if (playUrl.isEmpty) {
        throw StateError('没有可用播放地址');
      }
      // issue #8：全部清晰度都是 bytevc2 时 mpv 无法解码（画面黑屏但
      // 弹幕正常）。重解析与换设备的重试已收进仓库的 resolveForPlayback，
      // 这里只负责在仍然失败时给出明确原因，而不是黑屏。
      if (!isLocalFile && bundle.allUndecodable) {
        if (mounted) {
          _probe?.note('player_open_failure', <String, Object>{
            'failure': PlayerOpenFailure.unsupported,
          });
          setState(() {
            _loading = false;
            _error = '该集视频编码（bytevc2）暂不支持播放，请稍后重试';
            _errorPosition = player.state.position;
            _endAutoAdvanceTransition(revealControls: true);
          });
        }
        return;
      }

      // 首次进场或重建播放器时，等 Surface/Texture 就绪后再 open，否则
      // MediaCodec 可能因 surface 为空初始化失败；复用已正常出画的播放器
      // 切集时 Surface/Texture 已就绪，直接开流省掉无谓的 350ms 等待。
      // macOS 窗口在后台/被遮挡时无 VSync 帧回调，endOfFrame 会一直挂起导致
      // 后台切集与加载卡死；macOS 加短超时兜底，其余平台保持原行为。
      final bool reusingReadySurface =
          (androidAutoAdvance || reusingPlayer) &&
          _currentStream != null &&
          _videoWidth > 0 &&
          _videoHeight > 0;
      if (!reusingReadySurface) {
        if (mounted) setState(() {});
        if (defaultTargetPlatform == TargetPlatform.macOS) {
          await WidgetsBinding.instance.endOfFrame.timeout(
            const Duration(milliseconds: 100),
            onTimeout: () {},
          );
        } else {
          await WidgetsBinding.instance.endOfFrame;
        }
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
      if (superseded()) {
        return; // 等待期间退出或已被取代：保持销毁状态，不再 open。
      }
      // 后台着色器预编译和主播放器使用同一条实际开流地址及片源请求头。
      final String mediaUrl = cachedUri?.toString() ?? playUrl;
      final String userAgent = chosen.httpHeaders?['User-Agent'] ?? kCdnUserAgent;
      if (_superResolutionSupported) {
        _srRuntime.setMediaContext(
          media: mediaUrl,
          headers: chosen.httpHeaders ?? const <String, String>{},
          extraOptions: <String, String>{
            if (!isLocalFile) 'user-agent': userAgent,
            if (bundle.hasKey)
              'demuxer-lavf-o': 'decryption_key=${bundle.contentKeyHex}',
          },
        );
      }

      // 加密流：内容密钥交给 ffmpeg 解复用层（解密后编码器收到明文）。
      // 每次重建 / 切流后都必须重设；明文/本地流复用播放器时还原默认
      // `demuxer-lavf-o`（保留 HLS 重试与协议白名单），不整串置空。
      if (bundle.hasKey || reusingPlayer) {
        await (player.platform as dynamic).setProperty(
          'demuxer-lavf-o',
          buildDemuxerLavfOptions(
            player,
            decryptionKeyHex: bundle.hasKey ? bundle.contentKeyHex : '',
          ),
        );
      }
      // 线上流必须带官方 UA（mpv 默认 UA 拉视频 CDN 会被拒，W2 Windows 实测 + POC 结论）。
      if (!isLocalFile) {
        await (player.platform as dynamic).setProperty('user-agent', userAgent);
      }
      if (superseded()) return;
      await _configureWindowsAudio(player);
      await applyExternalAudioTrack(player, bundle);
      if (superseded()) return;
      if (!isLocalFile) {
        _attachOneShotOpenErrorSub(
          player: player,
          token: token,
          bundle: bundle,
          stream: chosen,
          cachedHead: cachedUri != null,
          logTag: '开流失败',
          resolveResumeFrom: () =>
              _loading ? resumeFrom : _cencResumePosition(player),
          resolvePlayWhenReady: () =>
              _loading ? playWhenReady : player.state.playing,
        );
      }
      // play:false —— 不能让 open 自己起播。
      //
      // open 默认会立刻开始播放：断点续播时先从头响了不到一秒，再 seek 到
      // 上次位置重新开始，听感就是"同一集播了两遍"。改成开流后静音待命，
      // 等续播位置 seek 到位再统一起播。
      try {
        await player.open(
          Media(mediaUrl, httpHeaders: chosen.httpHeaders),
          play: false,
        );
      } catch (_) {
        // 同一次失败可能先发出 error，随后 open 也抛异常。
        if (superseded()) return;
        if (isLocalFile) rethrow;
        await _runRecovery(
          bundle: bundle,
          stream: chosen,
          cachedHead: cachedUri != null,
          resumeFrom: resumeFrom,
          playWhenReady: playWhenReady,
        );
        return;
      }
      if (superseded()) return;
      _openedSeriesId = _seriesId;
      _openedEpisode = episode.number;
      if (!isLocalFile) {
        _activeHead = cachedUri == null ? null : warmedHead;
        _probe?.note('player_open_path', <String, Object>{
          'episode': episode.number,
          'head_cached': cachedUri != null,
        });
      }

      // 确保声音开启（部分设备/模拟器默认音量或静音状态会继承系统设置）。
      await player.setVolume(_playerGain);
      // 保持用户设置的倍速（切集 / 切清晰度不回落 1.0）。
      await player.setRate(_rate);
      if (resumeFrom > Duration.zero) {
        // open() 只下达加载命令就返回，此时发的 seek 会被 mpv 丢掉：
        // 等拿到时长（流已加载完）再跳。已知时长且短于原进度则钳到结尾。
        final Duration total = await _durationWhenLoaded(player);
        if (superseded()) {
          return;
        }
        final Duration target = total > Duration.zero && resumeFrom > total
            ? total
            : resumeFrom;
        if (target > Duration.zero) {
          _lastKnownPosition = target;
          _pendingSeekTarget = target;
          _pendingSeekTargetAt = widget.environment.now();
          if (fromCencRecovery && cencRecoverRunId == _cencRecoverRunId) {
            _cencSuppressLog = false;
          }
          await player.seek(target);
        }
      }
      if (fromCencRecovery && cencRecoverRunId == _cencRecoverRunId) {
        _cencSuppressLog = false;
      }
      // seek / 倍速设置等待期间可能已经切集，旧请求不能再改变新流的播停态。
      if (superseded()) return;
      bool currentPlayIntent() =>
          fromCencRecovery ? _cencPlayIntent : playWhenReady;
      bool cencHitEofDuringSeek() =>
          fromCencRecovery &&
          _lastDemuxerFatalAt != null &&
          player.state.completed;
      final bool cencAlreadyCompleted = cencHitEofDuringSeek();
      final bool shouldPlay = !cencAlreadyCompleted && currentPlayIntent();
      if (!shouldPlay && !cencAlreadyCompleted) {
        await player.pause();
        if (superseded()) return;
      }
      if (_superResolutionSupported && reusingPlayer && !cencAlreadyCompleted) {
        await _srRuntime.onStreamChanged(
          player,
          expectPlaying: shouldPlay,
          allowAutoPause: !_autoAdvanceTransition,
        );
        if (superseded()) return;
      }
      // 位置就位之后才决定播还是停，避免"先播一瞬再跳"。
      final bool finalShouldPlay =
          !cencHitEofDuringSeek() && currentPlayIntent();
      if (finalShouldPlay) {
        if (_superResolutionSupported) {
          await _srRuntime.playUnlessBackgroundCompilePaused(player);
        } else {
          await player.play();
        }
      } else if (shouldPlay) {
        await player.pause();
      }
      if (superseded()) return;
      _cencPlayIntent = finalShouldPlay;
      _currentStream = chosen;
      _preferredDefinition = chosen.definition;
      _probe?.note('player_opened', <String, Object>{
        'episode': episode.number,
        'encrypted': bundle.hasKey,
      });
      unawaited(_loadDanmaku(episode.id));

      if (mounted) {
        setState(() {
          _loading = false;
          // 自动连播的过渡到「新流已就绪」为止：控制层保持收起，加载圈
          // 也不再出现；下一帧起就是正常播放的观感。
          _autoAdvanceTransition = false;
        });
        finishCencRecoveryRun();
        if (fromCencRecovery && _lastDemuxerFatalAt != null) {
          if (player.state.completed) {
            _maybeRecoverFromCencCompletion(player);
          } else {
            _scheduleCencRecover(player);
          }
        }
        _autoAdvanceTimeout?.cancel();
        _autoAdvanceTimeout = null;
        _scheduleFreezeFrameRelease();
        _lastProgressWriteAt = 0;
        unawaited(_persistProgress(force: true));
        // 当前集开播后再预解析下一集，避免未观看也消耗解析额度。
        unawaited(_prefetchNext());
      }
    } on ApiException catch (error) {
      debugPrint('[player] 解析失败 ${error.code}: ${error.message}');
      if (superseded()) {
        return; // 旧启动的失败不能覆盖新启动的结果。
      }
      if (usedCachedBundle && !isQualitySwitch) {
        // 预取地址有时效，暂停久了可能已过期：丢弃缓存按正常链路重试一次。
        unawaited(
          _retryWithoutCache(
            stream: stream,
            resumeFrom: resumeFrom,
            playWhenReady: playWhenReady,
          ),
        );
        return;
      }
      if (isQualitySwitch) {
        await _handleSwitchFailure(stream, resumeFrom);
      } else if (mounted) {
        _probe?.note('player_open_failure', <String, Object>{
          'failure': PlayerOpenFailure.api,
        });
        setState(() {
          _loading = false;
          _error = error.userMessage;
          _errorPosition = player.state.position;
          _endAutoAdvanceTransition(revealControls: true);
        });
      }
    } catch (error) {
      if (superseded()) {
        return;
      }
      if (usedCachedBundle && !isQualitySwitch) {
        unawaited(
          _retryWithoutCache(
            stream: stream,
            resumeFrom: resumeFrom,
            playWhenReady: playWhenReady,
          ),
        );
        return;
      }
      if (isQualitySwitch) {
        await _handleSwitchFailure(stream, resumeFrom);
      } else if (mounted) {
        _probe?.note('player_open_failure', <String, Object>{
          'failure': PlayerOpenFailure.exception,
        });
        setState(() {
          _loading = false;
          _error = error is SourceFailure ? error.message : '播放失败，请重试';
          _errorPosition = player.state.position;
          _endAutoAdvanceTransition(revealControls: true);
        });
      }
    } finally {
      finishCencRecoveryRun();
      if (!identical(warmedHead, _activeHead)) unawaited(warmedHead?.close());
      if (!identical(previousHead, _activeHead)) unawaited(previousHead?.close());
    }
  }

  /// 已下载则返回只含本地文件的假 bundle（成品是已解密 MP4）；未下载返回
  /// null。纯同步探测（目录列表缓存在内存、existsSync 不进事件循环），
  /// widget 测试的 fake async 里也能安全调用。
  PlaybackBundle? _localBundleIfDownloaded(
    String dramaId,
    String episodeId,
  ) {
    try {
      for (final String root in DownloadPaths.knownRootsSync()) {
        final String path =
            DownloadStore.episodePath(root, dramaId, episodeId);
        final File file = File(path);
        if (file.existsSync()) {
          return PlaybackBundle(
            episodeId: episodeId,
            streams: <StreamInfo>[
              StreamInfo(
                definition: '已下载',
                url: Uri.file(path).toString(),
                backupUrl: '',
              ),
            ],
          );
        }
      }
    } catch (_) {
      // 文件系统探测失败按未下载处理，走线上解析。
    }
    return null;
  }

  /// 从 bundle 里挑出要播放的流：优先显式指定的档位，其次用户最近
  /// 选择的清晰度，最后按 [PlaybackBundle.preferred]（未加密 + 最高分辨率）。
  /// 同档位/兜底选择都优先跳过无法解码的流（bytevc2，issue #8）。
  StreamInfo _pickStream(PlaybackBundle bundle, StreamInfo? requested) {
    if (requested != null) {
      for (final StreamInfo item in bundle.streams) {
        if (item.definition == requested.definition &&
            item.url.isNotEmpty &&
            !item.undecodable) {
          return item;
        }
      }
      for (final StreamInfo item in bundle.streams) {
        if (item.definition == requested.definition && item.url.isNotEmpty) {
          return item;
        }
      }
    }
    if (_preferredDefinition.isNotEmpty) {
      for (final StreamInfo item in bundle.streams) {
        if (item.definition == _preferredDefinition &&
            item.url.isNotEmpty &&
            !item.undecodable) {
          return item;
        }
      }
      for (final StreamInfo item in bundle.streams) {
        if (item.definition == _preferredDefinition && item.url.isNotEmpty) {
          return item;
        }
      }
    }
    return bundle.decodablePreferred ??
        bundle.preferred ??
        const StreamInfo(definition: '未知', url: '', backupUrl: '');
  }

  /// 清晰度切换：mediacodec_embed 下在旧 Player 上复用 Surface 直接
  /// open 新流可能黑屏，因此走 dispose → 重建 Player → [._boot] 重开
  /// → seek 回原位置的整条链路，Surface 等待时序与首次进场完全一致。
  Future<void> _switchQuality(StreamInfo target) async {
    if (_switchingQuality || _loading || _textureBlackRebuilding) {
      return;
    }
    final Player? player = _player;
    if (player == null) {
      return;
    }
    final Duration resume = player.state.position;
    final bool wasPlaying = player.state.playing;
    // 换清晰度会重建当前播放器，预加载的下一集与常驻待机槽一并作废重来。
    _disposePreloadPool();
    // 换流前落盘当前进度；重建后节流写入会在新流上继续。
    _persistProgress(force: true);
    _switchingQuality = true;
    _probe?.note('player_quality_switch');
    try {
      await _completedSub?.cancel();
      _completedSub = null;
      _cancelCachedOpenErrorSub();
      _releaseProbe();
      if (_superResolutionSupported) {
        _srRuntime.cancelBackgroundCompile();
      }
      try {
        await player.dispose();
      } catch (_) {
        // 旧 Player 销毁失败不阻塞重建，继续尝试换新实例。
      }
      _player = null;
      _controller = null;
      if (mounted) {
        setState(() {});
      }
      try {
        _buildPlayer(expectPlaying: wasPlaying);
      } catch (_) {
        widget.environment.diagnosticSink?.record(
          'player_open_failure',
          <String, Object>{'failure': PlayerOpenFailure.exception},
        );
        if (mounted) {
          setState(() {
            _loading = false;
            _error = '播放器初始化失败';
            _errorPosition = _player?.state.position;
          });
        }
        return;
      }
      await _boot(
        stream: target,
        resumeFrom: resume,
        playWhenReady: wasPlaying,
        isQualitySwitch: true,
      );
    } finally {
      _switchingQuality = false;
    }
  }

  /// 统一恢复入口：按「备用地址 → 作废缓存重解析 → 停止」依次尝试。
  /// 每个会话内 backup / refresh 各最多一次，由 [_recovery] 保证。
  Future<void> _runRecovery({
    required PlaybackBundle bundle,
    required StreamInfo stream,
    bool cachedHead = false,
    required Duration resumeFrom,
    required bool playWhenReady,
  }) async {
    // 片头代理失败时先直连原网址，不消耗备用或重解析机会。
    if (cachedHead) {
      await _boot(
        androidAutoAdvance: true,
        directRetryBundle: bundle,
        stream: stream,
        resumeFrom: resumeFrom,
        playWhenReady: playWhenReady,
      );
      return;
    }
    final action = _recovery.next(stream);
    _probe?.note('player_recovery', <String, Object>{
      'action': action,
      'episode': _episode,
    });
    switch (action) {
      case PlaybackRecoveryAction.backup:
        await _boot(
          recoveryAction: action,
          directRetryBundle: bundle,
          stream: stream,
          resumeFrom: resumeFrom,
          playWhenReady: playWhenReady,
        );
      case PlaybackRecoveryAction.refresh:
        await _retryWithoutCache(
          stream: stream,
          resumeFrom: resumeFrom,
          playWhenReady: playWhenReady,
        );
      case PlaybackRecoveryAction.stop:
        // 耗尽时也使在途 open 失效，防止旧请求在错误页之后继续起播。
        _bootToken++;
        _cancelCachedOpenErrorSub();
        unawaited(_stopPlayback());
        if (mounted) {
          setState(() {
            _loading = false;
            _error = '播放失败，请重试';
            _errorPosition = _player?.state.position;
            _endAutoAdvanceTransition(revealControls: true);
          });
        }
    }
  }

  /// 复用的预取地址开流 / 启动失败：先作废该集在仓库里的解析缓存再重试。
  /// 只作废这一集——仓库缓存不淘汰，不作废的话 [._boot] 会拿回同一个
  /// 失效地址；整库作废则会丢掉其余分集已解析的结果。
  Future<void> _retryWithoutCache({
    StreamInfo? stream,
    Duration resumeFrom = Duration.zero,
    bool playWhenReady = true,
  }) {
    if (_resolvedEpisodeId.isNotEmpty) {
      ref.read(playbackRepositoryProvider).invalidate(_resolvedEpisodeId);
    }
    return _boot(
      recoveryAction: PlaybackRecoveryAction.refresh,
      stream: stream,
      resumeFrom: resumeFrom,
      playWhenReady: playWhenReady,
    );
  }

  /// 切档失败兜底：流 URL 带 expiresAt，过期是失败主因。
  /// 作废本集的解析缓存（下次 resolve 强制重新拉取），提示后用新地址重试一次；
  /// 重试再失败则落到通用错误态，不无限递归。
  Future<void> _handleSwitchFailure(
    StreamInfo? target,
    Duration resumeFrom,
  ) async {
    if (_resolvedEpisodeId.isNotEmpty) {
      ref.read(playbackRepositoryProvider).invalidate(_resolvedEpisodeId);
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('清晰度切换失败，请重新解析'),
            behavior: SnackBarBehavior.floating,
          ),
        );
    }
    if (_player == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '播放器初始化失败';
          _errorPosition = _player?.state.position;
        });
      }
      return;
    }
    await _boot(stream: target, resumeFrom: resumeFrom);
  }

  /// 流自然播完：定时选了「播完本集」就退出，否则按自动播放决定是否切下一集。
  void _onStreamCompleted() {
    final EpisodeEndAction action = episodeEndAction(
      autoPlay: _autoPlay,
      sleepTimerStopsAtEpisodeEnd: _sleepTimer.stopsAtEpisodeEnd,
    );
    if (action == EpisodeEndAction.advance && _superResolutionSupported) {
      // 用户手动继续播放后后台编译可能仍未结束：片尾切集前立即作废旧编译，
      // 避免旧结果在连播过渡/换季查询/滑动动画期间落到旧流或触发过期失败回调。
      _srRuntime.cancelBackgroundCompile();
    }
    switch (action) {
      case EpisodeEndAction.closeForSleepTimer:
        _closeForSleepTimer();
      case EpisodeEndAction.advance:
        if (_autoAdvanceExpected) {
          _beginAutoAdvance();
        } else if (!_hasNextEpisode) {
          unawaited(_advanceSeasonAtEnd());
        }
      case EpisodeEndAction.none:
        break;
    }
  }

  Future<void> _advanceSeasonAtEnd() async {
    if (_lookingForNextSeason) return;
    final int token = _bootToken;
    _lookingForNextSeason = true;
    try {
      final List<SeasonInfo> seasons = await _loadSeasons();
      if (!mounted || _route?.isActive != true || token != _bootToken ||
          !_autoPlay || _sleepTimer.stopsAtEpisodeEnd || _sleepTimerClosing ||
          _player?.state.completed != true) {
        return;
      }
      final current = seasons.where((s) => s.seriesId == _seriesId).firstOrNull;
      if (current == null) {
        // 单季剧、或 seriesId 与季列表对不上：没有可续播的下一季。
        debugPrint('[player] 季末续播跳过：当前季不在季列表里($_seriesId)');
        return;
      }
      final next = seasons.where((s) => s.index == current.index + 1).firstOrNull;
      if (next != null && next.episodeCount > 0 && next.seriesId.isNotEmpty) {
        _switchKeepsControlsHidden = !_controlsVisible || _controlsLocked;
        _switchSeason(next);
      }
    } catch (error) {
      // 续播失败只能放弃本次：片尾已经停住，用户仍可手动选集切季。
      debugPrint('[player] 季末续播失败: $error');
    } finally {
      _lookingForNextSeason = false;
    }
  }

  void _startAutoAdvanceTransition() {
    _autoAdvanceTransition = true;
    _cancelControlsHide();
    _pendingControlsReveal?.cancel();
    _pendingControlsReveal = null;
    // 解析挂住 / bytevc2 重试时不能一直“冻结帧 + 无控件 + 无加载圈”。
    _autoAdvanceTimeout?.cancel();
    _autoAdvanceTimeout = Timer(_autoAdvanceTimeoutLimit, () {
      if (!mounted || !_autoAdvanceTransition) {
        return;
      }
      debugPrint('[player] 连播过渡超时，恢复控制层');
      setState(() {
        _endAutoAdvanceTransition(revealControls: true);
      });
    });
  }

  /// 进入自动连播过渡：立即收起控制层且不做淡出。
  ///
  /// 若只靠上面 [_onPlayingChanged] 的压制，控制层本来已经收起时没问题；
  /// 但用户刚暂停/暂停中播完时它是可见的，这里要让它立刻消失，避免旧标题、
  /// 旧进度条与下一集集号在同一帧里闪一下。
  void _beginAutoAdvance() {
    // 片尾微抢跑已提前点火且门控仍在等待首帧流动：此时旧集已到片尾，
    // 立刻恢复新集音量并继续等门控放行，不重复触发交接。
    if (_preRollIgnited) {
      final Player? nextPlayer = _preloadPlayer;
      if (nextPlayer != null && _handoffGate?.isPending == true) {
        unawaited(
          fastSetVolume(nextPlayer, _playerGain).catchError((Object _) {}),
        );
        return;
      }
      _preRollIgnited = false;
    }
    if (_handoffCommitting) {
      return;
    }
    _startAutoAdvanceTransition();
    // 预加载播放器已经出好首帧：先点火等首帧真正流动再切上屏，零黑帧且零停顿。
    if (_preloadReady) {
      _freezeFrame?.dispose();
      _freezeFrame = null;
      _lastFrame?.dispose();
      _lastFrame = null;
      _hideControlsNow();
      _promotePreload(gateFirstMotion: true);
      return;
    }
    // 用片尾截到的最后一帧盖住重新 open 的黑帧；没有截图就维持原样。
    _freezeFrame?.dispose();
    _freezeFrame = _lastFrame;
    _lastFrame = null;
    _hideControlsNow();
    if (!_onEpisodeCompleted()) {
      _endAutoAdvanceTransition(revealControls: true);
      setState(() {});
    }
  }

  /// 结束连播过渡。[revealControls] 用于启动失败：错误页不能没有控制栏。
  void _endAutoAdvanceTransition({bool revealControls = false}) {
    if (!_autoAdvanceTransition) {
      return;
    }
    _autoAdvanceTransition = false;
    _autoAdvanceTimeout?.cancel();
    _autoAdvanceTimeout = null;
    _pendingControlsReveal?.cancel();
    _pendingControlsReveal = null;
    _cancelFreezeFrameRelease();
    if (revealControls) {
      _showControls(autoHide: false);
    }
    _freezeFrame?.dispose();
    _freezeFrame = null;
  }

  Future<void> _showSleepTimerSheet() async {
    final SleepTimerOption? picked = await _showPlayerSheet<SleepTimerOption>(
      builder: (BuildContext context) =>
          SleepTimerSheet(current: _sleepTimer.state.value),
    );
    if (picked == null || !mounted) {
      return;
    }
    _applySleepTimer(picked);
  }

  /// 应用定时选项并提示。重新选择即覆盖：倒计时与「播完本集」互斥。
  void _applySleepTimer(SleepTimerOption option) {
    if (option == SleepTimerOption.off) {
      _sleepTimer.cancel();
    } else if (option == SleepTimerOption.episodeEnd) {
      _sleepTimer.armUntilEpisodeEnd();
      _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
      _resetSilenceOnPreload();
      _cancelNextHead();
    } else {
      _sleepTimer.startCountdown(option.duration);
    }
    debugPrint('[player] 定时关闭：${option.label}');
    _showPlayerSnackBar(sleepTimerFeedback(option));
  }

  /// 播放页的短提示：底部悬浮条，会盖住底部控制行几秒（与页面内其它提示一致）。
  void _showPlayerSnackBar(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  /// 定时关闭到点：停播并退出播放页。
  ///
  /// 必须显式停掉播放器再退页：应用退到后台 / 息屏时 Flutter 不调度帧，
  /// 路由退场动画不会推进，[dispose] 要等下次回到前台才执行——只 pop 的话
  /// 声音会一直放到用户点亮屏幕。
  void _closeForSleepTimer() {
    if (_sleepTimerClosing || !mounted) {
      return;
    }
    _sleepTimerClosing = true;
    debugPrint('[player] 定时关闭到点：停止播放并退出');
    // 先解除定时：到点后不再处于任何模式，入口随之恢复成未开启的样子。
    _sleepTimer.cancel();
    // 作废还在路上的启动（例如刚触发的自动连播）：退场的 180ms 里本页仍
    // mounted，不作废的话它会把下一集开流。
    _bootToken++;
    _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
    _cancelNextHead();
    unawaited(_flushDeferredProgress());
    _persistProgress(force: true);
    unawaited(_stopPlayback());
    // 用户刚好自己按了返回（路由已在退场）时不再提示，也不再多 pop 一次。
    if (_popPlayerRoute()) {
      _showPlayerSnackBar('定时关闭，已停止播放');
    }
  }

  /// 停播并吞掉异常：[Player.stop] 是异步的，退页过程中播放器可能正被切档
  /// 重建销毁；失败也不阻塞退页，dispose 还会再停一次。
  Future<void> _stopPlayback() async {
    try {
      await _player?.stop();
    } catch (_) {}
  }

  /// 退出播放页，返回退页是否由本次调用发起。
  ///
  /// 上面还盖着弹层（选集 / 定时面板 / 弹幕设置）时一并关掉——否则 pop 只会
  /// 关掉最上层的弹层，播放器继续播。以 `true` 作为路由结果，让 [openPlayer]
  /// 的调用方知道这次退出来自定时关闭。
  bool _popPlayerRoute() {
    final ModalRoute<Object?>? route = _route;
    final NavigatorState? navigator = route?.navigator;
    // 路由已在退场（用户刚按了返回，180ms 动画里本页仍 mounted）或已被移除时
    // isActive 为 false，它也就不是「当前路由」：再往下走 popUntil 的谓词永远
    // 不成立，会一路 pop 到根路由，把整个导航栈清空。
    if (route == null ||
        !route.isActive ||
        navigator == null ||
        !navigator.mounted) {
      return false;
    }
    if (!route.isCurrent) {
      navigator.popUntil((Route<dynamic> above) => above == route);
    }
    if (!route.isCurrent) {
      return false;
    }
    navigator.pop(true);
    return true;
  }

  /// Android 自然播完时直接开下一集，iOS 竖屏保留上滑过渡。
  ///
  /// 返回是否真的启动了切集；没启动时调用方要把连播过渡收掉。
  bool _onEpisodeCompleted() {
    if (_autoAdvancing) {
      return false;
    }
    if (_episodeCount > 0 && _episode + 1 > _episodeCount) {
      return false;
    }
    if (_switchingQuality) {
      return false;
    }
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    if (isAndroid || !_isMobilePlatform || _isWideLayout) {
      if (isAndroid && (_swipeDirection != 0 || _swipeController.isAnimating)) {
        ++_swipeToken;
        _swipeController.stop();
        _swipeDy = 0;
        _swipeDirection = 0;
      }
      _playNext(androidAutoAdvance: isAndroid);
      return true;
    }
    _autoAdvancing = true;
    setState(() => _swipeDirection = 1);
    unawaited(
      _commitSwipe(1).whenComplete(() => _autoAdvancing = false),
    );
    return true;
  }

  /// 投屏期间本地播放器只是被暂停着：这些入口必须转给投屏会话，否则会出现
  /// 本地与电视同时出声，或下一集的预加载快路径（不经过 `_boot`）绕过停投屏。
  void _playNext({bool androidAutoAdvance = false}) {
    final CastController? cast = _cast;
    if (cast != null) {
      unawaited(cast.next());
      return;
    }
    if (_switchingQuality) {
      return;
    }
    final int next = _episode + 1;
    if (_episodeCount > 0 && next > _episodeCount) {
      return;
    }
    // 下一集已经预加载好：手动切集立即响应换槽起播，零黑帧。
    if (_preloadReady) {
      _promotePreload(gateFirstMotion: false);
      return;
    }
    _disposePreload(recycle: true);
    // 切集前把当前集的最终进度落盘（播完时 progress==duration，
    // 该集会自然移出「继续观看」但保留在历史里）。
    _persistProgress(force: true);
    setState(() {
      _switchKeepsControlsHidden = !_controlsVisible || _controlsLocked;
      _episode = next;
    });
    // 手动切下一集时片头已暖好就同样走快路径：复用已出画的 Surface、
    // 开流直接读回环缓存，不再白等 350ms 后冷开流（issue #149）。
    final bool warmedHeadReady =
        defaultTargetPlatform == TargetPlatform.android &&
        _nextHead?.playableUri != null;
    _boot(androidAutoAdvance: androidAutoAdvance || warmedHeadReady);
  }

  void _playPrevious() {
    final CastController? cast = _cast;
    if (cast != null) {
      unawaited(cast.previous());
      return;
    }
    if (_switchingQuality) {
      return;
    }
    final int previous = _episode - 1;
    if (previous < 1) {
      return;
    }
    _disposePreload(recycle: true);
    _persistProgress(force: true);
    setState(() {
      _switchKeepsControlsHidden = !_controlsVisible || _controlsLocked;
      _episode = previous;
    });
    _boot();
  }

  /// 是否走 Windows 窗口全屏形态：用 defaultTargetPlatform 而非
  /// Platform.isWindows，widget 测试才能以 debugDefaultTargetPlatformOverride
  /// 模拟 Windows；真实 Windows 桌面上二者一致。
  bool get _isWindowsPlatform => defaultTargetPlatform == TargetPlatform.windows;

  /// 超分辨率当前只放开 Windows；与 [_isWindowsPlatform] 分开，避免影响
  /// Windows 专属的其它播放行为。
  bool get _superResolutionSupported => superResolutionSupported;

  Future<void> _configureWindowsAudio(Player player) async {
    final PlatformPlayer? platform = player.platform;
    if (_isWindowsPlatform && platform is NativePlayer) {
      // Windows 的 libmpv 默认在高倍速下静音，放宽变速滤镜的上限。
      await platform.setProperty('af', 'scaletempo2:max-speed=8');
    }
  }

  /// 是否走窗口全屏（无标题栏）而不是「强制横屏 + 沉浸式系统栏」。
  ///
  /// Windows、macOS 和 Linux 通过 window_manager 控制窗口。
  /// 小窗（[_toggleMiniPlayer]）在 Windows 与 macOS 都有原生实现，见
  /// `apexduanju/mini_player` 通道。
  bool get _isWindowFullscreenPlatform =>
      _isWindowsPlatform ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  /// 是否需要退页时复位窗口置顶（macOS 的原生标题栏图钉）。
  /// Windows 的置顶是原生图钉（caption_pin.cpp，由系统标题栏管理），原生端
  /// 自己负责，这里不掺和。用 defaultTargetPlatform 以便测试覆盖。
  bool get _isMacOSPlatform => defaultTargetPlatform == TargetPlatform.macOS;

  /// 小窗有原生实现的平台：Windows 的二级 Win32 窗口、macOS 的 NSWindow
  /// 搬移（macos/Runner/MiniPlayerWindow.swift）。通道未注册的平台上
  /// invoke 会 MissingPluginException，入口必须先按平台收住。
  bool get _miniPlayerSupported => _isWindowsPlatform || _isMacOSPlatform;

  /// 「旋转画面」放出的平台：Windows 与 macOS。同一套纯 Dart 实现理论
  /// 上 Linux 也走得通，但全屏/窗口链路未在那边验收过，先不放出入口。
  bool get _screenRotationSupported => _isWindowsPlatform || _isMacOSPlatform;

  /// 老板键只在桌面窗口体系成立（issue #159）：移动端没有窗口可藏，
  /// 系统 Home 键本身就是「隐藏」，再叠一层只会多一次无意义暂停。
  bool get _bossKeySupported => _isDesktopPlatform;

  /// 进入播放页时挂全局热键回调并向原生注册 Ctrl+Alt+B。
  ///
  /// 仅 Windows / macOS 有原生实现；注册失败（组合键被别的应用占用、
  /// 通道未注册）只落日志，应用内快捷键仍可用（Linux 即走这条）。
  void _initBossKey() {
    if (!_bossKeySupported || !bossKeyEnabledNotifier.value) return;
    _bossKeyChannel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'bossKeyPressed') {
        await _toggleBossKey();
      }
    });
    unawaited(_registerBossKey());
  }

  Future<void> _registerBossKey() async {
    try {
      _bossNative =
          await _bossKeyChannel.invokeMethod<bool>(
            'register',
            bossKeyComboNotifier.value.channelArguments,
          ) ??
          false;
      if (!_bossNative && (_isWindowsPlatform || _isMacOSPlatform)) {
        // 注册没成（组合被占用/原生解析失败）：回退路径用最小化而非隐藏，
        // 任务栏始终留图标，压下去也能点回来，不会藏死。
        debugPrint('boss key global hotkey unavailable, fallback minimize');
      }
    } catch (error) {
      _bossNative = false;
      debugPrint('boss key register error: $error');
    }
  }

  /// 退页时注销热键；若正处于老板隐藏态必须先把窗口放回来，
  /// 否则窗口从任务栏/程序坞消失且没人能再按出它（原生热键已注销）。
  void _releaseBossKey() {
    if (!_bossKeySupported) return;
    _bossKeyChannel.setMethodCallHandler(null);
    if (_bossHidden) {
      _bossHidden = false;
      unawaited(_setBossWindowVisible(true));
    }
    unawaited(
      _bossKeyChannel.invokeMethod<void>('unregister').catchError(
        (Object error) => debugPrint('boss key unregister error: $error'),
      ),
    );
  }

  /// 老板键开关（issue #159）：未隐藏 → 按「隐藏时自动暂停」偏好停播 →
  /// 藏窗口；已隐藏 → 放回窗口 → 只续播被自己暂停的那次。
  /// 小窗模式下原生藏的是小窗本身，恢复后仍是小窗，如此循环。
  Future<void> _toggleBossKey() async {
    if (_bossBusy || !mounted) return;
    _bossBusy = true;
    try {
      if (_bossHidden) {
        await _setBossWindowVisible(true);
        _bossHidden = false;
        if (_bossPausedByMe) {
          _bossPausedByMe = false;
          final CastController? cast = _cast;
          if (cast != null) {
            unawaited(
              cast.resume().catchError(
                (Object error) => debugPrint('boss key cast resume error: $error'),
              ),
            );
          } else {
            final Player? player = _player;
            if (player != null) {
              if (_superResolutionSupported) {
                unawaited(
                  _srRuntime.continuePlaybackDuringBackgroundCompile(player),
                );
              } else {
                unawaited(player.play());
              }
            }
          }
        } else if (_superResolutionSupported) {
          final CastController? cast = _cast;
          final Player? player = _player;
          if (cast == null && player != null) {
            unawaited(_srRuntime.resumeAfterBackgroundCompileCancel(player));
          }
        }
        return;
      }
      final CastController? cast = _cast;
      final Player? player = _player;
      final bool pausedForCompile =
          _superResolutionSupported &&
          player != null &&
          _srRuntime.isPausedForBackgroundCompile(player);
      final bool wasPlaying =
          (player?.state.playing ?? false) || pausedForCompile;
      // 老板键优先级高于后台编译：先同步取消编译并释放自动暂停所有权，
      // 不等待旧 isolate，避免隐藏/投屏期间编译完成自动起播。
      if (_superResolutionSupported) {
        _srRuntime.cancelBackgroundCompile();
      }
      if (bossAutoStopNotifier.value) {
        _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
        _resetSilenceOnPreload();
        _resetSilenceOnMain(
          _silenceResetPlayer ?? _mainSilencePendingReloadPlayer,
        );
        if (cast != null) {
          _bossPausedByMe = true;
          unawaited(
            cast.pause().catchError(
              (Object error) => debugPrint('boss key cast pause error: $error'),
            ),
          );
        } else {
          _bossPausedByMe = wasPlaying;
          if (wasPlaying && player != null && player.state.playing) {
            unawaited(player.pause());
          }
        }
      } else {
        _bossPausedByMe = false;
        // 老板键只隐藏不暂停：若刚才只是被后台编译自动暂停，取消编译后
        // 恢复播放，保持“隐藏不改变播放状态”的语义。
        if (_superResolutionSupported && player != null) {
          await _srRuntime.resumeAfterBackgroundCompileCancel(
            player,
            reapply: false,
            keepCanceled: true,
          );
        }
        if (pausedForCompile) {
          unawaited(player.play());
        }
      }
      await _setBossWindowVisible(false);
      _bossHidden = true;
    } catch (error) {
      debugPrint('boss key toggle error: $error');
    } finally {
      _bossBusy = false;
    }
  }

  /// 隐藏/恢复当前可见窗口：原生热键注册成功时走原生通道（它知道小窗
  /// 在哪，主窗口通道藏不住小窗）；否则回退 window_manager（主窗口，
  /// 无小窗的平台够用）。失败只落日志，不阻断暂停/续播。
  Future<void> _setBossWindowVisible(bool visible) async {
    try {
      if (_bossNative) {
        await _bossKeyChannel.invokeMethod<void>(
          visible ? 'show' : 'hide',
        );
        return;
      }
      if (visible) {
        await windowManager.restore();
        await windowManager.show();
        await windowManager.focus();
      } else {
        // 回退路径没有全局热键，隐藏后无人能再按回来：用最小化代替，
        // 任务栏留图标随时点回（Linux 始终走这条）。
        await windowManager.minimize();
      }
    } catch (error) {
      debugPrint('boss key window ${visible ? 'show' : 'hide'} error: $error');
    }
  }

  /// 退页兜底：让原生把 macOS 标题栏图钉复位，避免退出播放页后窗口永久悬浮。
  /// dispose 里 fire-and-forget，吞异常只打日志；非 macOS 平台没有该通道实现，
  /// 调用会被 MissingPluginException 接住，直接不发。
  void _resetWindowPin() {
    if (!_isMacOSPlatform) return;
    unawaited(
      _windowPinChannel.invokeMethod<void>('unpin').catchError(
        (Object error) => debugPrint('window pin unpin error: $error'),
      ),
    );
  }

  /// 监听原生小窗事件：Windows 进小窗或结束原生拖动/缩放时若光标已不在
  /// 小窗客户区内，主动回传 pointerExited，补齐 WM_MOUSELEAVE 不会触发的场景。
  void _initMiniPlayerChannel() {
    if (!_miniPlayerSupported) return;
    _miniPlayerChannel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'pointerExited') {
        _handleMiniPointerExit();
      }
    });
  }

  void _startMiniPlayerDrag() {
    // 原生 SC_MOVE / performDrag 会吞掉鼠标抬起，先清掉按下记录，
    // 避免 _activePointers 残留导致小窗控制层无法自动隐藏。
    _activePointers.clear();
    unawaited(
      _miniPlayerChannel.invokeMethod<void>('drag').catchError(
        (Object error) => debugPrint('mini player drag error: $error'),
      ),
    );
  }

  /// 把视频宽高比同步给桌面小窗，让原生按画面比例钳制窗口、消除黑边。
  /// Windows 与 macOS 原生均实现了 `setAspectRatio`。
  Future<void> _syncMiniPlayerAspectRatio(double aspect) async {
    if (!_miniPlayerSupported || !(aspect > 0) || !aspect.isFinite) return;
    try {
      await _miniPlayerChannel.invokeMethod<void>('setAspectRatio', aspect);
    } catch (error) {
      debugPrint('mini player aspect ratio error: $error');
    }
  }

  Future<void> _toggleMiniPlayer() async {
    if (_windowBusy) return;
    _windowBusy = true;
    final bool entering = !_miniPlayer;
    try {
      // 小窗只展示当前一路视频，预加载的下一集与待机槽一并释放。
      if (entering) {
        _disposePreloadPool();
        // 旋转生效时先进小窗，主窗口视图会被搬走，方向先还原。
        _resetScreenRotationIfAny();
        // 先同步视频比例，让 enter 建窗时即按画面比例定位，避免瞬时黑边。
        if (_videoWidth > 0 && _videoHeight > 0) {
          await _syncMiniPlayerAspectRatio(_videoWidth / _videoHeight);
        }
      }
      // macOS 从全屏进小窗：原生 enter 里先退全屏、等过渡结束再搬视图，
      // 这里先记住来源态，退小窗后补回全屏（见 [_miniWasFullscreen]）。
      if (entering && _isMacOSPlatform) {
        _miniWasFullscreen = _isFullscreen;
      }
      // 先收起完整控制栏，避免缩窗时短暂溢出；恢复时等窗口放大再显示。
      if (entering) {
        setState(() {
          _miniPlayer = true;
          _miniPointerOutside = false;
        });
        // 同步宽高比等待期间若有 position 推送重启了预加载，置态后兜底清理。
        _disposePreloadPool();
      }
      await _miniPlayerChannel.invokeMethod<void>(
        entering ? 'enter' : 'exit',
        entering ? _videoHeight > _videoWidth : null,
      );
      if (!entering && mounted) {
        setState(() {
          _miniPlayer = false;
          _miniPointerOutside = false;
          _miniSeekPreview = null;
        });
        // 退回主窗口后若当前暂停，恢复主窗口的暂停常显语义。
        if (!_playing && !_controlsLocked) {
          _showControls(autoHide: false);
        }
        // 补回全屏：Windows 的主窗口全程保持全屏无需此步；macOS 的原生
        // 全屏在进小窗时退掉了，这里走与 F 键进全屏完全相同的链路。失败
        // 只落回窗口态（[_applyWindowsFullscreen] 内部会把标题栏恢复好），
        // [_isFullscreen] 跟着归位，不显示假全屏态。
        if (_miniWasFullscreen && _isMacOSPlatform) {
          _miniWasFullscreen = false;
          try {
            await _applyWindowsFullscreen(true);
          } catch (error) {
            debugPrint('mini player fullscreen restore error: $error');
            if (mounted) setState(() => _isFullscreen = false);
          }
        }
      }
    } catch (error) {
      _miniWasFullscreen = false;
      if (entering && mounted) {
        setState(() {
          _miniPlayer = false;
          _miniPointerOutside = false;
        });
      }
      debugPrint('mini player error: $error');
    } finally {
      _windowBusy = false;
    }
  }

  /// Windows 全屏形态切换：先藏系统标题栏再进窗口全屏；退出时先出全屏
  /// 再恢复标题栏（finally 保证必恢复，避免残留在无标题栏的中间态）。
  Future<void> _applyWindowsFullscreen(bool fullscreen) async {
    if (fullscreen) {
      await windowManager.setTitleBarStyle(
        TitleBarStyle.hidden,
        windowButtonVisibility: false,
      );
      try {
        await windowManager.setFullScreen(true);
      } catch (_) {
        // 进全屏失败必须把标题栏放回来，否则窗口无标题栏又不是全屏。
        await windowManager.setTitleBarStyle(TitleBarStyle.normal);
        rethrow;
      }
      return;
    }
    try {
      await windowManager.setFullScreen(false);
    } finally {
      await windowManager.setTitleBarStyle(TitleBarStyle.normal);
      // 兜底：全屏链路里 window_manager 会把窗口标成不可 resize，
      // 某些失败路径会残留，表现为标题栏拖不动、边框拉不动。
      await windowManager.setResizable(true);
      // macOS 的置顶由原生 WindowPinManager 管理，退出全屏后由它自己监听
      // didExitFullScreenNotification 补回 floating level，Dart 不掺和。
    }
  }

  /// 把主窗口恢复到「可拖动 / 可缩放 / 系统标题栏」状态。
  ///
  /// 只在 Windows 播放页使用；全屏失败、dispose 中途等路径都可能留下
  /// 无标题栏或不可 resize 的中间态。
  Future<void> _ensureWindowInteractive() async {
    if (!_isWindowFullscreenPlatform) {
      return;
    }
    try {
      await windowManager.setResizable(true);
      await windowManager.setTitleBarStyle(TitleBarStyle.normal);
    } catch (error) {
      debugPrint('windowManager restore interactive error: $error');
    }
  }

  /// dispose 路径的恢复：吞异常只打日志，不阻塞销毁。
  Future<void> _restoreWindowsWindow() async {
    try {
      await _applyWindowsFullscreen(false);
    } catch (error) {
      debugPrint('windowManager restore error: $error');
    }
    await _ensureWindowInteractive();
  }

  /// Android 全屏保留系统时间和电量，切回前台时也要恢复同一组系统栏。
  Future<void> _applyFullscreenSystemUi() {
    if (_isAndroidPlatform) {
      return SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: <SystemUiOverlay>[SystemUiOverlay.top],
      );
    }
    return SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  /// 全屏切换：桌面（Windows）用无标题栏的窗口全屏（不转方向、
  /// 不动系统栏）；移动端用系统横屏，Android 保留顶部状态栏。
  Future<void> _toggleFullscreen() async {
    if (_miniPlayer || _windowBusy) return;
    final bool fullscreen = !_isFullscreen;
    setState(() => _isFullscreen = fullscreen);
    if (_isWindowFullscreenPlatform) {
      _windowBusy = true;
      try {
        await _applyWindowsFullscreen(fullscreen);
      } catch (error) {
        debugPrint('windowManager fullscreen error: $error');
        // 切换失败把 UI 状态回滚，不显示假全屏态。
        if (mounted && _isFullscreen == fullscreen) {
          setState(() => _isFullscreen = !fullscreen);
        }
        return;
      } finally {
        _windowBusy = false;
      }
      if (!mounted) return;
      // 桌面进入/退出全屏都重新展示控制栏并重置计时：播放中按空闲超时
      // 隐藏，暂停时常显。
      _showControls();
      return;
    }
    if (fullscreen) {
      orientationPolicy.request(_landscapeOrientations);
      unawaited(_applyFullscreenSystemUi());
      // 进入全屏即开始计时，播放中 2 秒后收起控制层。
      _scheduleControlsHide();
    } else {
      // 退出全屏回到竖屏：取消计时并保证控制层可见。
      _showControls(autoHide: false);
      orientationPolicy.request(<DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      // 等方向恢复后再预取，避免仍处于横屏时被 gate 掉。
      Future<void>.delayed(const Duration(milliseconds: 400), () {
        if (mounted) {
          unawaited(_prefetchNext());
        }
      });
    }
  }

  /// 桌面「旋转画面」状态机：0 → 顺时针 90° → 逆时针 90° → 还原，循环。
  ///
  /// 首次旋转先自动进全屏（旋转的意义就是铺满物理竖放的那块屏幕）；
  /// 窗口全屏链路失败（如测试环境没有 window_manager 通道）只落日志，
  /// [_toggleFullscreen] 内部会回滚 UI 态，不阻断旋转本身。还原不强制
  /// 退全屏，全屏交给独立的开关管。
  Future<void> _cycleScreenRotation() async {
    if (_miniPlayer || _windowBusy) return;
    if (screenRotationTurns.value % 4 == 0 && !_isFullscreen) {
      await _toggleFullscreen();
    }
    const List<int> cycle = <int>[0, 1, 3];
    final int current = screenRotationTurns.value % 4;
    screenRotationTurns.value = cycle[(cycle.indexOf(current) + 1) % 3];
  }

  /// 旋转生效时进小窗前先还原方向：小窗把主窗口视图搬进独立悬浮窗，
  /// 旋转着进去窗口形态不可预期。
  void _resetScreenRotationIfAny() {
    if (screenRotationTurns.value % 4 != 0) {
      screenRotationTurns.value = 0;
    }
  }

  void _syncDesktopAudioFromGlobal() {
    if (!mounted || _disposing) {
      return;
    }
    final DesktopAudioState next = desktopAudioNotifier.value;
    if (next.volume == _volume && next.muted == _muted) {
      return;
    }
    setState(() {
      _volume = next.volume;
      _muted = next.muted;
    });
    _player?.setVolume(_playerGain);
    if (_handoffCommitting && _preloadPlayer != null) {
      unawaited(
        fastSetVolume(_preloadPlayer!, _playerGain).catchError((Object _) {}),
      );
    }
  }

  /// 播放器自身的音量（0..100）。音量归系统管时它只负责静音。
  double get _playerGain {
    if (_muted) {
      return 0;
    }
    return _systemVolume ? 100 : _volume * 100;
  }

  /// 音量归系统管时，把 [_volume] 对齐到当前系统音量：实体音量键、控制
  /// 中心随时会改它，展示或起拖之前都要重读。其他平台什么也不做。
  Future<void> _syncSystemVolume() async {
    if (!SystemVolumeService.supported) {
      return;
    }
    final double? value = await SystemVolumeService.get();
    if (!mounted || value == null) {
      return;
    }
    setState(() {
      _systemVolume = true;
      _volume = value;
    });
    if (value > 0.01) {
      _lastAudibleSystemVolume = value;
    }
  }

  void _toggleMute() {
    // 桌面走全局音量记忆；iOS（_systemVolume）与移动端走下方各自分支，
    // 三类平台互斥。
    if (_isDesktopPlatform) {
      _draggingVolumeSlider = false;
      unawaited(toggleDesktopMute());
      return;
    }
    final bool nextMuted = !_muted;
    setState(() => _muted = nextMuted);
    _player?.setVolume(_playerGain);
    if (_handoffCommitting && _preloadPlayer != null) {
      unawaited(
        fastSetVolume(_preloadPlayer!, _playerGain).catchError((Object _) {}),
      );
    }
    if (!nextMuted && _systemVolume) {
      unawaited(_restoreSilentSystemVolume());
    }
  }

  /// 音量归系统管时，静音只关播放器、不动系统音量；可系统音量本身也可能
  /// 是 0（滑杆拖到底、实体键按到底），这时只恢复播放器照样没声。取消
  /// 静音后把它抬回上一次听得见的值，没有就取一半。
  Future<void> _restoreSilentSystemVolume() async {
    // 实体键可能刚改过，以当前的系统音量为准。
    await _syncSystemVolume();
    if (!mounted || _muted || _volume > 0.01) {
      return;
    }
    final double restored = _lastAudibleSystemVolume ?? _unmuteFallbackVolume;
    setState(() => _volume = restored);
    await SystemVolumeService.set(restored);
  }

  void _setVolume(double value, {bool rememberNonZero = true}) {
    final double clamped = value.clamp(0.0, 1.0).toDouble();
    final bool nextMuted = clamped <= kDesktopVolumeMuteThreshold;
    setState(() {
      _volume = clamped;
      _muted = nextMuted;
    });
    if (_systemVolume) {
      unawaited(SystemVolumeService.set(clamped));
    }
    _player?.setVolume(_playerGain);
    if (_handoffCommitting && _preloadPlayer != null) {
      unawaited(
        fastSetVolume(_preloadPlayer!, _playerGain).catchError((Object _) {}),
      );
    }
    if (_isDesktopPlatform) {
      unawaited(
        saveDesktopAudioState(
          volume: _volume,
          muted: _muted,
          rememberNonZero: rememberNonZero,
        ),
      );
    }
  }

  void _onVolumeSlideStart(double _) {
    _draggingVolumeSlider = true;
  }

  void _onVolumeSlideChanged(double value) {
    _setVolume(value, rememberNonZero: !_draggingVolumeSlider);
  }

  void _onVolumeSlideEnd(double value) {
    _draggingVolumeSlider = false;
    final double clamped = value.clamp(0.0, 1.0).toDouble();
    if (_isDesktopPlatform && clamped > kDesktopVolumeMuteThreshold) {
      unawaited(
        saveDesktopAudioState(
          volume: clamped,
          muted: false,
          lastNonZeroVolume: clamped,
        ),
      );
    }
  }

  /// 播放页底部弹层统一容器（选集 / 清晰度 / 倍速共用同款样式）。
  Future<T?> _showPlayerSheet<T>({required WidgetBuilder builder}) {
    // 手机横屏时屏幕又宽又矮，弹层限宽居中，选项才不会被拉成大方块。
    // 判据与 [_isMobilePlatform] 一致用 shortestSide：主流手机横屏宽度
    // 普遍超过 720（844/851/932），按宽度判会把它们全漏掉。
    final Size size = MediaQuery.sizeOf(context);
    final bool phoneLandscape =
        size.width > size.height && size.shortestSide < 600;
    return showModalBottomSheet<T>(
      context: context,
      backgroundColor: AppTokens.immersiveSurface,
      isScrollControlled: true,
      constraints: phoneLandscape
          ? const BoxConstraints(maxWidth: _phoneSheetMaxWidth)
          : null,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      // 立放时弹层落在下半屏（默认会选折痕以上，盖住画面）。
      anchorPoint: _stageLayout.tabletop
          ? const Offset(0, double.maxFinite)
          : null,
      builder: builder,
    );
  }

  /// 手机横屏时底部弹层的最大宽度。
  static const double _phoneSheetMaxWidth = 460;

  /// 移动端播放设置：右栏「设置」和长按中间共用同一入口。
  Future<void> _showPlayerActions() async {
    if (_systemVolume) {
      // 滑杆要从当前系统音量起步。
      await _syncSystemVolume();
      if (!mounted) {
        return;
      }
    }
    final (String label, bool done) = _downloadStateOf(_currentEpisodeId);
    showPlayerActionsSheet(
      context,
      autoPlay: _autoPlay,
      onAutoPlayChanged: _setAutoPlay,
      volume: _muted ? 0 : _volume,
      muted: _muted,
      onVolumeChanged: _setVolume,
      qualityLabel: _currentStream?.definition ?? '',
      onQuality: _showQualitySheet,
      onDanmakuSettings: () => showDanmakuSettings(context),
      downloadLabel: label.isEmpty ? '下载本集' : label,
      downloadDone: done,
      onDownload: done || _externalSource ? null : () => _downloadCurrentEpisode(),
      // 「竖屏控制栏」只在手机竖屏生效（issue #161），横屏打开弹层不展示。
      // Duo 的姿态说变就变，两项在哪个姿态都列出，免得要先转屏才找得到。
      showPortraitControls: _isMobilePlatform && (!_isWideLayout || _isDuo),
      showPictureInPicture: _isAndroidPlatform,
      onPictureInPicture: _enterPictureInPicture,
      // 「横屏上下滑动」与竖屏控制栏互补：只在手机横屏展示（issue #175）。
      showLandscapeGesture: _isMobilePlatform && (_isWideLayout || _isDuo),
    );
  }

  /// 让 Android 系统把当前播放页收为画中画窗口，播放内核留在原 Activity。
  Future<void> _enterPictureInPicture() async {
    try {
      final bool entered =
          await _pictureInPictureChannel.invokeMethod<bool>(
            'enter',
            <String, double>{
              'width': _videoWidth > 0 ? _videoWidth.toDouble() : 16.0,
              'height': _videoHeight > 0 ? _videoHeight.toDouble() : 9.0,
            },
          ) ??
          false;
      if (!entered && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('此设备暂不支持系统画中画')),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('无法打开系统画中画：${error.message ?? error.code}')),
        );
      }
    }
  }

  /// 当前集的 episodeId（boot 时由服务端回填；本地兜底时是本地集 id）。
  String get _currentEpisodeId => _resolvedEpisodeId;

  // 扩展源的媒体请求头只交给播放器，下载和投屏入口使用同一限制。
  bool get _externalSource => SourceId.isExternal(_seriesId);

  /// 桌面顶栏下载按钮的状态（每次 build 读一次，避免重复扫描）。
  bool get _downloadDoneNow => _downloadStateOf(_currentEpisodeId).$2;
  String get _downloadLabelNow => _downloadStateOf(_currentEpisodeId).$1;

  /// 当前集的下载状态文案；已下载或已在队列中返回 (label, true)。
  (String, bool) _downloadStateOf(String episodeId) {
    if (_externalSource) return ('该片源暂不支持', false);
    if (episodeId.isEmpty) {
      // 本集还没解析出来（切集瞬间）：按可下载展示，点击会被
      // _downloadCurrentEpisode 拦下；不能标成「已下载」误导用户。
      return ('', false);
    }
    final DownloadSnapshot? snapshot =
        ref.read(downloadStoreProvider).value;
    if (snapshot != null && snapshot.hasEpisode(_seriesId, episodeId)) {
      return ('已下载', true);
    }
    final DownloadManager manager = ref.read(downloadManagerProvider);
    if (manager.isQueuedOrRunning(episodeId)) {
      final double progress = manager.progressOf(episodeId).value;
      return progress > 0
          ? ('下载中 ${(progress * 100).toStringAsFixed(0)}%', true)
          : ('排队下载中', true);
    }
    return ('', false);
  }

  /// 下载当前集（播放设置弹层 / 桌面顶栏入口）。
  void _downloadCurrentEpisode() {
    final String episodeId = _currentEpisodeId;
    if (episodeId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这一集还没准备好，稍后再试')),
      );
      return;
    }
    ref
        .read(downloadManagerProvider)
        .enqueue(
          _activeDrama,
          EpisodeInfo(
            id: episodeId,
            seriesId: _seriesId,
            number: _episode,
            title: '',
            playable: true,
          ),
        );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('已加入下载：第$_episode 集，可在「我的下载」查看进度')),
      );
  }

  Future<void> _showEpisodes() async {
    // 分栏布局里选集常驻在旁边的信息面板里，按钮改为展开 / 收起它。
    if (_stageLayout.canSplit) {
      setState(() => _episodePanelOpen = !_episodePanelOpen);
      return;
    }
    // 幂等：面板已在「准备中 / 打开中」就直接忽略，避免连点叠出多层弹窗。
    if (_episodesSheetOpen) {
      return;
    }
    _episodesSheetOpen = true;
    try {
      // 季列表可能还没缓存（刚从首页进播放页）：只把 future 交给面板，
      // 面板先开出来、季行等结果到了再补，不让点击表现为「没反应」。
      final Future<List<SeasonInfo>> seasonsFuture = _loadSeasons();
      final _EpisodePick? picked = await _showPlayerSheet<_EpisodePick>(
        builder: (BuildContext context) => _EpisodeSheet(
          episodes: _episodes,
          current: _episode,
          seasonsFuture: seasonsFuture,
          currentSeriesId: _seriesId,
          // 点其他季时按需拉该季分集，面板内先切列表、等用户选集。
          loadEpisodes: (String seriesId) =>
              ref.read(playbackRepositoryProvider).episodes(seriesId),
        ),
      );
      if (picked != null) {
        await _applyEpisodePick(picked, seasonsFuture);
      }
    } finally {
      _episodesSheetOpen = false;
    }
  }

  /// 选集生效：弹层与常驻面板共用。
  Future<void> _applyEpisodePick(
    _EpisodePick picked,
    Future<List<SeasonInfo>> seasonsFuture,
  ) async {
    if (!mounted) {
      return;
    }
    if (picked.seriesId != _seriesId) {
      // 换季 + 换集一起生效：找到对应季信息后整条重开。
      // 面板能点到其他季，说明季列表早就回来了，这里不会真的等。
      final List<SeasonInfo> seasons = await seasonsFuture;
      if (!mounted) {
        return;
      }
      for (final SeasonInfo season in seasons) {
        if (season.seriesId == picked.seriesId) {
          _switchSeason(season, episode: picked.number);
          break;
        }
      }
      return;
    }
    if (picked.number != _episode) {
      if (_switchingQuality) {
        return;
      }
      _persistProgress(force: true);
      _disposePreload(recycle: true);
      setState(() => _episode = picked.number);
      _boot();
    }
  }

  /// Duo 内屏横向的常驻信息面板：剧集信息在上、选集在下，一起滚动。
  ///
  /// 面板只在这一个姿态出现，里面没有独占的功能：选集在其它姿态走弹层，
  /// 剧集信息在详情页。
  ///
  /// 面板一直铺到窗口外沿、盖住竖栏那一条，所以它自己让开竖栏顶部归
  /// 系统的那个角，并在末尾垫出底部的高度（见 [duoStripCorner]）。
  Widget _buildEpisodePanel(PlayerStageLayout layout) {
    final DuoPose? pose = DuoPose.of(context);
    final double bottomInset = MediaQuery.paddingOf(context).bottom;
    final ({double top, double bottom}) corner = pose == null
        ? (top: 0, bottom: bottomInset)
        : duoStripCorner(
            layout.window,
            pose,
            DuoMediaQuery.regionsOf(context),
            bottomInset: bottomInset,
          );
    return _EpisodeSheet(
      episodes: _episodes,
      current: _episode,
      seasonsFuture: _panelSeasons,
      currentSeriesId: _seriesId,
      loadEpisodes: (String seriesId) =>
          ref.read(playbackRepositoryProvider).episodes(seriesId),
      onPicked: (_EpisodePick picked) =>
          unawaited(_applyEpisodePick(picked, _panelSeasons)),
      bottomInset: corner.bottom,
      header: PlayerInfoHeader(
        drama: _activeDrama,
        episodeCount: _episodeCount,
        synopsisExpanded: _synopsisExpanded,
        onToggleSynopsis: () =>
            setState(() => _synopsisExpanded = !_synopsisExpanded),
        onCollapse: () => setState(() => _episodePanelOpen = false),
        panelOnLeft: layout.stripOnLeft,
        cornerWidth: pose?.stripWidth ?? 0,
        cornerHeight: corner.top,
      ),
    );
  }

  /// 页面主体的外框：iOS 恒定包 [PlayerStage]，折叠前后树形不变。
  Widget _wrapStage(
    PlayerStageLayout layout,
    Widget child, {
    required Widget? strip,
  }) => _isIosPlatform
      ? PlayerStage(
          layout: layout,
          panel: layout.split ? _buildEpisodePanel(layout) : null,
          strip: strip,
          child: child,
        )
      : child;

  /// Duo 竖栏姿态下的操作栏：控件归竖栏（HIG），贴竖栏底部排。
  ///
  /// 贴底而不是居中：状态区在竖栏顶部，别的应用开着实时活动时会从 170pt
  /// 长到 250pt，这个变化不一定传得到这边；贴底就与它的高度无关，也合
  /// HIG 把底栏条目放在竖栏下段的顺序。
  ///
  /// 它在画面手势层之外，按住时要自己停掉自动隐藏计时。
  ///
  /// 只在 [_railInStrip] 时用；全屏、开着信息面板时操作栏压在画面上
  /// （[_buildActionRail]）。
  Widget _buildStripRail(DuoPose pose, {required bool compact}) {
    void release(PointerEvent event) {
      _activePointers.remove(event.pointer);
      _scheduleControlsHide();
    }

    return DuoStrip(
      pose: pose,
      alignment: Alignment.bottomCenter,
      child: Listener(
        onPointerDown: (PointerDownEvent event) {
          _activePointers.add(event.pointer);
          _scheduleControlsHide();
        },
        onPointerUp: release,
        onPointerCancel: release,
        child: PlayerStripRail(
          items: _railItems(compact: compact),
          reserve: DuoStrip.growthOf(context, pose),
        ),
      ),
    );
  }

  /// 画面层的外包：立放时只占折痕以上，竖栏姿态让开竖栏（见
  /// [_pictureInsets]）。iOS 恒定包这一层，姿态怎么变树形都不变；其它
  /// 平台直通——Android 的 PlatformView 多包一层会黑屏。
  Widget _videoSlot(PlayerStageLayout layout, Widget child) => _isIosPlatform
      ? Padding(padding: _pictureInsets(layout), child: child)
      : child;

  /// 控制层的骨架：顶栏在上、底部控制列在下、锁角标浮在左上。
  ///
  /// 其它平台是原来的三层叠放，互不相干。iOS 改成上下排：
  /// - [rail]（立放时的横排操作栏）接在顶栏正下方，位置跟着顶栏的实际
  ///   高度走，系统字号放大也压不到；
  /// - 底部控制列只占剩下的高度，放不下时先露出上面的进度与按钮、其余可
  ///   滚动，不再溢出。放得下时滚动区不认拖动，竖滑切集不受影响；
  /// - [side]（Duo 横向压在画面上的竖排操作栏）靠右，中心尽量落在距骨架
  ///   底边 [sideCenter] 处（画面窗格的正中），摆不下就夹在顶栏与底部
  ///   控制列之间，见 [PlayerRailBand]。
  /// iOS 恒定用这一种骨架，折叠前后顶栏与进度条都不重建。
  Widget _controlsFrame({
    required Widget top,
    required Widget? rail,
    required Widget? lock,
    required Widget bottom,
    Widget? side,
    double sideCenter = 0,
  }) {
    if (!_isIosPlatform) {
      return Stack(
        children: <Widget>[
          Align(alignment: Alignment.topCenter, child: top),
          ?lock,
          Align(alignment: Alignment.bottomCenter, child: bottom),
        ],
      );
    }
    return Stack(
      children: <Widget>[
        Column(
          children: <Widget>[
            top,
            if (rail != null)
              Padding(padding: const EdgeInsets.only(top: 20), child: rail),
            Expanded(
              child: PlayerRailBand(
                side: side,
                sideCenter: sideCenter,
                bottom: SingleChildScrollView(
                  physics: const ClampingScrollPhysics(),
                  child: bottom,
                ),
              ),
            ),
          ],
        ),
        ?lock,
      ],
    );
  }

  /// 切集过渡封面的外包：立放时裁在画面那半屏里，不滑过折痕、不垫到
  /// 下半屏的控件底下。其余情况直通。
  Widget _swipeSlot(PlayerStageLayout layout, Widget child) =>
      layout.tabletop ? ClipRect(child: child) : child;

  /// 画面中央的提示：与画面用同一块区域，保持同心，也就让开了 Duo 的
  /// 竖栏与折痕。
  Widget _statusSlot(PlayerStageLayout layout, Widget child) {
    if (!layout.tabletop && DuoPose.of(context) == null) {
      return child;
    }
    return Padding(padding: _pictureInsets(layout), child: child);
  }

  /// 取多季列表；播放页可能是从追剧/历史直接进来的，缓存未命中时补拉一次。
  Future<List<SeasonInfo>> _loadSeasons() async {
    final SeriesDetailData? cached =
        ref.read(seriesDetailProvider(widget.drama.id)).value;
    if (cached != null) {
      return cached.isMultiSeason ? cached.seasons : const <SeasonInfo>[];
    }
    try {
      final SeriesDetailData detail =
          await ref.read(seriesDetailProvider(widget.drama.id).future);
      return detail.isMultiSeason ? detail.seasons : const <SeasonInfo>[];
    } catch (_) {
      return const <SeasonInfo>[];
    }
  }

  /// 拉取这一集的弹幕；失败或切集后返回的旧结果直接丢弃。
  Future<void> _loadDanmaku(String episodeId) async {
    final String seriesId = _seriesId;
    _danmakuEpisodeId = episodeId;
    if (mounted) {
      setState(() => _danmakuCues = const <DanmakuCue>[]);
    }
    final List<DanmakuCue> cues =
        await ref.read(playbackRepositoryProvider).danmaku(seriesId, episodeId);
    if (!mounted || _danmakuEpisodeId != episodeId) {
      return;
    }
    setState(() => _danmakuCues = cues);
  }

  /// 弹幕开关：全局记忆，与倍速一样跨剧、跨会话保持。
  void _toggleDanmaku() {
    setState(() => _danmakuOn = !_danmakuOn);
    unawaited(saveDanmakuEnabled(_danmakuOn));
  }

  /// 切季：进度按季独立记账，所以先落盘当前季，再整体替换为新季并开播
  /// [episode]（选集面板里选的那一集，默认第 1 集）。
  void _switchSeason(SeasonInfo season, {int episode = 1}) {
    if (season.seriesId == _seriesId || _switchingQuality) {
      return;
    }
    if (season.episodeCount <= 0) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('该季暂未开播，敬请期待')),
        );
      return;
    }
    _persistProgress(force: true);
    // 预取 / 预加载的是上一季的地址，不清掉会播错集；桌面端可回收空闲槽。
    _clearPrefetch();
    _disposePreload(recycle: true);
    setState(() {
      _activeDrama = dramaForSeason(widget.drama, season);
      _seriesId = season.seriesId;
      _episode = episode;
      _episodeCount = season.episodeCount;
      _episodes = const <EpisodeInfo>[];
    });
    _boot();
  }

  Future<void> _showQualitySheet() async {
    if (_switchingQuality) {
      return;
    }
    final StreamInfo? picked = await _showPlayerSheet<StreamInfo>(
      builder: (BuildContext context) => _QualitySheet(
        streams: _bundle?.streams ?? const <StreamInfo>[],
        currentDefinition: _currentStream?.definition ?? '',
      ),
    );
    if (picked == null || !mounted) {
      return;
    }
    // 同档不切换。
    if (picked.definition == _currentStream?.definition) {
      return;
    }
    await _switchQuality(picked);
  }

  Future<void> _showSpeedSheet() async {
    final double? picked = await _showPlayerSheet<double>(
      builder: (BuildContext context) => _SpeedSheet(current: _rate),
    );
    if (picked == null || picked == _rate) {
      return;
    }
    _applyRate(picked);
  }

  /// 评论面板：展示当前分集评论并支持一键切到整剧剧评，幂等防连点叠层。
  Future<void> _showCommentsSheet() async {
    if (_commentsSheetOpen) {
      return;
    }
    _commentsSheetOpen = true;
    _cancelControlsHide();
    try {
      await _showPlayerSheet<void>(
        builder: (BuildContext _) => EpisodeCommentsSheet(
          seriesId: _seriesId,
          episodeId: _currentEpisodeId,
          episodeNumber: _episode,
          dramaTitle: _activeDrama.title,
        ),
      );
    } finally {
      _commentsSheetOpen = false;
      if (mounted) {
        _scheduleControlsHide();
      }
    }
  }

  /// 倍速即时生效并记住：状态记在 [_rate]，切集 / 切清晰度后由 _boot 保持，
  /// 同时写入本地偏好，下次进任何一部剧都沿用这个值。
  void _applyRate(double rate) {
    setState(() => _rate = rate);
    _player?.setRate(rate);
    final Player? preload = _preloadPlayer;
    if (preload != null) {
      _preloadAppliedRate = rate;
      unawaited(fastSetRate(preload, rate).catchError((Object _) {}));
    }
    if (!_handoffCommitting && !_preRollIgnited) {
      _preRollScheduler.cancel();
    }
    unawaited(rememberPlaybackRate(rate));
  }

  /// 倍速在右侧按钮上的短标签：1.0 显示「倍速」，其余显示如「1.5x」。
  String get _speedLabel => _rate == 1.0 ? '倍速' : '${_compactRate(_rate)}x';

  /// 在当前主播放器上挂载超分运行时（`_buildPlayer` 重建与预加载提升时调用）。
  void _attachSuperResolution(
    Player player,
    VideoController? controller, {
    bool? expectPlaying,
    bool allowAutoPause = true,
    PreloadSuperResolutionState? preapplied,
  }) {
    if (!_superResolutionSupported) {
      return;
    }
    _srRuntime.attachPlayer(
      player,
      controller,
      mode: _srMode,
      tier: _srTier,
      expectPlaying: expectPlaying,
      allowAutoPause: allowAutoPause,
      preapplied: preapplied,
    );
  }

  void _clearPreloadSuperResolutionIfNeeded({
    SuperResolutionMode? targetMode,
    SuperResolutionTier? targetTier,
  }) {
    if (!_superResolutionSupported) {
      return;
    }
    _srPreloadResetEpoch++;
    if (_preRollIgnited || _handoffCommitting) {
      return;
    }
    final Player? preload = _preloadPlayer;
    final PreloadSuperResolutionState? state = _preloadSrState;
    if (preload == null || state == null || state.failed) {
      return;
    }
    if (targetMode != null &&
        targetTier != null &&
        state.matches(targetMode, targetTier)) {
      return;
    }
    unawaited(
      _srRuntime.cancelPreloadSuperResolution(
        player: preload,
        videoController: _preloadController,
        state: state,
      ),
    );
  }

  void _onSuperResolutionFallback(String message) {
    if (!mounted || _disposing) {
      return;
    }
    setState(() => _srMode = SuperResolutionMode.off);
    unawaited(saveSuperResolutionMode(SuperResolutionMode.off.storageValue));
    _clearPreloadSuperResolutionIfNeeded();
    _showPlayerSnackBar(message);
  }

  void _applySuperResolutionSelection(
    SuperResolutionMode mode,
    SuperResolutionTier tier,
  ) {
    if (!mounted || _disposing) {
      return;
    }
    if (!_superResolutionSupported ||
        (mode != SuperResolutionMode.off &&
            !superResolutionModeSupportedForPlatform(
              defaultTargetPlatform,
              mode,
            ))) {
      return;
    }
    final bool selectionChanged = mode != _srMode || tier != _srTier;
    _setSuperResolutionSelection(mode, tier);
    if (shouldClearPreloadSuperResolution(
      targetMode: mode,
      targetTier: tier,
      selectionChanged: selectionChanged,
      backgroundCompileMode: superResolutionBackgroundCompileSupported(mode),
      preloadState: _preloadSrState,
    )) {
      _clearPreloadSuperResolutionIfNeeded(
        targetMode: mode == SuperResolutionMode.off ? null : mode,
        targetTier: mode == SuperResolutionMode.off ? null : tier,
      );
    }
    final Player? player = _player;
    // 播放器未就绪时仅记录偏好，待后续 attachPlayer 补发。
    if (player == null) {
      return;
    }
    unawaited(
      _srRuntime.apply(
        player: player,
        videoController: _controller,
        mode: mode,
        tier: tier,
        expectPlaying: player.state.playing,
        allowAutoPause: !_autoAdvanceTransition,
      ),
    );
  }

  Future<void> _showSuperResolutionSheet() async {
    if (!_superResolutionSupported) {
      return;
    }
    await _showPlayerSheet<void>(
      builder: (BuildContext context) => SuperResolutionSheet(
        initialMode: _srMode,
        initialTier: _srTier,
        onChanged: _applySuperResolutionSelection,
        modeListenable: superResolutionModeNotifier,
        tierListenable: superResolutionTierNotifier,
      ),
    );
  }

  static String _compactRate(double rate) {
    if (rate == rate.roundToDouble()) {
      return rate.toStringAsFixed(0);
    }
    return '$rate';
  }

  void _togglePlay() {
    // 投屏中点画面 / 按空格：唤出投屏面板，而不是让本地播放器恢复出声。
    if (_cast != null) {
      unawaited(_openCast());
      return;
    }
    final Player? player = _player;
    if (player == null) {
      return;
    }
    if (_cencRecoverInFlight) {
      _cencPlayIntent = !_cencPlayIntent;
      return;
    }
    if (_cencRecoverBlocked && player.state.completed) {
      _retryCencAfterGuard(player);
      return;
    }
    if (_superResolutionSupported) {
      // 后台编译自动暂停期间点播放：立即按当前模式继续播放，放弃自动恢复。
      if (_srRuntime.isPausedForBackgroundCompile(player)) {
        unawaited(_srRuntime.continuePlaybackDuringBackgroundCompile(player));
        return;
      }
      if (player.state.playing) {
        // 用户手动暂停：放弃编译完成后的自动起播。
        _srRuntime.relinquishBackgroundCompilePause(player);
      }
    }
    final bool wasHandoffActive = isSeamlessHandoffPending(
      preRollIgnited: _preRollIgnited,
      handoffCommitting: _handoffCommitting,
      promoteAfterAudioWarmup: _promoteAfterAudioWarmup,
    );
    if (player.state.playing || wasHandoffActive) {
      _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
      _resetSilenceOnPreload();
      if (identical(_silenceResetPlayer, player) ||
          identical(_mainSilencePendingReloadPlayer, player)) {
        _resetSilenceOnMain(player);
      }
    }
    if (shouldPauseWithoutToggleAfterHandoffCancel(
      wasHandoffActive: wasHandoffActive,
      mainPlaying: player.state.playing,
    )) {
      _persistProgressSafe();
      if (!_controlsLocked && !(_miniPlayer && _miniPointerOutside)) {
        _showControls(autoHide: false);
      }
      return;
    }
    player.playOrPause();
  }

  /// 桌面键盘快捷键表（↔ 移动端手势的键鼠映射，见类文档）。
  ///
  /// 空格不在表内：由 HardwareKeyboard 处理器兜底（控件点击夺走焦点
  /// 后 CallbackShortcuts 会失效，见 [_handleKeyEvent]）。
  ///
  /// 复用现有手势/按钮的同一批 handler；[Focus] 的 autofocus 只是普通
  /// 焦点节点（非文本输入），不弹软键盘也不抢别处输入框焦点——本页
  /// 范围内没有文本输入，弹层（选集/清晰度/倍速）是独立路由，打开时
  /// 焦点随之切走、快捷键自然暂停生效，关闭后回到本页继续。
  Map<ShortcutActivator, VoidCallback> get _shortcutBindings {
    final Map<ShortcutActivator, VoidCallback> bindings =
        <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.keyM): _toggleMute,
      const SingleActivator(LogicalKeyboardKey.keyF): _toggleFullscreen,
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (_miniPlayer) {
          _toggleMiniPlayer();
        } else if (_isFullscreen) {
          _toggleFullscreen();
        }
      },
    };
    // 老板键（issue #159）：应用获得焦点时的应用内路径。Windows/macOS
    // 已注册全局热键时操作系统先消费该组合键，不会与这里双触发；
    // Linux 只有这一条路径。恢复同理：窗口隐藏后应用内路径收不到键，
    // 靠全局热键（或任务栏点回图标后按一次直接续播——隐藏态被外部恢复
    // 时 _bossHidden 仍为真，下一次按键先「恢复」并续播，状态自洽）。
    if (_bossKeySupported && bossKeyEnabledNotifier.value) {
      bindings[bossKeyComboNotifier.value.activator] = () =>
          unawaited(_toggleBossKey());
    }
    // 控制栏可见时方向键归焦点系统（在控制栏内部走位），不再抢来切集/快进。
    // 桌面键盘保留 master 的快捷键：鼠标用户不靠方向键走焦点。
    if (!_controlsVisible || _isDesktopPlatform) {
      bindings[const SingleActivator(LogicalKeyboardKey.arrowUp)] =
          _playPrevious;
      bindings[const SingleActivator(LogicalKeyboardKey.pageUp)] = _playPrevious;
      bindings[const SingleActivator(LogicalKeyboardKey.arrowDown)] = _playNext;
      bindings[const SingleActivator(LogicalKeyboardKey.pageDown)] = _playNext;
      bindings[const SingleActivator(LogicalKeyboardKey.arrowLeft)] =
          () => _seekBy(-_keyboardSeekStep);
      // 桌面 → 由 [_handleArrowRight] 独占（点按快进 / 长按临时倍速）；
      // 手机 / 电视没有那套桌面硬件处理，快进仍走这里。
      if (!_isDesktopPlatform) {
        bindings[const SingleActivator(LogicalKeyboardKey.arrowRight)] =
            () => _seekBy(_keyboardSeekStep);
      }
    }
    return bindings;
  }

  /// 控制栏显隐时同步焦点：出现就把焦点放到「播放/暂停」，消失就交还页面。
  ///
  /// 遥控器上这是唯一能解释"现在按 OK 会作用到哪"的线索，配合全局焦点描边
  /// 用户才看得见自己站在哪个按钮上。
  // 初始为 false：首帧控制栏就是可见的，用 true 会判定"没变化"从而
  // 一次都不请求焦点，遥控器进来时焦点就停在整页的 Focus 上。
  bool _syncedControlsVisible = false;

  /// 页面级焦点节点（挂在 [CallbackShortcuts] 的 [Focus] 上）。
  ///
  /// 控制层收起后必须把焦点交回它：`_playButtonFocus.unfocus()` 默认用
  /// [UnfocusDisposition.scope]，会连整个 FocusScope 一起弹掉，
  /// CallbackShortcuts 所在的子树随之失焦，方向键 / F / M / Esc 全部失效。
  final FocusNode _pageFocus = FocusNode(debugLabel: 'player.page');

  void _syncControlsFocus() {
    if (_controlsVisible == _syncedControlsVisible) {
      return;
    }
    _syncedControlsVisible = _controlsVisible;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (_controlsVisible && !_controlsLocked) {
        _requestPlayFocus('sync');
      } else {
        _releaseControlsFocus();
      }
    });
  }

  /// 控制层收起 / 锁定时把焦点交还页面。
  ///
  /// 显式落到 [_pageFocus]，控制层里其余子节点（静音 / 选集…）也就一并
  /// 交出来了，不会再留着一个看不见的焦点位置。
  void _releaseControlsFocus() {
    _cancelFocusRetry();
    // 弹层 / 别的路由盖在上面时焦点归它，不去抢。
    if (_route?.isCurrent != true) {
      return;
    }
    _pageFocus.requestFocus();
  }

  /// 补请求焦点还剩几帧（见 [_scheduleFocusRetry]）。
  int _focusRetryFrames = 0;
  bool _focusRetryScheduled = false;

  void _cancelFocusRetry() {
    _focusRetryFrames = 0;
  }

  /// 请求播放键焦点，并在没拿到时用帧回调补两次。
  ///
  /// 控件可能在焦点层完成布局前还没挂到树上（控制栏有淡入/条件构建），
  /// 一次 requestFocus 落空就再也不会有第二次机会。
  ///
  /// 不用 `Future.delayed`：页面销毁 / 控制层收起 / 用户已把焦点移到别处
  /// 时，延时任务既拦不住也清不掉，会变成页面关掉之后仍在跑的 pending
  /// timer，还会把用户自己的选择（或弹层的焦点）抢回来。
  void _requestPlayFocus(String why) {
    if (_route?.isCurrent != true) {
      return; // 弹层 / 别的路由在上面：焦点归它。
    }
    _playButtonFocus.requestFocus();
    debugPrint(
      '[tv-focus] $why hasFocus=${_playButtonFocus.hasFocus} '
      'attached=${_playButtonFocus.context != null} '
      'visible=$_controlsVisible locked=$_controlsLocked',
    );
    _focusRetryFrames = 2;
    _scheduleFocusRetry();
  }

  void _scheduleFocusRetry() {
    if (_focusRetryScheduled) {
      return;
    }
    _focusRetryScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusRetryScheduled = false;
      if (!mounted || _focusRetryFrames <= 0) {
        return;
      }
      // 收起 / 锁定 / 弹层：都不再补焦点。
      if (!_controlsVisible || _controlsLocked || _route?.isCurrent != true) {
        _focusRetryFrames = 0;
        return;
      }
      final FocusNode? primary = FocusManager.instance.primaryFocus;
      final bool pageLevel =
          primary == null ||
          primary is FocusScopeNode ||
          identical(primary, _pageFocus) ||
          identical(primary, _playButtonFocus);
      if (!pageLevel) {
        // 用户已经自己选了别的控件：不抢。
        _focusRetryFrames = 0;
        return;
      }
      if (_playButtonFocus.hasFocus) {
        _focusRetryFrames = 0;
        return;
      }
      _focusRetryFrames--;
      _playButtonFocus.requestFocus();
      debugPrint(
        '[tv-focus] retry hasFocus=${_playButtonFocus.hasFocus} '
        'attached=${_playButtonFocus.context != null}',
      );
      _scheduleFocusRetry();
    });
  }

  /// 用户主动 seek：记录目标位置并清掉上一轮 CENC 恢复守卫。
  ///
  /// CENC 分片 seek 失败时 position 可能不更新或归零，恢复链必须以
  /// 这里记录的目标位置为准，不能依赖 player.state.position。已经记录的
  /// fatal 日志和待执行的恢复定时器保留，让恢复落在新的目标位置；恢复
  /// 开流期间则忽略 seek，避免对正在重开的播放器发命令。
  void _seekWithCencTracking(Player player, Duration target) {
    if (identical(player, _player)) {
      if (_loading && _cencRecoverInFlight) return;
      _lastKnownPosition = target;
      _pendingSeekTarget = target;
      _pendingSeekTargetAt = widget.environment.now();
      _clearCencRecoverGuard();
    }
    unawaited(player.seek(target));
  }

  void _seekToFraction(double fraction) {
    if (_cast != null) {
      return;
    }
    final Player? player = _player;
    if (player == null) {
      return;
    }
    final Duration total = player.state.duration;
    if (total == Duration.zero) {
      return;
    }
    _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
    _resetSilenceOnPreload();
    _seekWithCencTracking(player, total * fraction.clamp(0.0, 1.0));
  }

  /// 长按开始：临时切到 [_activeHoldRate] 倍速，松手恢复用户原倍速。
  /// 左右两侧行为一致（快进/快退交给左右滑动）。
  void _startHoldSpeed() {
    final Player? player = _player;
    if (player == null || _holdSpeedActive) {
      return;
    }
    _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
    _holdSpeedActive = true;
    player.setRate(_activeHoldRate);
    if (mounted) {
      setState(() {});
    }
  }

  void _stopHoldSpeed() {
    if (!_holdSpeedActive) {
      return;
    }
    _holdSpeedActive = false;
    _player?.setRate(_rate);
    if (mounted) {
      setState(() {});
    }
  }

  void _onSwipeTick() {
    final Animation<double>? animation = _swipeAnimation;
    if (animation == null || !mounted) {
      return;
    }
    setState(() => _swipeDy = animation.value);
  }

  Future<void> _animateSwipe(
    double target, {
    Duration duration = const Duration(milliseconds: 240),
  }) {
    final Completer<void> done = Completer<void>();
    _swipeController.stop();
    _swipeAnimation = Tween<double>(begin: _swipeDy, end: target).animate(
      CurvedAnimation(parent: _swipeController, curve: Curves.easeOutCubic),
    );
    _swipeController.duration = duration;
    // stop() 会取消 ticker；用 whenCompleteOrCancel 保证 Future 一定落地，
    // 否则快速二次滑动会让上一次 _commitSwipe 永久挂起。
    final TickerFuture ticker = _swipeController.forward(from: 0);
    ticker.whenCompleteOrCancel(() {
      _swipeAnimation = null;
      if (!done.isCompleted) {
        done.complete();
      }
    });
    return done.future;
  }

  /// 当前竖滑是否走「左亮度 / 右音量」（issue #175）：只在手机横屏且
  /// 偏好为亮度/音量时成立；竖屏与「上下切集」偏好都走旧切集手势。
  /// 投屏中本地播放器只是被暂停，调本地音量没有意义，同样保留切集
  /// 手势（切集入口本身会先停投屏，与其他本地播放入口同一规则）。
  bool get _landscapeAdjustActive =>
      _isMobilePlatform &&
      _isWideLayout &&
      _cast == null &&
      landscapeVerticalGestureNotifier.value ==
          LandscapeVerticalGesture.brightnessVolume;

  /// 跟手切集的行程：画面区域的高度。立放时画面只占折痕以上，过渡封面
  /// 也只在那半屏里滑；其余情况就是窗口高度。
  double get _swipeExtent => _stageLayout.videoArea.height;

  void _onVerticalDragStart(DragStartDetails details) {
    if (!_isMobilePlatform) {
      return;
    }
    _dragVoided = false;
    // 顶部系统手势保护区（issue #223）：全屏下拉通知栏从屏幕顶边起笔，
    // 若不拦截，竖滑进入竞技场就会按位移改亮度/音量且系统收走触摸也不回滚。
    // 按真实按下点判断并在起笔处作废，全程零数值写入，也不打断回弹动画。
    if (topEdgeGestureGuarded(_pointerDownGlobalDy)) {
      _dragVoided = true;
      _adjustToken++;
      _adjustDragging = false;
      return;
    }
    // 作废上一次未完成的提交/回弹，避免旧动画在松手后继续改集号。
    _swipeToken++;
    _swipeController.stop();
    if (!_landscapeAdjustActive) {
      _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
      _adjustDragging = false;
      return;
    }
    _adjustHideTimer?.cancel();
    _adjustToken++;
    _adjustDragging = true;
    _adjustStartReady = false;
    _adjustDy = 0;
    // 按画面窗格的宽度分左右：分栏时窗格只占窗口的一部分，按整窗算右半
    // 永远滑不到音量。分栏时画面用满窗格，中线就是画面的正中。
    final double width = _stageLayout.stage.width;
    _adjustBrightness = adjustZoneIsBrightness(details.localPosition.dx, width);
    if (_adjustBrightness) {
      _beginAdjustBrightness();
    } else if (_systemVolume) {
      _beginAdjustSystemVolume();
    } else {
      _adjustStartValue = _muted ? 0 : _volume;
      _adjustStartReady = true;
      setState(() => _adjustShownValue = _adjustStartValue);
    }
  }

  /// 亮度侧起点值：有缓存直接用；首次拖动先问原生要当前有效亮度，
  /// 位移在等待期间照常累积，值回来后按累积位移一次性应用。
  ///
  /// iOS 不用缓存：那里改的是整块屏的系统亮度，应用之外随时会变（控制
  /// 中心、自动亮度，iPhone Duo 开合后还会换到另一块屏），从缓存起步会
  /// 跳变。Android 改的是本窗口的覆盖值，只有自己会动。
  void _beginAdjustBrightness() {
    final double? cached =
        defaultTargetPlatform == TargetPlatform.iOS ? null : _brightness;
    if (cached != null) {
      _adjustStartValue = cached;
      _adjustStartReady = true;
      setState(() => _adjustShownValue = cached);
      return;
    }
    final int token = _adjustToken;
    unawaited(
      ScreenBrightnessService.get().then((double? value) {
        if (!mounted || token != _adjustToken || !_adjustDragging) {
          return;
        }
        _brightness = value ?? 0.5;
        _adjustStartValue = _brightness!;
        _adjustStartReady = true;
        _applyAdjust();
      }),
    );
  }

  /// 系统音量侧起点值：每次都问原生要（实体音量键随时会改），位移在
  /// 等待期间照常累积，与亮度侧同一套流程。
  void _beginAdjustSystemVolume() {
    final int token = _adjustToken;
    unawaited(
      SystemVolumeService.get().then((double? value) {
        if (!mounted || token != _adjustToken || !_adjustDragging) {
          return;
        }
        _adjustStartValue = value ?? _volume;
        _adjustStartReady = true;
        _applyAdjust();
      }),
    );
  }

  /// 把累积位移换算成新值并生效：音量复用 [_setVolume]，与底部滑杆、
  /// 静音、设置 sheet 同一份状态（iOS 上这份状态就是系统音量，其他平台
  /// 是播放器自身的音量，见 issue #175 讨论）；亮度走窗口级通道。
  void _applyAdjust() {
    final double height = MediaQuery.sizeOf(context).height;
    final double value = adjustValue(
      start: _adjustStartValue,
      dy: _adjustDy,
      extent: height,
    );
    if (_adjustBrightness) {
      _brightness = value;
      _brightnessTouched = true;
      unawaited(ScreenBrightnessService.set(value));
      setState(() => _adjustShownValue = value);
    } else {
      _setVolume(value);
      setState(() => _adjustShownValue = value);
    }
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (!_isMobilePlatform || _dragVoided) {
      return;
    }
    if (_adjustDragging) {
      _adjustDy += details.delta.dy;
      if (_adjustStartReady) {
        _applyAdjust();
      }
      return;
    }
    final double height = _swipeExtent;
    final double next = (_swipeDy + details.delta.dy).clamp(-height, height);
    if (next == _swipeDy) {
      return;
    }
    setState(() {
      _swipeDy = next;
      _swipeDirection = next < 0
          ? 1
          : next > 0
          ? -1
          : 0;
    });
  }

  void _onVerticalDragCancel() {
    _swipeToken++;
    unawaited(_animateSwipe(0));
    if (_adjustDragging) {
      _adjustDragging = false;
      _scheduleAdjustHide();
    }
  }

  /// 松手 / 取消后让 HUD 再停留一小段再收起。
  void _scheduleAdjustHide() {
    _adjustHideTimer?.cancel();
    _adjustHideTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) {
        setState(() => _adjustShownValue = null);
      }
    });
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (!_isMobilePlatform || _dragVoided) {
      return;
    }
    if (_adjustDragging) {
      _adjustDragging = false;
      _scheduleAdjustHide();
      return;
    }
    final double height = _swipeExtent;
    final int direction = swipeCommitDirection(
      dy: _swipeDy,
      velocity: details.velocity.pixelsPerSecond.dy,
      height: height,
    );
    if (direction == 0) {
      final int token = ++_swipeToken;
      unawaited(
        _animateSwipe(0, duration: const Duration(milliseconds: 220)).then((_) {
          if (mounted && token == _swipeToken) {
            setState(() => _swipeDirection = 0);
          }
        }),
      );
      return;
    }
    unawaited(_commitSwipe(direction));
  }

  Future<void> _commitSwipe(int direction) async {
    final int token = ++_swipeToken;
    final double height = _swipeExtent;
    await _animateSwipe(-direction * height);
    if (!mounted || token != _swipeToken) {
      return;
    }
    if (direction > 0) {
      _playNext();
      setState(() {
        _swipeDy = 0;
        _swipeDirection = 0;
      });
      return;
    }
    _playPrevious();
    setState(() {
      _swipeDy = 0;
      _swipeDirection = 0;
    });
  }

  EpisodeInfo? _episodeByNumber(int number) {
    for (final EpisodeInfo item in _episodes) {
      if (item.number == number) {
        return item;
      }
    }
    return null;
  }

  /// 当前集画面 + 弹幕。
  ///
  /// 独立成方法：静止时不要包 Transform——Android mediacodec_embed 的
  /// Video 是原生 PlatformView，放进 Transform 层会导致整块黑屏。
  Widget _buildCurrentVideoLayer(Drama drama) {
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (_controller == null ||
            (_currentStream == null && (_loading || _error != null)))
          PosterArtwork(drama: drama, variant: PosterVariant.full)
        else
          IgnorePointer(
            child: Center(
              child: Video(
                key: _mainVideoKey,
                controller: _controller!,
                controls: NoVideoControls,
                fit: BoxFit.contain,
              ),
            ),
          ),
        // 弹幕层压在画面上、控制层之下；关掉时不构建。
        // 只画在视频画面内：手机竖屏上下黑边、状态栏都不放弹幕。
        if (_danmakuOn && _danmakuCues.isNotEmpty)
          Positioned.fromRect(
            rect: danmakuVideoRect(
              area: MediaQuery.sizeOf(context),
              videoWidth: _videoWidth,
              videoHeight: _videoHeight,
            ),
            child: ValueListenableBuilder<DanmakuSettings>(
              valueListenable: danmakuSettingsNotifier,
              builder:
                  (
                    BuildContext context,
                    DanmakuSettings settings,
                    _,
                  ) {
                    return DanmakuLayer(
                      cues: _danmakuCues,
                      position: _danmakuClock,
                      playing: _danmakuPlaying,
                      travel: settings.travel,
                      fontSize: settings.fontSize,
                      area: settings.area,
                      // 长按临时倍速同样需要让弹幕跟上进度。
                      rate: _holdSpeedActive ? _activeHoldRate : _rate,
                    );
                  },
            ),
          ),
      ],
    );
  }

  /// 预解析相邻一集：只缓存解析结果，不创建第二个播放器。
  ///
  /// Android 真机上第二路 `mediacodec_embed` 会抢占视频输出（有声无画），
  /// 而真正稀缺的是解析额度——缓存 bundle 已足够让切集免二次解析。
  ///
  /// 所有平台都预取：这里既不建播放器也不碰视频输出，不存在双播放器的
  /// Surface 冲突；Windows 之前被 `_isMobilePlatform` 挡掉，导致每次自动
  /// 连播都要现场取址（一次网络往返 + 可能的 1s/3s/6s 重试），换集明显卡顿。
  Future<void> _prefetchNext() async {
    if (!_prefetchEnabled || _cast != null) {
      return;
    }
    final int next = nextPreloadEpisode(_episode, _episodeCount);
    if (next == 0) {
      _clearPrefetch();
      return;
    }
    if (_prefetchedEpisode == next) {
      if (_isBundleFresh(_prefetchedBundle)) {
        return;
      }
      final EpisodeInfo? staleInfo = _episodeByNumber(next);
      if (staleInfo != null) {
        ref.read(playbackRepositoryProvider).invalidate(staleInfo.id);
      }
      _clearPrefetch();
    }
    if (_prefetching) {
      // 切集很快时把请求排队，等当前预取结束后按新集重跑。
      _prefetchQueued = true;
      return;
    }
    _prefetching = true;
    // 预取期间可能切季：旧季在途的结果不能留给新季（集号相同但不是同一集）。
    final String seriesId = _seriesId;
    try {
      final EpisodeInfo? info = _episodeByNumber(next);
      if (info == null) {
        return;
      }
      final PlaybackBundle bundle = await ref
          .read(playbackRepositoryProvider)
          .resolve(info.id);
      if (!mounted) {
        return;
      }
      if (_episode != next - 1 ||
          seriesId != _seriesId ||
          !_prefetchEnabled ||
          _cast != null) {
        return;
      }
      _prefetchedBundle = bundle;
      _prefetchedEpisode = next;
      // 桌面端预解析完成立即检查提前预加载：覆盖拖动到片尾或短集场景。
      if (_isDesktopPlatform && _player != null) {
        _maybePreloadNext(_player!.state.position);
      }
    } catch (error) {
      // 预解析失败不打扰正片：切集时 _boot 会重新解析。
      final Object reason = SourceId.isExternal(seriesId) ? error.runtimeType : error;
      debugPrint('[player] 预解析失败 第$next集: $reason');
    } finally {
      _prefetching = false;
      if (_prefetchQueued) {
        _prefetchQueued = false;
        unawaited(_prefetchNext());
      }
    }
  }

  void _clearPrefetch() {
    _prefetchedBundle = null;
    _prefetchedEpisode = null;
    _cancelNextHead();
  }

  void _cancelNextHead() {
    final head = _nextHead;
    _nextHead = null;
    unawaited(head?.close());
  }

  void _maybePrefetchAndroidHead(Player player, Duration position) {
    if (defaultTargetPlatform != TargetPlatform.android ||
        _controller == null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        _headPrefetchAttempted ||
        !_autoAdvanceExpected ||
        _loading ||
        _switchingQuality ||
        _cast != null ||
        !player.state.playing ||
        player.state.buffering ||
        _prefetchedEpisode != _episode + 1) {
      return;
    }
    final remaining = player.state.duration - position;
    if (!shouldPrefetchAndroidHead(
      remaining: remaining,
      bufferedAhead: player.state.buffer - position,
    )) {
      return;
    }
    // 第二路预加载已在备首帧就不再重复暖片头下载同一份字节；它若失败
    // 会记 failed 集号，之后的位置回调仍可在这里补暖作回退（issue #149）。
    if (_preloadPlayer != null || _preloading) return;
    final bundle = _prefetchedBundle;
    if (bundle == null) return;
    final stream = _pickStream(bundle, null);
    final uri = Uri.tryParse(stream.url);
    if (!canWarmEpisodeHead(stream: stream, uri: uri) ||
        (bundle.expiresAt > 0 &&
            bundle.expiresAt * 1000 <
                widget.environment.now().add(remaining + const Duration(seconds: 5))
                    .millisecondsSinceEpoch)) {
      return;
    }
    _headPrefetchAttempted = true;
    // canWarmEpisodeHead 已保证 uri 非空，这里用 ! 收口类型。
    final head = EpisodeHeadCache(uri!);
    _nextHead = head;
    _probe?.note('player_head_start', <String, Object>{
      'episode': _episode + 1,
      'remaining_ms': remaining.inMilliseconds,
    });
    unawaited(
      head.prepare().then((_) {
        if (mounted && identical(_nextHead, head)) {
          _probe?.note('player_head_prepared', <String, Object>{
            'episode': _episode + 1,
            'ready': head.playableUri != null,
          });
        }
      }),
    );
  }

  /// 临近片尾时预加载下一集：只建第二路播放器、静音暂停在首帧。
  void _maybePreloadNext(Duration position) {
    if (!_seamlessPreloadEnabled || _preRollIgnited || _handoffCommitting) {
      return;
    }
    // macOS 窗口不在前台时无 VSync 帧回调，media_kit_video 的 VideoController
    // 构造会死等 addPostFrameCallback；而 media_kit 的 NativePlayer.lock 是
    // 全局静态锁，后台新建预加载播放器会占死全局锁并拖垮主播放器自动连播。
    if (defaultTargetPlatform == TargetPlatform.macOS &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    // 安卓同理：退后台时新建第二路 VideoController 会等帧回调卡住全局锁，
    // 先只在前台备下一集，回前台后位置回调自然补上（issue #149）。
    if (defaultTargetPlatform == TargetPlatform.android &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final Player? player = _player;
    if (player == null) {
      return;
    }
    final Duration total = player.state.duration;
    if (total <= Duration.zero) {
      return;
    }
    final Duration remaining = total - position;
    // 已经有预加载：先校验签名地址有效期，长集或久停过期后及时作废重拉；
    // 桌面端在有效期内整集常驻待命（用户随时拖到片尾都能零卡顿命中）；
    // 非桌面端（Android）仍仅保留片尾窗口，往回拖出窗口即释放省内存。
    if (_preloadPlayer != null) {
      if (_preloadBundle != null && !_isBundleFresh(_preloadBundle)) {
        final String expiredId = _preloadBundle!.episodeId;
        if (expiredId.isNotEmpty) {
          ref.read(playbackRepositoryProvider).invalidate(expiredId);
        }
        if (_prefetchedEpisode == _preloadEpisode &&
            !_isBundleFresh(_prefetchedBundle)) {
          _clearPrefetch();
        }
        _disposePreload(recycle: true);
        if (mounted && !_disposing) {
          setState(() {});
        }
        if (_isDesktopPlatform && _prefetchedBundle == null) {
          unawaited(_prefetchNext());
        }
      } else {
        if (!_isDesktopPlatform &&
            remaining > _preloadLead + const Duration(seconds: 2)) {
          _disposePreload();
        }
        return;
      }
    }
    final bool shouldStart = _isDesktopPlatform
        ? shouldStartDesktopPreload(
            enabled: _seamlessPreloadEnabled,
            alreadyPreloaded: false,
            preloading: _preloading,
            miniPlayer: _miniPlayer,
            switchingQuality: _switchingQuality,
            loading: _loading,
            failedThisEpisode: _preloadFailedEpisode == _episode + 1,
            autoAdvanceExpected: _autoAdvanceExpected,
            hasPrefetchedNext:
                _prefetchedEpisode == _episode + 1 &&
                _isBundleFresh(_prefetchedBundle),
            position: position,
            duration: total,
            lead: _preloadLead,
          )
        : shouldStartPreload(
            enabled: _seamlessPreloadEnabled,
            alreadyPreloaded: false,
            preloading: _preloading,
            miniPlayer: _miniPlayer,
            switchingQuality: _switchingQuality,
            loading: _loading,
            failedThisEpisode: _preloadFailedEpisode == _episode + 1,
            autoAdvanceExpected: _autoAdvanceExpected,
            remaining: remaining,
            lead: _preloadLead,
            minimum: _preloadMinRemaining,
          );
    if (!shouldStart) {
      return;
    }
    unawaited(_preloadNext());
  }

  /// 判断预取或预加载的签名流地址是否仍在有效期内。
  bool _isBundleFresh(
    PlaybackBundle? bundle, {
    Duration margin = kPreloadUrlExpiryMargin,
  }) {
    if (bundle == null) {
      return false;
    }
    return isPreloadBundleUsable(
      expiresAt: bundle.expiresAt,
      now: widget.environment.now(),
      margin: margin,
    );
  }

  void _cancelCachedOpenErrorSub() {
    final StreamSubscription<String>? sub = _cachedOpenErrorSub;
    _cachedOpenErrorSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
  }

  /// 首次开流、预加载转正和投屏接回共用同一份监听。
  /// 恢复时 _boot 会在首次等待前更新启动序号，旧流的重复报错不会消耗新流的机会。
  void _attachOneShotOpenErrorSub({
    required Player player,
    required int token,
    required PlaybackBundle? bundle,
    required StreamInfo? stream,
    required String logTag,
    bool cachedHead = false,
    required Duration Function() resolveResumeFrom,
    required bool Function() resolvePlayWhenReady,
  }) {
    _cancelCachedOpenErrorSub();
    if (bundle == null || stream == null || stream.url.startsWith('file:')) {
      return;
    }
    _cachedOpenErrorSub = player.stream.error.listen((String message) {
      if (!mounted ||
          token != _bootToken ||
          !identical(_player, player) ||
          _cast != null ||
          _sleepTimerClosing ||
          _error != null ||
          (!_loading && (_switchingQuality || _cencRecoverInFlight))) {
        return;
      }
      // 片源的原始错误可能包含限时地址，只记录错误类别。
      final kind = classifyPlayerErrorText(message, fallback: PlayerErrorKind.open);
      debugPrint('[player] $logTag: ${kind.name}');
      _cancelCachedOpenErrorSub();
      unawaited(
        _runRecovery(
          bundle: bundle,
          stream: stream,
          cachedHead: cachedHead,
          resumeFrom: resolveResumeFrom(),
          playWhenReady: resolvePlayWhenReady(),
        ),
      );
    });
  }

  /// 立即关闭隐藏预加载槽上的 `audio-stream-silence` 并重载暂停态 AO，避免整集
  /// 驻留、暂停、息屏或老板键隐藏期间长期向系统音频后端输出静音流。
  ///
  /// 取消与清理按播放器实例经 [_preloadAudioWarmup] 串行跟踪：在途预热及其
  /// `abortSilently()` 彻底落完前，该实例仍标记为 busy，防止随后的提升或回收
  /// 提前接管同一播放器被旧预热迟到静音/暂停。
  void _resetSilenceOnPreload() {
    _preloadSilenceArmToken++;
    _preloadSilenceFailedPlayer = null;
    final bool wasActive = _preloadSilenceActive;
    _preloadSilenceActive = false;
    final Player? preload = _preloadPlayer;
    if (preload == null) {
      return;
    }
    if (!wasActive && !_preloadAudioWarmup.isBusy(preload)) {
      return;
    }
    unawaited(
      _preloadAudioWarmup.run<void>(preload, () async {
        if (_preloadSilenceActive && identical(preload, _preloadPlayer)) {
          return;
        }
        try {
          await fastSetAudioStreamSilence(
            preload,
            false,
            reloadAudio: true,
          );
        } catch (_) {}
      }),
    );
  }

  bool _shouldKeepPreloadAudioSilence(
    Player? mainPlayer, {
    required bool preloadReady,
    Duration? position,
  }) {
    if (mainPlayer == null) {
      return false;
    }
    return shouldArmPreloadAudioSilence(
      isDesktop: _isDesktopPlatform,
      preloadReady: preloadReady,
      autoAdvanceExpected: _autoAdvanceExpected,
      loading: _loading,
      switchingQuality: _switchingQuality,
      miniPlayer: _miniPlayer,
      casting: _cast != null,
      bossHidden: _bossHidden,
      appHidden: _appHidden,
      mainPlaying: mainPlayer.state.playing,
      mainBuffering: mainPlayer.state.buffering,
      mainCompleted: mainPlayer.state.completed,
      position: position ?? mainPlayer.state.position,
      duration: mainPlayer.state.duration,
    );
  }

  /// 仅在主播放器正常播放并进入片尾临近窗口时，才对预加载槽开启
  /// `audio-stream-silence=yes`：普通流做一次静音短跑 + 回零预热，让音频输出
  /// 管线真正保持热待命（仅设属性无法消除 WASAPI 解暂停时约 200ms 的出声延迟）；
  /// 外挂音轨或加密 DASH 流复用 [shouldWarmUpPreloadAudioSilence] 跳过主动预热，
  /// 保持静态静音待命避免命中内置 libmpv 的 CENC seek 异常。
  void _maybeArmPreloadAudioSilence(Player player, Duration position) {
    if (_preRollIgnited ||
        _handoffCommitting ||
        _autoAdvanceTransition ||
        _promoteAfterAudioWarmup) {
      return;
    }
    final bool shouldArm = _shouldKeepPreloadAudioSilence(
      player,
      preloadReady: _preloadReady,
      position: position,
    );
    if (!shouldArm) {
      _preloadSilenceFailedPlayer = null;
      if (_preloadSilenceActive) {
        _resetSilenceOnPreload();
      }
      return;
    }
    final Player? preload = _preloadPlayer;
    if (preload == null ||
        _preloadSilenceActive ||
        _preloadAudioWarmup.isBusy(preload) ||
        identical(_preloadSilenceFailedPlayer, preload)) {
      return;
    }
    _preloadSilenceActive = true;
    final int token = ++_preloadSilenceArmToken;
    final PlaybackBundle? preloadBundle = _preloadBundle;
    final StreamInfo? preloadStream = _preloadStream;
    final bool allowActiveWarmup = shouldWarmUpPreloadAudioSilence(
      hasBundle: preloadBundle != null,
      hasStream: preloadStream != null,
      hasAudioTrack: preloadBundle?.hasAudioTrack ?? false,
      hasContentKey: preloadBundle?.hasKey ?? false,
      isDash: preloadStream?.dash ?? false,
    );
    if (!allowActiveWarmup) {
      unawaited(
        _preloadAudioWarmup.run<void>(preload, () async {
          if (!mounted ||
              token != _preloadSilenceArmToken ||
              !identical(preload, _preloadPlayer) ||
              !_preloadSilenceActive) {
            return;
          }
          try {
            await fastSetAudioStreamSilence(
              preload,
              true,
              reloadAudio: true,
            );
          } catch (_) {}
          if (!mounted ||
              token != _preloadSilenceArmToken ||
              !identical(preload, _preloadPlayer) ||
              !_preloadSilenceActive) {
            try {
              await fastSetAudioStreamSilence(
                preload,
                false,
                reloadAudio: true,
              );
            } catch (_) {}
          }
        }),
      );
      return;
    }
    unawaited(_warmPreloadAudioSilence(preload, token));
  }

  Future<void> _warmPreloadAudioSilence(Player preload, int token) async {
    await _preloadAudioWarmup.run<void>(preload, () async {
      bool cancelled() =>
          !mounted ||
          token != _preloadSilenceArmToken ||
          !identical(preload, _preloadPlayer) ||
          !_preloadSilenceActive ||
          _preRollIgnited ||
          _handoffCommitting;

      if (cancelled()) {
        return;
      }
      final DesktopWarmupOutcome outcome = await runDesktopPreloadWarmup(
        player: preload,
        isCancelled: cancelled,
        keepAudioSilence: true,
      );
      if (!mounted ||
          token != _preloadSilenceArmToken ||
          !identical(preload, _preloadPlayer) ||
          !_preloadSilenceActive) {
        return;
      }
      switch (outcome) {
        case DesktopWarmupOutcome.warmed:
          _preloadWarmed = true;
        case DesktopWarmupOutcome.settledAtZero:
          try {
            await fastSetAudioStreamSilence(preload, true, reloadAudio: true);
          } catch (_) {}
          if (!mounted ||
              token != _preloadSilenceArmToken ||
              !identical(preload, _preloadPlayer) ||
              !_preloadSilenceActive) {
            try {
              await fastSetAudioStreamSilence(
                preload,
                false,
                reloadAudio: true,
              );
            } catch (_) {}
            return;
          }
        case DesktopWarmupOutcome.needsFreshSlot:
          final bool promotePending = _promoteAfterAudioWarmup;
          _preloadSilenceActive = false;
          _disposePreload(recycle: true);
          _preloadSilenceFailedPlayer = preload;
          if (promotePending) {
            _playNext();
          }
          return;
        case DesktopWarmupOutcome.cancelled:
          return;
      }
    });
    if (!mounted ||
        token != _preloadSilenceArmToken ||
        !identical(preload, _preloadPlayer) ||
        !_preloadSilenceActive ||
        _promoteAfterAudioWarmup) {
      return;
    }
    final Player? mainPlayer = _player;
    if (mainPlayer != null) {
      _maybeSchedulePreRoll(mainPlayer, mainPlayer.state.position);
    }
  }

  /// 立即关闭主播放器上临时开启的 `audio-stream-silence`，释放 WASAPI。
  void _resetSilenceOnMain(
    Player? player, {
    bool clearPendingIfStopped = false,
  }) {
    _silenceResetTimer?.cancel();
    _silenceResetTimer = null;
    final Player? target =
        player ?? _silenceResetPlayer ?? _mainSilencePendingReloadPlayer;
    if (identical(_silenceResetPlayer, target)) {
      _silenceResetPlayer = null;
    }
    if (target == null) {
      return;
    }
    if (clearPendingIfStopped || !target.state.playing) {
      if (identical(_mainSilencePendingReloadPlayer, target)) {
        _mainSilencePendingReloadPlayer = null;
      }
      unawaited(
        fastSetAudioStreamSilence(
          target,
          false,
          reloadAudio: !clearPendingIfStopped,
        ).catchError((Object _) {}),
      );
      return;
    }
    _mainSilencePendingReloadPlayer = target;
    unawaited(
      fastSetProperty(target, 'audio-stream-silence', 'no')
          .catchError((Object _) {}),
    );
  }

  /// 主播放器进入暂停态后，若曾以 `audio-stream-silence=yes` 提升且尚未重载 AO，
  /// 趁暂停无播音时补发 `ao-reload` 释放系统音频会话。
  void _flushPendingMainSilenceReload(Player? player) {
    if (player == null ||
        !identical(_mainSilencePendingReloadPlayer, player) ||
        player.state.playing) {
      return;
    }
    _silenceResetTimer?.cancel();
    _silenceResetTimer = null;
    if (identical(_silenceResetPlayer, player)) {
      _silenceResetPlayer = null;
    }
    _mainSilencePendingReloadPlayer = null;
    unawaited(
      fastSetAudioStreamSilence(
        player,
        false,
        reloadAudio: true,
      ).catchError((Object _) {}),
    );
  }

  /// 预热提升为主播放器后延迟关闭 `audio-stream-silence`，既保换集瞬间
  /// WASAPI 热接续，又避免之后用户手动暂停时长期占用音频输出会话。
  void _scheduleMainSilenceReset(Player player) {
    final Player? previous =
        _silenceResetPlayer ?? _mainSilencePendingReloadPlayer;
    if (previous != null && !identical(previous, player)) {
      _resetSilenceOnMain(previous);
    }
    _silenceResetTimer?.cancel();
    _silenceResetPlayer = player;
    _mainSilencePendingReloadPlayer = player;
    _silenceResetTimer = Timer(
      kPostPromoteSilenceResetDelay,
      () => _resetSilenceOnMain(player),
    );
  }

  /// 彻底销毁桌面端 Ping-Pong 空闲待机槽。
  void _disposeStandbySlot() {
    final _StandbyPlayerSlot? slot = _standbySlot;
    _standbySlot = null;
    if (slot == null) {
      return;
    }
    slot.disposed = true;
    slot.probe?.release();
    unawaited(
      _stopAndDisposePreload(
        slot.player,
        silenceActive: slot.audioSilenceActive,
        pendingCleanup: _preloadAudioWarmup.isBusy(slot.player)
            ? _preloadAudioWarmup.waitForIdle(slot.player)
            : null,
      ),
    );
  }

  /// 释放预加载与常驻待机槽（退页 / 切清晰度 / 进小窗 / 关闭开关时调用）。
  void _disposePreloadPool() {
    _resetSilenceOnMain(
      _silenceResetPlayer ?? _mainSilencePendingReloadPlayer,
    );
    _disposePreload(recycle: false);
    _disposeStandbySlot();
  }

  /// 把桌面端退下来的播放器回收进 Ping-Pong 待机槽：保留其 D3D11 设备与
  /// `mpv_render_context`，仅卸载媒体，消除下一集重建/销毁对单渲染线程的阻塞。
  void _recycleToStandbySlot({
    required Player player,
    required VideoController controller,
    required PlayerProbe? probe,
    required GlobalKey videoKey,
    required bool hadSuperResolution,
    required bool audioSilenceActive,
    Duration stopDelay = Duration.zero,
    EpisodeHeadCache? staleHead,
    Future<void>? pendingCleanup,
  }) {
    _disposeStandbySlot();
    probe?.setRole(PlayerRole.preload);
    final Completer<void> ready = Completer<void>();
    final _StandbyPlayerSlot slot = _StandbyPlayerSlot(
      player: player,
      controller: controller,
      probe: probe,
      videoKey: videoKey,
      hadSuperResolution: hadSuperResolution,
      audioSilenceActive: audioSilenceActive,
      ready: ready.future,
    );
    _standbySlot = slot;
    unawaited(() async {
      try {
        if (pendingCleanup != null) {
          try {
            await pendingCleanup;
          } catch (_) {}
        }
        if (stopDelay > Duration.zero) {
          await Future<void>.delayed(stopDelay);
        }
        if (slot.disposed) {
          return;
        }
        if (audioSilenceActive) {
          try {
            await fastSetProperty(player, 'audio-stream-silence', 'no');
          } catch (_) {}
        }
        await fastStop(player);
      } catch (_) {
        slot.broken = true;
      } finally {
        unawaited(staleHead?.close());
        if (!ready.isCompleted) {
          ready.complete();
        }
        if (slot.broken && !slot.disposed && identical(_standbySlot, slot)) {
          _disposeStandbySlot();
        }
      }
    }());
  }

  Future<void> _preloadNext() async {
    final int next = _episode + 1;
    if (_episodeCount > 0 && next > _episodeCount) {
      return;
    }
    final EpisodeInfo? info = _episodeByNumber(next);
    if (info == null) {
      // 没有分集信息时也记录失败，避免每次进度更新都重试。
      _preloadFailedEpisode = next;
      return;
    }
    _preloading = true;
    final int generation = _preloadGeneration;
    bool superseded() =>
        !mounted ||
        generation != _preloadGeneration ||
        !_seamlessPreloadEnabled ||
        _miniPlayer ||
        _cast != null ||
        _switchingQuality ||
        _episode != next - 1;
    Player? player;
    VideoController? controller;
    PlayerProbe? probe;
    PreloadSuperResolutionState? preappliedSr;
    bool reusedSlot = false;
    bool slotHadSr = false;
    GlobalKey? reusedVideoKey;
    try {
      PlaybackBundle? prefetched;
      if (_prefetchedEpisode == next && _prefetchedBundle != null) {
        if (_isBundleFresh(_prefetchedBundle)) {
          prefetched = _prefetchedBundle;
        } else {
          ref.read(playbackRepositoryProvider).invalidate(info.id);
          _clearPrefetch();
        }
      }
      final PlaybackBundle bundle =
          prefetched ??
          await ref.read(playbackRepositoryProvider).resolve(info.id);
      if (superseded()) {
        return;
      }
      if (defaultTargetPlatform == TargetPlatform.macOS &&
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      final StreamInfo chosen = _pickStream(bundle, _currentStream);
      if (chosen.url.isEmpty ||
          ((_isWindowsPlatform ||
                  defaultTargetPlatform == TargetPlatform.android) &&
              bundle.allUndecodable)) {
        _preloadFailedEpisode = next;
        widget.environment.diagnosticSink?.record(
          'player_preload_fail',
          <String, Object>{
            'episode': next,
            'failure': PlayerOpenFailure.noStream,
          },
        );
        return;
      }
      // 主播放、预加载和备用地址都要使用同一片源的请求头。
      final String userAgent = chosen.httpHeaders?['User-Agent'] ?? kCdnUserAgent;
      final Media preloadMedia = Media(chosen.url, httpHeaders: chosen.httpHeaders);
      double preloadRate = _rate;
      int srResetEpoch = _srPreloadResetEpoch;
      bool isPreloadSrStale(PreloadSuperResolutionState state) =>
          shouldInvalidateInFlightPreloadSuperResolution(
            currentMode: _srMode,
            currentTier: _srTier,
            backgroundCompileMode: superResolutionBackgroundCompileSupported(
              _srMode,
            ),
            resetEpochChanged: srResetEpoch != _srPreloadResetEpoch,
            preloadState: state,
          );

      Future<bool> openDesktopSlot({required bool allowReuse}) async {
        if (allowReuse && _desktopPoolEnabled && _standbySlot != null) {
          final _StandbyPlayerSlot slot = _standbySlot!;
          _standbySlot = null;
          await slot.ready;
          if (superseded() || slot.broken) {
            slot.probe?.release();
            unawaited(
              _stopAndDisposePreload(
                slot.player,
                silenceActive: slot.audioSilenceActive,
              ),
            );
            return false;
          }
          player = slot.player;
          controller = slot.controller;
          probe = slot.probe;
          reusedVideoKey = slot.videoKey;
          slotHadSr = slot.hadSuperResolution;
          reusedSlot = true;
        }
        if (allowReuse) {
          widget.environment.diagnosticSink?.record(
            'player_preload_start',
            <String, Object>{
              'episode': next,
              'reused_slot': reusedSlot,
            },
          );
        }
        if (player == null) {
          final VideoOutputMode preloadMode =
              preloadOutputModeForPlatform(defaultTargetPlatform);
          final PlayerBundle created = widget.environment.createPlayer(
            videoOutputConfiguration(preloadMode),
            role: PlayerRole.preload,
            outputMode: preloadMode,
          );
          player = created.player;
          probe = created.probe;
          controller = created.controller;
          reusedSlot = false;
          slotHadSr = false;
          reusedVideoKey = null;
        }
        if (controller == null) {
          if (allowReuse) {
            _preloadFailedEpisode = next;
            probe?.note('player_preload_fail', <String, Object>{
              'failure': PlayerOpenFailure.noOutput,
            });
          }
          return false;
        }
        preloadRate = _rate;
        final Player activePlayer = player!;
        final VideoController activeController = controller!;
        await fastSetVolume(activePlayer, 0);
        await fastSetRate(activePlayer, preloadRate);
        if (bundle.hasKey || reusedSlot) {
          // 加密流附带密钥，明文/本地集复用槽还原默认 `demuxer-lavf-o`
          // （保留 HLS 重试与协议白名单，避免整串置空退化）。
          await fastSetProperty(
            activePlayer,
            'demuxer-lavf-o',
            buildDemuxerLavfOptions(
              activePlayer,
              decryptionKeyHex: bundle.hasKey ? bundle.contentKeyHex : '',
            ),
          );
        }
        await fastSetProperty(activePlayer, 'user-agent', userAgent);
        await applyExternalAudioTrack(activePlayer, bundle);
        if (superseded()) {
          return false;
        }
        if (_isWindowsPlatform) {
          if (!reusedSlot) {
            await _configureWindowsAudio(activePlayer);
          } else if (_superResolutionSupported && slotHadSr) {
            // 复用槽在上一集挂过超分时，趁 stop 空闲态先清掉旧着色器/VPP 与
            // 2× 纹理覆写再开流，避免新集首帧命中已停用滤镜、二次纹理重建，
            // 或旧 ArtCNN 在单渲染线程同步编译卡住当前主画面。
            await _srRuntime.clearPreloadPlayer(
              player: activePlayer,
              videoController: activeController,
            );
            slotHadSr = false;
            if (superseded()) {
              return false;
            }
          }
          if (superseded()) return false;
          await fastOpen(activePlayer, preloadMedia, play: false);
          // Windows 初始化时也会分配 1×1 纹理。等真实尺寸和片头数据，
          // 避免把尚在等 CDN 的播放器当成缓存命中；40ms 轮询压缩就绪延迟。
          final deadline = Stopwatch()..start();
          while (!_windowsPreloadReady(
            activeController.rect.value,
            activePlayer.state,
          )) {
            if (superseded()) return false;
            if (deadline.elapsed >= _preloadLead) {
              probe?.note('player_preload_timeout', <String, Object>{
                'elapsed_s': deadline.elapsed.inSeconds,
              });
              throw TimeoutException('片头缓冲超时');
            }
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        } else {
          // macOS / Linux 与 Windows 统一：暂停在第 0 帧开流并等纹理与片头缓冲
          // 就绪，彻底消除旧路径先播再停导致交接时闪错帧与 `seek(0)` 重解卡顿。
          // Linux 下 `media_kit_video` 在 `Texture` 挂载前 `rect` 恒为 1×1，
          // 故 Linux 跳过纹理尺寸门槛、改以视频宽高/时长/缓冲判就绪。
          await fastOpen(activePlayer, preloadMedia, play: false);
          final deadline = Stopwatch()..start();
          while (!desktopPreloadReady(
            texture: activeController.rect.value,
            duration: activePlayer.state.duration,
            buffer: activePlayer.state.buffer,
            videoWidth:
                activePlayer.state.width ?? activePlayer.state.videoParams.dw,
            videoHeight:
                activePlayer.state.height ?? activePlayer.state.videoParams.dh,
            requireTextureSize: defaultTargetPlatform != TargetPlatform.linux,
          )) {
            if (superseded()) return false;
            if (deadline.elapsed >= _preloadLead) {
              probe?.note('player_preload_timeout', <String, Object>{
                'elapsed_s': deadline.elapsed.inSeconds,
              });
              throw TimeoutException('片头缓冲超时');
            }
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }
        if (superseded()) {
          return false;
        }
        // Windows 预加载阶段提前挂载硬件 VPP 或已命中热缓存的 GLSL 超分，
        // 把着色器加载与 2× D3D11 纹理分配消化在片尾窗口内，换集零重建。
        srResetEpoch = _srPreloadResetEpoch;
        if (_isWindowsPlatform &&
            _superResolutionSupported &&
            _srMode != SuperResolutionMode.off) {
          preappliedSr = await _srRuntime.prewarmPreloadPlayer(
            player: activePlayer,
            videoController: activeController,
            mode: _srMode,
            tier: _srTier,
          );
          if (superseded()) {
            return false;
          }
          if (preappliedSr != null && isPreloadSrStale(preappliedSr!)) {
            await _srRuntime.cancelPreloadSuperResolution(
              player: activePlayer,
              videoController: activeController,
              state: preappliedSr!,
            );
            preappliedSr = null;
            if (superseded()) {
              return false;
            }
          }
        }
        // 复用槽位曾挂过超分、而本次未成功预挂载（用户关闭超分或命中冷缓存
        // ArtCNN）时，立即清掉旧滤镜/着色器与 2× 纹理覆盖，防止跨集串味。
        if (_isWindowsPlatform &&
            _superResolutionSupported &&
            reusedSlot &&
            slotHadSr &&
            preappliedSr == null) {
          await _srRuntime.clearPreloadPlayer(
            player: activePlayer,
            videoController: activeController,
          );
          if (superseded()) {
            return false;
          }
        }
        return true;
      }

      if (_isDesktopPlatform) {
        if (!await openDesktopSlot(allowReuse: true)) {
          return;
        }
      } else {
        widget.environment.diagnosticSink?.record(
          'player_preload_start',
          <String, Object>{
            'episode': next,
            'reused_slot': false,
          },
        );
        final VideoOutputMode preloadMode =
            preloadOutputModeForPlatform(defaultTargetPlatform);
        final PlayerBundle created = widget.environment.createPlayer(
          videoOutputConfiguration(preloadMode),
          role: PlayerRole.preload,
          outputMode: preloadMode,
        );
        player = created.player;
        probe = created.probe;
        controller = created.controller;
        if (controller == null) {
          _preloadFailedEpisode = next;
          probe?.note('player_preload_fail', <String, Object>{
            'failure': PlayerOpenFailure.noOutput,
          });
          return;
        }
        final Player activePlayer = player!;
        await activePlayer.setVolume(0);
        await activePlayer.setRate(preloadRate);
        if (bundle.hasKey) {
          await (activePlayer.platform as dynamic).setProperty(
            'demuxer-lavf-o',
            buildDemuxerLavfOptions(
              activePlayer,
              decryptionKeyHex: bundle.contentKeyHex,
            ),
          );
        }
        await (activePlayer.platform as dynamic).setProperty('user-agent', userAgent);
        await applyExternalAudioTrack(activePlayer, bundle);
        if (superseded()) {
          return;
        }
        // 安卓：先暂停开流（play:false），等解出首帧尺寸与时长才算备好。
        // 等不到就抛超时走 catch 记失败集号，回退暖片头/冷开流的原链路，
        // 不把一帧未出的播放器提升上来假装无缝（issue #149）。
        await activePlayer.open(preloadMedia, play: false);
        final deadline = Stopwatch()..start();
        const readyTimeout = Duration(seconds: 5);
        while (!preloadFirstFrameReady(
          width: activePlayer.state.width ?? 0,
          height: activePlayer.state.height ?? 0,
          duration: activePlayer.state.duration,
        )) {
          if (superseded()) return;
          if (deadline.elapsed >= readyTimeout) {
            probe?.note('player_preload_timeout', <String, Object>{
              'elapsed_s': deadline.elapsed.inSeconds,
            });
            throw TimeoutException('片头首帧超时');
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        if (superseded()) {
          return;
        }
      }
      // 桌面端真·主动静音预热：在主画面仍有充裕剩余时长时，让预加载播放器
      // 静音短跑 3~4 帧拉热硬解管线、D3D11 渲染表面池与 WASAPI 音频流，
      // 再精准回零；仅在临近片尾窗口才保留 `audio-stream-silence=yes`，
      // 避免整集提前常驻或暂停期间持续占用系统音频会话。
      // 外挂音轨 / 加密 DASH 分片流跳过回零 seek 预热，避免内置 libmpv 命中
      // FFmpeg CENC seek 异常导致未挂日志监听前断音或提前 EOF。
      bool warmed = false;
      bool silenceActive = false;
      if (_isDesktopPlatform && kEnableDesktopActiveWarmup) {
        Future<void> configureColdStandbyAudio(Player activePlayer) async {
          final bool keepSilence = _shouldKeepPreloadAudioSilence(
            _player,
            preloadReady: true,
          );
          try {
            await fastSetProperty(activePlayer, 'hr-seek', 'yes');
            if (keepSilence) {
              await fastSetAudioStreamSilence(
                activePlayer,
                true,
                reloadAudio: true,
              );
              silenceActive = true;
            }
          } catch (_) {}
        }

        final Player? mainPlayer = _player;
        final Duration mainRemaining =
            mainPlayer != null && mainPlayer.state.duration > Duration.zero
            ? mainPlayer.state.duration - mainPlayer.state.position
            : Duration.zero;
        final bool keepSilenceNow = _shouldKeepPreloadAudioSilence(
          mainPlayer,
          preloadReady: true,
        );
        final bool allowActiveWarmup = shouldWarmUpDesktopPreload(
          hasAudioTrack: bundle.hasAudioTrack,
          hasContentKey: bundle.hasKey,
          isDash: chosen.dash,
        );
        if (allowActiveWarmup &&
            mainRemaining >= kDesktopWarmupMinMainRemaining) {
          final DesktopWarmupOutcome outcome = await runDesktopPreloadWarmup(
            player: player!,
            isCancelled: superseded,
            keepAudioSilence: keepSilenceNow,
          );
          if (outcome == DesktopWarmupOutcome.cancelled || superseded()) {
            return;
          }
          switch (outcome) {
            case DesktopWarmupOutcome.warmed:
              warmed = true;
              silenceActive = keepSilenceNow;
            case DesktopWarmupOutcome.settledAtZero:
              await configureColdStandbyAudio(player!);
              if (superseded()) {
                return;
              }
            case DesktopWarmupOutcome.needsFreshSlot:
              // 预热两次回零仍未停稳：销毁当前槽并重建一次普通零 seek 待命，
              // 兑现预热失败不阻塞正常预加载、不记失败集号的契约。
              debugPrint(
                '[player] 预加载预热回零未停稳（${player!.state.position.inMilliseconds}ms），'
                '销毁当前槽并退回普通零 seek 待命',
              );
              final PreloadSuperResolutionState? brokenSr = preappliedSr;
              preappliedSr = null;
              _srRuntime.releasePreloadState(brokenSr);
              if (brokenSr != null && brokenSr.failed) {
                await _srRuntime.waitPreloadCleanup(brokenSr);
              }
              probe?.release();
              probe = null;
              final Player brokenPlayer = player!;
              player = null;
              controller = null;
              reusedSlot = false;
              slotHadSr = false;
              reusedVideoKey = null;
              await _stopAndDisposePreload(
                brokenPlayer,
                silenceActive: true,
              );
              if (superseded()) {
                return;
              }
              if (!await openDesktopSlot(allowReuse: false)) {
                return;
              }
              await configureColdStandbyAudio(player!);
              if (superseded()) {
                return;
              }
            case DesktopWarmupOutcome.cancelled:
              return;
          }
        } else {
          await configureColdStandbyAudio(player!);
          if (superseded()) {
            return;
          }
        }
      }
      final Player readyPlayer = player!;
      final VideoController readyController = controller!;
      if (preappliedSr != null) {
        if (isPreloadSrStale(preappliedSr!)) {
          await _srRuntime.cancelPreloadSuperResolution(
            player: readyPlayer,
            videoController: readyController,
            state: preappliedSr!,
          );
          preappliedSr = null;
          if (superseded()) {
            return;
          }
        } else {
          final bool srHealthy = await _srRuntime.verifyPreloadSuperResolution(
            player: readyPlayer,
            videoController: readyController,
            state: preappliedSr!,
          );
          if (superseded()) {
            return;
          }
          if (!srHealthy) {
            preappliedSr = null;
          }
          if (preappliedSr != null && isPreloadSrStale(preappliedSr!)) {
            await _srRuntime.cancelPreloadSuperResolution(
              player: readyPlayer,
              videoController: readyController,
              state: preappliedSr!,
            );
            preappliedSr = null;
            if (superseded()) {
              return;
            }
          }
        }
      }
      // 预热与超分复查为异步等待：入槽前复核当前是否仍允许维持静音流，
      // 避免期间暂停、老板键、息屏、回拖或关连播导致静音会话残留。
      if (silenceActive &&
          !_shouldKeepPreloadAudioSilence(_player, preloadReady: true)) {
        silenceActive = false;
        try {
          await fastSetAudioStreamSilence(
            readyPlayer,
            false,
            reloadAudio: true,
          );
        } catch (_) {}
        if (superseded()) {
          return;
        }
        if (preappliedSr != null && isPreloadSrStale(preappliedSr!)) {
          await _srRuntime.cancelPreloadSuperResolution(
            player: readyPlayer,
            videoController: readyController,
            state: preappliedSr!,
          );
          preappliedSr = null;
          if (superseded()) {
            return;
          }
        }
      }
      _preloadVideoKey =
          reusedVideoKey ?? GlobalKey(debugLabel: 'player.video.preload');
      _preloadPlayer = readyPlayer;
      _preloadController = readyController;
      _preloadEpisode = next;
      _preloadBundle = bundle;
      _preloadStream = chosen;
      _preloadAppliedRate = preloadRate;
      _preloadSrState = preappliedSr;
      _preloadWarmed = warmed;
      _preloadReusedSlot = reusedSlot;
      _preloadSilenceArmToken++;
      _preloadSilenceFailedPlayer = null;
      _preloadSilenceActive = silenceActive;
      _preloadProbe = probe;
      preappliedSr = null;
      probe = null;
      player = null; // 所有权交给预加载字段
      // 预加载中途用户可能修改了倍速，入槽瞬间立即对齐，交接期免再下发。
      if (_preloadAppliedRate != _rate && _preloadPlayer != null) {
        _preloadAppliedRate = _rate;
        unawaited(
          fastSetRate(_preloadPlayer!, _rate).catchError((Object _) {}),
        );
      }
      _preloadProbe?.note('player_preload_ready', <String, Object>{
        'episode': next,
        'warmed': warmed,
        'reused_slot': reusedSlot,
      });
      if (mounted) {
        setState(() {});
      }
    } catch (error) {
      // 预加载失败不打扰正片：片尾仍走原来的重新 open 路径。
      if (!superseded()) _preloadFailedEpisode = next;
      probe?.note('player_preload_fail', <String, Object>{
        'failure': PlayerOpenFailure.exception,
      });
      debugPrint('[player] 下一集预加载失败: ${_externalSource ? error.runtimeType : error}');
    } finally {
      _srRuntime.releasePreloadState(preappliedSr);
      final Player? leftover = player;
      if (leftover != null) {
        await _stopAndDisposePreload(leftover, silenceActive: true);
      }
      probe?.release();
      _preloading = false;
    }
  }

  bool get _preloadReady =>
      _preloadPlayer != null &&
      _preloadController != null &&
      _isBundleFresh(_preloadBundle) &&
      shouldPromotePreload(
        hasPreload: true,
        preloadEpisode: _preloadEpisode,
        currentEpisode: _episode,
      );

  /// 取消在途的微抢跑计时器与门控切屏；若预加载播放器已被微抢跑或 EOF 门控
  /// 提前拉起，按需立即静音暂停并回收/释放，同时结束连播过渡态，防止后台幽灵
  /// 出声或控制层长期被压制。
  void _cancelSeamlessHandoff({bool disposePreloadIfIgnited = false}) {
    _preRollScheduler.cancel();
    _handoffGate?.cancel();
    _handoffGate = null;
    _handoffWatch = null;
    final bool wasIgnited = _preRollIgnited || _handoffCommitting;
    final bool wasWarmupPromote = _promoteAfterAudioWarmup;
    final bool wasActive = isSeamlessHandoffPending(
      preRollIgnited: _preRollIgnited,
      handoffCommitting: _handoffCommitting,
      promoteAfterAudioWarmup: _promoteAfterAudioWarmup,
    );
    _preRollIgnited = false;
    _handoffCommitting = false;
    _promoteAfterAudioWarmup = false;
    _promoteGateAfterAudioWarmup = false;
    if (wasWarmupPromote) {
      _promoteWaitToken++;
    }
    if (wasActive) {
      _endAutoAdvanceTransition();
    }
    if (wasIgnited && disposePreloadIfIgnited) {
      final Player? pre = _preloadPlayer;
      if (pre != null && !_preloadAudioWarmup.isBusy(pre)) {
        unawaited(fastSetVolume(pre, 0).catchError((Object _) {}));
        unawaited(fastPause(pre).catchError((Object _) {}));
      }
      _disposePreload(recycle: true);
      if (mounted && !_disposing) {
        setState(() {});
      }
    }
  }

  /// 片尾最后 800ms 窗口内安排单次微抢跑计时器（提前约 85ms 点火下一集）。
  void _maybeSchedulePreRoll(Player player, Duration position) {
    if (!mounted || !identical(player, _player)) {
      return;
    }
    final Player? preload = _preloadPlayer;
    final bool eligible =
        _preloadReady &&
        preload != null &&
        _autoAdvanceExpected &&
        !_preloadAudioWarmup.isBusy(preload) &&
        !_preRollIgnited &&
        !_handoffCommitting &&
        !_promoteAfterAudioWarmup &&
        !_loading &&
        !_switchingQuality &&
        !_miniPlayer &&
        !_scrubbing &&
        !_holdSpeedActive &&
        _swipeDirection == 0 &&
        _swipeDy == 0 &&
        !_swipeController.isAnimating &&
        _cast == null &&
        player.state.playing &&
        !player.state.buffering &&
        !player.state.completed;
    _preRollScheduler.update(
      eligible: eligible,
      position: position,
      duration: player.state.duration,
      rate: _rate,
      onIgnite: _ignitePreRoll,
    );
  }

  /// 片尾精准微抢跑：静音唤醒隐藏在底层的预加载播放器，等其首次产生真实
  /// 进度推进后再原子切屏并开声，抵消 MP4 时长余量、EOF 回调与音频唤醒延迟。
  void _ignitePreRoll() {
    if (!mounted ||
        !_preloadReady ||
        !_autoAdvanceExpected ||
        _preRollIgnited ||
        _handoffCommitting ||
        _promoteAfterAudioWarmup ||
        _loading ||
        _switchingQuality ||
        _miniPlayer ||
        _scrubbing ||
        _holdSpeedActive ||
        _swipeDirection != 0 ||
        _swipeDy != 0 ||
        _swipeController.isAnimating ||
        _cast != null ||
        !_playing) {
      return;
    }
    final Player? currentPlayer = _player;
    if (currentPlayer == null ||
        !currentPlayer.state.playing ||
        currentPlayer.state.buffering ||
        currentPlayer.state.completed) {
      return;
    }
    final Player? nextPlayer = _preloadPlayer;
    if (nextPlayer == null || _preloadAudioWarmup.isBusy(nextPlayer)) {
      return;
    }
    _preRollIgnited = true;
    _handoffWatch = Stopwatch()..start();
    _startAutoAdvanceTransition();
    _lastFrame?.dispose();
    _lastFrame = null;
    _freezeFrame?.dispose();
    _freezeFrame = null;
    _hideControlsNow();
    if (_preloadAppliedRate != _rate) {
      _preloadAppliedRate = _rate;
      unawaited(fastSetRate(nextPlayer, _rate).catchError((Object _) {}));
    }
    // 抢跑期维持静音避免与上一集尾声重叠；首帧流动或旧集 EOF 瞬间开声。
    unawaited(fastPlay(nextPlayer).catchError((Object _) {}));
    final HandoffGate gate = HandoffGate(timeout: kPreRollGateTimeout);
    _handoffGate?.cancel();
    _handoffGate = gate;
    gate.start(
      player: nextPlayer,
      requireDelta: _preloadWarmed || nextPlayer.state.position > Duration.zero,
      onCommit: () {
        if (!mounted || !identical(_handoffGate, gate)) {
          return;
        }
        _handoffGate = null;
        _commitPromotedPreload(fromPreRoll: true);
      },
    );
  }

  void _disposePreload({bool recycle = false}) {
    _cancelSeamlessHandoff(disposePreloadIfIgnited: false);
    _preloadGeneration++;
    final Player? player = _preloadPlayer;
    final VideoController? controller = _preloadController;
    final PlayerProbe? probe = _preloadProbe;
    final GlobalKey key = _preloadVideoKey;
    final PreloadSuperResolutionState? preloadSr = _preloadSrState;
    final bool hadSr = preloadSr != null;
    final bool silenceActive = _preloadSilenceActive;
    _srRuntime.releasePreloadState(preloadSr);
    final Future<void>? pendingSrCleanup =
        preloadSr != null && preloadSr.failed
        ? _srRuntime.waitPreloadCleanup(preloadSr)
        : null;
    _preloadPlayer = null;
    _preloadController = null;
    _preloadEpisode = null;
    _preloadBundle = null;
    _preloadStream = null;
    _preloadAppliedRate = null;
    _preloadSrState = null;
    _preloadWarmed = false;
    _preloadReusedSlot = false;
    _preloadSilenceArmToken++;
    _preloadSilenceFailedPlayer = null;
    _promoteAfterAudioWarmup = false;
    _promoteGateAfterAudioWarmup = false;
    _promoteWaitToken++;
    _preloadSilenceActive = false;
    _preloadVideoKey = GlobalKey(debugLabel: 'player.video.preload');
    _preloadProbe = null;
    if (player == null) {
      probe?.release();
      return;
    }
    final Future<void>? pendingAudioCleanup =
        _preloadAudioWarmup.isBusy(player)
        ? _preloadAudioWarmup.waitForIdle(player)
        : null;
    final Future<void>? pendingCleanup =
        pendingSrCleanup != null && pendingAudioCleanup != null
        ? Future.wait<void>(<Future<void>>[
            pendingSrCleanup,
            pendingAudioCleanup,
          ])
        : (pendingSrCleanup ?? pendingAudioCleanup);
    if (recycle &&
        _desktopPoolEnabled &&
        !_miniPlayer &&
        !_switchingQuality &&
        !_disposing &&
        controller != null) {
      if (pendingAudioCleanup == null) {
        unawaited(fastSetVolume(player, 0).catchError((Object _) {}));
        unawaited(fastPause(player).catchError((Object _) {}));
      }
      _recycleToStandbySlot(
        player: player,
        controller: controller,
        probe: probe,
        videoKey: key,
        hadSuperResolution: hadSr,
        audioSilenceActive: silenceActive,
        pendingCleanup: pendingCleanup,
      );
      return;
    }
    probe?.release();
    unawaited(
      _stopAndDisposePreload(
        player,
        silenceActive: silenceActive,
        pendingCleanup: pendingCleanup,
      ),
    );
  }

  /// 先等在途预热/超分清理落完，再 await stop 与 dispose，防止异步命令竞争。
  Future<void> _stopAndDisposePreload(
    Player player, {
    bool silenceActive = false,
    Future<void>? pendingCleanup,
  }) async {
    if (pendingCleanup != null) {
      try {
        await pendingCleanup;
      } catch (_) {}
    }
    if (silenceActive) {
      try {
        await fastSetProperty(player, 'audio-stream-silence', 'no');
      } catch (_) {}
    }
    try {
      await fastStop(player);
    } catch (_) {}
    try {
      await player.dispose();
    } catch (_) {}
  }

  /// 启动预加载播放器提升：
  /// - 自动连播（`gateFirstMotion: true`）：先保持旧画面在顶层，无锁并行下发
  ///   `setVolume` + `play`，等新集首次产生真实进度推进（或 100ms 兜底）再原子
  ///   切上屏，彻底避免把静止的第 0 帧提前切到前景；
  /// - 手动切集（`gateFirstMotion: false`）：立即切屏并起播，响应零拖沓。
  void _promotePreload({bool gateFirstMotion = false}) {
    final Player? nextPlayer = _preloadPlayer;
    if (nextPlayer == null ||
        _preloadController == null ||
        _preloadEpisode == null) {
      return;
    }
    final PreloadPromoteAction action = resolvePreloadPromoteAction(
      handoffCommitting: _handoffCommitting,
      preRollIgnited: _preRollIgnited,
      gateFirstMotion: gateFirstMotion,
      audioWarmupBusy: _preloadAudioWarmup.isBusy(nextPlayer),
      isDesktop: _isDesktopPlatform,
      position: nextPlayer.state.position,
      buffering: nextPlayer.state.buffering,
    );
    switch (action) {
      case PreloadPromoteAction.ignoreDuplicateHandoff:
        return;
      case PreloadPromoteAction.commitActiveHandoff:
        _handoffGate?.cancel();
        _handoffGate = null;
        final bool wasPreRoll = _preRollIgnited;
        unawaited(fastPlay(nextPlayer).catchError((Object _) {}));
        _commitPromotedPreload(fromPreRoll: wasPreRoll);
        return;
      case PreloadPromoteAction.waitAndSettleAudio:
        if (!_promoteAfterAudioWarmup) {
          _promoteAfterAudioWarmup = true;
          _promoteGateAfterAudioWarmup = gateFirstMotion;
        } else if (!gateFirstMotion) {
          _promoteGateAfterAudioWarmup = false;
        }
        final int waitToken = ++_promoteWaitToken;
        unawaited(_promoteWhenAudioWarmupIdle(nextPlayer, waitToken));
        return;
      case PreloadPromoteAction.startPromote:
        break;
    }
    _preRollScheduler.cancel();
    _handoffGate?.cancel();
    _handoffGate = null;
    _handoffWatch ??= Stopwatch()..start();
    if (_preloadAppliedRate != _rate) {
      _preloadAppliedRate = _rate;
      unawaited(fastSetRate(nextPlayer, _rate).catchError((Object _) {}));
    }
    // 绕开 media_kit 全局静态锁下发音量与起播（同一 mpv ctx 内 FIFO 保证
    // 先设音量再解除暂停），且全平台预加载均已停在第 0 帧，不再调用会冲毁
    // 解码管线的 `seek(Duration.zero)`。
    unawaited(fastSetVolume(nextPlayer, _playerGain).catchError((Object _) {}));
    unawaited(fastPlay(nextPlayer).catchError((Object _) {}));
    if (!gateFirstMotion) {
      _commitPromotedPreload(fromPreRoll: false);
      return;
    }
    _handoffCommitting = true;
    final HandoffGate gate = HandoffGate(timeout: kHandoffGateTimeout);
    _handoffGate = gate;
    gate.start(
      player: nextPlayer,
      requireDelta: _preloadWarmed || nextPlayer.state.position > Duration.zero,
      onCommit: () {
        if (!mounted || !identical(_handoffGate, gate)) {
          return;
        }
        _handoffGate = null;
        _commitPromotedPreload(fromPreRoll: false);
      },
    );
  }

  /// 等待同一预加载实例上仍在途的静音预热或取消清理任务彻底退出，再复核
  /// 切集请求有效性并在同一实例串行队列内补做回零停稳校验，防止旧预热迟到
  /// 把新主播放器静音/暂停、并发切集发出过期 seek(0) 或带着非零位置提升。
  Future<void> _promoteWhenAudioWarmupIdle(
    Player nextPlayer,
    int waitToken,
  ) async {
    await _preloadAudioWarmup.waitForIdle(nextPlayer);
    bool isRequestCurrent() =>
        mounted &&
        waitToken == _promoteWaitToken &&
        _promoteAfterAudioWarmup &&
        _cast == null &&
        !_switchingQuality;
    if (!mounted ||
        waitToken != _promoteWaitToken ||
        !_promoteAfterAudioWarmup) {
      return;
    }
    if (_cast != null || _switchingQuality) {
      _promoteAfterAudioWarmup = false;
      _promoteGateAfterAudioWarmup = false;
      return;
    }
    if (!identical(_preloadPlayer, nextPlayer) || !_preloadReady) {
      _promoteAfterAudioWarmup = false;
      _promoteGateAfterAudioWarmup = false;
      _playNext();
      return;
    }
    if (_isDesktopPlatform &&
        (nextPlayer.state.position > kDesktopWarmupZeroTolerance ||
            nextPlayer.state.buffering)) {
      final bool settled = await _preloadAudioWarmup.run<bool>(
        nextPlayer,
        () => settlePreloadPlayerAtZero(
          player: nextPlayer,
          isCancelled: () =>
              !isRequestCurrent() || !identical(_preloadPlayer, nextPlayer),
        ),
      );
      if (!mounted ||
          waitToken != _promoteWaitToken ||
          !_promoteAfterAudioWarmup) {
        return;
      }
      if (_cast != null || _switchingQuality) {
        _promoteAfterAudioWarmup = false;
        _promoteGateAfterAudioWarmup = false;
        return;
      }
      if (!settled ||
          !identical(_preloadPlayer, nextPlayer) ||
          !_preloadReady ||
          nextPlayer.state.position > kDesktopWarmupZeroTolerance ||
          nextPlayer.state.buffering) {
        _promoteAfterAudioWarmup = false;
        _promoteGateAfterAudioWarmup = false;
        if (identical(_preloadPlayer, nextPlayer)) {
          _disposePreload(recycle: false);
        }
        _playNext();
        return;
      }
    }
    final bool gate = _promoteGateAfterAudioWarmup;
    _promoteAfterAudioWarmup = false;
    _promoteGateAfterAudioWarmup = false;
    _promotePreload(gateFirstMotion: gate);
  }

  /// 原子完成预加载播放器接管：复用原有 `VideoState`（零重建）、静音旧路、
  /// 热接管超分管线，桌面端把旧播放器回收进 Ping-Pong 待机槽免销毁重建，
  /// 并把进度落盘延后到切屏完成之后，不阻塞本帧渲染。
  void _commitPromotedPreload({required bool fromPreRoll}) {
    final Player? nextPlayer = _preloadPlayer;
    final VideoController? nextController = _preloadController;
    final int? nextEpisode = _preloadEpisode;
    final PlaybackBundle? bundle = _preloadBundle;
    final StreamInfo? stream = _preloadStream;
    final PreloadSuperResolutionState? preappliedSr = _preloadSrState;
    final bool wasWarmed = _preloadWarmed;
    final bool wasReusedSlot = _preloadReusedSlot;
    final bool hadSilence = _preloadSilenceActive;
    final int handoffMs = _handoffWatch?.elapsedMilliseconds ?? 0;
    _handoffWatch = null;
    if (nextPlayer == null || nextController == null || nextEpisode == null) {
      _preRollIgnited = false;
      _handoffCommitting = false;
      return;
    }
    // 作废仍在途的旧集 `_boot` / 季末切季任务，防止恢复回调回写旧集并操作已回收槽位。
    final int promotedToken = ++_bootToken;
    final EpisodeInfo? info = _episodeByNumber(nextEpisode);
    _recovery.reset();
    _health.reset();
    _autoAdvanceTimeout?.cancel();
    _autoAdvanceTimeout = null;
    _cancelFreezeFrameRelease();
    _preRollIgnited = false;
    _handoffCommitting = false;
    _preRollScheduler.reset();
    _clearCencRecoverGuard();
    _lastKnownPosition = Duration.zero;
    _pendingSeekTarget = null;
    _pendingSeekTargetAt = null;

    // 抢跑路径在此瞬间同步开新声、收旧声，消除两集交界串音与间隙。
    if (fromPreRoll) {
      unawaited(
        fastSetVolume(nextPlayer, _playerGain).catchError((Object _) {}),
      );
    }
    final Player? oldPlayer = _player;
    final VideoController? oldController = _controller;
    final PlayerProbe? oldProbe = _probe;
    final GlobalKey oldVideoKey = _mainVideoKey;
    final bool oldHadSr =
        _superResolutionSupported &&
        oldPlayer != null &&
        (_srRuntime.mayHaveEffectsOn(oldPlayer) ||
            _srMode != SuperResolutionMode.off);
    final bool oldHadSilence =
        oldPlayer != null &&
        (identical(_silenceResetPlayer, oldPlayer) ||
            identical(_mainSilencePendingReloadPlayer, oldPlayer));
    if (oldHadSilence) {
      _silenceResetTimer?.cancel();
      _silenceResetTimer = null;
      if (identical(_silenceResetPlayer, oldPlayer)) {
        _silenceResetPlayer = null;
      }
      if (identical(_mainSilencePendingReloadPlayer, oldPlayer)) {
        _mainSilencePendingReloadPlayer = null;
      }
    }
    if (oldPlayer != null) {
      unawaited(fastSetVolume(oldPlayer, 0).catchError((Object _) {}));
      unawaited(fastPause(oldPlayer).catchError((Object _) {}));
    }

    // 捕获旧集与新集进度快照并延后 350ms 合批落盘：避免切集当帧在 Windows
    // 主线程同步 fsync 拖慢首帧提交。
    final List<WatchSnapshot> pendingSnapshots = <WatchSnapshot>[];
    if (_cast == null && !_loading && _error == null && oldPlayer != null) {
      final int oldPos = oldPlayer.state.position.inSeconds;
      final int oldDur = oldPlayer.state.duration.inSeconds;
      if (oldPos > 0 || oldDur > 0) {
        pendingSnapshots.add(
          snapshotFromDrama(
            _activeDrama,
            episodeNumber: _episode,
            episodeTitle: _titleForEpisode(_episode),
            progressSeconds: oldDur > 0 && fromPreRoll ? oldDur : oldPos,
            durationSeconds: oldDur,
          ),
        );
      }
    }
    final int nextDur = nextPlayer.state.duration.inSeconds;
    if (_cast == null && nextDur > 0) {
      pendingSnapshots.add(
        snapshotFromDrama(
          _activeDrama,
          episodeNumber: nextEpisode,
          episodeTitle: _titleForEpisode(nextEpisode),
          progressSeconds: nextPlayer.state.position.inSeconds,
          durationSeconds: nextDur,
        ),
      );
    }
    _lastProgressWriteAt = 0;

    _castHadOpenErrorSub = false;
    _cancelCachedOpenErrorSub();
    final PlayerProbe? promoted = _preloadProbe;
    final GlobalKey promotedKey = _preloadVideoKey;
    _preloadProbe = null;
    _preloadPlayer = null;
    _preloadController = null;
    _preloadEpisode = null;
    _preloadBundle = null;
    _preloadStream = null;
    _preloadAppliedRate = null;
    _preloadSrState = null;
    _preloadWarmed = false;
    _preloadReusedSlot = false;
    _preloadSilenceArmToken++;
    _preloadSilenceFailedPlayer = null;
    _promoteAfterAudioWarmup = false;
    _promoteGateAfterAudioWarmup = false;
    _promoteWaitToken++;
    _preloadSilenceActive = false;
    _preloadVideoKey = GlobalKey(debugLabel: 'player.video.preload');
    // 已提升的这一集不再走暖片头开流，挂着的回环服务随提升关掉（issue #149）。
    _cancelNextHead();
    final bool recycleOld =
        _desktopPoolEnabled &&
        !_loading &&
        !_miniPlayer &&
        !_switchingQuality &&
        !_disposing &&
        oldPlayer != null &&
        oldController != null;
    if (!recycleOld) {
      // 旧主播放器的探针随它一起结束，这一路从现在起是新的主播放器。
      _releaseProbe();
    }
    _probe = promoted;
    promoted?.setRole(PlayerRole.main);
    promoted?.note('player_preload_promote', <String, Object>{
      'episode': nextEpisode,
      'preroll': fromPreRoll,
      'warmed': wasWarmed,
      'reused_slot': wasReusedSlot,
      'handoff_ms': handoffMs,
    });
    _lastFrame?.dispose();
    _lastFrame = null;
    _freezeFrame?.dispose();
    _freezeFrame = null;
    if (_swipeDirection != 0 || _swipeDy != 0 || _swipeController.isAnimating) {
      ++_swipeToken;
      _swipeController.stop();
    }
    setState(() {
      _mainVideoKey = promotedKey;
      _player = nextPlayer;
      _controller = nextController;
      _episode = nextEpisode;
      _bundle = bundle;
      _currentStream = stream;
      _resolvedEpisodeId = info?.id ?? '';
      _preferredDefinition = stream?.definition ?? _preferredDefinition;
      _loading = false;
      _error = null;
      _errorPosition = null;
      _openedSeriesId = _seriesId;
      _openedEpisode = nextEpisode;
      _autoAdvanceTransition = false;
      _playing = true;
      _swipeDy = 0;
      _swipeDirection = 0;
    });
    _switchKeepsControlsHidden = false;
    _pendingControlsReveal?.cancel();
    _pendingControlsReveal = null;
    _hideControlsNow();
    if (_controlsLocked) {
      _scheduleUnlockHide();
    }
    if (hadSilence) {
      _scheduleMainSilenceReset(nextPlayer);
    }
    _listenCompleted(nextPlayer);
    _observeProgress(nextPlayer);
    _listenPlayerLog(nextPlayer);
    _attachOneShotOpenErrorSub(
      player: nextPlayer,
      token: promotedToken,
      bundle: bundle,
      stream: stream,
      logTag: '预加载提升流出错',
      resolveResumeFrom: () => _cencResumePosition(nextPlayer),
      resolvePlayWhenReady: () => nextPlayer.state.playing || _playing,
    );
    if (_superResolutionSupported) {
      // 先取消旧播放器可能挂着的后台编译，避免 setMediaContext 用新流地址
      // 启动一次旧播放器的无用编译；随后 attachPlayer 按预挂结果直接接管。
      _srRuntime.cancelBackgroundCompile();
      final String promotedMedia = stream?.url ?? '';
      final bool promotedLocal = promotedMedia.startsWith('file:');
      _srRuntime.setMediaContext(
        media: promotedMedia,
        headers: stream?.httpHeaders ?? const <String, String>{},
        extraOptions: <String, String>{
          if (!promotedLocal && promotedMedia.isNotEmpty)
            'user-agent': stream?.httpHeaders?['User-Agent'] ?? kCdnUserAgent,
          if (bundle?.hasKey == true)
            'demuxer-lavf-o': 'decryption_key=${bundle!.contentKeyHex}',
        },
      );
    }
    final Future<void>? oldSrPending =
        recycleOld && _superResolutionSupported
            ? _srRuntime.waitPendingTasks()
            : null;
    _attachSuperResolution(
      nextPlayer,
      nextController,
      expectPlaying: true,
      allowAutoPause: false,
      preapplied: preappliedSr,
    );
    _scheduleDeferredProgress(pendingSnapshots);
    // 安卓兜底：提升后截一帧验真出帧，全黑就回退 embed 重开（#149）。
    // 真机验证为零黑帧时这条只多截一次图；纹理路在某些机型/驱动上出不来
    // 画面时靠它收场，而不是让用户整集看黑屏。
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_checkPromotedFrame(nextPlayer, nextEpisode, promotedToken));
    }
    if (info != null) {
      unawaited(_loadDanmaku(info.id));
    }
    // 本集经暖片头进场时挂在 _activeHead 上的回环服务随上一集播放器一并关掉；
    // 先捕获局部再置空字段，避免延迟回调关掉新集的头缓存。
    final EpisodeHeadCache? staleHead = _activeHead;
    _activeHead = null;
    // 与 _boot 对齐：提升进入新集后，片尾暖存回退要能重新启动（#149）。
    _headPrefetchAttempted = false;
    // 桌面端回收旧播放器到 Ping-Pong 待机槽（仅 200ms 后无锁 `fastStop`，
    // 不销毁 D3D11/mpv_render_context，零阻塞新集渲染线程）；非桌面端维持原
    // 延迟销毁释放策略。
    if (recycleOld) {
      _recycleToStandbySlot(
        player: oldPlayer,
        controller: oldController,
        probe: oldProbe,
        videoKey: oldVideoKey,
        hadSuperResolution: oldHadSr,
        audioSilenceActive: oldHadSilence,
        stopDelay: const Duration(milliseconds: 200),
        staleHead: staleHead,
        pendingCleanup: oldSrPending,
      );
    } else if (oldPlayer != null) {
      Future<void>.delayed(const Duration(milliseconds: 300), () async {
        if (oldHadSilence) {
          try {
            await fastSetProperty(oldPlayer, 'audio-stream-silence', 'no');
          } catch (_) {}
        }
        try {
          await fastStop(oldPlayer);
        } catch (_) {}
        try {
          await oldPlayer.dispose();
        } catch (_) {}
        unawaited(staleHead?.close());
      });
    } else {
      unawaited(staleHead?.close());
    }
    unawaited(_prefetchNext());
  }

  /// 提升后黑帧兜底（issue #149）：第二路纹理播放器在模拟器与个别驱动上
  /// 会「进度正常推进、画面全黑」。判定必须同时满足：正在播放、没在缓冲、
  /// 进度已过 1 秒（真黑帧的特征），且间隔 700ms 两次采样都黑——单次采样
  /// 会把片头淡入/夜戏暗场误判成黑帧，还会误关整场无缝切集。截图本身
  /// 失败时放弃判定，绝不凭一次失败误杀正常画面。守卫带上启动令牌与
  /// 加载/投屏状态：prev→next 往返后同一播放器会被 _boot 重新开流，
  /// 只查实例与集号会把旧判定套到新流上。
  Future<void> _checkPromotedFrame(Player player, int episode, int token) async {
    bool stillCurrent() =>
        mounted &&
        identical(_player, player) &&
        _episode == episode &&
        _cast == null &&
        !_loading &&
        token == _bootToken;
    bool playingWithProgress() =>
        player.state.playing &&
        !player.state.buffering &&
        player.state.position > const Duration(seconds: 1);

    Future<bool> sampleBlack() async {
      try {
        return await _frameLooksBlack(player);
      } catch (_) {
        return false; // 截图/解码失败不判定，避免误回退。
      }
    }

    await Future<void>.delayed(const Duration(milliseconds: 1200));
    if (!stillCurrent() || !playingWithProgress()) return;
    // 硬解探针（issue #150）：配置写明硬解不等于实际硬解——个别设备/
    // 编码会落回软解，整集软解正是当初关门禁的原因。明确读到软解
    // 就走与黑帧同一条回退链并关本场预加载，不让用户整集扛着跑。
    String? hwdecCurrent;
    try {
      final dynamic value =
          await (player.platform as dynamic).getProperty('hwdec-current');
      hwdecCurrent = value?.toString();
    } catch (_) {
      hwdecCurrent = null; // 读不到按未知放行，不误判。
    }
    if (!stillCurrent()) return;
    if (!hardDecodeAccepted(hwdecCurrent)) {
      debugPrint('[player] 提升后实际软解（hwdec-current=$hwdecCurrent），回退 embed 链路');
      _texturePreloadDisabled = true;
      _disposePreload();
      _probe?.note('player_hwdec_soft_fallback', <String, Object>{
        'episode': episode,
      });
      unawaited(_rebuildAfterTextureBlack(player));
      return;
    }
    if (!await sampleBlack() || !stillCurrent()) return;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (!stillCurrent() || !playingWithProgress()) return;
    if (!await sampleBlack() || !stillCurrent()) return;
    debugPrint('[player] 提升后纹理帧全黑，回退 embed 链路');
    _texturePreloadDisabled = true;
    _disposePreload();
    _probe?.note('player_texture_black_fallback', <String, Object>{
      'episode': episode,
    });
    unawaited(_rebuildAfterTextureBlack(player));
  }

  /// 截一帧并判它是否近乎全黑；拿不到帧返回 false（不判定）。
  ///
  /// 优先截呈现层（RepaintBoundary）：它截的是用户实际看到的合成画面，
  /// 呈现黑屏时必为黑。`player.screenshot()` 截的是解码帧，API 31 模拟器
  /// 实测过——呈现全黑但截图有画面，会漏判。边界捕获失败才回退截图法。
  Future<bool> _frameLooksBlack(Player player) async {
    final BuildContext? boundaryContext = _videoLayerBoundaryKey.currentContext;
    if (boundaryContext != null) {
      final RenderRepaintBoundary? boundary =
          boundaryContext.findRenderObject() as RenderRepaintBoundary?;
      if (boundary != null && !boundary.debugNeedsPaint) {
        final ui.Image image = await boundary.toImage(pixelRatio: 0.25);
        try {
          final ByteData? data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          if (data != null) {
            return frameMostlyBlack(
              rgba: data.buffer.asUint8List(),
              width: image.width,
              height: image.height,
            );
          }
        } finally {
          image.dispose();
        }
      }
    }
    final Uint8List? bytes = await player.screenshot(format: 'image/jpeg');
    if (bytes == null || bytes.isEmpty) return false;
    final ui.Codec codec = await ui.instantiateImageCodec(bytes);
    try {
      final ui.FrameInfo frame = await codec.getNextFrame();
      try {
        final ui.Image image = frame.image;
        final ByteData? data = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        if (data == null) return false;
        return frameMostlyBlack(
          rgba: data.buffer.asUint8List(),
          width: image.width,
          height: image.height,
        );
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  /// 提升后的纹理路已被判黑/软解：销毁它并按提升前主播放器的输出模式
  /// 重建、从当前进度重开本集。与「硬解失败退软解」的重建路径互为镜像。
  /// 不强制 embed：个别设备硬解本身坏死时主路径早已回退 texture
  /// （`_outputMode` 此时为 texture），强行 embed 会在坏硬解上打转。
  Future<void> _rebuildAfterTextureBlack(Player blackPlayer) async {
    if (_textureBlackRebuilding) return;
    final StreamInfo? stream = _currentStream;
    if (stream == null) return;
    _textureBlackRebuilding = true;
    final Duration resume = blackPlayer.state.position;
    final bool wasPlaying = blackPlayer.state.playing;
    try {
      await _completedSub?.cancel();
      _completedSub = null;
      _cancelCachedOpenErrorSub();
      _releaseProbe();
      if (_superResolutionSupported) {
        _srRuntime.cancelBackgroundCompile();
      }
      try {
        await blackPlayer.dispose();
      } catch (_) {
        // 旧播放器销毁失败不阻塞重建（与 [_rebuildWithSoftwareDecode] 一致）。
      }
      // 等待期间若已被其他路径换掉播放器，不再覆盖现场。
      if (!mounted || !identical(_player, blackPlayer)) return;
      _player = null;
      _controller = null;
      if (mounted) {
        setState(() {});
      }
      _buildPlayer(expectPlaying: wasPlaying);
      await _boot(stream: stream, resumeFrom: resume, playWhenReady: wasPlaying);
    } catch (_) {
      // 与软件重建相同的错误态兜底：重建失败时明确报错，不留无提示黑屏。
      final PlayerProbe? probe = _probe;
      if (probe != null) {
        probe.note('player_open_failure', <String, Object>{
          'failure': PlayerOpenFailure.exception,
        });
      } else {
        widget.environment.diagnosticSink?.record(
          'player_open_failure',
          <String, Object>{'failure': PlayerOpenFailure.exception},
        );
      }
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '播放器初始化失败';
          _errorPosition = _player?.state.position;
        });
      }
    } finally {
      _textureBlackRebuilding = false;
    }
  }

  /// 单步 seek（桌面 ←/→ 快捷键用）：在当前位置上叠加
  /// [delta]（正 = 快进、负 = 快退），钳制在 [0, duration]；
  /// 时长未知时忽略。
  void _seekBy(Duration delta) {
    if (_cast != null) {
      return;
    }
    final Player? player = _player;
    if (player == null) {
      return;
    }
    final Duration total = player.state.duration;
    if (total == Duration.zero) {
      return;
    }
    Duration target = player.state.position + delta;
    if (target < Duration.zero) {
      target = Duration.zero;
    }
    if (target > total) {
      target = total;
    }
    _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
    _resetSilenceOnPreload();
    _seekWithCencTracking(player, target);
    if (mounted) {
      setState(() {}); // 刷新中央指示器的时间。
    }
  }

  /// 左右滑调进度：整屏宽的位移 = 整集时长的比例换算，松手提交。
  void _startScrub() {
    final Player? player = _player;
    if (player == null || player.state.duration == Duration.zero) {
      return;
    }
    _cancelSeamlessHandoff(disposePreloadIfIgnited: true);
    _resetSilenceOnPreload();
    _scrubbing = true;
    _cancelControlsHide();
    _scrubTarget = player.state.position;
    setState(() {});
  }

  void _updateScrub(double dx, double width) {
    final Player? player = _player;
    if (player == null || width <= 0) {
      return;
    }
    final Duration total = player.state.duration;
    if (total == Duration.zero) {
      return;
    }
    Duration next = _scrubTarget + total * (dx / width);
    if (next < Duration.zero) {
      next = Duration.zero;
    }
    if (next > total) {
      next = total;
    }
    _scrubTarget = next;
    setState(() {});
  }

  void _endScrub() {
    if (!_scrubbing) {
      return;
    }
    _scrubbing = false;
    final Player? player = _player;
    if (player != null && player.state.duration > Duration.zero) {
      _seekWithCencTracking(player, _scrubTarget);
      _persistProgress(force: true);
    }
    // 拖动结束后重新计时，让控制层回到自动隐藏节奏。
    _scheduleControlsHide();
    setState(() {});
  }

  Widget _buildMiniPlayerControls() {
    final Player? player = _player;
    const TextStyle timeStyle = TextStyle(
      color: Colors.white,
      fontSize: 11,
      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 原生最小短边 180pt（9:16 竖屏小窗最小 180×320）：宽度不足 208pt 时
        // 左右切集键会与居中 ±10s 步进键横向相撞，改在中间区域上下两行排布。
        final bool narrowSkipLayout = constraints.maxWidth < 208;
        Widget buildCenterCapsule({required bool compact}) {
          return DecoratedBox(
            decoration: const ShapeDecoration(
              color: Colors.black54,
              shape: StadiumBorder(),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _GlassSquareButton(
                  icon: Icons.replay_10_rounded,
                  tooltip: '后退 10 秒',
                  onPressed: () => _seekBy(const Duration(seconds: -10)),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: _danmakuPlaying,
                  builder: (context, playing, _) => IconButton(
                    tooltip: playing ? '暂停' : '播放',
                    focusNode: _playButtonFocus,
                    icon: Icon(
                      playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                    iconSize: compact ? 28 : 30,
                    padding: compact ? EdgeInsets.zero : null,
                    constraints: compact
                        ? const BoxConstraints.tightFor(width: 40, height: 40)
                        : null,
                    color: Colors.white,
                    onPressed: _togglePlay,
                  ),
                ),
                _GlassSquareButton(
                  icon: Icons.forward_10_rounded,
                  tooltip: '前进 10 秒',
                  onPressed: () => _seekBy(const Duration(seconds: 10)),
                ),
              ],
            ),
          );
        }

        Widget buildSkipButton({
          required IconData icon,
          required String tooltip,
          required VoidCallback onPressed,
        }) {
          return DecoratedBox(
            decoration: const BoxDecoration(
              color: Colors.black54,
              shape: BoxShape.circle,
            ),
            child: _GlassSquareButton(
              icon: icon,
              tooltip: tooltip,
              onPressed: onPressed,
            ),
          );
        }

        return Stack(
          children: <Widget>[
            const Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[
                        Colors.black38,
                        Colors.transparent,
                        Colors.transparent,
                        Colors.black87,
                      ],
                      stops: <double>[0, 0.25, 0.75, 1],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 2,
              right: 4,
              child: _GlassSquareButton(
                icon: Icons.open_in_full_rounded,
                tooltip: '返回播放窗口',
                onPressed: _toggleMiniPlayer,
              ),
            ),
            if (player != null && !_loading && _error == null) ...<Widget>[
              if (narrowSkipLayout)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 40,
                  bottom: 52,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        buildCenterCapsule(compact: true),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            buildSkipButton(
                              icon: Icons.skip_previous_rounded,
                              tooltip: '上一集',
                              onPressed: _playPrevious,
                            ),
                            const SizedBox(width: 16),
                            buildSkipButton(
                              icon: Icons.skip_next_rounded,
                              tooltip: '下一集',
                              onPressed: _playNext,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
              else ...<Widget>[
                Center(child: buildCenterCapsule(compact: false)),
                // 左右两侧切集：避开顶部返回键与底部进度条，只在中间窄带内占
                // 36pt 边条，中间空白区域仍留给小窗拖动（下层 GestureDetector）。
                Positioned(
                  left: 4,
                  top: 42,
                  bottom: 50,
                  child: Center(
                    child: buildSkipButton(
                      icon: Icons.skip_previous_rounded,
                      tooltip: '上一集',
                      onPressed: _playPrevious,
                    ),
                  ),
                ),
                Positioned(
                  right: 4,
                  top: 42,
                  bottom: 50,
                  child: Center(
                    child: buildSkipButton(
                      icon: Icons.skip_next_rounded,
                      tooltip: '下一集',
                      onPressed: _playNext,
                    ),
                  ),
                ),
              ],
              Positioned(
                left: 10,
                right: 10,
                bottom: 2,
                child: StreamBuilder<Duration>(
                  stream: player.stream.duration,
                  initialData: player.state.duration,
                  builder: (context, snapshot) {
                    final Duration total = snapshot.data ?? Duration.zero;
                    return ValueListenableBuilder<Duration>(
                      valueListenable: _danmakuClock,
                      builder: (context, position, _) {
                        final double fraction =
                            _miniSeekPreview ??
                            (total.inMilliseconds > 0
                                ? (position.inMilliseconds /
                                          total.inMilliseconds)
                                      .clamp(0.0, 1.0)
                                : 0.0);
                        return Row(
                          children: <Widget>[
                            Text(
                              _formatDuration(total * fraction),
                              style: timeStyle,
                            ),
                            Expanded(
                              child: _EscapableSlider(
                                builder: (FocusNode node) => Slider(
                                  focusNode: node,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 14,
                                  ),
                                  activeColor: AppTokens.immersiveAccent,
                                  inactiveColor: Colors.white38,
                                  thumbColor: Colors.white,
                                  value: fraction,
                                  semanticFormatterCallback: (value) =>
                                      _formatDuration(total * value),
                                  onChangeStart: (value) {
                                    _cancelControlsHide();
                                    setState(() => _miniSeekPreview = value);
                                  },
                                  onChanged: total > Duration.zero
                                      ? (value) => setState(
                                            () => _miniSeekPreview = value,
                                          )
                                      : null,
                                  onChangeEnd: (value) {
                                    _seekToFraction(value);
                                    setState(() => _miniSeekPreview = null);
                                    if (_miniPlayer &&
                                        _miniPointerOutside &&
                                        _activePointers.isEmpty) {
                                      _hideControlsNow();
                                    } else {
                                      _scheduleControlsHide();
                                    }
                                  },
                                ),
                              ),
                            ),
                            Text(_formatDuration(total), style: timeStyle),
                          ],
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  /// 右侧操作栏。
  /// 收藏与详情页 / 追剧页共用同一 store，状态天然联动。
  /// 手机竖屏收成薄雾胶囊（弹幕 / 评论 / 设置 / 收藏）；宽屏非 Duo
  /// （桌面三端、平板、手机横屏）收成柔焦薄雾圆角卡片，且不含分享；
  /// Duo 按 HIG 保留分享，裸排交给竖栏或 [_controlsFrame] 摆放。
  ///
  /// [fitHeight]：高度不够时自己收拢（见 [PlayerActionRail.fitHeight]），
  /// 交给 [_controlsFrame] 摆在顶栏与底部控制列之间时用。
  Widget _buildActionRail({
    required bool compact,
    Axis axis = Axis.vertical,
    bool fitHeight = false,
  }) {
    final bool mistCard = !compact && !_isDuo;
    final Widget rail = PlayerActionRail(
      items: _railItems(compact: compact),
      axis: axis,
      fitHeight: fitHeight,
      // 常显时栏体长期在屏，图标略缩小减少遮挡（issue #161 后续）；
      // 宽屏柔焦卡片内用 25pt（Stash #215 确认原型 B）。
      iconSize: _portraitAlwaysVisible ? 23 : mistCard ? 25 : 27,
    );
    if (mistCard) {
      // 方案 B 柔焦薄雾卡片：blur 14 + 深底 44% + 圆角 26 + 16% 白描边；
      // 阴影放在 ClipRRect 外层，避免外阴影被圆角裁掉。
      return Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          boxShadow: const <BoxShadow>[
            BoxShadow(
              color: Color(0x47000000),
              blurRadius: 28,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(26),
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0x7018181E),
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: const Color(0x29FFFFFF)),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 12,
                ),
                child: rail,
              ),
            ),
          ),
        ),
      );
    }
    // 竖屏胶囊容器：半透明深底 + 细描边，让按钮组在画面上是一个
    // 悬浮工具条而不是散落的大字按钮。
    if (!compact) {
      return rail;
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0x8C141418),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0x1FFFFFFF)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        child: rail,
      ),
    );
  }

  /// 操作栏的条目，靠前的优先保留（见 [PlayerStripRail]）。
  ///
  /// [compact]（手机竖屏）：只保留弹幕 / 评论 / 设置 / 收藏。
  /// 宽屏非 Duo（桌面三端、平板、手机横屏）：弹幕 / 弹幕设置 / 评论 / 收藏，
  /// 不含分享（分享仍可从详情页进入），卡片内间距统一 15（Stash #215 原型 B）。
  ///
  /// iPhone Duo 上各姿态同一组、同一顺序（HIG：功能不随姿态增减，控件
  /// 相对位置不变）：设置一律开「播放设置」（弹幕设置在它里面），分享
  /// 一律保留，放不下时由竖栏收进「更多」。
  ///
  /// 评论：手机竖屏紧跟弹幕开关，其余平台排在设置之后。Duo 上排在收藏
  /// 之后——外屏横向的竖栏只放得下四格，末尾两项进「更多」；收藏是带状态
  /// 的开关，留在外面，评论与分享都是点开一层面板，收进菜单不丢信息。
  List<PlayerRailItem> _railItems({required bool compact}) {
    final bool favorited = ref.watch(isFavoriteProvider(_seriesId));
    final bool duo = _isDuo;
    final List<PlayerRailItem> items = <PlayerRailItem>[
      PlayerRailItem(
        icon: _danmakuOn
            ? Icons.subtitles_rounded
            : Icons.subtitles_off_rounded,
        label: _danmakuOn ? '弹幕开' : '弹幕关',
        onTap: _toggleDanmaku,
      ),
      if (compact || duo)
        // 稳定打开清晰度 / 弹幕设置 / 自动播放 / 音量。
        PlayerRailItem(
          icon: Icons.tune_rounded,
          label: '设置',
          tooltip: '播放设置',
          onTap: _showPlayerActions,
          gapBefore: 10,
        )
      else
        // 开关旁边紧邻设置入口：桌面端开浮动面板。
        PlayerRailItem(
          icon: Icons.tune_rounded,
          label: '弹幕设置',
          onTap: () => showDanmakuSettings(context),
          gapBefore: 15,
        ),
      PlayerRailItem(
        icon: favorited ? Icons.star_rounded : Icons.star_border_rounded,
        label: favorited ? '已收藏' : '收藏',
        onTap: _toggleFavorite,
        iconColor: favorited ? const Color(0xFFFFC94D) : null,
        gapBefore: compact || duo ? 18 : 15,
      ),
      if (duo)
        PlayerRailItem(
          icon: Icons.forward_rounded,
          label: '分享',
          onTap: () {
            // 分享面板关闭后重新计时，保证控制层不会被面板挡着时超时隐藏。
            DramaShare.share(context, _activeDrama.title).then((_) {
              if (mounted) {
                _scheduleControlsHide();
              }
            });
          },
          gapBefore: 20,
        ),
    ];
    // 评论只有红果 SDK 提供，不能把扩展片源的标识发给它。
    if (_externalSource) return items;
    items.insert(
      duo
          ? 3
          : compact
          ? 1
          : 2,
      PlayerRailItem(
        icon: Icons.chat_bubble_outline_rounded,
        label: '评论',
        tooltip: '查看评论',
        onTap: _showCommentsSheet,
        gapBefore: duo
            ? 18
            : compact
            ? 10
            : 15,
      ),
    );
    return items;
  }

  /// 收藏切换：带上当前集与播放进度，收藏列表可显示「看到第 N 集」。
  Future<void> _toggleFavorite() async {
    final Player? player = _player;
    await ref
        .read(favoritesProvider.notifier)
        .toggleFavorite(
          snapshotFromDrama(
            _activeDrama,
            episodeNumber: _episode,
            episodeTitle: _titleForEpisode(_episode),
            progressSeconds: player?.state.position.inSeconds ?? 0,
            durationSeconds: player?.state.duration.inSeconds ?? 0,
          ),
        );
  }

  /// 中央指示器的文案与图标：左右滑动 = 松手跳转，长按 = 临时 2x。
  ({IconData icon, String label, String time}) _seekIndicatorData() {
    final Duration total = _player?.state.duration ?? Duration.zero;
    final Duration shown = _scrubbing
        ? _scrubTarget
        : (_player?.state.position ?? Duration.zero);
    final String time = '${_formatDuration(shown)} / ${_formatDuration(total)}';
    if (_scrubbing) {
      return (
        icon: shown >= (_player?.state.position ?? Duration.zero)
            ? Icons.fast_forward_rounded
            : Icons.fast_rewind_rounded,
        label: '松手跳转',
        time: time,
      );
    }
    return (
      icon: Icons.fast_forward_rounded,
      label: '${_compactRate(_activeHoldRate)}x 播放中',
      time: time,
    );
  }

  /// 取某一集的标题：优先真实分集数据，回退到剧集内置的占位标题。
  String _titleForEpisode(int number) {
    for (final EpisodeInfo item in _episodes) {
      if (item.number == number) {
        return item.title;
      }
    }
    return _activeDrama.episodeTitle(number);
  }

  @override
  Widget build(BuildContext context) {
    _syncControlsFocus();
    final Drama drama = _activeDrama;
    final int nextEpisode = _episodeCount > 0 && _episode >= _episodeCount
        ? 1
        : _episode + 1;
    // 横屏布局跟随窗口形状：全屏按钮（SystemChrome 请求）与物理旋转
    // 任一生效都表现为宽>高。避免部分设备方向请求被系统忽略时，竖屏
    // 锚点把操作栏顶到画面上半部；折叠屏内屏方向与形状不一致时同理。
    final bool isWide = _isWideLayout;
    // 移动端竖屏：底部只留进度 + 全屏，传输按钮交给点按/滑动。
    // 只看窗口大小：Duo 内屏竖向够宽，沿用完整控制行。
    final bool compactControls = !isWide && _isPhoneSizedWindow;
    final PlayerStageLayout layout = _stageLayout;
    final DuoPose? pose = DuoPose.of(context);
    // 操作栏放哪：竖栏里，还是压在画面上。
    final bool railInStrip = _railInStrip(layout);
    // iPhone Duo 上压在画面上时让开右侧安全区（全屏时是右侧的竖栏，操作栏
    // 停在竖栏以内）；分栏时画面窗格里没有水平安全区。其它设备位置不动。
    final double railInset = layout.split || !_isDuo
        ? 0
        : MediaQuery.paddingOf(context).right;
    final double screenHeight = MediaQuery.sizeOf(context).height;
    final double swipeExtent = layout.videoArea.height;
    // 锁定态：除锁角标外全部手势禁用（识别器直接不注册，最干净）。
    final bool locked = _controlsLocked;
    final bool windowsLocked = _isWindowsPlatform && locked;
    // 移动端竖滑识别器总开关：竖屏切集 / 横屏切集或亮度音量按偏好分流
    // （回调内判定）；锁定态与小窗不注册。
    final bool swipeToSwitch = _isMobilePlatform && !locked && !_miniPlayer;
    final bool canEnterMiniPlayer =
        _miniPlayerSupported &&
        !_loading &&
        _error == null &&
        _videoWidth > 0 &&
        _videoHeight > 0;
    final Widget? miniPlayerButton = canEnterMiniPlayer
        ? _GlassSquareButton(
            icon: Icons.picture_in_picture_alt_rounded,
            tooltip: '打开小窗',
            onPressed: _toggleMiniPlayer,
          )
        : null;
    // 老板键入口（issue #159）：桌面控制栏一枚，与全局热键同一开关。
    final Widget? bossKeyButton =
        _bossKeySupported && bossKeyEnabledNotifier.value && !_miniPlayer
        ? _GlassSquareButton(
            icon: Icons.visibility_off_rounded,
            tooltip: '老板键 (${bossKeyComboNotifier.value.label})',
            onPressed: () => unawaited(_toggleBossKey()),
          )
        : null;
    // 桌面「旋转画面」：状态本身在全局 notifier（旋转包在 App 根部），
    // 这里只做入口，包 ValueListenableBuilder 让提示文案跟着状态变。
    final Widget? rotateButton = _screenRotationSupported && !_miniPlayer
        ? ValueListenableBuilder<int>(
            valueListenable: screenRotationTurns,
            builder: (BuildContext context, int turns, _) => _GlassSquareButton(
              icon: Icons.screen_rotation_alt_rounded,
              tooltip: screenRotationTooltip(turns),
              onPressed: _cycleScreenRotation,
            ),
          )
        : null;
    // 横屏片源 + 竖屏播放：画面下方会留出黑边，在黑边右侧放一个「全屏」
    // 快捷入口（抖音式）。只对真横屏片源生效；画面本来就竖着铺满时没有
    // 黑边可放，也就没有这个入口。黑边太浅（<40）时不放，避免压到进度条。
    final Rect pictureArea = _pictureArea(layout);
    final Rect fullscreenHintVideoRect = danmakuVideoRect(
      area: pictureArea.size,
      videoWidth: _videoWidth,
      videoHeight: _videoHeight,
    ).shift(pictureArea.topLeft);
    final bool showFullscreenHint =
        compactControls &&
        !locked &&
        _error == null &&
        _videoHeight > 0 &&
        _videoWidth > _videoHeight &&
        screenHeight - fullscreenHintVideoRect.bottom >= 40;
    final Widget? miniPlayerControls = _miniPlayer ? _buildMiniPlayerControls() : null;
    // 连播过渡期间控制层必须完全收起（含小窗的加载/错误兜底）。
    // 竖屏常显档：即使 [_controlsVisible] 被切集等路径收起也保持显示，
    // 但锁定时仍收起（唯一可点目标只留解锁角标）。
    final bool showControls =
        !locked &&
        !_autoAdvanceTransition &&
        (_controlsVisible ||
            layout.tabletop ||
            (_portraitAlwaysVisible && !_controlsLocked) ||
            (_miniPlayer && (_loading || _error != null)));
    final bool showRail = showControls && !_miniPlayer && !windowsLocked;
    // Duo 横向、操作栏压在画面上：交给控制层骨架去摆。外屏横向全屏只有
    // 466pt 高，系统字号一大，居中摆会压到顶栏或进度条。
    final bool railInFrame =
        showRail && !railInStrip && !layout.tabletop && _isDuo && isWide;
    final bool hideCursor = _desktopFullscreen &&
        _playerRouteCurrent &&
        _playing &&
        !_loading &&
        _error == null &&
        !showControls &&
        !(windowsLocked && _unlockVisible);

    return PopScope(
      // 锁定时拦截返回（防误触滑退），竖屏放开锁屏后靠左上解锁角标退出锁定。
      canPop: !_backNeedsPortraitExit && !_controlsLocked,
      onPopInvokedWithResult: (bool didPop, Object? result) async {
        if (didPop) {
          // canPop = true 时 pop 先发生再回调：旋转复位必须在 pop 已
          // 发生的分支做，让下面的页面从退场动画第一帧起就是正的。
          _resetScreenRotationIfAny();
          return;
        }
        if (_controlsLocked) {
          // 触发返回只提示已锁定，不退出播放页；锁定态点画面可唤出解锁角标。
          return;
        }
        // 移动端全屏态：先转回竖屏再退出，详情页不再经历横屏帧。
        await _restorePortraitBeforePop();
        // 桌面旋转态：退页前先还原方向（canPop = false 的拦截路径，
        // 复位后手动 pop）。
        _resetScreenRotationIfAny();
        if (context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: CallbackShortcuts(
      bindings: _shortcutBindings,
      child: Focus(
        focusNode: _pageFocus,
        skipTraversal: true,
        autofocus: true,
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarColor: AppTokens.playerBackground,
            systemNavigationBarIconBrightness: Brightness.light,
          ),
          child: Scaffold(
            backgroundColor: AppTokens.playerBackground,
            // 键盘只会出现在播放页之上的对话框里（投屏「手动添加」）。Duo
            // 上页面不跟着键盘缩：立放时下半屏本来就只够放控件，一缩就
            // 溢出，画面也会跟着跳。其它设备沿用默认。
            resizeToAvoidBottomInset: _isDuo ? false : null,
            // 手势方案：
            // - 点击按 PointerEvent 来源分流（[_handleScreenTapUp]）：
            //   鼠标维持桌面语义，单击立即切播放；触摸/触控笔复用移动横屏
            //   语义，单击显隐控制栏、双击切播放（桌面触屏同样生效）；
            //   移动端竖屏触摸保留一次点击切播放/暂停；
            //   触摸与合成鼠标按位置和时间窗去重，优先真实触摸。
            // - 锁定后仅通过角标解锁，桌面/移动端点击画面可唤出角标。
            // - 上下滑切集用底层 Listener 直接比对指针位移，绕开手势竞技场，
            //   避免被子级滚动/滑块等识别器抢走；
            // - 长按左/右半屏持续快退/快进，左右滑拖动进度（竞技场里按住不动
            //   → 长press 胜出，先滑动 → drag 胜出，与上/下滑切集天然互斥）。
            body: _wrapStage(
              layout,
              strip: showRail && pose != null && railInStrip
                  ? _buildStripRail(pose, compact: compactControls)
                  : null,
              MouseRegion(
              onEnter: _onMouseEnter,
              onHover: _onMouseHover,
              onExit: _onMouseExit,
              cursor: hideCursor
                  ? SystemMouseCursors.none
                  : _isWindowsPlatform
                  ? SystemMouseCursors.basic
                  : MouseCursor.defer,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                // 点击统一走自建单击/双击序列（[_handleScreenTapUp]）：
                // 不注册 onTap/onDoubleTap，避免 Flutter 默认 300ms 双击
                // 窗口把手速稍慢的双击退化成两次单击。控制层按钮的点击
                // 会被手势竞技场吃掉，不会误触发画面点击。
                onTapUp: locked
                    ? (_) => _showUnlockBadge()
                    : _handleScreenTapUp,
                // 长按画面：仅移动端临时 2x，松手恢复原倍速。
                // 桌面端不挂长按，保持原有鼠标/空格交互不变。
                // 移动端竖屏：长按中间 1/3 弹播放设置，左右两侧仍是临时 2x。
                // 全屏保持原行为（任意位置长按 2x）；桌面不挂长按。
                onLongPressStart: _isMobilePlatform && !locked
                    ? (LongPressStartDetails details) {
                        final double width =
                            MediaQuery.sizeOf(context).width;
                        if (!isWide &&
                            isPlayerSheetZone(
                              details.localPosition.dx,
                              width,
                            )) {
                          _showPlayerActions();
                        } else {
                          _startHoldSpeed();
                        }
                      }
                    : null,
                onLongPressEnd: _isMobilePlatform && !locked
                    ? (_) => _stopHoldSpeed()
                    : null,
                onLongPressCancel: _isMobilePlatform && !locked
                    ? _stopHoldSpeed
                    : null,
                onHorizontalDragStart: locked || _miniPlayer
                    ? null
                    : (_) => _startScrub(),
                onHorizontalDragUpdate: locked || _miniPlayer
                    ? null
                    : (DragUpdateDetails details) {
                        _updateScrub(details.delta.dx, layout.stage.width);
                      },
                onHorizontalDragEnd: locked || _miniPlayer
                    ? null
                    : (_) => _endScrub(),
                onHorizontalDragCancel: locked || _miniPlayer
                    ? null
                    : _endScrub,
                // 移动端竖滑：竖屏与「上下切集」偏好走跟手切集；手机横屏
    // 且偏好为亮度/音量时改走左亮度 / 右音量（issue #175，分流在
    // 回调内按横屏态与偏好判定）。桌面不注册竖向识别器，避免抢走长按。
    onVerticalDragStart: swipeToSwitch ? _onVerticalDragStart : null,
    onVerticalDragUpdate: swipeToSwitch ? _onVerticalDragUpdate : null,
    onVerticalDragEnd: swipeToSwitch ? _onVerticalDragEnd : null,
    onVerticalDragCancel: !swipeToSwitch ? null : _onVerticalDragCancel,
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  // 桌面滚轮上下切集（与触摸上/下滑同语义：下滚 = 下一集）。
                  onPointerSignal: _handleWheelSignal,
                  onPointerDown: (PointerDownEvent event) {
                    _pointerDownGlobalDy = event.position.dy;
                    _pointerStart = event.position;
                    _activePointers.add(event.pointer);
                    _miniPointerOutside = false;
                    if (_isDirectPointerKind(event.kind)) {
                      _recordDirectInput(event.position);
                    }
                    // 按住任意控件（含控制栏按钮）期间先停表，
                    // 松手后再恢复自动隐藏计时；锁定态则唤出解锁角标。
                    if (_controlsLocked) {
                      _showUnlockBadge();
                    } else {
                      _scheduleControlsHide();
                    }
                  },
                  onPointerUp: (PointerUpEvent event) {
                    _activePointers.remove(event.pointer);
                    if (_controlsLocked) {
                      _scheduleUnlockHide();
                    } else if (_miniPlayer &&
                        _miniPointerOutside &&
                        _miniSeekPreview == null &&
                        _activePointers.isEmpty) {
                      _hideControlsNow();
                    } else {
                      _scheduleControlsHide();
                    }
                    final Offset? start = _pointerStart;
                    _pointerStart = null;
                    if (_controlsLocked) {
                      return; // 锁定态禁用滑动切集。
                    }
                    if (_miniPlayer || _isMobilePlatform) {
                      return; // 移动端竖向切集交给跟手动画
                    }
                    if (start == null) {
                      return;
                    }
                    final Offset delta = event.position - start;
                    // 垂直滑动：上滑 = 下一集，下滑 = 上一集（与主流短剧一致）。
                    if (delta.dy.abs() >= 90 &&
                        delta.dy.abs() > delta.dx.abs() * 1.5) {
                      if (delta.dy < 0) {
                        _playNext();
                      } else {
                        _playPrevious();
                      }
                    }
                  },
                  onPointerCancel: (PointerCancelEvent event) {
                    _activePointers.remove(event.pointer);
                    _pointerStart = null;
                    if (_controlsLocked) {
                      _scheduleUnlockHide();
                    } else if (_miniPlayer &&
                        _miniPointerOutside &&
                        _miniSeekPreview == null &&
                        _activePointers.isEmpty) {
                      _hideControlsNow();
                    } else {
                      _scheduleControlsHide();
                    }
                  },
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      // 当前集画面 + 弹幕：整体跟手上移/下移。
                      // 注意：vo=mediacodec_embed 下 Video 是原生 PlatformView，
                      // 会吞掉其覆盖范围内的全部触摸（导致点按切换控制层、上滑/下滑、
                      // 选集面板点击全部失效），因此必须包一层 IgnorePointer，
                      // 把所有手势交还给上层的 Flutter 手势层。
                      // 只要已经开过流就保留视频层：否则一次失败的启动会把
                      // 正在播放的画面换成封面，表现为"有声音、没画面还在报错"。
                      // 静止态完全保持改动前的树：Video/弹幕直接作为 Stack
                      // 子节点。Android mediacodec_embed 的 Video 是原生
                      // PlatformView，放进 Positioned/Transform/嵌套 Stack
                      // 都会导致整块黑屏。只有拖动位移非 0 时才切到嵌套层。
                      // 移动端横屏只让过渡封面滑动、当前画面不动：横屏画面
                      // 占满全屏，整体平移时 mediacodec_embed 的黑块会先于
                      // 封面露出来，表现成「一碰就黑」。
                      // iOS 恒走这一支：滑动途中展开内屏时画面不必重新挂载。
                      if (_swipeDy == 0 ||
                          _isMobilePlatform ||
                          _isIosPlatform) ...<Widget>[
                        // 下一集预加载画面：先藏在当前画面后面，纹理持续
                        // 出帧；切集时把它提升为主画面，直接换 key 显示。
                        // 安卓手机同样挂载预加载纹理：不挂载时第二路帧可能
                        // 不渲染，挂上后下方的黑底隔断把它盖住，不改变观感。
                        if (_preloadController != null)
                          IgnorePointer(
                            child: Center(
                              child: Video(
                                key: _preloadVideoKey,
                                controller: _preloadController!,
                                controls: NoVideoControls,
                                fit: BoxFit.contain,
                              ),
                            ),
                          ),
                        // 黑底隔断：两集画幅不同时，当前集的上下黑边不会
                        // 露出下一集的首帧。
                        // 安卓手机同样挂载预加载纹理：不挂载时第二路帧可能
                        // 不渲染，挂上后下方的黑底隔断把它盖住，不改变观感。
                        if (_preloadController != null)
                          const Positioned.fill(
                            child: ColoredBox(
                              color: AppTokens.playerBackground,
                            ),
                          ),
                        if (_controller == null ||
                            (_currentStream == null &&
                                (_loading || _error != null)))
                          _videoSlot(
                            layout,
                            PosterArtwork(
                              drama: drama,
                              variant: PosterVariant.full,
                            ),
                          )
                        else
                          _videoSlot(
                            layout,
                            RepaintBoundary(
                              key: _videoLayerBoundaryKey,
                              child: IgnorePointer(
                                child: Center(
                                  child: Video(
                                    key: _mainVideoKey,
                                    controller: _controller!,
                                    controls: NoVideoControls,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (_danmakuOn && _danmakuCues.isNotEmpty)
                          Positioned.fromRect(
                            rect: danmakuVideoRect(
                              area: pictureArea.size,
                              videoWidth: _videoWidth,
                              videoHeight: _videoHeight,
                            ).shift(pictureArea.topLeft),
                            child: ValueListenableBuilder<DanmakuSettings>(
                              valueListenable: danmakuSettingsNotifier,
                              builder:
                                  (
                                    BuildContext context,
                                    DanmakuSettings settings,
                                    _,
                                  ) {
                                    return DanmakuLayer(
                                      cues: _danmakuCues,
                                      position: _danmakuClock,
                                      playing: _danmakuPlaying,
                                      travel: settings.travel,
                                      fontSize: settings.fontSize,
                                      area: settings.area,
                                      // 长按临时倍速同样需要让弹幕跟上进度。
                                      rate: _holdSpeedActive
                                          ? _activeHoldRate
                                          : _rate,
                                    );
                                  },
                            ),
                          ),
                      ] else
                        Positioned.fill(
                          child: Transform.translate(
                            offset: Offset(0, _swipeDy),
                            child: _buildCurrentVideoLayer(drama),
                          ),
                        ),
                      // 上滑（下一集）不再挂第二路 Video：Android 的
                      // mediacodec_embed 抢占视频输出会导致有声无画。
                      // 过渡期间用封面，松手后由 _boot 走缓存重开。
                      // 与画面用同一块区域：不进 Duo 的竖栏，立放时只在画面
                      // 那半屏里滑（见 [_swipeSlot]）。
                      if (_swipeDirection > 0 && !_miniPlayer)
                        Positioned.fill(
                          left: pictureArea.left,
                          right: layout.stage.width - pictureArea.right,
                          bottom: layout.videoBottom,
                          child: _swipeSlot(
                            layout,
                            Transform.translate(
                              offset: Offset(0, swipeExtent + _swipeDy),
                              child: PosterArtwork(
                                drama: _activeDrama,
                                variant: PosterVariant.full,
                              ),
                            ),
                          ),
                        ),
                      // 下滑（上一集）同样用封面从顶部进入。
                      if (_swipeDirection < 0 && !_miniPlayer)
                        Positioned.fill(
                          left: pictureArea.left,
                          right: layout.stage.width - pictureArea.right,
                          bottom: layout.videoBottom,
                          child: _swipeSlot(
                            layout,
                            Transform.translate(
                              offset: Offset(0, -swipeExtent + _swipeDy),
                              child: PosterArtwork(
                                drama: _activeDrama,
                                variant: PosterVariant.full,
                              ),
                            ),
                          ),
                        ),
                      if (_miniPlayer)
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onPanStart: (_) => _startMiniPlayerDrag(),
                          ),
                        ),
                      // 桌面自动连播：重新 open 期间先盖住最后一帧，避免黑屏。
                      // 手机竖屏的连播走整页上滑动画，不叠这层。
                      if (_freezeFrame != null && !_isMobilePlatform)
                        Positioned.fill(
                          bottom: layout.videoBottom,
                          child: ColoredBox(
                            color: AppTokens.playerBackground,
                            child: RawImage(
                              image: _freezeFrame,
                              fit: BoxFit.contain,
                            ),
                          ),
                        ),
                      // 连播过渡期间不显示加载圈：片尾到下一集起播之间只该
                      // 保留画面，不该出现"正在加载一集"的观感。
                      if (_loading && !_autoAdvanceTransition)
                        _statusSlot(
                          layout,
                          const _CenteredStatus(loading: true),
                        ),
                      if (_error != null)
                        _statusSlot(
                          layout,
                          _CenteredStatus(message: _error!, onRetry: _boot),
                        ),
                      // 后台编译提示：非阻塞、不拦截点击，避开顶栏控制区。
                      if (_srCompilingShader != null &&
                          !_loading &&
                          !_autoAdvanceTransition &&
                          _error == null)
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: SafeArea(
                            bottom: false,
                            child: IgnorePointer(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  56,
                                  16,
                                  0,
                                ),
                                child: Center(
                                  child: _BackgroundCompileHint(
                                    key: const Key(
                                      'sr-background-compile-hint',
                                    ),
                                    shaderLabel: _srCompilingShader!,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      AnimatedOpacity(
                        key: const Key('player-controls'),
                        opacity: showControls ? 1 : 0,
                        // 过渡期不走淡出：旧标题/进度条一帧都不该露出来。
                        duration: _autoAdvanceTransition || windowsLocked
                            ? Duration.zero
                            : const Duration(milliseconds: 160),
                        child: IgnorePointer(
                          ignoring: !showControls,
                          child: miniPlayerControls ?? DecoratedBox(
                            // 遮罩只压顶栏/底栏两段，中间画面不压暗
                            // （issue #139；常量见 docs/prototypes/player-scrim-compare.html）。
                            // 立放时控件不在画面上，不需要遮罩。
                            decoration: layout.tabletop
                                ? const BoxDecoration()
                                : const BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: <Color>[
                                        Color(0xA6000000),
                                        Color(0x00000000),
                                        Color(0x00000000),
                                        Color(0xD9000000),
                                      ],
                                      stops: <double>[0, 0.16, 0.84, 1],
                                    ),
                                  ),
                            // 用 top/bottom 对齐而不是 Column+Spacer：
                            // Spacer 会铺满中间区域并吞掉点击，导致下层手势层收不到事件。
                            // （iOS 的排法见 [_controlsFrame]，中间同样不拦点击。）
                            child: SafeArea(
                              minimum: EdgeInsets.only(top: layout.controlsTop),
                              child: _controlsFrame(
                                // 立放时半屏放不下竖排操作栏，横排接在
                                // 顶栏下面。
                                rail: showRail && !railInStrip && layout.tabletop
                                    ? _buildActionRail(
                                        compact: false,
                                        axis: Axis.horizontal,
                                      )
                                    : null,
                                side: railInFrame
                                    ? _buildActionRail(
                                        compact: false,
                                        fitHeight: true,
                                      )
                                    : null,
                                sideCenter: layout.stage.height / 2 -
                                    MediaQuery.paddingOf(context).bottom,
                                top: _PlayerTopBar(
                                      drama: drama,
                                      episodeNumber: _episode,
                                      qualityLabel:
                                          _currentStream?.definition ?? '',
                                      sleepTimer: _sleepTimer.state,
                                      onSleepTimer: _showSleepTimerSheet,
                                      showMobileActions: compactControls,
                                      speedLabel: _speedLabel,
                                      onSpeed: _showSpeedSheet,
                                      isFullscreen: _fullscreenIndicator,
                                      onToggleFullscreen: _toggleFullscreen,
                                      onCast: !_externalSource && castEntryAvailable()
                                          ? _openCast
                                          : null,
                                      casting: _cast?.isCasting ?? false,
                                      // 移动端顶栏不放下载（收进播放设置弹层）。
                                      onDownload:
                                          (compactControls || _externalSource ||
                                              _currentEpisodeId.isEmpty)
                                          ? null
                                          : () => _downloadCurrentEpisode(),
                                      downloadDone: _downloadDoneNow,
                                      downloadTooltip: _downloadLabelNow.isEmpty
                                          ? '下载本集'
                                          : _downloadLabelNow,
                                    ),
                                  // 播放锁与 Windows 缓存开关放在顶栏下方。
                                  lock: !_lockAvailable
                                    ? null
                                    : Align(
                                      alignment: Alignment.topLeft,
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                          left: 8,
                                          top: 52,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            _GlassSquareButton(
                                              icon: Icons.lock_open_rounded,
                                              tooltip: '锁定控制层',
                                              onPressed: _toggleLock,
                                            ),
                                            if (_isWindowsPlatform)
                                              IconButton(
                                                tooltip: windowsPreloadEnabled
                                                    ? '关闭下一集预缓存'
                                                    : '开启下一集预缓存',
                                                isSelected: windowsPreloadEnabled,
                                                icon: const Icon(Icons.cloud_off_outlined),
                                                selectedIcon: const Icon(Icons.cloud_download_outlined),
                                                color: Colors.white,
                                                onPressed: _toggleWindowsPreload,
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  bottom: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        if (_player != null)
                                          Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                              16,
                                              0,
                                              16,
                                              2,
                                            ),
                                            child: _PlaybackProgress(
                                              // 预加载期间总时长可能已经发出，切集时重读新播放器状态。
                                              key: ObjectKey(_player),
                                              player: _player!,
                                              onTogglePlay: _togglePlay,
                                              playFocusNode: _playButtonFocus,
                                              onSeek: _seekToFraction,
                                              onPrevious: _playPrevious,
                                              onNext: _playNext,
                                              muted: _muted,
                                              volume: _volume,
                                              onToggleMute: _toggleMute,
                                              onVolumeChangeStart:
                                                  _onVolumeSlideStart,
                                              onVolumeChanged:
                                                  _onVolumeSlideChanged,
                                              onVolumeChangeEnd:
                                                  _onVolumeSlideEnd,
                                              // 桌面音量条聚焦时 → 仍归长按
                                              // 判定管（issue #88）；电视保留
                                              // Slider 内建调值。
                                              onArrowRightHold: _isDesktopPlatform
                                                  ? _handleArrowRight
                                                  : null,
                                              speedLabel: _speedLabel,
                                              onSpeed: _showSpeedSheet,
                                              onSuperResolution:
                                                  _superResolutionSupported
                                                  ? _showSuperResolutionSheet
                                                  : null,
                                              superResolutionSelected:
                                                  _srMode !=
                                                  SuperResolutionMode.off,
                                              onShowQuality: _showQualitySheet,
                                              onOpenEpisodes: _showEpisodes,
                                              rotateButton: rotateButton,
                                              miniPlayerButton: miniPlayerButton,
                                              bossKeyButton: bossKeyButton,
                                              isFullscreen:
                                                  _fullscreenIndicator,
                                              onToggleFullscreen:
                                                  _toggleFullscreen,
                                              // 手机端才收进右侧操作栏；
                                              // Windows 始终保持原桌面布局。
                                              compact: compactControls,
                                              // 竖屏选集条用的集号与总集数。
                                              episodeNumber: _episode,
                                              episodeTotal: _episodeCount > 0
                                                  ? _episodeCount
                                                  : drama.episodes,
                                            ),
                                          )
                                        else
                                          // Player 未就绪（纯 UI 环境）：右侧
                                          // 按钮组不依赖播放器实例，照常可用；
                                          // 只隐藏播放/切集/音量这些需要实例的。
                                          Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                              12,
                                              0,
                                              8,
                                              0,
                                            ),
                                            child: Row(
                                              children: <Widget>[
                                                const Spacer(),
                                                if (!compactControls) ...<
                                                  Widget
                                                >[
                                                  if (_superResolutionSupported)
                                                    _GlassSquareButton(
                                                      icon: Icons
                                                          .auto_awesome_rounded,
                                                      tooltip: '超分辨率',
                                                      iconColor:
                                                          _srMode !=
                                                              SuperResolutionMode
                                                                  .off
                                                          ? AppTokens
                                                                .immersiveAccent
                                                          : null,
                                                      onPressed:
                                                          _showSuperResolutionSheet,
                                                    ),
                                                  _RailTextAction(
                                                    label: _speedLabel,
                                                    onTap: _showSpeedSheet,
                                                  ),
                                                  _GlassSquareButton(
                                                    icon: Icons
                                                        .high_quality_rounded,
                                                    tooltip: '清晰度',
                                                    onPressed:
                                                        _showQualitySheet,
                                                  ),
                                                  _GlassSquareButton(
                                                    icon: Icons.list_rounded,
                                                    tooltip: '选集',
                                                    onPressed: _showEpisodes,
                                                  ),
                                                ],
                                                // 移动端竖屏：全屏与倍速在顶栏，
                                                // Player 未就绪时底部不再兜底。
                                                if (!compactControls)
                                                  _GlassSquareButton(
                                                    icon: _fullscreenIndicator
                                                        ? Icons
                                                              .fullscreen_exit_rounded
                                                        : Icons
                                                              .fullscreen_rounded,
                                                    tooltip:
                                                        _fullscreenIndicator
                                                        ? '退出全屏'
                                                        : '全屏',
                                                    onPressed:
                                                        _toggleFullscreen,
                                                  ),
                                              ],
                                            ),
                                          ),
                                        // 桌面端保留原「下一集」面板；移动端
                                        // 竖屏已改成上下滑切集，不再展示。
                                        if (!isWide && !_isPhoneSizedWindow) ...<
                                          Widget
                                        >[
                                          const SizedBox(height: 10),
                                          _NextEpisodePanel(
                                            drama: drama,
                                            nextEpisode: nextEpisode,
                                            episodeTitle: _titleForEpisode(
                                              nextEpisode,
                                            ),
                                            autoPlay: _autoPlay,
                                            enabled:
                                                _episodeCount == 0 ||
                                                _episode < _episodeCount,
                                            onToggleAutoPlay: () =>
                                                _setAutoPlay(!_autoPlay),
                                            onOpenNext: _playNext,
                                          ),
                                        ],
                                      ],
                                    ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // 竖屏播放横屏片源：黑边里的「全屏」快捷入口，水平居中。
                      // 刻意放在控制层外面——它不随控制层自动隐藏，
                      // 否则画面一暗用户就没机会发现这个入口。
                      if (showFullscreenHint)
                        Positioned(
                          top: fullscreenHintVideoRect.bottom + 4,
                          left: pictureArea.left,
                          right: layout.stage.width - pictureArea.right,
                          child: Center(
                            child: _PortraitFullscreenHint(
                              key: const Key('portrait-fullscreen-hint'),
                              onPressed: _toggleFullscreen,
                            ),
                          ),
                        ),
                      // 移动端暂停反馈：中心半透明灰白播放图标（抖音式）。
                      // 与加载圈同样对准画面中心，立放时不落在折痕上。
                      _statusSlot(
                        layout,
                        IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: shouldShowPausedIndicator(
                                mobile: _isMobilePlatform,
                                hasPlayer: _player != null,
                                playing: _playing,
                                // 连播过渡不算暂停，别闪一下中央播放图标。
                                loading: _loading || _autoAdvanceTransition,
                                hasError: _error != null,
                              )
                              ? 1
                              : 0,
                          duration: const Duration(milliseconds: 160),
                          child: const Center(
                            child: Icon(
                              Icons.play_arrow_rounded,
                              size: 64,
                              color: Color(0x9EFFFFFF),
                              shadows: <Shadow>[
                                Shadow(
                                  color: Color(0x59000000),
                                  blurRadius: 10,
                                ),
                              ],
                            ),
                          ),
                        ),
                        ),
                      ),
                      // 长按 2x 提示贴顶部居中（不挡画面）；
                      // 左右滑调进度仍用中央指示器。
                      // 时间接位置流实时刷新：桌面长按动辄几十秒，
                      // 用 build 时的快照会一直停在长按起点（issue #88）。
                      if (_holdSpeedActive)
                        _statusSlot(
                          layout,
                          Align(
                          alignment: Alignment.topCenter,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 104),
                            child: StreamBuilder<Duration>(
                              stream: _player?.stream.position,
                              initialData: _player?.state.position,
                              builder: (BuildContext context, _) =>
                                  _SeekIndicator(data: _seekIndicatorData()),
                            ),
                          ),
                          ),
                        ),
                      // 锁定角标独立于遮罩，桌面端与移动端统一随用户活动显示，
                      // 按 5 秒超时自动隐藏；与控制层无关地放在最上层，保证
                      // 锁定态唯一可点目标。
                      if (locked && _unlockVisible)
                        Align(
                          alignment: Alignment.topLeft,
                          child: SafeArea(
                            minimum: EdgeInsets.only(top: layout.controlsTop),
                            child: Padding(
                              padding: const EdgeInsets.only(left: 8, top: 52),
                              child: _GlassSquareButton(
                                icon: Icons.lock_rounded,
                                tooltip: '解除锁定',
                                onPressed: _toggleLock,
                              ),
                            ),
                          ),
                        ),
                      // 全屏北京时间（issue #202）：独立于自动隐藏的控制层，
                      // 沉浸观看与控制层锁定态都常显，但不进小窗、非全屏不显示。
                      // 位置避开 viewPadding（沉浸态 status bar 隐藏时 padding
                      // 可能为 0，刘海/挖孔要看 viewPadding）：控制层展开时放在
                      // 顶栏下方并左让右侧操作栏，收起时回到右上角。
                      ValueListenableBuilder<bool>(
                        valueListenable: fullscreenClockNotifier,
                        builder: (BuildContext context, bool enabled, Widget? _) {
                          if (!enabled || !_fullscreenIndicator || _miniPlayer) {
                            return const SizedBox.shrink();
                          }
                          final EdgeInsets viewPad =
                              MediaQuery.viewPaddingOf(context);
                          final EdgeInsets pad = MediaQuery.paddingOf(context);
                          final double safeTop = viewPad.top > pad.top
                              ? viewPad.top
                              : pad.top;
                          final double safeRight = viewPad.right > pad.right
                              ? viewPad.right
                              : pad.right;
                          return AnimatedPositioned(
                            duration: const Duration(milliseconds: 160),
                            curve: Curves.easeOutCubic,
                            top: showControls ? safeTop + 52 : safeTop + 12,
                            right: showControls
                                ? safeRight + 72
                                : safeRight + 16,
                            child: IgnorePointer(
                              child: FullscreenClockBadge(
                                key: const Key('fullscreen-clock'),
                                now: widget.environment.now,
                              ),
                            ),
                          );
                        },
                      ),
                      if (_scrubbing)
                        _statusSlot(
                          layout,
                          Center(
                            child: _SeekIndicator(data: _seekIndicatorData()),
                          ),
                        ),
                      // 横屏亮度/音量调节 HUD（issue #175）：拖动中与松手后
                      // 短暂停留，图标 + 百分比 + 横向进度条。
                      if (_adjustShownValue != null)
                        _statusSlot(
                          layout,
                          Center(
                            child: _AdjustHud(
                              brightness: _adjustBrightness,
                              value: _adjustShownValue!,
                            ),
                          ),
                        ),
                      // 操作栏：竖屏右侧垂直居中（手机端只放弹幕 / 设置 /
                      // 收藏，不再贴着进度条，避免下方控制行拥挤）；
                      // 横屏（全屏 / 物理旋转）同样右侧垂直居中。
                      // 例外：竖屏常显档（issue #161 后续）——控制层不消失，
                      // 居中会长期挡画面中心，改锚到右下角贴底对齐（抖音式），
                      // 并缩小图标；其余档位保持居中。
                      // Duo：没全屏也没开面板的竖栏姿态改放进竖栏，见
                      // [_buildStripRail]；立放时横排，接在顶栏下面；横向
                      // 压在画面上时由 [_controlsFrame] 摆（同样右侧、上下
                      // 居中，窗口矮时夹在顶栏与底部控制列之间）。
                      if (showRail &&
                          !railInStrip &&
                          !railInFrame &&
                          !layout.tabletop) ...<Widget>[
                        if (isWide)
                          Positioned(
                            right: 10 + railInset,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: _buildActionRail(compact: false),
                            ),
                          )
                        else if (_portraitAlwaysVisible && compactControls)
                          Positioned(
                            right: 12 + railInset,
                            // 避开底部进度行与选集条（安全区内约 100~110 高）。
                            bottom: 120,
                            child: _buildActionRail(compact: compactControls),
                          )
                        else
                          Positioned(
                            right: 12 + railInset,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              // 桌面端即使窗口偏窄也保持宽屏操作栏
                              // （弹幕 / 弹幕设置 / 评论 / 收藏卡片），
                              // 不换成手机竖屏版布局。
                              child: _buildActionRail(
                                compact: compactControls,
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            ),
          ),
        ),
      ),
    ),
    );
  }
}

/// 长按快进/快退、左右滑调进度时的中央指示胶囊。
class _SeekIndicator extends StatelessWidget {
  const _SeekIndicator({required this.data});

  final ({IconData icon, String label, String time}) data;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(data.icon, size: 20, color: Colors.white),
          const SizedBox(width: 8),
          Text(
            data.label,
            style: const TextStyle(
              fontSize: 14,
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 10),
          Text(
            data.time,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.2,
              color: Colors.white.withValues(alpha: 0.75),
            ),
          ),
        ],
      ),
    );
  }
}

/// 横屏亮度/音量调节 HUD（issue #175）：与 [_SeekIndicator] 同款中央
/// 胶囊，多一条横向进度条直观表示 0..1 的位置。
class _AdjustHud extends StatelessWidget {
  const _AdjustHud({required this.brightness, required this.value});

  final bool brightness;
  final double value;

  @override
  Widget build(BuildContext context) {
    final double clamped = value.clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                brightness
                    ? Icons.brightness_6_rounded
                    : Icons.volume_up_rounded,
                size: 20,
                color: Colors.white,
              ),
              const SizedBox(width: 8),
              Text(
                brightness ? '亮度' : '音量',
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '${(clamped * 100).round()}%',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.2,
                  color: Colors.white.withValues(alpha: 0.75),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: 120,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: clamped,
                minHeight: 4,
                backgroundColor: Colors.white.withValues(alpha: 0.24),
                valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CenteredStatus extends StatelessWidget {
  const _CenteredStatus({this.loading = false, this.message, this.onRetry});

  final bool loading;
  final String? message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: loading
          ? const SizedBox(
              width: 26,
              height: 26,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  message ?? '',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: Colors.white.withValues(alpha: 0.86),
                  ),
                ),
                const SizedBox(height: 14),
                Material(
                  color: AppTokens.immersiveAccent,
                  borderRadius: BorderRadius.circular(9),
                  child: InkWell(
                    onTap: onRetry,
                    borderRadius: BorderRadius.circular(9),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 9,
                      ),
                      child: Text(
                        '重试',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _PlayerTopBar extends StatelessWidget {
  const _PlayerTopBar({
    required this.drama,
    required this.episodeNumber,
    required this.qualityLabel,
    required this.sleepTimer,
    required this.onSleepTimer,
    this.showMobileActions = false,
    this.speedLabel = '',
    this.onSpeed,
    this.isFullscreen = false,
    this.onToggleFullscreen,
    this.onCast,
    this.casting = false,
    this.onDownload,
    this.downloadDone = false,
    this.downloadTooltip = '下载本集',
  });

  final Drama drama;
  final int episodeNumber;

  /// 当前流清晰度（如 1080P）；空串表示未就绪，副标题只显示集数。
  final String qualityLabel;

  /// 定时关闭的状态与入口：各布局都放在顶栏右侧，随状态切换倒计时。
  final ValueListenable<SleepTimerState?> sleepTimer;
  final VoidCallback onSleepTimer;

  /// 移动端竖屏：标题右侧放倍速 pill 与全屏按钮（全屏从底部控制行上移）。
  final bool showMobileActions;
  final String speedLabel;
  final VoidCallback? onSpeed;
  final bool isFullscreen;
  final VoidCallback? onToggleFullscreen;

  /// 投屏入口；null 表示当前平台不展示（例如 iOS 未开启实验性开关）。
  final VoidCallback? onCast;
  final bool casting;

  /// 下载入口：null 不展示（移动端收进播放设置弹层）；[downloadDone] 置灰。
  final VoidCallback? onDownload;
  final bool downloadDone;
  final String downloadTooltip;

  @override
  Widget build(BuildContext context) {
    final String subtitle = qualityLabel.isEmpty
        ? '第$episodeNumber集'
        : '第$episodeNumber集 · $qualityLabel';
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 6, 0),
      child: Row(
        children: <Widget>[
          IconButton(
            tooltip: '返回',
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(
              Icons.arrow_back_ios_new_rounded,
              size: 20,
              color: Colors.white,
            ),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 44, height: 44),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  drama.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: Colors.white.withValues(alpha: 0.94),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.2,
                    color: Colors.white.withValues(alpha: 0.60),
                  ),
                ),
              ],
            ),
          ),
          if (onCast != null)
            _GlassSquareButton(
              icon: casting
                  ? Icons.cast_connected_rounded
                  : Icons.cast_rounded,
              tooltip: casting ? '正在投屏' : '投屏',
              onPressed: onCast!,
            ),
          // 桌面端顶栏放下载按钮（移动端顶栏挤，下载收进播放设置弹层）。
          if (onDownload != null)
            _GlassSquareButton(
              icon: downloadDone
                  ? Icons.download_done_rounded
                  : Icons.download_rounded,
              tooltip: downloadTooltip,
              onPressed: downloadDone ? null : onDownload,
            ),
          // macOS 窗口置顶在原生标题栏图钉（WindowPinManager），顶栏不放入口。
          // 定时关闭：竖屏与宽屏布局都放在顶栏右侧，标题是 Expanded 不会挤溢出。
          SleepTimerEntry(timer: sleepTimer, onTap: onSleepTimer),
          if (showMobileActions) ...<Widget>[
            _RailTextAction(label: speedLabel, onTap: onSpeed ?? () {}),
            _GlassSquareButton(
              icon: isFullscreen
                  ? Icons.fullscreen_exit_rounded
                  : Icons.fullscreen_rounded,
              tooltip: isFullscreen ? '退出全屏' : '全屏',
              onPressed: onToggleFullscreen ?? () {},
            ),
          ],
        ],
      ),
    );
  }
}

class _GlassSquareButton extends StatelessWidget {
  const _GlassSquareButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.iconColor,
    this.width,
  });

  final IconData icon;
  final String tooltip;

  /// 为 null 时按钮置灰不可点（如「已下载」状态下的下载按钮）。
  final VoidCallback? onPressed;
  final Color? iconColor;

  /// 横向占的宽度；null 为自然宽度（触屏上是 48pt 的点按区）。底部控制行
  /// 放不下时据此挤紧，见 [_PlaybackProgress]。
  final double? width;

  @override
  Widget build(BuildContext context) {
    final Widget button = IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(
        icon,
        size: 20,
        color: iconColor ?? Colors.white.withValues(alpha: 0.86),
      ),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 36, height: 36),
    );
    return width == null ? button : SizedBox(width: width, child: button);
  }
}

/// 后台着色器编译的非阻塞提示：只读展示，不拦截播放控制与超分切换。
class _BackgroundCompileHint extends StatelessWidget {
  const _BackgroundCompileHint({super.key, required this.shaderLabel});

  final String shaderLabel;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xCC000000),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0x1FFFFFFF)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '正在后台编译 $shaderLabel 着色器，可继续播放或切换其他选项，完成后自动应用',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: Colors.white.withValues(alpha: 0.92),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 移动端暂停反馈：有播放器、未播放、未加载、无错误时显示中心播放图标。
@visibleForTesting
bool shouldShowPausedIndicator({
  required bool mobile,
  required bool hasPlayer,
  required bool playing,
  required bool loading,
  required bool hasError,
}) {
  return mobile && hasPlayer && !playing && !loading && !hasError;
}

/// 长按中间 1/3 打开播放设置；两侧仍走临时 2x。
@visibleForTesting
bool isPlayerSheetZone(double x, double width) {
  if (width <= 0) {
    return false;
  }
  return x >= width / 3 && x <= width * 2 / 3;
}

const double _swipeCommitFraction = 0.28;
const double _swipeCommitVelocity = 800;

/// 相邻集预解析开关（只缓存解析结果，不建第二个播放器）。
const bool _kEnablePrefetch = true;

const Duration _nextEpisodeLead = Duration(seconds: 30);

@visibleForTesting
bool shouldPrefetchAndroidHead({
  required Duration remaining,
  required Duration bufferedAhead,
}) =>
    remaining <= _nextEpisodeLead &&
    remaining >= const Duration(seconds: 2) &&
    bufferedAhead >= const Duration(seconds: 2);

/// 哪种流值得暖片头：渐进 MP4 的直链才行。加密（cenc）流同样可暖——
/// 回环服务原样转发密文字节，mpv 在 open 前设的 decryption_key 照常解密
/// （issue #149 安卓切集黑屏：此前带密钥整批被排除，只能冷开流）。
/// 扩展片源的专用请求头仅供播放器直连，不能交给片头缓存或回环服务。
@visibleForTesting
bool canWarmEpisodeHead({required StreamInfo stream, required Uri? uri}) =>
    stream.httpHeaders == null &&
    !stream.undecodable &&
    !stream.hls &&
    !stream.dash &&
    uri != null &&
    uri.hasAuthority &&
    (uri.scheme == 'https' || uri.scheme == 'http');

/// 允许第二路预加载做无缝切集的平台。桌面与 Android 开启，iOS 沿用单
/// 播放器开流。
///
/// Android 曾按 texture 模式建第二路（issue #149 真机零黑帧），但该配置
/// 在安卓默认落到 `vo=gpu + hwdec=no` 全软解，issue #150 二轮复测否决
/// 后关门禁。现在第二路改用与主播放器同款的 embed 配置建（见
/// [preloadOutputModeForPlatform]）：显式 `hwdec=mediacodec` 不仅绕开
/// 插件「硬件加速关 → 默认软解」的选择，连播提升后也仍是硬解管线；
/// 运行时再由 hwdec-current 探针确认实际解码方式，不对就回退关门禁。
@visibleForTesting
bool seamlessPreloadEnabledForPlatform(TargetPlatform platform) =>
    platform == TargetPlatform.android ||
    platform == TargetPlatform.windows ||
    platform == TargetPlatform.macOS ||
    platform == TargetPlatform.linux;

/// 第二路预加载播放器的输出模式。安卓用 embed（与主播放器完全同款的
/// `vo=mediacodec_embed + hwdec=mediacodec`），其余平台保持既有 texture
/// 路径不变。在安卓插件里两种模式最终都渲染到同一套纹理表面，差别只在
/// vo/hwdec 选择——这正是 #150 软解的来源，故只在安卓换配置。
@visibleForTesting
VideoOutputMode preloadOutputModeForPlatform(TargetPlatform platform) =>
    platform == TargetPlatform.android
        ? VideoOutputMode.embed
        : VideoOutputMode.texture;

/// 运行时硬解探针的判定：`hwdec-current` 读不到（null/空）视为未知放行，
/// 只有明确落在软解 `no` 上才判不可接受（交给黑帧同款回退链处理）。
@visibleForTesting
bool hardDecodeAccepted(String? hwdecCurrent) => hwdecCurrent != 'no';

/// 安卓预加载的就绪判据：第二路必须已经解出首帧尺寸与时长才算备好，
/// 只 open 成功不算，宁可判超时走回原开流链路也不提升一帧未出的播放器。
@visibleForTesting
bool preloadFirstFrameReady({
  required int width,
  required int height,
  required Duration duration,
}) =>
    width > 0 && height > 0 && duration > Duration.zero;

/// 一帧是否近乎全黑：采样约 1024 个像素，任一通道最大值达到 8 即判非黑。
/// 无有效像素数据时不判定（返回 false），避免误回退正常画面。
@visibleForTesting
bool frameMostlyBlack({
  required Uint8List rgba,
  required int width,
  required int height,
}) {
  if (width <= 0 || height <= 0) return false;
  final int total = width * height;
  if (rgba.length < total * 4) return false;
  final int step = total > 1024 ? total ~/ 1024 : 1;
  for (int i = 0; i < total; i += step) {
    final int o = i * 4;
    final int r = rgba[o];
    final int g = rgba[o + 1];
    final int b = rgba[o + 2];
    final int brightest = r > g ? (r > b ? r : b) : (g > b ? g : b);
    if (brightest >= 8) return false;
  }
  return true;
}

/// 下一集预解析目标；最后一集或不合法输入返回 0。
@visibleForTesting
int nextPreloadEpisode(int current, int count) {
  if (count <= 0 || current < 1 || current >= count) {
    return 0;
  }
  return current + 1;
}

/// 片尾暂停是否要压住控制层（不弹标题与进度条）。
///
/// 只有「确实会连播」且「暂停来自片尾」时才压；最后一集、关自动播放、
/// 定时「播完本集」都要正常唤出控制层。
@visibleForTesting
bool shouldSuppressPauseControls({
  required bool autoPlay,
  required bool sleepTimerStopsAtEpisodeEnd,
  required bool lastEpisode,
  required bool episodeEnded,
}) {
  return episodeEnded &&
      autoPlay &&
      !sleepTimerStopsAtEpisodeEnd &&
      !lastEpisode;
}

/// 是否应该开始预加载下一集。
@visibleForTesting
bool shouldStartPreload({
  required bool enabled,
  required bool alreadyPreloaded,
  required bool preloading,
  required bool miniPlayer,
  required bool switchingQuality,
  required bool loading,
  required bool failedThisEpisode,
  required bool autoAdvanceExpected,
  required Duration remaining,
  Duration lead = const Duration(seconds: 8),
  Duration minimum = const Duration(seconds: 1),
}) {
  if (!enabled ||
      alreadyPreloaded ||
      preloading ||
      miniPlayer ||
      switchingQuality ||
      loading ||
      failedThisEpisode ||
      !autoAdvanceExpected) {
    return false;
  }
  return remaining <= lead && remaining >= minimum;
}

/// 预加载播放器是否可以提升为当前集。
@visibleForTesting
bool shouldPromotePreload({
  required bool hasPreload,
  required int? preloadEpisode,
  required int currentEpisode,
}) {
  return hasPreload && preloadEpisode == currentEpisode + 1;
}

/// 切换超分模式/档位时是否应作废预加载槽上的旧超分状态：
/// 切到 `off` 或非后台预编译模式（如切换硬件 VPP / 快着色器 / 档位）时作废
/// 不匹配的旧预挂状态，避免后续切到冷缓存后台编译模式时复活已放弃模式；
/// 直接切到后台预编译模式（如 ArtCNN）时保留既有预挂模式作为编译期回退基线。
@visibleForTesting
bool shouldClearPreloadSuperResolution({
  required SuperResolutionMode targetMode,
  required SuperResolutionTier targetTier,
  required bool selectionChanged,
  required bool backgroundCompileMode,
  PreloadSuperResolutionState? preloadState,
}) {
  if (targetMode == SuperResolutionMode.off) {
    return true;
  }
  if (backgroundCompileMode) {
    return false;
  }
  return selectionChanged ||
      (preloadState != null && !preloadState.matches(targetMode, targetTier));
}

/// `_preloadNext` 在途异步阶段完成后，校验已预挂载的超分状态是否已过期。
///
/// 除关闭超分或 `_srPreloadResetEpoch` 变化外，若当前已回退/切至非后台编译模式
/// 且与预挂载结果不匹配，同样必须作废清理，避免把失败的后台编译模式提交入槽。
@visibleForTesting
bool shouldInvalidateInFlightPreloadSuperResolution({
  required SuperResolutionMode currentMode,
  required SuperResolutionTier currentTier,
  required bool backgroundCompileMode,
  required bool resetEpochChanged,
  required PreloadSuperResolutionState preloadState,
}) {
  if (currentMode == SuperResolutionMode.off || resetEpochChanged) {
    return true;
  }
  if (backgroundCompileMode) {
    return false;
  }
  return !preloadState.matches(currentMode, currentTier);
}

/// 在无缝交接窗口内按播放/暂停键取消交接后，若当前主播放器已处于暂停/播完态
/// （如 EOF 门控切屏期间），直接保持暂停而不调用 `playOrPause()`，
/// 避免把已播完的上一集从 00:00 重新起播。
@visibleForTesting
bool shouldPauseWithoutToggleAfterHandoffCancel({
  required bool wasHandoffActive,
  required bool mainPlaying,
}) => wasHandoffActive && !mainPlaying;

/// Windows 的备用播放器停在开头，至少缓存两秒（超短片缓存到片尾）。
bool _windowsPreloadReady(Rect? texture, PlayerState state) =>
    desktopPreloadReady(
      texture: texture,
      duration: state.duration,
      buffer: state.buffer,
      videoWidth: state.width ?? state.videoParams.dw,
      videoHeight: state.height ?? state.videoParams.dh,
    );

/// 上下滑松手方向：1 = 下一集，-1 = 上一集，0 = 回弹。
@visibleForTesting
int swipeCommitDirection({
  required double dy,
  required double velocity,
  required double height,
}) {
  if (height <= 0) {
    return 0;
  }
  final double threshold = height * _swipeCommitFraction;
  if (dy < 0 && (dy.abs() >= threshold || velocity <= -_swipeCommitVelocity)) {
    return 1;
  }
  if (dy > 0 && (dy.abs() >= threshold || velocity >= _swipeCommitVelocity)) {
    return -1;
  }
  return 0;
}

/// 横屏竖滑分区（issue #175）：起点在左半屏调亮度，右半屏调音量。
@visibleForTesting
bool adjustZoneIsBrightness(double x, double width) =>
    width <= 0 || x < width / 2;

/// 顶部系统手势保护区高度（逻辑像素，issue #223）：覆盖状态栏高度并留触摸余量。
const double kTopEdgeGestureGuardExtent = 32;

/// 手指按下点是否落在顶部系统手势保护区内（按屏幕全局纵坐标判断）。
@visibleForTesting
bool topEdgeGestureGuarded(double globalDy) =>
    globalDy >= 0 && globalDy <= kTopEdgeGestureGuardExtent;

/// 竖滑位移换算到 0..1：上滑（dy 为负）增大、下滑减小，整屏高位移
/// 走满全值域；起点与结果都钳制在 0..1。
@visibleForTesting
double adjustValue({
  required double start,
  required double dy,
  required double extent,
}) {
  if (extent <= 0) {
    return start.clamp(0.0, 1.0);
  }
  return (start - dy / extent).clamp(0.0, 1.0);
}

String _formatDuration(Duration value) {
  final int totalSeconds = value.inSeconds;
  final int minutes = (totalSeconds ~/ 60) % 60;
  final int seconds = totalSeconds % 60;
  final int hours = totalSeconds ~/ 3600;
  final String mm = minutes.toString().padLeft(2, '0');
  final String ss = seconds.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
}

/// 底部控制区（参考桌面播放器惯例）：
/// 上行——当前时间、全宽细进度条、总时长两端对齐；
/// 下行——上一集 / 播放暂停 / 下一集 / 静音 + 内联音量条靠左，
/// 倍速 / 清晰度 / 选集 / 全屏靠右。
class _PlaybackProgress extends StatelessWidget {
  const _PlaybackProgress({
    super.key,
    required this.player,
    required this.onTogglePlay,
    this.playFocusNode,
    required this.onSeek,
    required this.onPrevious,
    required this.onNext,
    required this.muted,
    required this.volume,
    required this.onToggleMute,
    this.onVolumeChangeStart,
    required this.onVolumeChanged,
    this.onVolumeChangeEnd,
    this.onArrowRightHold,
    required this.speedLabel,
    required this.onSpeed,
    this.onSuperResolution,
    this.superResolutionSelected = false,
    required this.onShowQuality,
    required this.onOpenEpisodes,
    this.rotateButton,
    this.miniPlayerButton,
    this.bossKeyButton,
    required this.isFullscreen,
    required this.onToggleFullscreen,
    this.compact = false,
    this.episodeNumber = 1,
    this.episodeTotal = 0,
  });

  final Player player;
  final VoidCallback onTogglePlay;

  /// 宽屏/电视控制栏里那个播放键的焦点节点（遥控器进入时落在这里）。
  final FocusNode? playFocusNode;
  final ValueChanged<double> onSeek;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final bool muted;
  final double volume;
  final VoidCallback onToggleMute;
  final ValueChanged<double>? onVolumeChangeStart;
  final ValueChanged<double> onVolumeChanged;
  final ValueChanged<double>? onVolumeChangeEnd;

  /// 桌面：音量条聚焦时长按 → 的点按/长按判定（[_PlayerScreenState
  /// ._handleArrowRight]）。传 null（电视端）保持 Slider 内建 ←/→ 调值。
  final bool Function(KeyEvent event)? onArrowRightHold;
  final String speedLabel;
  final VoidCallback onSpeed;

  /// Windows 超分入口；null（非 Windows）不展示。
  final VoidCallback? onSuperResolution;
  final bool superResolutionSelected;
  final VoidCallback onShowQuality;
  final VoidCallback onOpenEpisodes;

  /// 桌面「旋转画面」入口；null 不展示（移动端 / 小窗）。
  final Widget? rotateButton;
  final Widget? miniPlayerButton;

  /// 桌面老板键入口（issue #159）；null 不展示（移动端 / 小窗 / 已在设置关闭）。
  final Widget? bossKeyButton;
  final bool isFullscreen;
  final VoidCallback onToggleFullscreen;
  final bool compact;

  /// 竖屏底部选集条要显示的当前集与总集数（0 = 未知）。
  final int episodeNumber;
  final int episodeTotal;

  /// 音量条窄到这个宽度以下就不值得留了。
  static const double _minVolumeSlider = 40;

  /// 图标键挤紧时每个最少占的宽度：按键本身的大小，再窄就叠在一起了。
  /// 眼下最窄的一处（Duo 外屏竖着全屏，安全宽度 382）算出来是 43 上下，
  /// 在设计规范对密集工具栏的下限 40 之上；窗格再窄才会接着往下收。
  static const double _minButtonPitch = 36;

  /// 传输键与音量之间的间隔。
  static const double _volumeGap = 6;

  /// 控制行怎么排才放得下：[slider] 留不留音量条，[pitch] 每个图标键占
  /// 多宽（null = 自然宽度）。
  ///
  /// 窄窗格（Duo 内屏半折、外屏竖着全屏，只有三四百点宽）放不下整行：
  /// 先收起音量条（静音键还在，音量在竖滑手势和「播放设置」里），再把
  /// 图标键的横向点按区从 48 往下收（见 [_minButtonPitch]），高度不变。
  /// 按键一个不少、顺序不变——折起与展平之间控件不增不减（HIG）。
  ///
  /// 只在触屏平台收：那里每个图标键占满 48pt 点按区，宽度算得准。桌面的
  /// 点按区随主题收紧，窗口也宽，维持原样。
  ({bool slider, double? pitch}) _fit(BuildContext context, double width) {
    if (compact ||
        Theme.of(context).materialTapTargetSize !=
            MaterialTapTargetSize.padded) {
      return (slider: true, pitch: null);
    }
    // 上一集 / 播放 / 下一集 / 静音 / 清晰度 / 选集 / 全屏（外加超分）可以
    // 挤紧；旋转、小窗、老板键是外面建好传进来的，按自然宽度算。
    final int own = 7 + (onSuperResolution == null ? 0 : 1);
    final int passed =
        (rotateButton == null ? 0 : 1) +
        (miniPlayerButton == null ? 0 : 1) +
        (bossKeyButton == null ? 0 : 1);
    final double room =
        width -
        _volumeGap -
        _RailTextAction.widthOf(context, speedLabel) -
        passed * kMinInteractiveDimension;
    final double natural = own * kMinInteractiveDimension;
    if (room >= natural) {
      return (slider: room - natural >= _minVolumeSlider, pitch: null);
    }
    final double pitch = room / own;
    return (
      slider: false,
      pitch: pitch < _minButtonPitch ? _minButtonPitch : pitch,
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) =>
        _buildContent(context, _fit(context, box.maxWidth)),
  );

  Widget _buildContent(
    BuildContext context,
    ({bool slider, double? pitch}) fit,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        StreamBuilder<Duration>(
          stream: player.stream.position,
          initialData: player.state.position,
          builder: (BuildContext context, AsyncSnapshot<Duration> posSnap) {
            return StreamBuilder<Duration>(
              stream: player.stream.duration,
              initialData: player.state.duration,
              builder: (BuildContext context, AsyncSnapshot<Duration> durSnap) {
                final Duration position = posSnap.data ?? Duration.zero;
                final Duration total = durSnap.data ?? Duration.zero;
                final double fraction = total.inMilliseconds > 0
                    ? (position.inMilliseconds / total.inMilliseconds).clamp(
                        0.0,
                        1.0,
                      )
                    : 0.0;
                return Column(
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Text(
                          _formatDuration(position),
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.2,
                            color: Colors.white.withValues(alpha: 0.72),
                          ),
                        ),
                        Expanded(
                          child: Semantics(
                            label: '播放进度 ${(fraction * 100).round()}%',
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              child: _ProgressBar(
                                value: fraction,
                                onSeek: onSeek,
                              ),
                            ),
                          ),
                        ),
                        Text(
                          _formatDuration(total),
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.2,
                            color: Colors.white.withValues(alpha: 0.72),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    // 移动端竖屏：进度条下方一行选集入口，点开选集面板。
                    // 侧栏的选集已移除，这里是竖屏唯一的选集入口，所以只有
                    // 「确定只有一集」（电影 / 单集）才不展示；分集没拉到
                    // （总数为 0）仍要留着，否则用户会没有入口。
                    if (compact && episodeTotal != 1)
                      Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 6),
                        child: _CompactEpisodeBar(
                          episodeNumber: episodeNumber,
                          total: episodeTotal,
                          onTap: onOpenEpisodes,
                        ),
                      ),
                    Row(
                      children: <Widget>[
                        // 移动端竖屏：点画面暂停、上下滑切集；全屏与倍速
                        // 已上移到顶栏，底部只留时间与进度条。
                        if (!compact) ...<Widget>[
                          _GlassSquareButton(
                            width: fit.pitch,
                            icon: Icons.skip_previous_rounded,
                            tooltip: '上一集',
                            onPressed: onPrevious,
                          ),
                          StreamBuilder<bool>(
                            stream: player.stream.playing,
                            initialData: player.state.playing,
                            builder:
                                (
                                  BuildContext context,
                                  AsyncSnapshot<bool> snapshot,
                                ) {
                                  final bool playing =
                                      snapshot.data ?? false;
                                  return Semantics(
                                    button: true,
                                    label: playing ? '暂停' : '播放',
                                    child: SizedBox(
                                    width: fit.pitch,
                                    child: IconButton(
                                      tooltip: playing ? '暂停' : '播放',
                                      focusNode: playFocusNode,
                                      onPressed: onTogglePlay,
                                      icon: Icon(
                                        playing
                                            ? Icons.pause_rounded
                                            : Icons.play_arrow_rounded,
                                        size: 26,
                                        color: Colors.white,
                                      ),
                                      padding: EdgeInsets.zero,
                                      constraints:
                                          const BoxConstraints.tightFor(
                                            width: 34,
                                            height: 34,
                                          ),
                                    ),
                                    ),
                                  );
                                },
                          ),
                          _GlassSquareButton(
                            width: fit.pitch,
                            icon: Icons.skip_next_rounded,
                            tooltip: '下一集',
                            onPressed: onNext,
                          ),
                          const SizedBox(width: _volumeGap),
                          _GlassSquareButton(
                            width: fit.pitch,
                            icon: muted
                                ? Icons.volume_off_rounded
                                : Icons.volume_up_rounded,
                            tooltip: muted ? '取消静音' : '静音',
                            onPressed: onToggleMute,
                          ),
                          if (!fit.slider)
                            const Spacer()
                          else
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: SizedBox(
                                width: 90,
                                child: SliderTheme(
                                  data: SliderThemeData(
                                    trackHeight: 3,
                                    overlayShape: SliderComponentShape.noOverlay,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 5,
                                    ),
                                    activeTrackColor: AppTokens.immersiveAccent,
                                    inactiveTrackColor: Colors.white.withValues(
                                      alpha: 0.24,
                                    ),
                                    thumbColor: Colors.white,
                                  ),
                                  child: _EscapableSlider(
                                    // 音量条聚焦时长按 → 也归临时倍速管，
                                    // 不再被 Slider 抢成持续调高音量（issue #88）。
                                    onArrowRight: onArrowRightHold,
                                    builder: (FocusNode node) => Slider(
                                      focusNode: node,
                                      value: (muted ? 0.0 : volume).clamp(
                                        0.0,
                                        1.0,
                                      ),
                                      onChangeStart: onVolumeChangeStart,
                                      onChanged: onVolumeChanged,
                                      onChangeEnd: onVolumeChangeEnd,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (onSuperResolution != null)
                            _GlassSquareButton(
                              width: fit.pitch,
                              icon: Icons.auto_awesome_rounded,
                              tooltip: '超分辨率',
                              iconColor: superResolutionSelected
                                  ? AppTokens.immersiveAccent
                                  : null,
                              onPressed: onSuperResolution,
                            ),
                          _RailTextAction(
                            label: speedLabel,
                            onTap: onSpeed,
                          ),
                          _GlassSquareButton(
                            width: fit.pitch,
                            icon: Icons.high_quality_rounded,
                            tooltip: '清晰度',
                            onPressed: onShowQuality,
                          ),
                          _GlassSquareButton(
                            width: fit.pitch,
                            icon: Icons.list_rounded,
                            tooltip: '选集',
                            onPressed: onOpenEpisodes,
                          ),
                          ?rotateButton,
                          ?miniPlayerButton,
                          ?bossKeyButton,
                          _GlassSquareButton(
                            width: fit.pitch,
                            icon: isFullscreen
                                ? Icons.fullscreen_exit_rounded
                                : Icons.fullscreen_rounded,
                            tooltip: isFullscreen ? '退出全屏' : '全屏',
                            onPressed: onToggleFullscreen,
                          ),
                        ],
                      ],
                    ),
                  ],
                );
              },
            );
          },
        ),
      ],
    );
  }
}

/// 竖屏播放横屏片源时，画面下方黑边右侧的「全屏」入口。
/// 常驻显示（不进控制层），点一下进横屏全屏，和顶栏的全屏按钮同一个动作。
class _PortraitFullscreenHint extends StatelessWidget {
  const _PortraitFullscreenHint({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '全屏播放',
      child: Material(
        color: const Color(0x73000000),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0x1FFFFFFF)),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.fullscreen_rounded,
                  size: 16,
                  color: Color(0xE6FFFFFF),
                ),
                SizedBox(width: 4),
                Text(
                  '全屏',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: Color(0xE6FFFFFF),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 移动端竖屏、进度条下方的选集入口。
/// 一行深色胶囊：列表图标 +「选集」+ 当前集 / 总集数 + 上箭头，
/// 点开的是和右侧操作栏同一个选集面板。
class _CompactEpisodeBar extends StatelessWidget {
  const _CompactEpisodeBar({
    required this.episodeNumber,
    required this.total,
    required this.onTap,
  });

  final int episodeNumber;
  final int total;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final String count = total > 0 ? '共 $total 集' : '';
    final String subtitle = count.isEmpty
        ? '第 $episodeNumber 集'
        : '第 $episodeNumber 集 · $count';
    return Semantics(
      button: true,
      label: '选集，当前$subtitle',
      child: Material(
        color: const Color(0x8C141418),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0x1FFFFFFF)),
            ),
            child: Row(
              children: <Widget>[
                const Icon(
                  Icons.video_library_outlined,
                  size: 17,
                  color: Color(0xFFE8E8EC),
                ),
                const SizedBox(width: 8),
                const Text(
                  '选集',
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.2,
                      color: Color(0xB3FFFFFF),
                    ),
                  ),
                ),
                const Icon(
                  Icons.keyboard_arrow_up_rounded,
                  size: 20,
                  color: Color(0xB3FFFFFF),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 底部控制行的文字按钮（倍速「1.5x」等）。
class _RailTextAction extends StatelessWidget {
  const _RailTextAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  static const TextStyle _style = TextStyle(
    fontSize: 12.5,
    height: 1.2,
    fontWeight: FontWeight.w600,
  );

  static TextScaler _scalerOf(BuildContext context) =>
      MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);

  /// 这个按钮排出来的宽度（含两侧留白），控制行据此判断放不放得下。
  static double widthOf(BuildContext context, String label) {
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: label,
        style: DefaultTextStyle.of(context).style.merge(_style),
      ),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: _scalerOf(context),
    )..layout();
    final double width = painter.width;
    painter.dispose();
    return width + 20;
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Text(
            label,
            textScaler: _scalerOf(context),
            style: _style.copyWith(color: Colors.white.withValues(alpha: 0.90)),
          ),
        ),
      ),
    );
  }
}

/// 主播放进度条：拖动中只本地预览位置，松手才提交一次 seek。
///
/// issue #142：旧实现把每个拖动事件都变成一次 seek，快速拖动时
/// 每秒几十上百个 seek 连发砸向播放器，画面卡顿甚至整进程崩溃。
/// 与小窗进度条、全屏滑动调进度同一语义：预览只改显示，松手落点才 seek。
class _ProgressBar extends StatefulWidget {
  const _ProgressBar({required this.value, required this.onSeek});

  final double value;
  final ValueChanged<double> onSeek;

  @override
  State<_ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<_ProgressBar> {
  /// 拖动中的预览分数；非拖动时为 null，显示播放器真实位置。
  double? _dragPreview;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 22,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double width = constraints.maxWidth;
          final double playedWidth = width * (_dragPreview ?? widget.value);

          double? fractionAt(Offset localPosition) {
            if (width <= 0) {
              return null;
            }
            return (localPosition.dx / width).clamp(0.0, 1.0);
          }

          return GestureDetector(
            key: const Key('player-progress-bar'),
            behavior: HitTestBehavior.opaque,
            // 单击：抬起时 seek 一次；拖动获胜后 tap 不再触发，
            // 故一次拖动全程只在松手时发一次 seek。
            onTapUp: (TapUpDetails details) {
              final double? fraction = fractionAt(details.localPosition);
              if (fraction != null) {
                widget.onSeek(fraction);
              }
            },
            onHorizontalDragStart: (DragStartDetails details) {
              setState(() => _dragPreview = fractionAt(details.localPosition));
            },
            onHorizontalDragUpdate: (DragUpdateDetails details) {
              setState(() => _dragPreview = fractionAt(details.localPosition));
            },
            onHorizontalDragEnd: (DragEndDetails details) {
              final double? preview = _dragPreview;
              setState(() => _dragPreview = null);
              if (preview != null) {
                widget.onSeek(preview);
              }
            },
            onHorizontalDragCancel: () {
              setState(() => _dragPreview = null);
            },
            child: Stack(
              alignment: Alignment.centerLeft,
              children: <Widget>[
                Container(
                  height: 2,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.24),
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
                Container(
                  width: playedWidth,
                  height: 2,
                  decoration: BoxDecoration(
                    color: AppTokens.immersiveAccent,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
                Positioned(
                  left: (playedWidth - 4).clamp(0, width),
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppTokens.immersiveAccent,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.85),
                        width: 1,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _NextEpisodePanel extends StatelessWidget {
  const _NextEpisodePanel({
    required this.drama,
    required this.nextEpisode,
    required this.episodeTitle,
    required this.autoPlay,
    required this.enabled,
    required this.onToggleAutoPlay,
    required this.onOpenNext,
  });

  final Drama drama;
  final int nextEpisode;

  /// 当前集标题；用于在「下一集」卡片里展示剧集名。
  final String episodeTitle;
  final bool autoPlay;

  /// 已是最后一集时禁用跳转。
  final bool enabled;
  final VoidCallback onToggleAutoPlay;
  final VoidCallback onOpenNext;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 12),
      decoration: const BoxDecoration(
        color: Color(0xFF101014),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(top: BorderSide(color: Color(0x14FFFFFF), width: 0.8)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Text(
                  '下一集',
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const Spacer(),
                Text(
                  '自动播放',
                  style: TextStyle(
                    fontSize: 10.5,
                    height: 1.2,
                    color: Colors.white.withValues(alpha: 0.52),
                  ),
                ),
                const SizedBox(width: 7),
                _AutoPlaySwitch(value: autoPlay, onToggle: onToggleAutoPlay),
              ],
            ),
            const SizedBox(height: 11),
            Opacity(
              opacity: enabled ? 1 : 0.45,
              child: InkWell(
                onTap: enabled ? onOpenNext : null,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: <Widget>[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: SizedBox(
                          width: 56,
                          height: 72,
                          child: PosterArtwork(
                            drama: drama,
                            variant: PosterVariant.thumb,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '第$nextEpisode集',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                height: 1.25,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              episodeTitle.isNotEmpty
                                  ? episodeTitle
                                  : drama.episodeTitle(nextEpisode),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.3,
                                color: Colors.white.withValues(alpha: 0.58),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        Icons.play_circle_outline_rounded,
                        size: 26,
                        color: Colors.white.withValues(alpha: 0.74),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AutoPlaySwitch extends StatelessWidget {
  const _AutoPlaySwitch({required this.value, required this.onToggle});

  final bool value;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      toggled: value,
      label: '自动播放',
      child: GestureDetector(
        onTap: onToggle,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 36,
          height: 21,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: value
                ? AppTokens.immersiveAccent
                : Colors.white.withValues(alpha: 0.20),
            borderRadius: BorderRadius.circular(11),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 17,
              height: 17,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 选集面板：季、集号区间和分集网格。
///
/// 点季只切换"当前要选哪一季的分集列表"，不立即换播放画面；
/// 选中某一集后才把「季 + 集」一起交给播放页，避免误点季就跳走。
class _EpisodeSheet extends StatefulWidget {
  const _EpisodeSheet({
    required this.episodes,
    required this.current,
    required this.seasonsFuture,
    required this.currentSeriesId,
    required this.loadEpisodes,
    this.onPicked,
    this.header,
    this.bottomInset = 0,
  });

  /// 非 null 表示常驻面板：选中后回调而不是 pop，并跟随播放页的当前集。
  final ValueChanged<_EpisodePick>? onPicked;

  /// 常驻面板顶部的剧集信息，和选集排成一列一起滚动；弹层不用。
  final Widget? header;

  /// 常驻面板的内容滚到窗口底边，末尾要垫出的高度（主屏幕指示条等）；
  /// 弹层在安全区内，不用。
  final double bottomInset;

  /// 当前播放季的分集（首屏直接复用，不重复请求）；为空表示还没拉回来。
  final List<EpisodeInfo> episodes;
  final int current;

  /// 多季剧的季列表（可能还在请求中）；不足两季时不显示季行。
  final Future<List<SeasonInfo>> seasonsFuture;
  final String currentSeriesId;

  /// 按季拉分集；点其他季时按需调用。
  final Future<List<EpisodeInfo>> Function(String seriesId) loadEpisodes;

  @override
  State<_EpisodeSheet> createState() => _EpisodeSheetState();
}

class _EpisodeSheetState extends State<_EpisodeSheet> {
  late String _seriesId = widget.currentSeriesId;
  late List<EpisodeInfo> _episodes = widget.episodes;
  List<SeasonInfo> _seasons = const <SeasonInfo>[];
  bool _loading = false;
  String? _error;

  /// 季切换请求序号：连点多个季时只认最后一次的结果。
  int _seasonToken = 0;

  /// 分集网格滚动控制器：打开面板时定位到当前集所在行。
  late final ScrollController _gridController = ScrollController(
    // 常驻面板进出全屏要恢复原位置，弹层每次打开都定位到当前集。
    keepScrollOffset: widget.onPicked != null,
  );

  /// 手动切到的区间首集下标。未手动切换时，按正在播放的集定位。
  int? _rangeStart;

  /// 是否需要在下一次布局后把网格滚到当前集（首次打开 / 换季拉回数据）。
  bool _scrollToCurrentPending = false;

  /// 最近一次布局时网格的宽度，以及网格前面内容的高度——常驻面板里网格
  /// 只是整列中的一段，前面还有剧集信息；弹层里网格自己滚，为 0。
  double _gridWidth = 0;
  double _gridLeading = 0;

  /// 视口底部被主屏幕指示条占去的高度：常驻面板的内容滚到窗口底边，
  /// 压在那一段里的行不算「在眼前」。弹层在安全区内，为 0。
  double _gridBottomInset = 0;

  @override
  void initState() {
    super.initState();
    // 面板先开、数据后补：季列表在请求中，或刚进播放页分集还没回来，
    // 都先让面板立即可见，不让用户觉得点了没反应。
    unawaited(_loadSeasons());
    if (widget.episodes.isEmpty) {
      _loading = true; // initState 里直接赋值即可，无需 setState
      unawaited(_fetchEpisodes(_seriesId));
    }
    // 弹层一打开就定位到当前集。常驻面板不抢：它先给人看的是顶部的
    // 剧集信息，当前集的跟随见 [didUpdateWidget]。
    _scrollToCurrentPending = widget.onPicked == null;
  }

  @override
  void didUpdateWidget(_EpisodeSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onPicked == null) {
      return; // 弹层是一次性的，不跟随播放页。
    }
    // 只有原来的当前集就在眼前，才跟着新的当前集滚：人已经滚去读简介
    // 或翻别的集时，自动连播不把面板拽走。
    final bool following =
        _seriesId == oldWidget.currentSeriesId &&
        _rowVisible(_rowOf(oldWidget.current));
    final bool seasonChanged =
        widget.currentSeriesId != oldWidget.currentSeriesId;
    if (seasonChanged && widget.currentSeriesId != _seriesId) {
      _seriesId = widget.currentSeriesId;
      _episodes = const <EpisodeInfo>[];
      _error = null;
      _loading = true;
      if (widget.episodes.isEmpty) {
        unawaited(_fetchEpisodes(_seriesId));
      }
    }
    if (_seriesId == widget.currentSeriesId && widget.episodes.isNotEmpty) {
      _seasonToken++; // 播放页已有数据，作废自己还在路上的请求。
      _episodes = widget.episodes;
      _error = null;
      _loading = false;
    }
    if (seasonChanged || widget.current != oldWidget.current) {
      _scrollToCurrentPending = following;
    }
  }

  @override
  void dispose() {
    _gridController.dispose();
    super.dispose();
  }

  Future<void> _loadSeasons() async {
    final List<SeasonInfo> seasons = await widget.seasonsFuture;
    if (!mounted) {
      return;
    }
    setState(() => _seasons = seasons);
  }

  Future<void> _selectSeason(SeasonInfo season) async {
    if (season.seriesId == _seriesId) {
      return;
    }
    final bool empty = season.episodeCount <= 0;
    setState(() {
      // 空季不再发请求，也需要让上一季未完成的请求失效。
      if (empty) {
        _seasonToken++;
      }
      _rangeStart = null;
      _seriesId = season.seriesId;
      _episodes = const <EpisodeInfo>[];
      _error = empty ? '该季暂未开播，敬请期待' : null;
      _loading = !empty;
    });
    if (empty) {
      return;
    }
    await _fetchEpisodes(season.seriesId);
  }

  /// 拉某一季的分集：点季切换与「面板先开后补首屏」共用，只认最后一次请求。
  Future<void> _fetchEpisodes(String seriesId) async {
    final int token = ++_seasonToken;
    try {
      final List<EpisodeInfo> list = await widget.loadEpisodes(seriesId);
      if (!mounted || token != _seasonToken) {
        return;
      }
      setState(() {
        _episodes = list;
        _loading = false;
        _error = list.isEmpty ? '该季暂未开播，敬请期待' : null;
        // 数据到位后布局会变，下一帧再定位当前集（常驻面板不抢，同上）。
        _scrollToCurrentPending = widget.onPicked == null;
      });
    } on ApiException catch (error) {
      _showEpisodeLoadError(token, error.userMessage);
    } on SourceFailure catch (error) {
      _showEpisodeLoadError(token, error.message);
    }
  }

  // 切到其他季后，旧分集请求的失败也不能覆盖当前面板。
  void _showEpisodeLoadError(int token, String message) {
    if (!mounted || token != _seasonToken) return;
    setState(() {
      _loading = false;
      _error = message;
    });
  }

  /// 当前集号在分集列表里的下标；找不到（未开播等）返回 0，回落到列表顶部。
  int _indexOfNumber(int number) {
    for (int i = 0; i < _episodes.length; i++) {
      if (_episodes[i].number == number) {
        return i;
      }
    }
    return 0;
  }

  /// 格子列数随宽度收紧：桌面宽弹层 10 列、中等 7 列、手机 5 列，避免
  /// 百集面板被巨格撑爆。
  static int _columnsFor(double width) =>
      width >= 560 ? 10 : (width >= 380 ? 7 : 5);

  /// 某一集所在的行（按最近一次布局的列数）。
  int _rowOf(int number) => _indexOfNumber(number) ~/ _columnsFor(_gridWidth);

  /// 第 [row] 行在滚动内容里的起止位置；网格还没排过版时返回 null。
  ({double top, double bottom})? _rowSpan(int row) {
    if (row < 0 || _gridWidth <= 0) {
      return null;
    }
    final int columns = _columnsFor(_gridWidth);
    final double cellWidth = (_gridWidth - 32 - (columns - 1) * 7) / columns;
    final double cellHeight = cellWidth / 1.6;
    final double top = _gridLeading + row * (cellHeight + 7);
    return (top: top, bottom: top + cellHeight);
  }

  /// 第 [row] 行此刻是否完整地在视口里。
  bool _rowVisible(int row) {
    final ({double top, double bottom})? span = _rowSpan(row);
    if (span == null || !_gridController.hasClients) {
      return false;
    }
    final ScrollPosition position = _gridController.position;
    return span.top >= position.pixels &&
        span.bottom <=
            position.pixels + position.viewportDimension - _gridBottomInset;
  }

  /// 把网格滚到当前集所在行并尽量居中；面板刚开时视口还没量好， clamp 兜底。
  void _scrollToCurrent(int row) {
    final ({double top, double bottom})? span = _rowSpan(row);
    if (!mounted || span == null || !_gridController.hasClients) {
      return;
    }
    // 常驻面板里点的集本来就在眼前，再居中只会让列表跳一下。
    if (widget.onPicked != null && _rowVisible(row)) {
      return;
    }
    final ScrollPosition position = _gridController.position;
    final double viewport = position.viewportDimension - _gridBottomInset;
    final double target = span.top - (viewport - (span.bottom - span.top)) / 2;
    _gridController.jumpTo(target.clamp(0.0, position.maxScrollExtent));
  }

  String get _subtitle {
    if (_loading) return '加载中';
    if (_episodes.isEmpty) return '暂无分集';
    return '共${_episodes.length}集';
  }

  // 点击区间只切换网格，不退出面板。其他栏从首行开始浏览。
  void _selectRange(int start) {
    setState(() {
      _rangeStart = start;
      _scrollToCurrentPending = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    // Duo 常驻面板与简介一起连续滚动，只有弹层按用户设置分栏。
    if (widget.onPicked != null) {
      return _buildDocked(_seriesId == widget.currentSeriesId, _subtitle);
    }
    return ValueListenableBuilder<int>(
      valueListenable: episodesPerPageNotifier,
      builder: _buildSheet,
    );
  }

  Widget _buildSheet(BuildContext context, int pageSize, Widget? child) {
    // 手机横屏有季和区间两排标签，给下面的集号网格留出滚动空间。
    final double height = MediaQuery.sizeOf(context).height;
    final double maxHeight = height < 480 ? height * 0.88 : height * 0.62;
    final bool sameSeason = _seriesId == widget.currentSeriesId;
    final int currentIndex = sameSeason ? _indexOfNumber(widget.current) : 0;
    final EpisodeRange range = EpisodeRange(
      total: _episodes.length,
      pageSize: pageSize,
      anchor: _rangeStart ?? currentIndex,
    );
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            PlayerSheetHeader(title: '选集', subtitle: _subtitle),
            if (_seasons.length > 1) _buildSeasonRow(),
            if (range.count > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: EpisodeRangeTabs(
                  range: range,
                  onSelectStart: _selectRange,
                ),
              ),
            Flexible(child: _buildBody(range, sameSeason, currentIndex)),
          ],
        ),
      ),
    );
  }

  /// 常驻面板：剧集信息、选集标题、季行、分集网格排成一列，整列一起滚
  /// （网格是其中一段 sliver，仍按需构建）。
  ///
  /// 带 [PageStorageKey]：进出全屏面板会离开树，回来时接着原来的位置。
  /// 内容一直滚到窗口底边，末尾垫出主屏幕指示条的高度。
  Widget _buildDocked(bool sameSeason, String subtitle) {
    final Widget? header = widget.header;
    final String? hint = _bodyHint;
    _gridBottomInset = widget.bottomInset;
    return CustomScrollView(
      key: const PageStorageKey<String>('player-info-panel'),
      controller: _gridController,
      slivers: <Widget>[
        if (header != null) SliverToBoxAdapter(child: header),
        SliverToBoxAdapter(
          child: PlayerPanelHeader(title: '选集', subtitle: subtitle),
        ),
        if (_seasons.length > 1) SliverToBoxAdapter(child: _buildSeasonRow()),
        if (hint != null)
          SliverToBoxAdapter(child: _hint(hint))
        else
          SliverLayoutBuilder(
            builder: (BuildContext context, SliverConstraints box) {
              final int columns = _columnsFor(box.crossAxisExtent);
              _gridWidth = box.crossAxisExtent;
              _gridLeading = box.precedingScrollExtent;
              final int row = sameSeason && widget.current > 0
                  ? _indexOfNumber(widget.current) ~/ columns
                  : -1;
              _scheduleScrollToCurrent(row);
              return SliverPadding(
                padding: _gridPadding,
                sliver: SliverGrid.builder(
                  gridDelegate: _gridDelegate(columns),
                  itemCount: _episodes.length,
                  itemBuilder: (BuildContext context, int index) =>
                      _buildCell(context, index, sameSeason),
                ),
              );
            },
          ),
        SliverToBoxAdapter(child: SizedBox(height: _gridBottomInset)),
      ],
    );
  }

  /// 季行：只切换下面列出哪一季的分集。
  Widget _buildSeasonRow() {
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        itemCount: _seasons.length,
        separatorBuilder: (BuildContext _, int _) =>
            const SizedBox(width: 8),
        itemBuilder: (BuildContext context, int index) {
          final SeasonInfo season = _seasons[index];
          final bool selected = season.seriesId == _seriesId;
          return Material(
            color: selected
                ? AppTokens.immersiveAccent
                : Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              // 只切换列表，不换播放画面；选集后再一起切。
              onTap: () => _selectSeason(season),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Center(
                  child: Text(
                    season.index > 0
                        ? '第${season.index}季'
                        : season.title,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.1,
                      fontWeight: selected
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: selected
                          ? Colors.white
                          : Colors.white.withValues(alpha: 0.78),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 分集还列不出来时的说明；列得出来返回 null。
  String? get _bodyHint => _loading
      ? '正在加载分集…'
      : _error ?? (_episodes.isEmpty ? '分集还在加载，请稍候…' : null);

  static const EdgeInsets _gridPadding = EdgeInsets.fromLTRB(16, 0, 16, 18);

  static SliverGridDelegate _gridDelegate(int columns) =>
      SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 7,
        crossAxisSpacing: 7,
        childAspectRatio: 1.6,
      );

  /// 需要定位时（弹层首次打开 / 换季拉回数据，常驻面板跟随当前集），等
  /// 这一帧排完把当前集所在行滚到眼前，省得百集剧翻半天。
  void _scheduleScrollToCurrent(int row) {
    if (!_scrollToCurrentPending) {
      return;
    }
    _scrollToCurrentPending = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToCurrent(row);
    });
  }

  Widget _buildBody(EpisodeRange range, bool sameSeason, int currentIndex) {
    final String? hint = _bodyHint;
    if (hint != null) {
      return _hint(hint);
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final int columns = _columnsFor(box.maxWidth);
        _gridWidth = box.maxWidth;
        _gridLeading = 0;
        // 当前集在其他栏时从本栏首行开始，不能按全剧下标滚动。
        final bool inRange =
            currentIndex >= range.start && currentIndex < range.end;
        final int row = inRange ? (currentIndex - range.start) ~/ columns : 0;
        _scheduleScrollToCurrent(row);
        return GridView.builder(
          controller: _gridController,
          padding: _gridPadding,
          gridDelegate: _gridDelegate(columns),
          itemCount: range.end - range.start,
          itemBuilder: (BuildContext context, int index) =>
              _buildCell(context, range.start + index, sameSeason),
        );
      },
    );
  }

  /// 一格分集。弹层的网格与常驻面板的整列共用。
  Widget _buildCell(BuildContext context, int index, bool sameSeason) {
    final EpisodeInfo episode = _episodes[index];
    final bool selected =
        sameSeason && episode.number == widget.current;
    // 服务端禁止播放的分集不可选，避免点了才失败。
    final bool enabled = episode.playable;
    return Material(
      color: !enabled
          ? Colors.white.withValues(alpha: 0.04)
          : selected
          ? AppTokens.immersiveAccent
          : Colors.white.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(7),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled
            ? () {
                final _EpisodePick pick = _EpisodePick(
                  seriesId: _seriesId,
                  number: episode.number,
                );
                final ValueChanged<_EpisodePick>? onPicked =
                    widget.onPicked;
                if (onPicked != null) {
                  onPicked(pick);
                } else {
                  Navigator.of(context).pop(pick);
                }
              }
            : null,
        child: Center(
          child: Text(
            '${episode.number}',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.1,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: !enabled
                  ? Colors.white.withValues(alpha: 0.30)
                  : selected
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.78),
            ),
          ),
        ),
      ),
    );
  }

  Widget _hint(String message) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
      child: Text(
        message,
        style: TextStyle(
          fontSize: 12.5,
          color: Colors.white.withValues(alpha: 0.52),
        ),
      ),
    );
  }
}

/// 清晰度面板：列出当前分集的全部候选流，当前档高亮。
/// 点选后 pop 回 [StreamInfo]，由播放页执行切档。
class _QualitySheet extends StatelessWidget {
  const _QualitySheet({required this.streams, required this.currentDefinition});

  final List<StreamInfo> streams;
  final String currentDefinition;

  @override
  Widget build(BuildContext context) {
    final double maxHeight = MediaQuery.sizeOf(context).height * 0.62;
    // 高分辨率在前，便于从高往低选。
    final List<StreamInfo> ordered = <StreamInfo>[...streams]
      ..sort((StreamInfo a, StreamInfo b) => b.height.compareTo(a.height));
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            PlayerSheetHeader(
              title: '清晰度',
              subtitle: ordered.isEmpty ? '解析中' : '共${ordered.length}档',
            ),
            Flexible(
              child: ordered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(18, 10, 18, 28),
                      child: Text(
                        '播放地址还在解析，请稍候…',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.white.withValues(alpha: 0.52),
                        ),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
                      itemCount: ordered.length,
                      itemBuilder: (BuildContext context, int index) {
                        final StreamInfo stream = ordered[index];
                        final bool selected =
                            stream.definition == currentDefinition;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Material(
                            color: selected
                                ? AppTokens.immersiveAccent
                                : Colors.white.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(10),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => Navigator.of(context).pop(stream),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                child: Row(
                                  children: <Widget>[
                                    Expanded(
                                      child: Text(
                                        stream.label,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          height: 1.2,
                                          fontWeight: selected
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: selected
                                              ? Colors.white
                                              : Colors.white.withValues(
                                                  alpha: 0.78,
                                                ),
                                        ),
                                      ),
                                    ),
                                    if (selected) ...<Widget>[
                                      const SizedBox(width: 8),
                                      const Icon(
                                        Icons.check_rounded,
                                        size: 18,
                                        color: Colors.white,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 倍速面板：点选后 pop 回速率值，播放页 setRate 即时生效。
class _SpeedSheet extends StatelessWidget {
  const _SpeedSheet({required this.current});

  final double current;

  static const List<double> _rates = kPlaybackRateOptions;

  @override
  Widget build(BuildContext context) {
    final double maxHeight = MediaQuery.sizeOf(context).height * 0.62;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const PlayerSheetHeader(title: '倍速播放', subtitle: '立即生效'),
            Flexible(
              child: GridView.builder(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
                shrinkWrap: true,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 2.4,
                ),
                itemCount: _rates.length,
                itemBuilder: (BuildContext context, int index) {
                  final double rate = _rates[index];
                  final bool selected = rate == current;
                  return Material(
                    color: selected
                        ? AppTokens.immersiveAccent
                        : Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => Navigator.of(context).pop(rate),
                      child: Center(
                        child: Text(
                          '${rate}x',
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.1,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: selected
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.78),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 选集弹层的返回值：seriesId 与集号。换季时 seriesId 变化、集号回到 1。
class _EpisodePick {
  const _EpisodePick({required this.seriesId, required this.number});

  final String seriesId;
  final int number;
}


/// 让横向 Slider 不再"抓住"遥控器焦点。
///
/// Slider 自己响应 ←/→ 调值是对的，但焦点落在它上面之后 ↑/↓ 也被吞掉，
/// 遥控器就再也移不出去。这里给 Slider 挂一个自带 [FocusNode.onKeyEvent]
/// 的节点：事件先到我们手里，把 ↑/↓ 翻译成方向焦点移动；桌面上的 →
/// 可经 [onArrowRight] 转交页面做点按/长按判定，其余照旧交给 Slider
/// （← 调值、OK 无操作）。
class _EscapableSlider extends StatefulWidget {
  const _EscapableSlider({
    required this.builder,
    this.onArrowRight,
  });

  final Widget Function(FocusNode focusNode) builder;

  /// 桌面：→ 键先于 Slider 内建行为处理（返回 true 表示已消费）。
  ///
  /// 焦点链先于页面级 HardwareKeyboard 处理器分发（FocusManager 在绑定
  /// 初始化时就注册了全局处理器，注册顺序在前），Slider 内建方向键行为
  /// 会把按住 → 抢成持续调值，页面处理器根本收不到，所以必须在焦点
  /// 节点这一层拦下转交（issue #88）。
  final bool Function(KeyEvent event)? onArrowRight;

  @override
  State<_EscapableSlider> createState() => _EscapableSliderState();
}

class _EscapableSliderState extends State<_EscapableSlider> {
  late final FocusNode _node = FocusNode(
    debugLabel: 'player.slider',
    onKeyEvent: _onKey,
  );

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // → 在 KeyDown/KeyRepeat/KeyUp 三种事件上都要拦：交给页面的
    // 点按/长按二义判定（[_PlayerScreenState._handleArrowRight]）。
    if (widget.onArrowRight != null &&
        event.logicalKey == LogicalKeyboardKey.arrowRight) {
      return widget.onArrowRight!(event)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final LogicalKeyboardKey key = event.logicalKey;
    final TraversalDirection? direction = key == LogicalKeyboardKey.arrowUp
        ? TraversalDirection.up
        : key == LogicalKeyboardKey.arrowDown
        ? TraversalDirection.down
        : null;
    if (direction == null) {
      return KeyEventResult.ignored;
    }
    Actions.invoke(context, DirectionalFocusIntent(direction));
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_node);
}
