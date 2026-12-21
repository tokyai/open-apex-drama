import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import 'app_pill_button.dart';

/// 电视搜索页左侧的应用内全拼键盘（issue #135 后续）。
///
/// 电视系统输入法在各盒子上叫不出来，故搜索页在遥控模式下改用本键盘：
/// 逐键拼出拼音串后喂现有联想接口（搜索接口本身不认拼音整串，联想认
/// 全拼与前缀），选中中文候选词再提交搜索。每个键都是可聚焦控件，
/// 方向键遍历、确定键激活，焦点描边由全局 FocusRingOverlay 绘制。
class TvSearchKeyboard extends StatefulWidget {
  const TvSearchKeyboard({
    super.key,
    required this.query,
    required this.onAppend,
    required this.onDelete,
    required this.onClear,
    required this.onSearch,
  });

  /// 当前查询显示（拼音草稿或已提交词）。
  final String query;

  /// 追加一个字符（字母已转小写传入）。
  final ValueChanged<String> onAppend;
  final VoidCallback onDelete;
  final VoidCallback onClear;
  final VoidCallback onSearch;

  @override
  State<TvSearchKeyboard> createState() => _TvSearchKeyboardState();
}

class _TvSearchKeyboardState extends State<TvSearchKeyboard> {
  static const List<String> _rows = <String>[
    '1234567890',
    'ABCDEFGHIJ',
    'KLMNOPQRST',
    'UVWXYZ',
  ];

  /// 首键焦点节点：进页把遥控焦点落在键盘上。
  final FocusNode _firstKeyFocus = FocusNode(debugLabel: 'search.tvKey.first');

  @override
  void dispose() {
    _firstKeyFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppColors colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: colors.hairline, width: 0.8),
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  widget.query.isEmpty ? '搜短剧、剧名' : widget.query,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: widget.query.isEmpty
                        ? colors.textTertiary
                        : colors.textPrimary,
                  ),
                ),
              ),
              Container(
                width: 3,
                height: 24,
                color: colors.brand,
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text(
            widget.query.isEmpty ? '在左边键盘上按字母，拼出拼音' : '',
            maxLines: 1,
            style: TextStyle(fontSize: 12.5, color: colors.textTertiary),
          ),
        ),
        const SizedBox(height: 10),
        for (int r = 0; r < _rows.length; r++)
          Padding(
            padding: EdgeInsets.only(bottom: r == _rows.length - 1 ? 0 : 8),
            child: Row(
              children: <Widget>[
                for (final String key in _rows[r].split(''))
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 7),
                      child: _key(
                        colors,
                        key,
                        onTap: () => widget.onAppend(key.toLowerCase()),
                        autofocus: r == 1 && key == 'A',
                      ),
                    ),
                  ),
                if (r == _rows.length - 1)
                  Expanded(
                    flex: 3,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 7),
                      child: _key(
                        colors,
                        '删除',
                        onTap: widget.onDelete,
                        fontSize: 15,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(right: 7),
                child: _key(colors, '清空', onTap: widget.onClear, fontSize: 15),
              ),
            ),
            Expanded(
              flex: 2,
              child: Padding(
                padding: const EdgeInsets.only(right: 7),
                child: _key(
                  colors,
                  '空格',
                  onTap: () => widget.onAppend(' '),
                  fontSize: 15,
                ),
              ),
            ),
            Expanded(
              flex: 2,
              child: Padding(
                padding: const EdgeInsets.only(right: 7),
                child: AppPillButton(
                  label: '搜索',
                  onPressed: widget.onSearch,
                  height: 56,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _key(
    AppColors colors,
    String label, {
    required VoidCallback onTap,
    bool autofocus = false,
    double fontSize = 20,
  }) {
    return Material(
      color: colors.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        focusNode: autofocus ? _firstKeyFocus : null,
        autofocus: autofocus,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 56,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.hairline, width: 0.8),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}
