// 作者：SHIXIAOYANG，2026/12/12。
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'source.dart';

/// 红果固定展示，线路与其他片源一样可以独立切换。
class SourceOption {
  const SourceOption(
    this.source, {
    this.name = '',
    this.remark = '',
    this.enabled = true,
    this.remote = false,
  });
  final DramaSource source;
  final String name;
  final String remark;
  final bool enabled;
  final bool remote;
  String get label => name.isEmpty ? source.label : name;

  /// 只保存用户的选择，运行时回退不改变线路偏好。
  Map<String, Object> toJson() => {
    'source': source.name,
    'name': name,
    'remark': remark,
    'enabled': enabled,
    'remote': remote,
  };
}

/// 源管理按一次保存提交整份顺序。缺少的源表示用户已移除，恢复默认时再加入。
List<SourceOption> defaultSources() => [
  for (final source in DramaSource.values) SourceOption(source),
];

final sourceOptions = ValueNotifier<List<SourceOption>>(defaultSources());
const _key = 'multiSource.options.v1';

/// 旧设置、已移除的源和恢复默认后的源都走现有本地实现。
bool prefersRemote(DramaSource source) {
  for (final item in sourceOptions.value) {
    if (item.source == source) return item.remote;
  }
  return false;
}

/// 读取本机偏好。损坏的配置不阻断原应用启动。
Future<void> loadSourceOptions() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return;
    final records = jsonDecode(raw);
    if (records is! List) return;
    final next = <SourceOption>[];
    final seen = <DramaSource>{};
    for (final item in records.whereType<Map<String, dynamic>>()) {
      final source = DramaSource.fromName('${item['source']}');
      if (source == null || !seen.add(source)) continue;
      next.add(
        SourceOption(
          source,
          name: item['name'] is String ? item['name'] : '',
          remark: item['remark'] is String ? item['remark'] : '',
          enabled: source == DramaSource.hongguo || item['enabled'] != false,
          remote: item['remote'] == true,
        ),
      );
    }
    if (!seen.contains(DramaSource.hongguo)) {
      next.insert(0, const SourceOption(DramaSource.hongguo));
    }
    sourceOptions.value = List.unmodifiable(next);
  } catch (error) {
    debugPrint('片源偏好读取失败，保留默认配置（${error.runtimeType}）');
  }
}

/// 保存成功才通知首页、分类和搜索，失败时保留原来的可用配置。
Future<void> saveSourceOptions(List<SourceOption> options) async {
  final prefs = await SharedPreferences.getInstance();
  if (!await prefs.setString(_key, jsonEncode(options))) {
    throw const SourceFailure('无法保存片源设置');
  }
  sourceOptions.value = List.unmodifiable(options);
}

/// 当前片源被停用或移除时只回到红果，绝不把同一游标交给其他片源。
DramaSource activeSource(DramaSource requested) {
  for (final option in sourceOptions.value) {
    if (option.source == requested && option.enabled) return requested;
  }
  return DramaSource.hongguo;
}
