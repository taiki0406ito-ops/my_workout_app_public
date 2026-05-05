import 'package:flutter/foundation.dart';

/// アプリケーション全体の環境設定を管理するクラス
class AppConfig {
  // ★ 修正：'ENVIRONMENT' → 'ENV' に統一（Environment クラスと同じキーを使う）
  static const String environment = String.fromEnvironment(
    'ENV', // ← ここを 'ENVIRONMENT' から 'ENV' に変更
    defaultValue: 'dev', // ← デフォルト値も 'dev' に統一
  );

  // 環境判定用のゲッター
  // ★ 修正：判定文字列も 'prod' に合わせる
  static bool get isDevelopment =>
      environment == 'dev' || environment == 'development';
  static bool get isStaging => environment == 'staging';
  static bool get isProduction =>
      environment == 'prod' || environment == 'production';

  // 現在の環境名を取得
  static String get environmentName {
    if (isProduction) return '本番環境';
    if (isStaging) return 'ステージング環境';
    return '開発環境';
  }

  // Firebase関連の設定
  static FirebaseConfig get firebaseConfig {
    if (isProduction) return FirebaseConfig.production;
    if (isStaging) return FirebaseConfig.staging;
    return FirebaseConfig.development;
  }

  // SSL証明書ピンニングの設定
  static CertificatePinningConfig get certificatePinningConfig {
    if (isProduction) return CertificatePinningConfig.production;
    if (isStaging) return CertificatePinningConfig.staging;
    return CertificatePinningConfig.development;
  }

  // API設定
  static ApiConfig get apiConfig {
    if (isProduction) return ApiConfig.production;
    if (isStaging) return ApiConfig.staging;
    return ApiConfig.development;
  }

  // デバッグ情報の表示
  static void printEnvironmentInfo() {
    if (kDebugMode) debugPrint('========================================');
    if (kDebugMode) debugPrint('📱 アプリケーション環境設定');
    if (kDebugMode) debugPrint('========================================');
    // ★ 修正：ENVの生の値も表示してわかりやすくする
    if (kDebugMode) debugPrint('ENV変数の値: "$environment"');
    if (kDebugMode) debugPrint('環境: $environmentName');
    if (kDebugMode) debugPrint('開発環境: $isDevelopment');
    if (kDebugMode) debugPrint('ステージング環境: $isStaging');
    if (kDebugMode) debugPrint('本番環境: $isProduction');
    if (kDebugMode) debugPrint('');
    if (kDebugMode)
      debugPrint(
        '🔐 SSL証明書ピンニング: ${certificatePinningConfig.enabled ? "有効" : "無効"}',
      );
    if (kDebugMode)
      debugPrint('📋 許可ドメイン数: ${certificatePinningConfig.allowedHosts.length}');
    if (kDebugMode)
      debugPrint(
        '🔑 証明書ハッシュ設定数: ${certificatePinningConfig.certificateHashes.length}',
      );
    if (kDebugMode) debugPrint('========================================');
  }
}

/// Firebase設定クラス（変更なし）
class FirebaseConfig {
  final String projectId;
  final String storageBucket;
  final String apiKey;

  const FirebaseConfig({
    required this.projectId,
    required this.storageBucket,
    required this.apiKey,
  });

  static const development = FirebaseConfig(
    projectId: 'YOUR_DEV_FIREBASE_PROJECT_ID',
    storageBucket: 'YOUR_DEV_FIREBASE_STORAGE_BUCKET',
    apiKey: 'YOUR_DEV_API_KEY',
  );

  static const staging = FirebaseConfig(
    projectId: 'workout-records-staging',
    storageBucket: 'workout-records-staging.appspot.com',
    apiKey: 'YOUR_STAGING_API_KEY',
  );

  static const production = FirebaseConfig(
    projectId: 'YOUR_PROD_FIREBASE_PROJECT_ID',
    storageBucket: 'YOUR_PROD_FIREBASE_STORAGE_BUCKET',
    apiKey: 'YOUR_PRODUCTION_API_KEY',
  );
}

