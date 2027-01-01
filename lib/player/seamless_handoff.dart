import 'dart:async';
import 'dart:ui' show Rect;

import 'package:media_kit/media_kit.dart';

/// 是否启用片尾微抢跑点火（约提前 85ms 在后台静音启动下一集预加载播放器，
/// 用于抵消 MP4 时长元数据余量、EOF 回调与音视频流唤醒延迟；如需一键回退到
/// 纯 EOF 门控切屏，将此常量置 false 即可）。
const bool kEnablePreRollIgnition = true;

/// 是否启用桌面端 Ping-Pong 双槽常驻播放器池（切集后回收旧播放器而非销毁
/// 重建，避免 Windows `VideoOutputManager` 单渲染线程因 `D3D11CreateDevice`
/// 与 `mpv_render_context_free` 阻塞主画面 200ms+；如需回退置 false）。
const bool kEnableDesktopPlayerPool = true;

/// 是否启用桌面端预加载播放器主动静音预热（短跑数帧拉热 D3D11VA/渲染管线
/// 与 WASAPI 音频流，并开启 `audio-stream-silence=yes` 维持热待机后再回到第 0 帧；
/// 如需一键回退到纯静态首帧预加载，置 false 即可）。
const bool kEnableDesktopActiveWarmup = true;

/// 是否启用桌面端提前预加载（当前集平稳开播且下一集地址预取就绪后即刻预热，
/// 不再等到最后 30 秒，覆盖拖进度到片尾与短片场景；如需回退置 false）。
const bool kEnableDesktopEagerPreload = true;

/// 进入片尾最后这段墙钟窗口后，开始安排单次微抢跑计时器。
const Duration kPreRollArmWindow = Duration(milliseconds: 800);

/// 提前点火窗口：实测加密 MP4 的 `duration` 元数据通常比最后一帧视频 PTS
/// 多出约 35~45ms（音频帧对齐填充），加上预热后首帧推进与单帧 VSync 合成约
/// 35~40ms，取 85ms 可令切屏精准落在实际片尾帧上，消除 EOF 后冻帧感。
const Duration kPreRollLead = Duration(milliseconds: 85);

/// 极短片段不做微抢跑，直接走 EOF 门控切屏，避免时长元数据偏差误切。
const Duration kPreRollMinEpisodeDuration = Duration(seconds: 5);

/// 纯 EOF 触发的门控切屏超时上限：等下一集首次进度推进，超时即放行。
const Duration kHandoffGateTimeout = Duration(milliseconds: 100);

/// 微抢跑触发后的门控切屏超时上限（略大于 preRollLead + 唤醒耗时）。
const Duration kPreRollGateTimeout = Duration(milliseconds: 140);

/// 切集完成后的延迟进度落盘间隔，避免在画面切换当帧阻塞 UI 线程刷盘。
const Duration kDeferredProgressFlushDelay = Duration(milliseconds: 350);

/// 桌面端主动静音预热目标推进时长（约 3~4 帧），足以拉热硬解 DPB、D3D11
/// 渲染表面池与 WASAPI 音频通道。
const Duration kDesktopWarmupTargetPosition = Duration(milliseconds: 120);

/// 主动静音预热单阶段超时上限（拉热与回零各不超过此值），防止弱网拖慢就绪。
const Duration kDesktopWarmupStepTimeout = Duration(milliseconds: 500);

/// 回零完成判据：部分 MP4 首个视频帧 PTS 略大于 0（如 8~33ms），
/// 落在此窗口内且未缓冲即视为已停稳在首帧。
const Duration kDesktopWarmupZeroTolerance = Duration(milliseconds: 45);

/// 执行主动静音预热所需的当前集最小剩余时长：用户临时拖到片尾最后 1.5 秒内时
/// 跳过 200ms 跑帧回零，优先保证在 EOF 前就绪。
const Duration kDesktopWarmupMinMainRemaining = Duration(milliseconds: 1500);

/// 桌面端提前预加载所需当前集已播放最小时长（避开刚开播前 1 秒的缓冲竞争）。
const Duration kDesktopEagerPreloadMinElapsed = Duration(milliseconds: 1000);

/// 桌面端允许补发预加载的最小剩余时长（双槽复用建流仅 ~150ms）。
const Duration kDesktopPreloadMinRemaining = Duration(milliseconds: 250);

/// 预热提升为主播放器后延迟关闭 `audio-stream-silence` 的时长：保证切集瞬间
/// WASAPI 持续热运行，之后切回默认以便用户暂停时正常释放音频会话。
const Duration kPostPromoteSilenceResetDelay = Duration(milliseconds: 1500);

