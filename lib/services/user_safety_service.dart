import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

class UserSafetyException implements Exception {
  final String message;

  const UserSafetyException(this.message);

  @override
  String toString() => message;
}

class UserSafetyService {
  UserSafetyService._internal();

  static final UserSafetyService _instance = UserSafetyService._internal();

  factory UserSafetyService() => _instance;

  FirebaseApp get _app => Firebase.app('app');

  FirebaseAuth get _auth => FirebaseAuth.instanceFor(app: _app);

  FirebaseFunctions get _functions =>
      FirebaseFunctions.instanceFor(app: _app, region: 'us-central1');

  FirebaseFirestore get _firestore => FirebaseFirestore.instanceFor(app: _app);

  String _requireUid() {
    final uid = _auth.currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      throw const UserSafetyException('ログインしていません');
    }
    return uid;
  }

  Future<String?> submitUserReport({
    required String targetUid,
    required String reason,
    String details = '',
  }) async {
    _requireUid();

    try {
      final result = await _functions.httpsCallable('submitUserReport').call({
        'targetUid': targetUid,
        'reason': reason,
        'details': details,
      });

      final data = result.data;
      if (data is Map) {
        return data['reportId']?.toString();
      }

      return null;
    } on FirebaseFunctionsException catch (e) {
      if (kDebugMode) {
        debugPrint('❌ submitUserReport failed: ${e.code} ${e.message}');
      }
      throw UserSafetyException(e.message ?? '通報に失敗しました');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ submitUserReport unexpected error: $e');
      }
      throw const UserSafetyException('通報に失敗しました');
    }
  }

  Future<void> blockUser({required String targetUid}) async {
    _requireUid();

    try {
      await _functions.httpsCallable('blockUser').call({
        'targetUid': targetUid,
      });
    } on FirebaseFunctionsException catch (e) {
      if (kDebugMode) {
        debugPrint('❌ blockUser failed: ${e.code} ${e.message}');
      }
      throw UserSafetyException(e.message ?? 'ブロックに失敗しました');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ blockUser unexpected error: $e');
      }
      throw const UserSafetyException('ブロックに失敗しました');
    }
  }

  Future<Set<String>> loadBlockedUserIds() async {
    final uid = _requireUid();

    try {
      final snapshot = await _firestore
          .collection('userBlocks')
          .where('blockerUid', isEqualTo: uid)
          .where('active', isEqualTo: true)
          .get();

      return snapshot.docs
          .map((doc) => doc.data()['blockedUid'])
          .whereType<String>()
          .where((blockedUid) => blockedUid.isNotEmpty)
          .toSet();
    } on FirebaseException catch (e) {
      if (kDebugMode) {
        debugPrint('❌ loadBlockedUserIds failed: ${e.code} ${e.message}');
      }
      throw UserSafetyException(e.message ?? 'ブロック一覧の取得に失敗しました');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ loadBlockedUserIds unexpected error: $e');
      }
      throw const UserSafetyException('ブロック一覧の取得に失敗しました');
    }
  }
}
