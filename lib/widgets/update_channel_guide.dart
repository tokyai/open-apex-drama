import 'package:flutter/material.dart';

import '../app_state/update_channel_prefs.dart';
import '../theme/app_colors.dart';

/// 通道引导的宽窗断点：与 AppShell 的宽布局断点（720）同口径。
const double updateChannelGuideWideBreakpoint = 720;

const Map<UpdateChannel, String> _channelDescriptions =
    <UpdateChannel, String>{
      UpdateChannel.prerelease: '更新及时，抢先体验新功能；可能偶尔不稳定',
      UpdateChannel.stable: '只收转正的正式版，更稳定，更新节奏慢一些',
    };

/// 弹出通道引导。返回用户确认的通道；点「稍后再说」、点遮罩关闭均返回 null。
///
/// 宽窗（桌面）走居中对话框，窄窗走底部弹层；落盘动作由调用方负责。
Future<UpdateChannel?> showUpdateChannelGuide(BuildContext context) async {
  final bool wide =
      MediaQuery.sizeOf(context).width >= updateChannelGuideWideBreakpoint;
  if (wide) {
    return showDialog<UpdateChannel>(
      context: context,
      builder: (BuildContext dialogContext) => Dialog(
        // 上下边距收窄：电视 1080p 在逻辑像素下只有 540 高，默认边距加内容高度
        // 会让底部「稍后再说」溢出被裁；再包一层滚动兜住更矮的窗口。
        insetPadding: const EdgeInsets.symmetric(horizontal: 40, vertical: 12),
        backgroundColor: dialogContext.colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: const SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.fromLTRB(40, 28, 40, 24),
              child: UpdateChannelGuide(wide: true),
            ),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<UpdateChannel>(
    context: context,
    backgroundColor: context.colors.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (BuildContext sheetContext) => const SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 6, 20, 24),
          child: UpdateChannelGuide(),
        ),
      ),
    ),
  );
}

/// 通道引导内容：新版变化说明 + 通道二选一。
///
/// [onConfirm] / [onPostpone] 供测试注入捕获结果；为空时通过 Navigator
/// 返回结果（确认返回所选通道，推迟返回 null）。
class UpdateChannelGuide extends StatefulWidget {
  const UpdateChannelGuide({
    super.key,
    this.wide = false,
    this.onConfirm,
    this.onPostpone,
  });

  /// 宽窗形态只放大标题字号；布局结构与窄窗一致。
  final bool wide;
  final ValueChanged<UpdateChannel>? onConfirm;
  final VoidCallback? onPostpone;

  @override
  State<UpdateChannelGuide> createState() => _UpdateChannelGuideState();
}

class _UpdateChannelGuideState extends State<UpdateChannelGuide> {
  UpdateChannel _selected = UpdateChannel.prerelease;

  void _confirm() {
    if (widget.onConfirm != null) {
      widget.onConfirm!(_selected);
    } else {
      Navigator.of(context).pop<UpdateChannel>(_selected);
    }
  }

  void _postpone() {
    if (widget.onPostpone != null) {
      widget.onPostpone!();
    } else {
      Navigator.of(context).pop<UpdateChannel>();
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppColors colors = context.colors;
    final TextTheme textTheme = Theme.of(context).textTheme;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 350),
      builder: (BuildContext context, double t, Widget? child) =>
          Opacity(opacity: t, child: child),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(width: 18, height: 2, color: colors.brand),
              const SizedBox(width: 10),
              Text(
                '新 版 变 化',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 2.4,
                  color: colors.accentText,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(child: Divider(height: 1, color: colors.hairline)),
            ],
          ),
          const SizedBox(height: 16),
          Text.rich(
            TextSpan(
              children: <InlineSpan>[
                const TextSpan(text: '更新，'),
                TextSpan(
                  text: '更快一步',
                  style: TextStyle(color: colors.brandBright),
                ),
              ],
            ),
            style: TextStyle(
              fontSize: widget.wide ? 28 : 24,
              fontWeight: FontWeight.w700,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          Text.rich(
            TextSpan(
              children: <InlineSpan>[
                const TextSpan(text: '从这版开始，默认跟随 '),
                TextSpan(
                  text: '预发布通道',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
                const TextSpan(
                  text: '：新功能与问题修复会第一时间推给你，比正式版早一步。'
                      '偏好安静也可以选「稳定」。',
                ),
              ],
            ),
            style: TextStyle(
              fontSize: 13.5,
              height: 1.75,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(height: 20),
          for (final UpdateChannel channel in <UpdateChannel>[
            UpdateChannel.prerelease,
            UpdateChannel.stable,
          ]) ...<Widget>[
            _channelCard(colors, textTheme, channel),
            const SizedBox(height: 10),
          ],
          const SizedBox(height: 6),
          _confirmButton(colors),
          TextButton(
            key: const ValueKey<String>('channel-guide-postpone'),
            onPressed: _postpone,
            style: TextButton.styleFrom(
              foregroundColor: colors.textTertiary,
              textStyle: const TextStyle(fontSize: 13.5),
            ),
            child: const Text('稍后再说，先去逛逛'),
          ),
          const SizedBox(height: 6),
          Text(
            '之后可随时在 设置 → 更新通道 里切换',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: colors.textTertiary),
          ),
        ],
      ),
    );
  }

  Widget _channelCard(
    AppColors colors,
    TextTheme textTheme,
    UpdateChannel channel,
  ) {
    final bool selected = channel == _selected;
    final bool isPrerelease = channel == UpdateChannel.prerelease;
    return Semantics(
      button: true,
      selected: selected,
      label: channel.label,
      child: InkWell(
        key: ValueKey<String>('channel-card-${channel.storageValue}'),
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => _selected = channel),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
          decoration: BoxDecoration(
            color: selected ? colors.accentSoft : colors.surfaceMuted,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? colors.brand : Colors.transparent,
            ),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  color: selected ? null : colors.accentSoft,
                  gradient: selected ? colors.brandGradient : null,
                ),
                child: Icon(
                  isPrerelease ? Icons.bolt : Icons.shield_outlined,
                  size: 19,
                  color: selected ? colors.onBrand : colors.accentText,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Text(
                          channel.label,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: colors.textPrimary,
                          ),
                        ),
                        if (isPrerelease && !selected) ...<Widget>[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: colors.accentSoftBorder,
                              ),
                            ),
                            child: Text(
                              '默认',
                              style: TextStyle(
                                fontSize: 10,
                                color: colors.accentText,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _channelDescriptions[channel] ?? channel.description,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? colors.brand : colors.textTertiary,
                    width: 1.5,
                  ),
                ),
                child: selected
                    ? Center(
                        child: Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: colors.brand,
                          ),
                        ),
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _confirmButton(AppColors colors) {
    final String label = _selected == UpdateChannel.prerelease
        ? '保持预发布通道'
        : '改用稳定通道';
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: colors.brandGradient,
        borderRadius: BorderRadius.circular(14),
        boxShadow: <BoxShadow>[
          BoxShadow(color: colors.glowPrimary, blurRadius: 22),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey<String>('channel-guide-confirm'),
          borderRadius: BorderRadius.circular(14),
          onTap: _confirm,
          child: SizedBox(
            height: 50,
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w600,
                  color: colors.onBrand,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
