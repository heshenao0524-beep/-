import '../../../models/dict_item.dart';
import 'data_api.dart';

/// 字典加载器：默认走 [DictService.instance]，页面预览/测试时可以注入假实现。
typedef DictLoader =
    Future<List<DictItem>> Function(String dictType, {bool refresh});

/// 后台字典读取与进程内缓存。
///
/// 用法：`final goals = await DictService.instance.load('training_goal');`
class DictService {
  DictService._();

  static final DictService instance = DictService._();

  final Map<String, List<DictItem>> _cache = <String, List<DictItem>>{};

  Future<List<DictItem>> load(String dictType, {bool refresh = false}) async {
    if (!refresh) {
      final cached = _cache[dictType];
      if (cached != null) {
        return cached;
      }
    }
    final result = await DictDataApi.instance.getDicts(dictType);
    final data = result['data'];
    final items = <DictItem>[];
    if (data is List) {
      for (final entry in data) {
        if (entry is Map) {
          final item = DictItem.fromJson(Map<String, dynamic>.from(entry));
          if (item.label.isNotEmpty) {
            items.add(item);
          }
        }
      }
    }
    final loaded = List<DictItem>.unmodifiable(items);
    _cache[dictType] = loaded;
    return loaded;
  }

  /// 清空缓存（后台改了字典后可强制重新拉取）。
  void clear() => _cache.clear();
}