/// 预加载/预取流地址有效期安全余量（与仓库层 `SdkPlaybackRepository._expiryMargin`
/// 对齐）：临近过期即丢弃重解析，避免长集或久停后带过期签名地址提升。
const Duration kPreloadUrlExpiryMargin = Duration(seconds: 30);

/// 仅在距片尾最后这段窗口内才在隐藏预加载槽维持 `audio-stream-silence=yes`，
/// 避免整集提前常驻、手动暂停或老板键隐藏期间持续向系统音频后端输出静音流。
const Duration kPreloadAudioSilenceArmWindow = Duration(seconds: 5);

/// 预加载或预取流地址是否仍在有效期内（`expiresAt <= 0` 表示服务端未给失效时间）。
bool isPreloadBundleUsable({
  required int expiresAt,
  required DateTime now,
  Duration margin = kPreloadUrlExpiryMargin,
}) {
  if (expiresAt <= 0) {
    return true;
  }
  return expiresAt * 1000 > now.add(margin).millisecondsSinceEpoch;
}

/// 桌面端隐藏预加载槽当前是否应维持 `audio-stream-silence=yes` 热待机：
/// 仅在主播放器正常播放、未缓冲、未隐藏、允许自动连播且处于片尾最后
/// [armWindow] 内时返回 true；回拖离开窗口、暂停、老板键隐藏、应用退后台或
/// 关闭连播时返回 false，调用方据此立即关闭静音流释放系统音频会话。
bool shouldArmPreloadAudioSilence({
  required bool isDesktop,
  required bool preloadReady,
  required bool autoAdvanceExpected,
  required bool loading,
  required bool switchingQuality,
  required bool miniPlayer,
  required bool casting,
  required bool bossHidden,
  required bool appHidden,
  required bool mainPlaying,
  required bool mainBuffering,
  required bool mainCompleted,
  required Duration position,
  required Duration duration,
  bool activeWarmupEnabled = kEnableDesktopActiveWarmup,
  Duration armWindow = kPreloadAudioSilenceArmWindow,
}) {
  if (!isDesktop ||
      !activeWarmupEnabled ||
      !preloadReady ||
      !autoAdvanceExpected ||
      loading ||
      switchingQuality ||
      miniPlayer ||
      casting ||
      bossHidden ||
      appHidden ||
      !mainPlaying ||
      mainBuffering ||
      mainCompleted ||
      duration <= Duration.zero) {
    return false;
  }
  final Duration remaining = duration - position;
  return remaining > Duration.zero && remaining <= armWindow;
}

/// 绕开 media_kit 全局静态锁 `NativePlayer.lock` 的快速音量设置。
///
/// 仅在目标播放器已初始化完毕且无并发调用方时使用（如静置在首帧的预加载
/// 播放器、或交接瞬间静音旧播放器），防止跨实例锁争用拖慢换集。
Future<void> fastSetVolume(Player player, double volume) {
  final PlatformPlayer? platform = player.platform;
  if (platform is NativePlayer) {
    return platform.setVolume(volume, synchronized: false);
  }
  return player.setVolume(volume);
}

/// 绕开 media_kit 全局静态锁 `NativePlayer.lock` 的快速起播。
Future<void> fastPlay(Player player) {
  final PlatformPlayer? platform = player.platform;
  if (platform is NativePlayer) {
    return platform.play(synchronized: false);
  }
  return player.play();
}

/// 绕开 media_kit 全局静态锁 `NativePlayer.lock` 的快速暂停。
Future<void> fastPause(Player player) {
  final PlatformPlayer? platform = player.platform;
  if (platform is NativePlayer) {
    return platform.pause(synchronized: false);
  }
  return player.pause();
}

/// 绕开 media_kit 全局静态锁 `NativePlayer.lock` 的快速倍速设置。
Future<void> fastSetRate(Player player, double rate) {
  final PlatformPlayer? platform = player.platform;
  if (platform is NativePlayer) {
    return platform.setRate(rate, synchronized: false);
  }
  return player.setRate(rate);
}

/// 绕开 media_kit 全局静态锁 `NativePlayer.lock` 的快速停止。
Future<void> fastStop(Player player) {
  final PlatformPlayer? platform = player.platform;
  if (platform is NativePlayer) {
    return platform.stop(synchronized: false);
  }
  return player.stop();
}

/// 绕开 media_kit 全局静态锁 `NativePlayer.lock` 的快速定位（供独立预加载槽使用）。
Future<void> fastSeek(Player player, Duration position) {
  final PlatformPlayer? platform = player.platform;
  if (platform is NativePlayer) {
    return platform.seek(position, synchronized: false);
  }
  return player.seek(position);
}

