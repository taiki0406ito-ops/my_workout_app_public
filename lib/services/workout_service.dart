import 'api_client.dart';

class WorkoutService {
  final ApiClient _apiClient = ApiClient();

  // ワークアウト一覧を取得
  Future<List<Workout>> getWorkouts() async {
    try {
      final response = await _apiClient.get('/workouts');
      
      if (response.statusCode == 200) {
        final List<dynamic> data = response.data;
        return data.map((json) => Workout.fromJson(json)).toList();
      } else {
        throw ApiException('ワークアウトの取得に失敗しました');
      }
    } catch (e) {
      rethrow;
    }
  }

  // ワークアウトを作成
  Future<Workout> createWorkout(Map<String, dynamic> workoutData) async {
    try {
      final response = await _apiClient.post(
        '/workouts',
        data: workoutData,
      );
      
      if (response.statusCode == 201) {
        return Workout.fromJson(response.data);
      } else {
        throw ApiException('ワークアウトの作成に失敗しました');
      }
    } catch (e) {
      rethrow;
    }
  }

  // ワークアウトを更新
  Future<Workout> updateWorkout(String id, Map<String, dynamic> workoutData) async {
    try {
      final response = await _apiClient.put(
        '/workouts/$id',
        data: workoutData,
      );
      
      if (response.statusCode == 200) {
        return Workout.fromJson(response.data);
      } else {
        throw ApiException('ワークアウトの更新に失敗しました');
      }
    } catch (e) {
      rethrow;
    }
  }

  // ワークアウトを削除
  Future<void> deleteWorkout(String id) async {
    try {
      final response = await _apiClient.delete('/workouts/$id');
      
      if (response.statusCode != 204 && response.statusCode != 200) {
        throw ApiException('ワークアウトの削除に失敗しました');
      }
    } catch (e) {
      rethrow;
    }
  }
}

// ワークアウトモデル
class Workout {
  final String id;
  final String name;
  final String description;
  final int duration;
  final DateTime createdAt;

  Workout({
    required this.id,
    required this.name,
    required this.description,
    required this.duration,
    required this.createdAt,
  });

  factory Workout.fromJson(Map<String, dynamic> json) {
    return Workout(
      id: json['id'],
      name: json['name'],
      description: json['description'] ?? '',
      duration: json['duration'] ?? 0,
      createdAt: DateTime.parse(json['created_at']),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'description': description,
      'duration': duration,
      'created_at': createdAt.toIso8601String(),
    };
  }
}