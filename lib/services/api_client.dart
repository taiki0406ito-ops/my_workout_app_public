import 'dart:io';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import '../config/app_config.dart';

class ApiClient {
  static final ApiClient _instance = ApiClient._internal();
  factory ApiClient() => _instance;
  ApiClient._internal();

  late Dio _dio;

  // 証明書ピンニングの有効/無効（デバッグモードでは自動的に無効化）
  static bool get _enableCertificatePinning {
    if (kDebugMode) {
      return false; // 開発中は無効（デバッグビルド）
    }
    // リリースモードでは環境設定に従う
    return AppConfig.certificatePinningConfig.enabled;
  }

  // 許可するドメインのリスト（環境設定から取得）
  static List<String> get _allowedHosts {
    return AppConfig.certificatePinningConfig.allowedHosts;
  }

  // 各ドメインの証明書ハッシュ（環境設定から取得）
  static Map<String, List<String>> get _certificateHashesByHost {
    return AppConfig.certificatePinningConfig.certificateHashes;
  }

  void initialize() {
    // 環境情報を表示（デバッグモードのみ）
    if (kDebugMode) {
      AppConfig.printEnvironmentInfo();
    }

    // API設定を環境に応じて取得
    final apiConfig = AppConfig.apiConfig;

    _dio = Dio(
      BaseOptions(
        connectTimeout: apiConfig.connectTimeout,
        receiveTimeout: apiConfig.receiveTimeout,
        sendTimeout: apiConfig.sendTimeout,
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
      ),
    );

    // 証明書ピンニングの設定
    if (_enableCertificatePinning) {
      _setupCertificatePinning();
      if (kDebugMode) {
        debugPrint('🔒 SSL証明書ピンニングが有効化されました');
      }
    } else {
      if (kDebugMode) {
        if (kDebugMode)
          debugPrint('⚠️ ${AppConfig.environmentName}: SSL証明書ピンニングは無効化されています');
      }
    }

    // デバッグモードまたはログ有効時にログ出力
    if (kDebugMode || apiConfig.enableLogging) {
      _dio.interceptors.add(
        LogInterceptor(
          request: true,
          requestHeader: true,
          requestBody: true,
          responseHeader: true,
          responseBody: true,
          error: true,
        ),
      );
    }
  }

  void _setupCertificatePinning() {
    (_dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
      final client = HttpClient();

      client.badCertificateCallback =
          (X509Certificate cert, String host, int port) {
            if (kDebugMode) {
              debugPrint('========== 証明書検証 ==========');
              if (kDebugMode) debugPrint('環境: ${AppConfig.environmentName}');
              if (kDebugMode) debugPrint('Host: $host');
              if (kDebugMode) debugPrint('Port: $port');
            }

            // ホスト名の検証
            if (!_allowedHosts.contains(host)) {
              if (kDebugMode) debugPrint('❌ 許可されていないホスト: $host');
              return false;
            }

            // このホストの許可された証明書ハッシュを取得
            final allowedHashes = _certificateHashesByHost[host];

            if (allowedHashes == null || allowedHashes.isEmpty) {
              if (kDebugMode) {
                debugPrint('⚠️ $host の証明書ハッシュが設定されていません');
                final actualHash = _calculatePublicKeyHash(cert);
                if (kDebugMode) debugPrint('実際のハッシュ: $actualHash');
                if (kDebugMode)
                  debugPrint(
                    'このハッシュを AppConfig の ${AppConfig.environment} 環境に追加してください',
                  );
              }
              return false;
            }

            // 公開鍵のハッシュを計算
            final publicKeyHash = _calculatePublicKeyHash(cert);

            if (kDebugMode) {
              debugPrint('計算されたハッシュ: $publicKeyHash');
              if (kDebugMode) debugPrint('許可リスト: $allowedHashes');
            }

            // ハッシュが許可リストに含まれているか確認
            final isValid = allowedHashes.contains(publicKeyHash);

            if (kDebugMode) {
              debugPrint(isValid ? '✅ 証明書検証成功' : '❌ 証明書検証失敗');
              if (kDebugMode) debugPrint('==============================');
            }

            return isValid;
          };

      return client;
    };
  }

  String _calculatePublicKeyHash(X509Certificate cert) {
    final publicKeyBytes = cert.der;
    final hash = sha256.convert(publicKeyBytes);
    return base64.encode(hash.bytes);
  }

  // API呼び出しメソッド
  Future<Response> get(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.get(
        path,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Response> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.post(
        path,
        data: data,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Response> put(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.put(
        path,
        data: data,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Response> delete(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.delete(
        path,
        data: data,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Exception _handleError(DioException error) {
    if (kDebugMode) {
      debugPrint('========== APIエラー ==========');
      if (kDebugMode) debugPrint('Type: ${error.type}');
      if (kDebugMode) debugPrint('Message: ${error.message}');
      if (kDebugMode) debugPrint('Response: ${error.response?.data}');
      if (kDebugMode) debugPrint('==============================');
    }

    switch (error.type) {
      case DioExceptionType.connectionTimeout:
        return ApiException('接続がタイムアウトしました');

      case DioExceptionType.sendTimeout:
        return ApiException('送信がタイムアウトしました');

      case DioExceptionType.receiveTimeout:
        return ApiException('受信がタイムアウトしました');

      case DioExceptionType.badCertificate:
        return ApiException(
          'SSL証明書の検証に失敗しました。\n'
          'ネットワーク接続が安全でない可能性があります。',
        );

      case DioExceptionType.badResponse:
        final statusCode = error.response?.statusCode;
        switch (statusCode) {
          case 400:
            return ApiException('リクエストが不正です');
          case 401:
            return ApiException('認証が必要です');
          case 403:
            return ApiException('アクセスが拒否されました');
          case 404:
            return ApiException('リソースが見つかりません');
          case 500:
            return ApiException('サーバーエラーが発生しました');
          default:
            return ApiException('通信エラーが発生しました (${statusCode ?? 'Unknown'})');
        }

      case DioExceptionType.cancel:
        return ApiException('リクエストがキャンセルされました');

      case DioExceptionType.connectionError:
        return ApiException('インターネット接続を確認してください');

      default:
        return ApiException('予期しないエラーが発生しました');
    }
  }

  // 認証トークンの設定
  void setAuthToken(String token) {
    _dio.options.headers['Authorization'] = 'Bearer $token';
    if (kDebugMode) {
      debugPrint('🔑 認証トークンが設定されました');
    }
  }

  // 認証トークンの削除
  void clearAuthToken() {
    _dio.options.headers.remove('Authorization');
    if (kDebugMode) {
      debugPrint('🔓 認証トークンが削除されました');
    }
  }
}

// カスタム例外クラス
class ApiException implements Exception {
  final String message;
  ApiException(this.message);

  @override
  String toString() => message;
}