/// 绕开 media_kit 全局静态锁 `NativePlayer.lock` 的快速开流（供独立预加载槽使用，
/// 避免 `TempFile` 写入与 `loadlist` 持锁阻塞主播放器交互）。
Future<void> fastOpen(Player player, Media media, {bool play = false}) {
  final PlatformPlayer? platform = player.platform;
  if (platform is NativePlayer) {
    return platform.open(media, play: play, synchronized: false);
  }
  return player.open(media, play: play);
}

/// 安全设置底层 libmpv 属性（仅 NativePlayer 生效，假播放器/测试环境静默忽略）。
Future<void> fastSetProperty(
  Player player,
  String property,
  String value,
) async {
  final PlatformPlayer? platform = player.platform;
  if (platform is NativePlayer) {
    await platform.setProperty(property, value);
  }
}

/// 安全发送底层 libmpv 命令（仅 NativePlayer 生效，假播放器/测试环境静默忽略）。
Future<void> fastCommand(Player player, List<String> args) async {
  final PlatformPlayer? platform = player.platform;
  if (platform is NativePlayer) {
    await platform.command(args);
  }
}

/// 切换底层 libmpv 的 `audio-stream-silence` 选项。
///
/// mpv 的 `audio-stream-silence` 未标记 `UPDATE_AUDIO`，仅在初始化 AO 时读取
/// 一次并写入 `ao->stream_silence`；因此对暂停态预加载播放器动态开关时必须
/// 补发 `ao-reload` 重载音频输出，否则新值不会生效或无法释放系统音频会话。
/// 正在出声播放的主播放器传入 `reloadAudio: false`，避免播音中重载导致爆音。
Future<void> fastSetAudioStreamSilence(
  Player player,
  bool enabled, {
  bool reloadAudio = true,
  Future<void> Function(Player player, String property, String value)
      setProperty = fastSetProperty,
  Future<void> Function(Player player, List<String> args) command = fastCommand,
}) async {
  await setProperty(player, 'audio-stream-silence', enabled ? 'yes' : 'no');
  if (reloadAudio) {
    await command(player, const <String>['ao-reload']);
  }
}

/// 构造保留 `media_kit` 默认参数的 `demuxer-lavf-o` 选项串，按需附加 CENC 密钥。
///
/// 复用播放器/待机槽切到明文流时绝不能把 `demuxer-lavf-o` 整串置空，否则会
/// 抹除 `NativePlayer._create()` 预置的 `seg_max_retry=5`、`allowed_extensions=ALL`
/// 与 `protocol_whitelist`，导致后续 HLS 断片重试与扩展名兼容退化。
String buildDemuxerLavfOptions(
  Player player, {
  String decryptionKeyHex = '',
}) {
  final List<String> whitelist =
      player.platform?.configuration.protocolWhitelist ??
      const PlayerConfiguration().protocolWhitelist;
  final List<String> options = <String>[
    'seg_max_retry=5',
    'strict=experimental',
    'allowed_extensions=ALL',
    'protocol_whitelist=[${whitelist.join(',')}]',
    if (decryptionKeyHex.isNotEmpty) 'decryption_key=$decryptionKeyHex',
  ];
  return options.join(',');
}

/// 桌面端预加载当前流是否允许执行「静音短跑 + 回零 seek」主动预热。
///
/// 当前内置 libmpv（2026-11-23）不含 FFmpeg `038d8b6cfcf1`，对带独立外挂音轨
/// 或 CENC 加密 DASH 分片流在缓冲后执行回退 `seek(0)` 会触发加密样本索引错位，
/// 而预加载期尚未挂载日志恢复监听，可能令音轨或视频提前 EOF；此类流保持在
/// `fastOpen(..., play: false)` 零 seek 首帧即可。
bool shouldWarmUpDesktopPreload({
  required bool hasAudioTrack,
  required bool hasContentKey,
  required bool isDash,
  bool enabled = kEnableDesktopActiveWarmup,
}) {
  if (!enabled) {
    return false;
  }
  return !hasAudioTrack && !(hasContentKey && isDash);
}

/// 片尾最后 5 秒为已就绪预加载槽触发二次静音预热时的流类型判据：
/// 复用 [shouldWarmUpDesktopPreload]，缺少流信息、带独立外挂音轨或加密 DASH
/// 分片流一律回退静态 `audio-stream-silence` 待命，避免播放并 `fastSeek(0)`。
bool shouldWarmUpPreloadAudioSilence({
  required bool hasBundle,
  required bool hasStream,
  required bool hasAudioTrack,
  required bool hasContentKey,
  required bool isDash,
  bool enabled = kEnableDesktopActiveWarmup,
}) {
  if (!hasBundle || !hasStream) {
    return false;
  }
  return shouldWarmUpDesktopPreload(
    hasAudioTrack: hasAudioTrack,
    hasContentKey: hasContentKey,
    isDash: isDash,
    enabled: enabled,
  );
}

