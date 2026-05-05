import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'secure_storage_service.dart';
import 'api_client.dart';
import 'package:firebase_core/firebase_core.dart';

/// Firebase Authentication と SecureStorage を統合した認証サービス
class AuthService {
  static final AuthService _instance = AuthService._internal();
  factory AuthService() => _instance;
  AuthService._internal();

  final FirebaseAuth _auth = FirebaseAuth.instanceFor(app: Firebase.app('app'));
  final SecureStorageService _secureStorage = SecureStorageService();
  final ApiClient _apiClient = ApiClient();

  /// 現在のユーザーを取得
  User? get currentUser => _auth.currentUser;

  /// ログイン状態を監視
  Stream<User?> get authStateChanges => _auth.authStateChanges();

  // ========================================
  // ログイン関連
  // ========================================

  /// メールアドレスとパスワードでログイン
  Future<User?> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    try {
      // Firebaseでログイン
      final userCredential = await _auth.signInWithEmailAndPassword(
        email: email,
        password: password,
      );

      final user = userCredential.user;
      if (user != null) {
        // ユーザー情報を保存
        await _saveUserData(user);

        if (kDebugMode) {
          debugPrint('✅ ログイン成功: ${user.uid}');
        }
      }

      return user;
    } on FirebaseAuthException catch (e) {
      if (kDebugMode) {
        debugPrint('❌ ログイン失敗: ${e.code} - ${e.message}');
      }
      rethrow;
    }
  }

  /// 新規登録
  Future<User?> signUpWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    try {
      final userCredential = await _auth.createUserWithEmailAndPassword(
        email: email,
        password: password,
      );

      final user = userCredential.user;
      if (user != null) {
        await _saveUserData(user);

        if (kDebugMode) {
          debugPrint('✅ 新規登録成功: ${user.uid}');
        }
      }

      return user;
    } on FirebaseAuthException catch (e) {
      if (kDebugMode) {
        debugPrint('❌ 新規登録失敗: ${e.code} - ${e.message}');
      }
      rethrow;
    }
  }

  /// ログアウト
  Future<void> signOut() async {
    try {
      // Firebaseからサインアウト
      await _auth.signOut();

      // セキュアストレージとAPIトークンを削除
      await clearLocalAccountData(clearPreferences: false);

      if (kDebugMode) {
        debugPrint('✅ ログアウト成功');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ ログアウト失敗: $e');
      }
      rethrow;
    }
  }

  /// ローカルに保存された認証・ユーザー情報を削除
  Future<void> clearLocalAccountData({bool clearPreferences = true}) async {
    try {
      await _secureStorage.clearAuthTokens();
      await _secureStorage.delete('user_id');
      await _secureStorage.delete('user_email');

      _apiClient.clearAuthToken();

      if (clearPreferences) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.clear();
      }

      if (kDebugMode) {
        debugPrint('✅ ローカルアカウントデータ削除成功');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ ローカルアカウントデータ削除失敗: $e');
      }
      rethrow;
    }
  }

  // ========================================
  // トークン管理
  // ========================================

  /// Firebase IDトークンを取得して保存
  Future<String?> getAndSaveIdToken({bool forceRefresh = false}) async {
    try {
      final user = _auth.currentUser;
      if (user == null) {
        if (kDebugMode) {
          debugPrint('⚠️ ユーザーがログインしていません');
        }
        return null;
      }

      // Firebase IDトークンを取得
      final idToken = await user.getIdToken(forceRefresh);

      if (idToken != null) {
        // セキュアストレージに保存
        await _secureStorage.saveAccessToken(idToken);

        // APIクライアントにトークンを設定
        _apiClient.setAuthToken(idToken);

        if (kDebugMode) {
          debugPrint('✅ IDトークン取得・保存成功');
        }
      }

      return idToken;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ IDトークン取得失敗: $e');
      }
      return null;
    }
  }

  /// 保存されたトークンを取得してAPIクライアントに設定
  Future<void> restoreAuthToken() async {
    try {
      final token = await _secureStorage.getAccessToken();

      if (token != null) {
        _apiClient.setAuthToken(token);

        if (kDebugMode) {
          debugPrint('✅ 保存されたトークンを復元しました');
        }
      } else {
        // トークンがない場合は再取得
        await getAndSaveIdToken();
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ トークン復元失敗: $e');
      }
    }
  }

  /// トークンをリフレッシュ
  Future<void> refreshToken() async {
    await getAndSaveIdToken(forceRefresh: true);
  }

  // ========================================
  // ユーザーデータの管理
  // ========================================

  /// ユーザー情報をセキュアストレージに保存
  Future<void> _saveUserData(User user) async {
    try {
      // ユーザーID保存
      await _secureStorage.saveUserId(user.uid);

      // メールアドレス保存
      if (user.email != null) {
        await _secureStorage.saveUserEmail(user.email!);
      }

      // IDトークンを取得して保存
      await getAndSaveIdToken();

      if (kDebugMode) {
        debugPrint('✅ ユーザーデータ保存完了');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ ユーザーデータ保存失敗: $e');
      }
    }
  }

  /// 保存されたユーザーIDを取得
  Future<String?> getSavedUserId() async {
    return await _secureStorage.getUserId();
  }

  /// 保存されたメールアドレスを取得
  Future<String?> getSavedUserEmail() async {
    return await _secureStorage.getUserEmail();
  }

  // ========================================
  // セッション管理
  // ========================================

  /// アプリ起動時のセッション復元
  Future<bool> restoreSession() async {
    try {
      final user = _auth.currentUser;

      if (user != null) {
        // ユーザーがログインしている場合
        await restoreAuthToken();

        if (kDebugMode) {
          debugPrint('✅ セッション復元成功: ${user.uid}');
        }
        return true;
      } else {
        // ログインしていない場合
        if (kDebugMode) {
          debugPrint('⚠️ ログインセッションなし');
        }
        return false;
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ セッション復元失敗: $e');
      }
      return false;
    }
  }

  /// セッションが有効かチェック
  Future<bool> isSessionValid() async {
    try {
      final user = _auth.currentUser;
      if (user == null) return false;

      // トークンが取得できるか確認
      final token = await user.getIdToken();
      return token != null;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ セッション確認失敗: $e');
      }
      return false;
    }
  }
}
