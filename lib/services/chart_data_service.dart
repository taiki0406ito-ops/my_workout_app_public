import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

class ChartDataService {
  final FirebaseFirestore _firestore = FirebaseFirestore.instanceFor(
    app: Firebase.app('app'),
  );
  final FirebaseAuth _auth = FirebaseAuth.instanceFor(app: Firebase.app('app'));

  // 日別カロリーデータを取得（直近7日間）
  // 日別カロリーデータを取得（直近7日間）
  Future<Map<String, double>> getDailyCalories() async {
    final user = _auth.currentUser;
    if (user == null) return {};

    try {
      final now = DateTime.now();
      final labels = List.generate(7, (i) {
        final date = now.subtract(Duration(days: 6 - i));
        return _formatDate(date);
      });

      // ★修正：サーバーから最新データを取得
      final snapshot = await _firestore
          .collection('users')
          .doc(user.uid)
          .collection('dailySummaries')
          .get(const GetOptions(source: Source.server)); // ← これを追加

      final Map<String, double> dailyMap = {};
      for (final label in labels) {
        dailyMap[label] = 0.0;
      }

      for (final doc in snapshot.docs) {
        final data = doc.data();
        final date = data['date'] as String?;
        final calories = (data['totalCalories'] as num?)?.toDouble() ?? 0.0;

        if (date != null && dailyMap.containsKey(date)) {
          dailyMap[date] = calories;
        }
      }

      return dailyMap;
    } catch (e) {
      if (kDebugMode) debugPrint('日別カロリー取得エラー: $e');
      return {};
    }
  }

  // 月別カロリーデータを取得（直近5ヶ月）
  Future<Map<String, double>> getMonthlyCalories() async {
    final user = _auth.currentUser;
    if (user == null) return {};

    try {
      final now = DateTime.now();
      final labels = List.generate(5, (i) {
        final date = DateTime(now.year, now.month - (4 - i), 1);
        return _formatMonth(date);
      });

      final Map<String, double> monthlyMap = {};
      for (final label in labels) {
        monthlyMap[label] = 0.0;
      }

      // ★修正：サーバーから最新データを取得
      final snapshot = await _firestore
          .collection('users')
          .doc(user.uid)
          .collection('dailySummaries')
          .get(const GetOptions(source: Source.server)); // ← これを追加

      for (final doc in snapshot.docs) {
        final data = doc.data();
        final date = data['date'] as String?;
        final calories = (data['totalCalories'] as num?)?.toDouble() ?? 0.0;

        if (date != null && date.length >= 7) {
          final monthKey = date.substring(0, 7);
          if (monthlyMap.containsKey(monthKey)) {
            monthlyMap[monthKey] = (monthlyMap[monthKey] ?? 0.0) + calories;
          }
        }
      }

      return monthlyMap;
    } catch (e) {
      if (kDebugMode) debugPrint('月別カロリー取得エラー: $e');
      return {};
    }
  }

  String _formatDate(DateTime date) {
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  String _formatMonth(DateTime date) {
    return '${date.year}-${date.month.toString().padLeft(2, '0')}';
  }

  // 日付を「M/D」形式に変換
  String formatShortDate(String dateStr) {
    final parts = dateStr.split('-');
    if (parts.length < 3) return dateStr;
    return '${int.parse(parts[1])}/${int.parse(parts[2])}';
  }

  // 月を「M月」形式に変換
  String formatJapaneseMonth(String monthStr) {
    final parts = monthStr.split('-');
    if (parts.length < 2) return monthStr;
    return '${int.parse(parts[1])}月';
  }
}