/// 当前是否处于任一待提交的无缝交接状态（微抢跑、首帧门控，或等待片尾静音预热
/// 完成后立即提升）。暂停/取消路径据此识别并取消待交接，避免误把已结束旧集重播
/// 或在预热结束后仍提交切集。
bool isSeamlessHandoffPending({
  required bool preRollIgnited,
  required bool handoffCommitting,
  required bool promoteAfterAudioWarmup,
}) => preRollIgnited || handoffCommitting || promoteAfterAudioWarmup;

/// `_promotePreload` 的状态路由动作。
enum PreloadPromoteAction {
  /// 已有门控/微抢跑在途且本次为手动切集：取消门控、确保 `fastPlay` 后立即提交。
  commitActiveHandoff,

  /// 已有门控/微抢跑在途且本次为重复自动触发：忽略，继续等待现有门控。
  ignoreDuplicateHandoff,

  /// 预加载实例仍有在途静音预热/清理，或桌面端停在非零位/缓冲态：先串行排空/回零。
  waitAndSettleAudio,

  /// 预加载实例空闲且已停稳零点：直接下发音量与 `fastPlay` 启动提升。
  startPromote,
}

/// 决定 `_promotePreload` 的下一步动作：
/// 已进入 `_handoffCommitting` 或 `_preRollIgnited` 的播放器已起播，必须先于
/// 桌面端缓冲/位置回零判据处理，避免起播缓冲期手动切集误触发暂停回零后再提交
/// 导致新集停在暂停态。
PreloadPromoteAction resolvePreloadPromoteAction({
  required bool handoffCommitting,
  required bool preRollIgnited,
  required bool gateFirstMotion,
  required bool audioWarmupBusy,
  required bool isDesktop,
  required Duration position,
  required bool buffering,
  Duration zeroTolerance = kDesktopWarmupZeroTolerance,
}) {
  if (handoffCommitting || preRollIgnited) {
    return gateFirstMotion
        ? PreloadPromoteAction.ignoreDuplicateHandoff
        : PreloadPromoteAction.commitActiveHandoff;
  }
  if (audioWarmupBusy ||
      (isDesktop && (position > zeroTolerance || buffering))) {
    return PreloadPromoteAction.waitAndSettleAudio;
  }
  return PreloadPromoteAction.startPromote;
}

/// 桌面端是否应立即启动下一集预加载（含提前预加载与片尾兜底窗口）。
///
/// 与 [shouldStartPreload] 互补：后者继续作为跨平台/单测的经典片尾窗口判据；
/// 桌面端在下一集地址已预解析（避免提前消耗额外解析额度）且当前集已平稳播放
/// [minElapsed] 或进入片尾 [lead] 窗口时即刻预加载，彻底覆盖拖动到片尾的场景。
bool shouldStartDesktopPreload({
  required bool enabled,
  required bool alreadyPreloaded,
  required bool preloading,
  required bool miniPlayer,
  required bool switchingQuality,
  required bool loading,
  required bool failedThisEpisode,
  required bool autoAdvanceExpected,
  required bool hasPrefetchedNext,
  required Duration position,
  required Duration duration,
  required Duration lead,
  Duration minRemaining = kDesktopPreloadMinRemaining,
  Duration minElapsed = kDesktopEagerPreloadMinElapsed,
  bool eagerEnabled = kEnableDesktopEagerPreload,
}) {
  if (!enabled ||
      alreadyPreloaded ||
      preloading ||
      miniPlayer ||
      switchingQuality ||
      loading ||
      failedThisEpisode ||
      !autoAdvanceExpected ||
      duration <= Duration.zero) {
    return false;
  }
  final Duration remaining = duration - position;
  if (remaining < minRemaining) {
    return false;
  }
  if (remaining <= lead) {
    return true;
  }
  return eagerEnabled && hasPrefetchedNext && position >= minElapsed;
}

