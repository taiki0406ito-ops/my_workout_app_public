import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/foundation.dart';

/// セキュアストレージを管理するサービスクラス
/// iOS Keychain / Android EncryptedSharedPreferences を使用
class SecureStorageService {
  // シングルトンパターン
  static final SecureStorageService _instance =
      SecureStorageService._internal();
  factory SecureStorageService() => _instance;
  SecureStorageService._internal();

  // FlutterSecureStorageのインスタンス
  late final FlutterSecureStorage _storage;

  // ストレージキーの定数
  static const String _keyAccessToken = 'access_token';
  static const String _keyRefreshToken = 'refresh_token';
  static const String _keyUserId = 'user_id';
  static const String _keyUserEmail = 'user_email';
  static const String _keyDeviceToken = 'device_token';
  static const String _keyApiKey = 'api_key';

  /// 初期化（アプリ起動時に1回だけ呼ぶ）
  void initialize() {
    // Android用の追加オプション
    const androidOptions = AndroidOptions(
      encryptedSharedPreferences: true, // 暗号化されたSharedPreferencesを使用
    );

    // iOS用の追加オプション
    const iosOptions = IOSOptions(
      accessibility: KeychainAccessibility.first_unlock, // デバイス起動後最初のアンロックで利用可能
    );

    _storage = const FlutterSecureStorage(
      aOptions: androidOptions,
      iOptions: iosOptions,
    );

    if (kDebugMode) {
      debugPrint('🔐 SecureStorageService initialized');
    }
  }

  // ========================================
  // 認証トークンの管理
  // ========================================

  /// アクセストークンを保存
  Future<void> saveAccessToken(String token) async {
    try {
      await _storage.write(key: _keyAccessToken, value: token);
      if (kDebugMode) {
        debugPrint('✅ アクセストークン保存成功');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ アクセストークン保存失敗: $e');
      }
      rethrow;
    }
  }

  /// アクセストークンを取得
  Future<String?> getAccessToken() async {
    try {
      final token = await _storage.read(key: _keyAccessToken);
      if (kDebugMode && token != null) {
        if (kDebugMode) debugPrint('✅ アクセストークン取得成功');
      }
      return token;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ アクセストークン取得失敗: $e');
      }
      return null;
    }
  }

  /// リフレッシュトークンを保存
  Future<void> saveRefreshToken(String token) async {
    try {
      await _storage.write(key: _keyRefreshToken, value: token);
      if (kDebugMode) {
        debugPrint('✅ リフレッシュトークン保存成功');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ リフレッシュトークン保存失敗: $e');
      }
      rethrow;
    }
  }

  /// リフレッシュトークンを取得
  Future<String?> getRefreshToken() async {
    try {
      return await _storage.read(key: _keyRefreshToken);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ リフレッシュトークン取得失敗: $e');
      }
      return null;
    }
  }

  /// 認証トークンをすべて削除（ログアウト時）
  Future<void> clearAuthTokens() async {
    try {
      await _storage.delete(key: _keyAccessToken);
      await _storage.delete(key: _keyRefreshToken);
      if (kDebugMode) {
        debugPrint('✅ 認証トークン削除成功');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ 認証トークン削除失敗: $e');
      }
      rethrow;
    }
  }

  // ========================================
  // ユーザー情報の管理
  // ========================================

  /// ユーザーIDを保存
  Future<void> saveUserId(String userId) async {
    try {
      await _storage.write(key: _keyUserId, value: userId);
      if (kDebugMode) {
        debugPrint('✅ ユーザーID保存成功: $userId');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ ユーザーID保存失敗: $e');
      }
      rethrow;
    }
  }

  /// ユーザーIDを取得
  Future<String?> getUserId() async {
    try {
      return await _storage.read(key: _keyUserId);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ ユーザーID取得失敗: $e');
      }
      return null;
    }
  }

  /// ユーザーメールアドレスを保存
  Future<void> saveUserEmail(String email) async {
    try {
      await _storage.write(key: _keyUserEmail, value: email);
      if (kDebugMode) {
        debugPrint('✅ メールアドレス保存成功');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ メールアドレス保存失敗: $e');
      }
      rethrow;
    }
  }

  /// ユーザーメールアドレスを取得
  Future<String?> getUserEmail() async {
    try {
      return await _storage.read(key: _keyUserEmail);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ メールアドレス取得失敗: $e');
      }
      return null;
    }
  }

  // ========================================
  // デバイストークンの管理（プッシュ通知用）
  // ========================================

  /// デバイストークンを保存
  Future<void> saveDeviceToken(String token) async {
    try {
      await _storage.write(key: _keyDeviceToken, value: token);
      if (kDebugMode) {
        debugPrint('✅ デバイストークン保存成功');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ デバイストークン保存失敗: $e');
      }
      rethrow;
    }
  }

  /// デバイストークンを取得
  Future<String?> getDeviceToken() async {
    try {
      return await _storage.read(key: _keyDeviceToken);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ デバイストークン取得失敗: $e');
      }
      return null;
    }
  }

  // ========================================
  // APIキーの管理
  // ========================================

  /// APIキーを保存
  Future<void> saveApiKey(String apiKey) async {
    try {
      await _storage.write(key: _keyApiKey, value: apiKey);
      if (kDebugMode) {
        debugPrint('✅ APIキー保存成功');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ APIキー保存失敗: $e');
      }
      rethrow;
    }
  }

  /// APIキーを取得
  Future<String?> getApiKey() async {
    try {
      return await _storage.read(key: _keyApiKey);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ APIキー取得失敗: $e');
      }
      return null;
    }
  }

  // ========================================
  // 汎用メソッド
  // ========================================

  /// カスタムキーで値を保存
  Future<void> write(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
      if (kDebugMode) {
        debugPrint('✅ データ保存成功: $key');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ データ保存失敗: $key, $e');
      }
      rethrow;
    }
  }

  /// カスタムキーで値を取得
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ データ取得失敗: $key, $e');
      }
      return null;
    }
  }

  /// カスタムキーで値を削除
  Future<void> delete(String key) async {
    try {
      await _storage.delete(key: key);
      if (kDebugMode) {
        debugPrint('✅ データ削除成功: $key');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ データ削除失敗: $key, $e');
      }
      rethrow;
    }
  }

  /// すべてのデータを削除（アプリリセット時）
  Future<void> deleteAll() async {
    try {
      await _storage.deleteAll();
      if (kDebugMode) {
        debugPrint('✅ すべてのデータ削除成功');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ すべてのデータ削除失敗: $e');
      }
      rethrow;
    }
  }

  /// 保存されているすべてのキーを取得（デバッグ用）
  Future<Map<String, String>> getAllData() async {
    if (!kDebugMode) {
      throw Exception('getAllData() はデバッグモードでのみ使用できます');
    }

    try {
      return await _storage.readAll();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ 全データ取得失敗: $e');
      }
      return {};
    }
  }

  /// キーが存在するか確認
  Future<bool> containsKey(String key) async {
    try {
      return await _storage.containsKey(key: key);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ キー存在確認失敗: $key, $e');
      }
      return false;
    }
  }
}
