import 'package:flutter/foundation.dart';

enum BuildEnvironment { development, production }

class Environment {
  static BuildEnvironment get current {
    // ★ リリースビルドは常に本番（指定忘れを防ぐ）
    if (kReleaseMode) return BuildEnvironment.production;

    // デバッグ・プロファイルビルドは ENV で切り替え
    const env = String.fromEnvironment('ENV', defaultValue: 'dev');

    assert(() {
      if (kDebugMode) debugPrint('🌍 [Environment] ENV raw value: "$env"');
      return true;
    }());

    switch (env.toLowerCase()) {
      case 'prod':
      case 'production':
        return BuildEnvironment.production;
      case 'dev':
      case 'development':
      default:
        return BuildEnvironment.development;
    }
  }

  static bool get isDevelopment => current == BuildEnvironment.development;
  static bool get isProduction => current == BuildEnvironment.production;

  static String get projectName {
    return isDevelopment ? 'YOUR_DEV_FIREBASE_PROJECT_ID' : 'YOUR_PROD_FIREBASE_PROJECT_ID';
  }
}