/// SSL証明書ピンニング設定クラス（変更なし）
class CertificatePinningConfig {
  final bool enabled;
  final List<String> allowedHosts;
  final Map<String, List<String>> certificateHashes;

  const CertificatePinningConfig({
    required this.enabled,
    required this.allowedHosts,
    required this.certificateHashes,
  });

  static const development = CertificatePinningConfig(
    enabled: false,
    allowedHosts: [
      'identitytoolkit.googleapis.com',
      'firestore.googleapis.com',
      'firebasestorage.googleapis.com',
      'firebaseappcheck.googleapis.com',
      'YOUR_DEV_CLOUD_FUNCTIONS_HOST',
    ],
    certificateHashes: {},
  );

  static const staging = CertificatePinningConfig(
    enabled: true,
    allowedHosts: [
      'identitytoolkit.googleapis.com',
      'firestore.googleapis.com',
      'firebasestorage.googleapis.com',
      'firebaseappcheck.googleapis.com',
      'us-central1-workout-records-staging.cloudfunctions.net',
    ],
    certificateHashes: {
      'identitytoolkit.googleapis.com': [
        'z2h6BLb/h9w+UIAiVtsDKImvDwkUdf6hikiDhPc8vb0=',
      ],
      'firestore.googleapis.com': [
        '/75j35yXnrpAOuT33dx4k34ePPn1ZWIqkQTznPwqeWk=',
      ],
      'firebasestorage.googleapis.com': [
        'IDO9ljfAJkLF9sjwZw88gpjljYlhvayRIGly/DPXaSQ=',
      ],
      'firebaseappcheck.googleapis.com': [
        'IDO9ljfAJkLF9sjwZw88gpjljYlhvayRIGly/DPXaSQ=',
      ],
      'us-central1-workout-records-staging.cloudfunctions.net': [
        'GQuwyFxph43mnr97jZNYDFwqZ2huo5yACRcj/tBlVdM=',
      ],
    },
  );

  static const production = CertificatePinningConfig(
    enabled: true,
    allowedHosts: [
      'identitytoolkit.googleapis.com',
      'firestore.googleapis.com',
      'firebasestorage.googleapis.com',
      'firebaseappcheck.googleapis.com',
      'YOUR_PROD_CLOUD_FUNCTIONS_HOST',
    ],
    certificateHashes: {
      'identitytoolkit.googleapis.com': [
        'z2h6BLb/h9w+UIAiVtsDKImvDwkUdf6hikiDhPc8vb0=',
      ],
      'firestore.googleapis.com': [
        '/75j35yXnrpAOuT33dx4k34ePPn1ZWIqkQTznPwqeWk=',
      ],
      'firebasestorage.googleapis.com': [
        'IDO9ljfAJkLF9sjwZw88gpjljYlhvayRIGly/DPXaSQ=',
      ],
      'firebaseappcheck.googleapis.com': [
        'IDO9ljfAJkLF9sjwZw88gpjljYlhvayRIGly/DPXaSQ=',
      ],
      'YOUR_PROD_CLOUD_FUNCTIONS_HOST': [
        'GQuwyFxph43mnr97jZNYDFwqZ2huo5yACRcj/tBlVdM=',
      ],
    },
  );
}

/// API設定クラス（変更なし）
class ApiConfig {
  final Duration connectTimeout;
  final Duration receiveTimeout;
  final Duration sendTimeout;
  final bool enableLogging;

  const ApiConfig({
    required this.connectTimeout,
    required this.receiveTimeout,
    required this.sendTimeout,
    required this.enableLogging,
  });

  static const development = ApiConfig(
    connectTimeout: Duration(seconds: 60),
    receiveTimeout: Duration(seconds: 60),
    sendTimeout: Duration(seconds: 60),
    enableLogging: true,
  );

  static const staging = ApiConfig(
    connectTimeout: Duration(seconds: 45),
    receiveTimeout: Duration(seconds: 45),
    sendTimeout: Duration(seconds: 45),
    enableLogging: true,
  );

  static const production = ApiConfig(
    connectTimeout: Duration(seconds: 30),
    receiveTimeout: Duration(seconds: 30),
    sendTimeout: Duration(seconds: 30),
    enableLogging: false,
  );
}
