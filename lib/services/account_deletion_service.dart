import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_service.dart';

class AccountDeletionException implements Exception {
  final String message;

  const AccountDeletionException(this.message);

  @override
  String toString() => message;
}

enum AccountDeletionStatus { completed, authPending }

class _PendingDeletionMarker {
  final String uid;
  final String email;
  final String state;
  final String? pendingKey;
  final int createdAtMs;
  final int updatedAtMs;

  const _PendingDeletionMarker({
    required this.uid,
    required this.email,
    required this.state,
    required this.pendingKey,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  Map<String, dynamic> toJson() {
    return {
      'uid': uid,
      'email': email,
      'state': state,
      'pendingKey': pendingKey,
      'createdAtMs': createdAtMs,
      'updatedAtMs': updatedAtMs,
    };
  }

  _PendingDeletionMarker copyWith({
    String? uid,
    String? email,
    String? state,
    String? pendingKey,
    int? createdAtMs,
    int? updatedAtMs,
  }) {
    return _PendingDeletionMarker(
      uid: uid ?? this.uid,
      email: email ?? this.email,
      state: state ?? this.state,
      pendingKey: pendingKey ?? this.pendingKey,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  static _PendingDeletionMarker? fromStoredValue(Object? raw) {
    if (raw is! String) {
      return null;
    }

    try {
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic>) {
        return null;
      }

      final uid = data['uid']?.toString() ?? '';
      final email = data['email']?.toString() ?? '';
      final state = data['state']?.toString() ?? '';
      final pendingKey = data['pendingKey']?.toString();
      final createdAtMs = (data['createdAtMs'] as num?)?.toInt();
      final updatedAtMs = (data['updatedAtMs'] as num?)?.toInt();

      if (uid.isEmpty ||
          email.isEmpty ||
          state.isEmpty ||
          createdAtMs == null ||
          updatedAtMs == null) {
        return null;
      }

      return _PendingDeletionMarker(
        uid: uid,
        email: email,
        state: state,
        pendingKey: pendingKey,
        createdAtMs: createdAtMs,
        updatedAtMs: updatedAtMs,
      );
    } catch (_) {
      return null;
    }
  }
}

class _RemoteAccountDeletionResult {
  final AccountDeletionStatus status;
  final String? pendingKey;

  const _RemoteAccountDeletionResult({
    required this.status,
    required this.pendingKey,
  });
}

class AccountDeletionService {
  static const String _pendingDeletionMarkerKey = 'account_deletion_pending';

  AccountDeletionService._internal();

  static final AccountDeletionService _instance =
      AccountDeletionService._internal();

  factory AccountDeletionService() => _instance;

  FirebaseApp get _app => Firebase.app('app');

  FirebaseAuth get _auth => FirebaseAuth.instanceFor(app: _app);

  FirebaseFunctions get _functions =>
      FirebaseFunctions.instanceFor(app: _app, region: 'us-central1');

  FirebaseFirestore get _firestore => FirebaseFirestore.instanceFor(app: _app);

  final AuthService _authService = AuthService();

  Future<AccountDeletionStatus> deleteCurrentAccount({
    required String password,
  }) async {
    final user = _auth.currentUser;
    if (user == null) {
      throw const AccountDeletionException('ログインしていません');
    }

    final email = user.email;
    if (email == null || email.isEmpty) {
      throw const AccountDeletionException('メールアドレスが取得できませんでした');
    }

    await _reauthenticate(user: user, email: email, password: password);
    final remoteResult = await _deleteAccountRemotely();
    await _finalizeLocalDeletionState(
      result: remoteResult,
      user: user,
      email: email,
    );
    return remoteResult.status;
  }

  Future<void> _reauthenticate({
    required User user,
    required String email,
    required String password,
  }) async {
    try {
      final credential = EmailAuthProvider.credential(
        email: email,
        password: password,
      );
      await user.reauthenticateWithCredential(credential);
    } on FirebaseAuthException catch (e) {
      if (kDebugMode) {
        debugPrint('❌ アカウント削除: 再認証失敗 ${e.code}');
      }

      switch (e.code) {
        case 'wrong-password':
        case 'invalid-credential':
          throw const AccountDeletionException('パスワードが正しくありません');
        default:
          throw const AccountDeletionException('認証に失敗しました');
      }
    }
  }

  Future<_RemoteAccountDeletionResult> _deleteAccountRemotely() async {
    try {
      final result = await _functions.httpsCallable('deleteMyAccountData').call();
      final remoteResult = _remoteResultFromData(result.data);

      if (kDebugMode) {
        debugPrint(
          'ℹ️ アカウント削除 callable status=${remoteResult?.status} pendingKey=${remoteResult?.pendingKey != null}',
        );
      }

      if (remoteResult != null) {
        return remoteResult;
      }
    } on FirebaseFunctionsException catch (e) {
      if (kDebugMode) {
        debugPrint('❌ アカウント削除: cleanup callable失敗 ${e.code} ${e.message}');
      }

      final fallbackResult = await _lookupDeletionJobForCurrentUser();
      if (fallbackResult != null) {
        return fallbackResult;
      }
    }

    throw const AccountDeletionException('アカウント削除に失敗しました');
  }

  Future<void> _clearLocalSession() async {
    await _auth.signOut();
    await _authService.clearLocalAccountData();
  }

  Future<void> signOutDeletedUser() async {
    await clearPendingDeletionMarker();
    await _clearLocalSession();
  }

  Future<void> _finalizeLocalDeletionState({
    required _RemoteAccountDeletionResult result,
    required User user,
    required String email,
  }) async {
    switch (result.status) {
      case AccountDeletionStatus.completed:
        await signOutDeletedUser();
        return;
      case AccountDeletionStatus.authPending:
        await _savePendingDeletionMarker(
          uid: user.uid,
          email: email,
          pendingKey: result.pendingKey,
        );
        return;
    }
  }

  Future<bool> resolvePendingDeletionMarkerOnColdStart({
    required bool isLoggedIn,
  }) async {
    final marker = await _loadPendingDeletionMarker();
    if (marker == null) {
      return false;
    }

    if (isLoggedIn) {
      final currentUid = _auth.currentUser?.uid;
      if (currentUid != null && currentUid != marker.uid) {
        await clearPendingDeletionMarker();
        await _clearLocalSession();
        return false;
      }

      final currentJob = await _lookupDeletionJobForCurrentUser();
      if (currentJob?.status == AccountDeletionStatus.completed) {
        await signOutDeletedUser();
        return false;
      }

      final shouldKeepPending = await _loggedInUserShouldRemainPending(marker);
      if (!shouldKeepPending) {
        await _clearLocalSession();
        return false;
      }

      await _writePendingDeletionMarker(
        marker.copyWith(
          pendingKey: currentJob?.pendingKey,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return true;
    }

    final shouldKeepPending = await _loggedOutMarkerShouldRemainPending(marker);
    if (shouldKeepPending) {
      await _writePendingDeletionMarker(
        marker.copyWith(updatedAtMs: DateTime.now().millisecondsSinceEpoch),
      );
      return true;
    }

    await _clearLocalSession();
    return false;
  }

  Future<bool> hasPendingDeletionMarker() async {
    return await _loadPendingDeletionMarker() != null;
  }

  Future<_PendingDeletionMarker?> _loadPendingDeletionMarker() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.get(_pendingDeletionMarkerKey);

    final marker = _PendingDeletionMarker.fromStoredValue(raw);
    if (marker != null) {
      return marker;
    }

    if (raw == true) {
      final migratedMarker = await _migrateLegacyPendingDeletionMarker();
      if (migratedMarker == null) {
        await clearPendingDeletionMarker();
        return null;
      }

      await _writePendingDeletionMarker(migratedMarker);
      return migratedMarker;
    }

    if (raw != null) {
      await clearPendingDeletionMarker();
    }
    return null;
  }

  Future<void> clearPendingDeletionMarker() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_pendingDeletionMarkerKey);
  }

  Future<void> _savePendingDeletionMarker({
    required String uid,
    required String email,
    required String? pendingKey,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await _writePendingDeletionMarker(
      _PendingDeletionMarker(
        uid: uid,
        email: email,
        state: 'auth_pending',
        pendingKey: pendingKey,
        createdAtMs: nowMs,
        updatedAtMs: nowMs,
      ),
    );
  }

  Future<void> _writePendingDeletionMarker(_PendingDeletionMarker marker) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _pendingDeletionMarkerKey,
      jsonEncode(marker.toJson()),
    );
  }

  Future<_PendingDeletionMarker?> _migrateLegacyPendingDeletionMarker() async {
    final currentUser = _auth.currentUser;
    final uid = currentUser?.uid ?? await _authService.getSavedUserId();
    final email = currentUser?.email ?? await _authService.getSavedUserEmail();

    if (uid == null || uid.isEmpty || email == null || email.isEmpty) {
      return null;
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    return _PendingDeletionMarker(
      uid: uid,
      email: email,
      state: 'auth_pending',
      pendingKey: null,
      createdAtMs: nowMs,
      updatedAtMs: nowMs,
    );
  }

  _RemoteAccountDeletionResult? _remoteResultFromData(Object? raw) {
    if (raw is! Map) {
      return null;
    }

    final status = raw['status']?.toString() ?? raw['state']?.toString();
    final pendingKey =
        raw['pendingKey']?.toString() ?? raw['clientPendingKey']?.toString();
    switch (status) {
      case 'cleanup_in_progress':
      case 'auth_pending':
        return _RemoteAccountDeletionResult(
          status: AccountDeletionStatus.authPending,
          pendingKey: pendingKey,
        );
      case 'completed':
        return _RemoteAccountDeletionResult(
          status: AccountDeletionStatus.completed,
          pendingKey: pendingKey,
        );
      default:
        return null;
    }
  }

  Future<_RemoteAccountDeletionResult?> _lookupDeletionJobForCurrentUser() async {
    final uid = _auth.currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      return null;
    }

    try {
      final doc = await _firestore.collection('accountDeletionJobs').doc(uid).get();
      if (!doc.exists) {
        return null;
      }

      final result = _remoteResultFromData(doc.data());
      if (kDebugMode) {
        debugPrint(
          '📋 current deletion job lookup: uid=$uid status=${result?.status} pendingKey=${result?.pendingKey != null}',
        );
      }
      return result;
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          '❌ current deletion job lookup failed: $e',
        );
      }
      return null;
    }
  }

  Future<bool> _loggedOutMarkerShouldRemainPending(
    _PendingDeletionMarker marker,
  ) async {
    final pendingKey = marker.pendingKey;
    if (pendingKey == null || pendingKey.isEmpty) {
      return false;
    }

    try {
      final result = await _functions
          .httpsCallable('getAccountDeletionRecoveryState')
          .call({'uid': marker.uid, 'pendingKey': pendingKey});
      final remoteResult = _remoteResultFromData(result.data);
      if (kDebugMode) {
        debugPrint(
          '📋 logged-out deletion recovery: uid=${marker.uid} status=${remoteResult?.status}',
        );
      }

      return remoteResult?.status == AccountDeletionStatus.authPending;
    } on FirebaseFunctionsException catch (e) {
      if (kDebugMode) {
        debugPrint(
          '❌ logged-out deletion recovery failed: ${e.code} ${e.message}',
        );
      }
      return true;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ logged-out deletion recovery error: $e');
      }
      return true;
    }
  }

  Future<bool> _loggedInUserShouldRemainPending(
    _PendingDeletionMarker marker,
  ) async {
    final currentUser = _auth.currentUser;
    if (currentUser == null || currentUser.uid != marker.uid) {
      return false;
    }

    try {
      await currentUser.reload();
      final reloadedUser = _auth.currentUser;
      if (reloadedUser == null || reloadedUser.uid != marker.uid) {
        return false;
      }

      await reloadedUser.getIdToken(true);
      return true;
    } on FirebaseAuthException catch (e) {
      if (kDebugMode) {
        debugPrint(
          '❌ logged-in pending revalidation failed: ${e.code} ${e.message}',
        );
      }
      return !_isCompletedDeletionAuthState(e.code);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ logged-in pending revalidation error: $e');
      }
      return true;
    }
  }

  bool _isCompletedDeletionAuthState(String code) {
    return code == 'user-not-found' ||
        code == 'user-token-expired' ||
        code == 'invalid-user-token';
  }
}