/// 桌面端预加载播放器主动静音预热：
///
/// 1. 保持静音并开启 `audio-stream-silence=yes` + `hr-seek=yes`；
/// 2. 短暂起播至 [targetPosition]（约 3~4 帧），把 D3D11VA 硬解管线、
///    `VideoOutput` D3D11 渲染表面与 WASAPI 音频输出全部拉入热态；
/// 3. 立即暂停并精准回零至首帧，等待进度归零且非缓冲态，利用
///    `audio-stream-silence=yes` 让 WASAPI 维持活跃静音态待命。
///
/// 任意阶段超时、异常或被取消都会立即静音暂停并复位，不阻塞正常预加载就绪。
Future<bool> warmUpDesktopPreloadPlayer({
  required Player player,
  required bool Function() isCancelled,
  Future<void> Function(Player player, String property, String value)
      setProperty = fastSetProperty,
  Future<void> Function(Player player, List<String> args) command = fastCommand,
  Duration targetPosition = kDesktopWarmupTargetPosition,
  Duration stepTimeout = kDesktopWarmupStepTimeout,
  Duration zeroTolerance = kDesktopWarmupZeroTolerance,
  bool enabled = kEnableDesktopActiveWarmup,
  bool keepAudioSilence = true,
}) async {
  if (!enabled || isCancelled()) {
    return false;
  }
  final Duration duration = player.state.duration;
  if (duration < const Duration(milliseconds: 500)) {
    return false;
  }
  final Duration third = Duration(milliseconds: duration.inMilliseconds ~/ 3);
  final Duration goal = third < targetPosition ? third : targetPosition;
  if (goal <= Duration.zero) {
    return false;
  }

  Future<void> abortSilently() async {
    try {
      await fastSetVolume(player, 0);
    } catch (_) {}
    try {
      await fastPause(player);
    } catch (_) {}
    try {
      await fastSetAudioStreamSilence(
        player,
        false,
        reloadAudio: true,
        setProperty: setProperty,
        command: command,
      );
    } catch (_) {}
  }

  try {
    await fastSetVolume(player, 0);
    if (isCancelled()) {
      await abortSilently();
      return false;
    }
    try {
      await setProperty(player, 'hr-seek', 'yes');
    } catch (_) {}
    // 仅在需要保留热待机静音流时以 `yes` + `ao-reload` 初始化 AO；
    // `keepAudioSilence=false` 时显式按 `no` + `ao-reload` 跑帧，避免 AO
    // 被锁死在 `AO_INIT_STREAM_SILENCE` 下无法释放系统音频会话。
    try {
      await fastSetAudioStreamSilence(
        player,
        keepAudioSilence,
        reloadAudio: true,
        setProperty: setProperty,
        command: command,
      );
    } catch (_) {}
    if (isCancelled()) {
      await abortSilently();
      return false;
    }

    // 阶段 1：静音短跑数帧，拉热解码器、渲染表面与 WASAPI。
    final Completer<bool> advanced = Completer<bool>();
    StreamSubscription<Duration>? advSub;
    Timer? advTimer;
    void finishAdvance(bool ok) {
      if (advanced.isCompleted) return;
      advTimer?.cancel();
      advTimer = null;
      final StreamSubscription<Duration>? sub = advSub;
      advSub = null;
      if (sub != null) {
        unawaited(sub.cancel());
      }
      advanced.complete(ok);
    }

    final bool didAdvance;
    try {
      advSub = player.stream.position.listen((Duration pos) {
        if (isCancelled()) {
          finishAdvance(false);
        } else if (pos >= goal) {
          finishAdvance(true);
        }
      });
      advTimer = Timer(stepTimeout, () => finishAdvance(false));

      await fastPlay(player);
      if (player.state.position >= goal) {
        finishAdvance(true);
      }
      didAdvance = await advanced.future;
    } finally {
      finishAdvance(false);
    }
    if (isCancelled()) {
      await abortSilently();
      return false;
    }

    // 阶段 2：立即暂停并精确回零，等首帧重新停稳。
    await fastPause(player);
    if (isCancelled()) {
      await abortSilently();
      return false;
    }
    await fastSeek(player, Duration.zero);
    if (isCancelled()) {
      await abortSilently();
      return false;
    }

    bool settledAtZero() =>
        player.state.position <= zeroTolerance && !player.state.buffering;

    if (!settledAtZero()) {
      final Completer<bool> settled = Completer<bool>();
      StreamSubscription<Duration>? posSub;
      StreamSubscription<bool>? bufSub;
      Timer? settleTimer;
      void finishSettle(bool ok) {
        if (settled.isCompleted) return;
        settleTimer?.cancel();
        settleTimer = null;
        final StreamSubscription<Duration>? s1 = posSub;
        final StreamSubscription<bool>? s2 = bufSub;
        posSub = null;
        bufSub = null;
        if (s1 != null) unawaited(s1.cancel());
        if (s2 != null) unawaited(s2.cancel());
        settled.complete(ok);
      }

      void check() {
        if (isCancelled()) {
          finishSettle(false);
        } else if (settledAtZero()) {
          finishSettle(true);
        }
      }

      try {
        posSub = player.stream.position.listen((_) => check());
        bufSub = player.stream.buffering.listen((_) => check());
        settleTimer = Timer(stepTimeout, () => finishSettle(false));
        check();
        await settled.future;
      } finally {
        finishSettle(false);
      }
    }

    if (isCancelled()) {
      await abortSilently();
      return false;
    }
    final bool ok = didAdvance && settledAtZero();
    if (!ok) {
      await abortSilently();
      return false;
    }
    await fastSetVolume(player, 0);
    return true;
  } catch (_) {
    await abortSilently();
    return false;
  }
}

