import '../../app/app_config.dart';
import '../../models/exercise.dart';
import '../../models/exercise_point.dart';
import '../../network/lina_api_client.dart';

/// 动作库（exercise）接口。
class ExerciseApi {
  const ExerciseApi(this._client);

  static final instance = ExerciseApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 分页查询动作库（App 自助接口，登录即可读，「动作库」页使用）。
  /// 支持 pageNum、pageSize、code、name、primaryMuscle、equipment、difficulty、status。
  ///
  /// 每次都会带上 `version`：APP_VERSION 去掉点号后的整数（1.0.1 → 101），
  /// 后端按动作的 `version` 字段过滤。
  Future<Map<String, dynamic>> listLibrary(Map<String, Object?> query) {
    final version = AppConfig.versionNumber;
    return _client.get(
      '/app/business/exercise/library',
      queryParameters: {...query, 'version': ?version},
    );
  }

  /// 拉取动作库全量数据。
  ///
  /// 动作库页的分类 / 器械 / 搜索都在本地过滤，所以这里按 pageSize 循环翻页，
  /// 直到累计条数达到后端返回的 total。传给后端的分页参数仍然是 pageNum/pageSize。
  Future<List<Exercise>> listAllLibrary({int pageSize = 200}) async {
    final exercises = <Exercise>[];
    var pageNum = 1;
    var total = 0;

    do {
      final response = await listLibrary({
        'pageNum': pageNum,
        'pageSize': pageSize,
      });
      final rows = response['rows'];
      if (rows is! List || rows.isEmpty) {
        break;
      }
      for (final row in rows) {
        if (row is Map) {
          exercises.add(Exercise.fromJson(Map<String, Object?>.from(row)));
        }
      }
      total = int.tryParse('${response['total']}') ?? exercises.length;
      pageNum++;
    } while (exercises.length < total && pageNum <= 50);

    return exercises;
  }

  /// 按动作编码 / id 在 App 动作库里查一个动作（详情页用，登录即可读）。
  /// 优先用 code，计划项没有 code 时再退回 id。
  Future<Exercise?> getLibraryExercise({int? id, String? code}) async {
    final normalizedCode = code?.trim() ?? '';
    final query = <String, Object?>{'pageNum': 1, 'pageSize': 20};
    if (normalizedCode.isNotEmpty) {
      query['code'] = normalizedCode;
    } else if (id != null) {
      query['id'] = id;
    } else {
      return null;
    }

    final response = await listLibrary(query);
    final rows = response['rows'];
    if (rows is List) {
      for (final row in rows) {
        if (row is! Map) continue;
        final exercise = Exercise.fromJson(Map<String, Object?>.from(row));
        final codeMatched =
            normalizedCode.isNotEmpty && exercise.code == normalizedCode;
        final idMatched = id != null && exercise.id == id;
        if (codeMatched || idMatched) {
          return exercise;
        }
      }
    }
    return null;
  }

  /// 查询某个动作的动作要领 / 注意事项（App 自助接口，登录即可读）。
  ///
  /// `GET /app/business/exercise/{exerciseId}/points`，返回 keyPoints（动作要领）
  /// 与 attentions（注意事项）两组，后端已按 sort_no 排好序。
  Future<ExercisePoints> getExercisePoints(int exerciseId) async {
    final response = await _client.get(
      '/app/business/exercise/$exerciseId/points',
    );
    final data = response['data'];
    if (data is Map) {
      return ExercisePoints.fromJson(Map<String, Object?>.from(data));
    }
    return ExercisePoints(exerciseId: exerciseId);
  }

  /// 分页查询动作列表，支持 pageNum、pageSize、code、name、view、status。
  Future<Map<String, dynamic>> listExercise(Map<String, Object?> query) {
    return _client.get('/business/exercise/list', queryParameters: query);
  }

  /// 查询动作详情。
  Future<Map<String, dynamic>> getExercise(Object id) {
    return _client.get('/business/exercise/$id');
  }

  /// 按动作编码查询，例如 pec_fly_handle。
  Future<Map<String, dynamic>> getExerciseByCode(String code) {
    return _client.get('/business/exercise/code/${Uri.encodeComponent(code)}');
  }

  /// 新增动作。
  Future<Map<String, dynamic>> addExercise(Map<String, Object?> data) {
    return _client.post('/business/exercise', data: data);
  }

  /// 修改动作。
  Future<Map<String, dynamic>> updateExercise(Map<String, Object?> data) {
    return _client.put('/business/exercise', data: data);
  }

  /// 删除动作，多个 id 用逗号分隔；规则由外键级联删除。
  Future<Map<String, dynamic>> delExercise(Object ids) {
    return _client.delete('/business/exercise/$ids');
  }
}
