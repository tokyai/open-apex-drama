import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 分类页记住的体裁：`short_play` / `comic_series` / `ai_series`，空串为「全部」。
///
/// 只记体裁：它决定了整个筛选面板的 scene（漫剧有画风、主题 id 也不同），
/// 每次启动都回到「全部」会让漫剧用户反复多点两下；主题、设定、排序等标签
/// 每次会话重新选更符合预期。
final ValueNotifier<String> categoryGenreNotifier = ValueNotifier<String>('');

const String _kGenreKey = 'category.genre.v1';

/// 启动时恢复分类页体裁（在 runApp 前调用）。
Future<void> loadCategoryPrefs() async {
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    categoryGenreNotifier.value = prefs.getString(_kGenreKey) ?? '';
  } catch (_) {
    // 偏好读不出来不影响使用：按「全部」处理。
  }
}

/// 记住用户选的体裁；空串表示回到「全部」。
Future<void> saveCategoryGenre(String genre) async {
  if (categoryGenreNotifier.value == genre) {
    return;
  }
  categoryGenreNotifier.value = genre;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kGenreKey, genre);
  } catch (_) {
    // 落盘失败不影响本次会话状态。
  }
}