/// 桌面端预加载主动静音预热的编排结果。
enum DesktopWarmupOutcome {
  /// 主动静音预热与回零均成功，槽位已热待命在第 0 帧。
  warmed,

  /// 主动预热未完成但播放器已停稳在第 0 帧容差内且未缓冲，可直接按普通零 seek 待命。
  settledAtZero,

  /// 二次回零后位置仍超出容差或持续缓冲，调用方应销毁当前槽并退回普通零 seek 待命，
  /// 不得把整集判为预加载失败。
  needsFreshSlot,

  /// 预热或回零期间被取消，调用方直接退出。
  cancelled,
}

/// 执行桌面端主动静音预热，并在未停稳首帧时补做一次精准回零；
/// 两次回零均未停稳（位置超容差或仍处于缓冲态）时不抛异常，返回
/// [DesktopWarmupOutcome.needsFreshSlot] 交由调用方销毁污染槽并退回普通零 seek 待命。
Future<DesktopWarmupOutcome> runDesktopPreloadWarmup({
  required Player player,
  required bool Function() isCancelled,
  Future<void> Function(Player player, String property, String value)
      setProperty = fastSetProperty,
  Future<void> Function(Player player, List<String> args) command = fastCommand,
  Duration targetPosition = kDesktopWarmupTargetPosition,
  Duration stepTimeout = kDesktopWarmupStepTimeout,
  Duration zeroTolerance = kDesktopWarmupZeroTolerance,
  Duration retrySettleDelay = const Duration(milliseconds: 120),
  bool enabled = kEnableDesktopActiveWarmup,
  bool keepAudioSilence = true,
}) async {
  final bool warmed = await warmUpDesktopPreloadPlayer(
    player: player,
    isCancelled: isCancelled,
    setProperty: setProperty,
    command: command,
    targetPosition: targetPosition,
    stepTimeout: stepTimeout,
    zeroTolerance: zeroTolerance,
    enabled: enabled,
    keepAudioSilence: keepAudioSilence,
  );
  if (isCancelled()) {
    return DesktopWarmupOutcome.cancelled;
  }
  if (warmed) {
    return DesktopWarmupOutcome.warmed;
  }
  bool settledAtZero() =>
      player.state.position <= zeroTolerance && !player.state.buffering;
  if (settledAtZero()) {
    return DesktopWarmupOutcome.settledAtZero;
  }
  try {
    await fastPause(player);
    await fastSeek(player, Duration.zero);
    await Future<void>.delayed(retrySettleDelay);
  } catch (_) {}
  if (isCancelled()) {
    return DesktopWarmupOutcome.cancelled;
  }
  if (settledAtZero()) {
    return DesktopWarmupOutcome.settledAtZero;
  }
  return DesktopWarmupOutcome.needsFreshSlot;
}

