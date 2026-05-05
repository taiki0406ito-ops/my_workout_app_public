// services/calorie_updater.dart
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

class CalorieUpdater {
  final FirebaseFirestore _firestore = FirebaseFirestore.instanceFor(
    app: Firebase.app('app'),
  );
  final FirebaseAuth _auth = FirebaseAuth.instanceFor(app: Firebase.app('app'));

  /// 継続日数を再計算（削除時用）
  Future<void> recalculateTrainingDays() async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return;

    final userRef = _firestore.collection('users').doc(uid);

    try {
      // dailySummaries から記録のある日付を取得
      final summariesSnapshot = await _firestore
          .collection('users')
          .doc(uid)
          .collection('dailySummaries')
          .get();

      // カロリーが0より大きい日付のみを抽出
      final recordedDates = <String>{};
      for (final doc in summariesSnapshot.docs) {
        final data = doc.data();
        final totalCalories =
            (data['totalCalories'] as num?)?.toDouble() ?? 0.0;
        if (totalCalories > 0) {
          recordedDates.add(doc.id); // ドキュメントIDが日付(YYYY-MM-DD形式)
        }
      }

      // 継続日数を計算
      final newStreak = _calculateTrainingStreak(recordedDates);

      // lastTrainingDate を最新の記録日に更新
      String? lastDate;
      if (recordedDates.isNotEmpty) {
        final sortedDates = recordedDates.toList()..sort();
        lastDate = sortedDates.last;
      }

      // Firestoreを更新
      await userRef.update({
        'trainingDays': newStreak,
        'lastTrainingDate': lastDate ?? '',
        'updatedAt': FieldValue.serverTimestamp(),
      });

      if (kDebugMode) debugPrint('✅ 継続日数再計算完了: $newStreak 日');
    } catch (e) {
      if (kDebugMode) debugPrint('❌ 継続日数再計算エラー: $e');
      rethrow;
    }
  }

  /// 継続日数を計算（index.html の updateStreak と同じロジック）
  int _calculateTrainingStreak(Set<String> recordedDates) {
    if (recordedDates.isEmpty) return 0;

    final now = DateTime.now();
    final today =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    // 今日の記録があるかチェック
    final hasTodayRecord = recordedDates.contains(today);

    int streak = 0;
    DateTime currentDate = now;

    // 今日の記録がない場合、昨日から開始
    if (!hasTodayRecord) {
      currentDate = currentDate.subtract(const Duration(days: 1));
    }

    // 連続している日数をカウント
    while (true) {
      final dateStr =
          '${currentDate.year.toString().padLeft(4, '0')}-${currentDate.month.toString().padLeft(2, '0')}-${currentDate.day.toString().padLeft(2, '0')}';

      if (recordedDates.contains(dateStr)) {
        streak++;
        currentDate = currentDate.subtract(const Duration(days: 1));
      } else {
        break;
      }

      // 無限ループ防止（最大1000日）
      if (streak > 1000) break;
    }

    return streak;
  }

  Future<bool> removeTrainingRecordComplete({
    required double calories,
    required String dateStr,
    required String userId,
    required DocumentReference workoutRecordRef,
  }) async {
    // 1. workoutRecordsを削除
    await workoutRecordRef.delete();

    // 2. カロリーフィールドを更新
    await removeTrainingRecord(calories, dateStr);

    // 3. dailySummariesを更新
    final summaryRef = _firestore
        .collection('users')
        .doc(userId)
        .collection('dailySummaries')
        .doc(dateStr);

    bool summaryDeleted = false;

    await _firestore.runTransaction((transaction) async {
      final summaryDoc = await transaction.get(summaryRef);
      if (summaryDoc.exists) {
        final currentTotal =
            (summaryDoc.data()?['totalCalories'] as num?)?.toDouble() ?? 0.0;
        final newTotal = currentTotal - calories;
        if (newTotal <= 0) {
          transaction.delete(summaryRef);
          summaryDeleted = true;
        } else {
          transaction.update(summaryRef, {
            'totalCalories': newTotal,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }
    });

    // 4. trainingDaysを更新（必要な場合）
    if (summaryDeleted) {
      await updateTrainingDays();
    }

    // ★★★ 修正: 削除時は常に継続日数を再計算 ★★★
    await recalculateTrainingDays();

    // ★ summaryDeleted を返す
    return summaryDeleted;
  }

  /// トレーニング記録を削除して各種カロリーを減算
  Future<void> removeTrainingRecord(double calories, String dateStr) async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return;

    final userRef = _firestore.collection('users').doc(uid);

    // 日付パース
    final parts = dateStr.split('-');
    final year = int.parse(parts[0]);
    final month = int.parse(parts[1]);

    final yearMonth = '$year-${month.toString().padLeft(2, '0')}';

    // 週の開始日を計算
    final date = DateTime(year, month, int.parse(parts[2]));
    final weekStart = _getWeekStartDate(date);

    try {
      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(userRef);

        if (!snapshot.exists) {
          throw Exception('User document does not exist');
        }

        final data = snapshot.data()!;

        // 現在の値を取得
        final currentTotalCalories = (data['totalCalories'] ?? 0).toDouble();
        final dailyCalories = Map<String, dynamic>.from(
          data['dailyCalories'] ?? {},
        );
        final monthlyCalories = Map<String, dynamic>.from(
          data['monthlyCalories'] ?? {},
        );
        final weeklyCalories = Map<String, dynamic>.from(
          data['weeklyCalories'] ?? {},
        );

        // 新しい値を計算（減算）
        final newTotalCalories = (currentTotalCalories - calories).clamp(
          0.0,
          double.infinity,
        );

        if (dailyCalories.containsKey(dateStr)) {
          final newDaily = ((dailyCalories[dateStr] ?? 0).toDouble() - calories)
              .clamp(0.0, double.infinity);
          if (newDaily > 0) {
            dailyCalories[dateStr] = newDaily;
          } else {
            dailyCalories.remove(dateStr);
          }
        }

        if (monthlyCalories.containsKey(yearMonth)) {
          final newMonthly =
              ((monthlyCalories[yearMonth] ?? 0).toDouble() - calories).clamp(
                0.0,
                double.infinity,
              );
          if (newMonthly > 0) {
            monthlyCalories[yearMonth] = newMonthly;
          } else {
            monthlyCalories.remove(yearMonth);
          }
        }

        if (weeklyCalories.containsKey(weekStart)) {
          final newWeekly =
              ((weeklyCalories[weekStart] ?? 0).toDouble() - calories).clamp(
                0.0,
                double.infinity,
              );
          if (newWeekly > 0) {
            weeklyCalories[weekStart] = newWeekly;
          } else {
            weeklyCalories.remove(weekStart);
          }
        }

        // Firestoreを更新
        transaction.update(userRef, {
          'totalCalories': newTotalCalories,
          'dailyCalories': dailyCalories,
          'monthlyCalories': monthlyCalories,
          'weeklyCalories': weeklyCalories,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });

      if (kDebugMode) debugPrint('✅ カロリー削除成功: -$calories kcal');
    } catch (e) {
      if (kDebugMode) debugPrint('❌ カロリー削除エラー: $e');
      rethrow;
    }
  }

  /// トレーニング記録を追加して各種カロリーを更新
  Future<void> addTrainingRecord(double calories) async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return;

    final userRef = _firestore.collection('users').doc(uid);
    final now = DateTime.now();

    // 日付フォーマット
    final today =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final yearMonth = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final weekStart = _getWeekStartDate(now);

    try {
      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(userRef);

        if (!snapshot.exists) {
          throw Exception('User document does not exist');
        }

        final data = snapshot.data()!;

        // 現在の値を取得
        final currentTotalCalories = (data['totalCalories'] ?? 0).toDouble();
        final dailyCalories = Map<String, dynamic>.from(
          data['dailyCalories'] ?? {},
        );
        final monthlyCalories = Map<String, dynamic>.from(
          data['monthlyCalories'] ?? {},
        );
        final weeklyCalories = Map<String, dynamic>.from(
          data['weeklyCalories'] ?? {},
        );

        // 新しい値を計算
        final newTotalCalories = currentTotalCalories + calories;
        dailyCalories[today] =
            ((dailyCalories[today] ?? 0).toDouble()) + calories;
        monthlyCalories[yearMonth] =
            ((monthlyCalories[yearMonth] ?? 0).toDouble()) + calories;
        weeklyCalories[weekStart] =
            ((weeklyCalories[weekStart] ?? 0).toDouble()) + calories;

        // Firestoreを更新
        transaction.update(userRef, {
          'totalCalories': newTotalCalories,
          'dailyCalories': dailyCalories,
          'monthlyCalories': monthlyCalories,
          'weeklyCalories': weeklyCalories,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });

      if (kDebugMode) debugPrint('✅ カロリー更新成功: $calories kcal');
    } catch (e) {
      if (kDebugMode) debugPrint('❌ カロリー更新エラー: $e');
      rethrow;
    }
  }

  /// 週の開始日（月曜日）を取得
  String _getWeekStartDate(DateTime date) {
    final day = date.weekday; // 1(月) ~ 7(日)
    final diff = 1 - day; // 月曜日までの差分
    final weekStart = date.add(Duration(days: diff));

    return '${weekStart.year}-${weekStart.month.toString().padLeft(2, '0')}-${weekStart.day.toString().padLeft(2, '0')}';
  }

  /// 継続日数を更新
  Future<void> updateTrainingDays() async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return;

    final userRef = _firestore.collection('users').doc(uid);
    final today = DateTime.now().toIso8601String().split('T')[0];

    try {
      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(userRef);

        if (!snapshot.exists) return;

        final data = snapshot.data()!;
        final lastTrainingDate = data['lastTrainingDate'] as String?;
        final currentStreak = (data['trainingDays'] ?? 0) as int;

        if (lastTrainingDate == today) {
          // 今日既にトレーニング済み
          return;
        }

        // 昨日の日付を計算
        final yesterday = DateTime.now()
            .subtract(const Duration(days: 1))
            .toIso8601String()
            .split('T')[0];

        int newStreak;
        if (lastTrainingDate == yesterday) {
          // 連続記録継続
          newStreak = currentStreak + 1;
        } else if (lastTrainingDate == null || lastTrainingDate.isEmpty) {
          // 初回記録
          newStreak = 1;
        } else {
          // 連続記録が途切れた
          newStreak = 1;
        }

        transaction.update(userRef, {
          'trainingDays': newStreak,
          'lastTrainingDate': today,
          'updatedAt': FieldValue.serverTimestamp(),
        });

        if (kDebugMode) debugPrint('✅ 継続日数更新: $newStreak 日');
      });
    } catch (e) {
      if (kDebugMode) debugPrint('❌ 継続日数更新エラー: $e');
      rethrow;
    }
  }

  /// レベルアップ処理
  Future<Map<String, int>?> checkAndUpdateLevel() async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return null;

    final userRef = _firestore.collection('users').doc(uid);
    int? oldLevel;
    int? newLevel;

    try {
      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(userRef);

        if (!snapshot.exists) return;

        final data = snapshot.data()!;
        final totalCalories = (data['totalCalories'] ?? 0).toDouble();
        final currentLevel = (data['level'] ?? 1) as int;

        oldLevel = currentLevel;
        newLevel = _calculateLevel(totalCalories);

        if (newLevel! > currentLevel) {
          transaction.update(userRef, {
            'level': newLevel,
            'updatedAt': FieldValue.serverTimestamp(),
          });

          if (kDebugMode)
            debugPrint('✅ レベルアップ: Lv.$currentLevel → Lv.$newLevel');
        }
      });

      // レベルアップがあった場合のみ両方を返す
      if (newLevel != null && oldLevel != null && newLevel! > oldLevel!) {
        return {'oldLevel': oldLevel!, 'newLevel': newLevel!};
      }
      return null;
    } catch (e) {
      if (kDebugMode) debugPrint('❌ レベル更新エラー: $e');
      rethrow;
    }
  }

  /// トレーニング完了時に呼び出す統合メソッド
  Future<Map<String, int>?> completeTraining(double calories) async {
    try {
      await addTrainingRecord(calories);
      await updateTrainingDays();
      final levelInfo = await checkAndUpdateLevel();

      if (kDebugMode) debugPrint('✅ トレーニング記録完了');
      return levelInfo;
    } catch (e) {
      if (kDebugMode) debugPrint('❌ トレーニング記録エラー: $e');
      rethrow;
    }
  }

  int _calculateLevel(double totalCalories) {
    const levelThresholds = [
      0,
      500,
      1500,
      3000,
      5000,
      7500,
      10000,
      15000,
      20000,
      30000,
    ];

    int level = 1;
    for (int i = 0; i < levelThresholds.length; i++) {
      if (totalCalories >= levelThresholds[i]) {
        level = i + 1;
      } else {
        break;
      }
    }

    return level;
  }

  /// ユーザーの現在の統計情報を取得
  Future<Map<String, dynamic>> getUserStats() async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) {
      throw Exception('ユーザーがログインしていません');
    }

    final doc = await _firestore.collection('users').doc(uid).get();

    if (!doc.exists) {
      throw Exception('ユーザーデータが存在しません');
    }

    final data = doc.data()!;
    final now = DateTime.now();
    final today =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final yearMonth = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final weekStart = _getWeekStartDate(now);

    final dailyCalories = data['dailyCalories'] as Map<String, dynamic>?;
    final monthlyCalories = data['monthlyCalories'] as Map<String, dynamic>?;
    final weeklyCalories = data['weeklyCalories'] as Map<String, dynamic>?;

    return {
      'totalCalories': (data['totalCalories'] ?? 0).toDouble(),
      'todayCalories': (dailyCalories?[today] ?? 0).toDouble(),
      'monthCalories': (monthlyCalories?[yearMonth] ?? 0).toDouble(),
      'weekCalories': (weeklyCalories?[weekStart] ?? 0).toDouble(),
      'trainingDays': data['trainingDays'] ?? 0,
      'level': data['level'] ?? 1,
      'nickname': data['nickname'] ?? '匿名ユーザー',
      'iconURL': data['iconURL'] ?? 'assets/images/icon1.png',
    };
  }
}

// 使用例
/*
final calorieUpdater = CalorieUpdater();

// トレーニング完了時
await calorieUpdater.completeTraining(50.5);

// 統計情報取得
final stats = await calorieUpdater.getUserStats();
if (kDebugMode) debugPrint('今日のカロリー: ${stats['todayCalories']} kcal');
if (kDebugMode) debugPrint('累計カロリー: ${stats['totalCalories']} kcal');
if (kDebugMode) debugPrint('継続日数: ${stats['trainingDays']} 日');
*/
