import 'dart:io';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:flutter/foundation.dart';

import '../config/environment.dart';
import 'ad_manager.dart';

class AnalyticsService {
  // シングルトン
  static final AnalyticsService _instance = AnalyticsService._internal();
  factory AnalyticsService() => _instance;
  AnalyticsService._internal();

  // ✅ 宣言時に直接 instance を代入（initialize() 不要）
  final FirebaseAnalytics _analytics = FirebaseAnalytics.instance;

  Future<void> configureStartupCollection() async {
    if (kIsWeb) {
      return;
    }

    if (Environment.isDevelopment || kDebugMode) {
      await _analytics.setConsent(
        analyticsStorageConsentGranted: false,
        adStorageConsentGranted: false,
        adUserDataConsentGranted: false,
        adPersonalizationSignalsConsentGranted: false,
      );
      await _analytics.setAnalyticsCollectionEnabled(false);
      if (kDebugMode) {
        debugPrint('📊 Analytics: 収集無効（dev/debugビルド）');
      }
      return;
    }

    if (Platform.isIOS) {
      await _analytics.setConsent(
        analyticsStorageConsentGranted: false,
        adStorageConsentGranted: false,
        adUserDataConsentGranted: false,
        adPersonalizationSignalsConsentGranted: false,
      );
      await _analytics.setAnalyticsCollectionEnabled(false);
      if (kDebugMode) {
        debugPrint('📊 Analytics: iOS は privacy フロー完了まで収集無効');
      }
      return;
    }

    await _analytics.setAnalyticsCollectionEnabled(true);
    if (kDebugMode) {
      debugPrint('📊 Analytics: 収集有効（prodビルド）');
    }
  }

  Future<void> configureAfterIosPrivacyFlow({required AdMode adMode}) async {
    if (kIsWeb || !Platform.isIOS) {
      return;
    }

    final analyticsEnabled = !(Environment.isDevelopment || kDebugMode);
    final allowsPersonalizedAds = adMode == AdMode.standard;

    await _analytics.setConsent(
      analyticsStorageConsentGranted: analyticsEnabled,
      adStorageConsentGranted: allowsPersonalizedAds,
      adUserDataConsentGranted: allowsPersonalizedAds,
      adPersonalizationSignalsConsentGranted: allowsPersonalizedAds,
    );
    await _analytics.setAnalyticsCollectionEnabled(analyticsEnabled);

    if (kDebugMode) {
      debugPrint(
        '📊 Analytics: iOS privacy フロー反映 '
        '(enabled=$analyticsEnabled, adMode=$adMode)',
      );
    }
  }

  // =========================================
  // ログイン・アカウント関連
  // =========================================

  Future<void> logLogin() async {
    await _analytics.logLogin(loginMethod: 'email');
  }

  Future<void> logSignUp() async {
    await _analytics.logSignUp(signUpMethod: 'email');
  }

  // =========================================
  // トレーニング記録関連
  // =========================================

  Future<void> logWorkoutSaved({
    required String exerciseName,
    required double calories,
  }) async {
    await _analytics.logEvent(
      name: 'workout_saved',
      parameters: {
        'exercise_name': exerciseName,
        'calories_burned': calories.round(),
      },
    );
  }

  // =========================================
  // クエスト関連
  // =========================================

  Future<void> logQuestStarted({required int questId}) async {
    await _analytics.logLevelStart(levelName: 'quest_$questId');
  }

  Future<void> logQuestCleared({required int questId}) async {
    await _analytics.logLevelEnd(levelName: 'quest_$questId', success: 1);
  }

  // =========================================
  // レベルアップ
  // =========================================

  Future<void> logLevelUp({
    required int oldLevel,
    required int newLevel,
  }) async {
    await _analytics.logLevelUp(level: newLevel, character: 'player');
  }

  // =========================================
  // アイコン解放
  // =========================================

  Future<void> logIconUnlocked({required String iconName}) async {
    await _analytics.logEvent(
      name: 'icon_unlocked',
      parameters: {'icon_name': iconName},
    );
  }

  // =========================================
  // フレンド関連
  // =========================================

  Future<void> logFriendRequestSent() async {
    await _analytics.logEvent(name: 'friend_request_sent');
  }

  Future<void> logEvent(
    String eventName, {
    Map<String, Object>? parameters,
  }) async {
    await _analytics.logEvent(name: eventName, parameters: parameters);
  }
}