/// 在持有预加载播放器实例的串行任务内补做暂停与精准回零，并限时确认位置回到
/// [zeroTolerance] 内且播放器已退出缓冲态。
///
/// - 暂停返回后、发出 `fastSeek(Duration.zero)` 前复核 [isCancelled]，避免过期
///   请求向已移交的新主播放器发送回零命令；
/// - 任意命令抛错、取消或超时后仍未停稳零点时返回 `false`，调用方据此丢弃脏槽
///   并在切集请求仍有效时回退普通开流。
Future<bool> settlePreloadPlayerAtZero({
  required Player player,
  required bool Function() isCancelled,
  Duration zeroTolerance = kDesktopWarmupZeroTolerance,
  Duration timeout = kDesktopWarmupStepTimeout,
}) async {
  bool settledAtZero() =>
      player.state.position <= zeroTolerance && !player.state.buffering;

  if (isCancelled()) {
    return false;
  }
  if (settledAtZero()) {
    return true;
  }
  try {
    await fastPause(player);
  } catch (_) {
    return false;
  }
  if (isCancelled()) {
    return false;
  }
  try {
    await fastSeek(player, Duration.zero);
  } catch (_) {
    return false;
  }
  if (isCancelled()) {
    return false;
  }
  if (settledAtZero()) {
    return true;
  }

  final Completer<bool> settled = Completer<bool>();
  StreamSubscription<Duration>? posSub;
  StreamSubscription<bool>? bufSub;
  Timer? timer;

  void finish(bool ok) {
    if (settled.isCompleted) return;
    timer?.cancel();
    timer = null;
    final StreamSubscription<Duration>? s1 = posSub;
    final StreamSubscription<bool>? s2 = bufSub;
    posSub = null;
    bufSub = null;
    if (s1 != null) unawaited(s1.cancel());
    if (s2 != null) unawaited(s2.cancel());
    settled.complete(ok);
  }

  void check() {
    if (isCancelled()) {
      finish(false);
    } else if (settledAtZero()) {
      finish(true);
    }
  }

  try {
    posSub = player.stream.position.listen((_) => check());
    bufSub = player.stream.buffering.listen((_) => check());
    timer = Timer(timeout, () => finish(false));
    check();
    await settled.future;
  } finally {
    finish(false);
  }

  return !isCancelled() && settledAtZero();
}

/// 桌面端（Windows / macOS / Linux）统一预加载就绪判据：
/// 纹理已摆脱 1×1 占位（Linux 下 `media_kit_video` 直到 `Texture` 挂载才
/// 更新 `rect`，可由 [requireTextureSize] 关闭该项）、新流已解出视频宽高
///（避免 Ping-Pong 复用槽凭上一集残留纹理尺寸误判就绪）、时长已知且至少缓存
/// [minLead]（超短片缓存至片尾）。
bool desktopPreloadReady({
  required Rect? texture,
  required Duration duration,
  required Duration buffer,
  required int? videoWidth,
  required int? videoHeight,
  Duration minLead = const Duration(seconds: 2),
  bool requireTextureSize = true,
}) {
  if ((requireTextureSize &&
          (texture == null || texture.width <= 1 || texture.height <= 1)) ||
      (videoWidth ?? 0) <= 0 ||
      (videoHeight ?? 0) <= 0 ||
      duration <= Duration.zero) {
    return false;
  }
  final Duration target = duration < minLead ? duration : minLead;
  return buffer >= target;
}

/// 是否需要在片尾前截取最后一帧作为降级切集遮罩。
///
/// 已有预加载播放器（就绪或加载中）时直接跳过：避免在结尾前 1.2s 做
/// GPU 回读与纯 Dart JPEG 编码并占死全局 `NativePlayer.lock`。
bool shouldCaptureLastFrame({
  required bool isDesktop,
  required bool hasLastFrame,
  required bool capturingFrame,
  required bool autoAdvanceExpected,
  required bool hasPreloadOrPreloading,
  required Duration position,
  required Duration duration,
  Duration lead = const Duration(milliseconds: 1200),
}) {
  if (!isDesktop ||
      hasLastFrame ||
      capturingFrame ||
      !autoAdvanceExpected ||
      hasPreloadOrPreloading ||
      duration <= Duration.zero) {
    return false;
  }
  return position >= duration - lead;
}

/// 片尾精准微抢跑调度器。
///
/// 仅在距片尾最后 [armWindow] 内安排一次单次 [Timer]，并在每次 `position`
/// 推送偏差超过 [rescheduleDrift] 时微调；任意暂停、拖动、缓冲或倍速突变
/// 立即取消，保证同一集最多触发一次，零轮询开销。
class SeamlessPreRollScheduler {
  SeamlessPreRollScheduler({
    DateTime Function()? now,
    this.armWindow = kPreRollArmWindow,
    this.lead = kPreRollLead,
    this.rescheduleDrift = const Duration(milliseconds: 15),
    this.minEpisodeDuration = kPreRollMinEpisodeDuration,
    this.enabled = kEnablePreRollIgnition,
  }) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final Duration armWindow;
  final Duration lead;
  final Duration rescheduleDrift;
  final Duration minEpisodeDuration;
  final bool enabled;

  Timer? _timer;
  DateTime? _scheduledAt;
  bool _fired = false;

  /// 当前是否已安排待触发计时器。
  bool get isArmed => _timer != null;

  /// 当前集是否已经触发过微抢跑点火。
  bool get hasFired => _fired;

  /// 根据当前播放位置与倍速更新或取消微抢跑计划。
  void update({
    required bool eligible,
    required Duration position,
    required Duration duration,
    required double rate,
    required void Function() onIgnite,
  }) {
    if (!enabled ||
        !eligible ||
        _fired ||
        duration < minEpisodeDuration ||
        !rate.isFinite ||
        rate <= 0) {
      cancel();
      return;
    }
    final Duration mediaRemaining = duration - position;
    if (mediaRemaining <= Duration.zero) {
      cancel();
      return;
    }
    final int wallRemainingMs =
        (mediaRemaining.inMicroseconds / rate / 1000.0).round();
    if (wallRemainingMs > armWindow.inMilliseconds) {
      cancel();
      return;
    }
    final int delayMs = wallRemainingMs - lead.inMilliseconds;
    if (delayMs <= 0) {
      cancel();
      _fired = true;
      onIgnite();
      return;
    }
    final DateTime targetAt = _now().add(Duration(milliseconds: delayMs));
    if (_timer != null &&
        _scheduledAt != null &&
        targetAt.difference(_scheduledAt!).abs() <= rescheduleDrift) {
      return;
    }
    cancel();
    _scheduledAt = targetAt;
    _timer = Timer(Duration(milliseconds: delayMs), () {
      _timer = null;
      _scheduledAt = null;
      if (_fired) {
        return;
      }
      _fired = true;
      onIgnite();
    });
  }

  /// 取消当前待触发的计时器（不重置本集已触发状态）。
  void cancel() {
    _timer?.cancel();
    _timer = null;
    _scheduledAt = null;
  }

  /// 切入新的一集时复位调度器。
  void reset() {
    cancel();
    _fired = false;
  }

  void dispose() => cancel();
}

/// 门控切屏控制器：等待新播放器首次产生真实进度推进（或硬超时兜底）后再
/// 原子切换前台画面，避免把仍停在暂停态的第 0 帧提前切到屏幕最前方。
class HandoffGate {
  HandoffGate({this.timeout = kHandoffGateTimeout});

  final Duration timeout;

  StreamSubscription<Duration>? _positionSub;
  Timer? _timeoutTimer;
  bool _committed = false;
  bool _cancelled = false;

  bool get isPending => !_committed && !_cancelled;
  bool get isCommitted => _committed;

  void start({
    required Player player,
    required void Function() onCommit,
    bool requireDelta = false,
  }) {
    if (_committed || _cancelled) {
      return;
    }
    final Duration baseline = requireDelta ? player.state.position : Duration.zero;
    if (!requireDelta && player.state.position > Duration.zero) {
      _commit(onCommit);
      return;
    }
    _positionSub = player.stream.position.listen((Duration position) {
      if (position > baseline) {
        _commit(onCommit);
      }
    });
    _timeoutTimer = Timer(timeout, () => _commit(onCommit));
  }

  void _commit(void Function() onCommit) {
    if (_committed || _cancelled) {
      return;
    }
    _committed = true;
    _cleanup();
    onCommit();
  }

  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    _cleanup();
  }

  void _cleanup() {
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    final StreamSubscription<Duration>? sub = _positionSub;
    _positionSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
  }
}

/// 按播放器实例串行跟踪桌面端预加载静音预热及其清理任务。
///
/// 即便预热已被 token 取消，只要其 `abortSilently()` 或串行静音复位尚未落完，
/// [isBusy] 仍保持为 true；提升、预抢跑、回收进待机槽或销毁前必须先经
/// [waitForIdle] 排空同一实例的旧任务，避免旧预热迟到调用 `pause`/`setVolume(0)`
/// 打断并静音已接管的新主播放器。
class PreloadAudioWarmupCoordinator {
  final Map<Player, Future<void>> _inFlight =
      Map<Player, Future<void>>.identity();

  /// 该播放器实例当前是否仍有在途的静音预热或清理任务（含已取消但尚未退出者）。
  bool isBusy(Player player) => _inFlight.containsKey(player);

  /// 等待该播放器实例上全部在途及排队中的预热/清理任务彻底结束。
  Future<void> waitForIdle(Player player) async {
    while (true) {
      final Future<void>? current = _inFlight[player];
      if (current == null) {
        return;
      }
      try {
        await current;
      } catch (_) {}
    }
  }

  /// 在指定播放器实例的串行队列上执行一段预热或静音清理任务。
  Future<T> run<T>(Player player, Future<T> Function() action) {
    final Future<void>? previous = _inFlight[player];
    final Completer<void> done = Completer<void>();
    final Future<void> marker = done.future;
    _inFlight[player] = marker;

    Future<T> execute() async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {}
      }
      try {
        return await action();
      } finally {
        if (identical(_inFlight[player], marker)) {
          _inFlight.remove(player);
        }
        if (!done.isCompleted) {
          done.complete();
        }
      }
    }

    return execute();
  }
}
