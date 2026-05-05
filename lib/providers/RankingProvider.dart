// providers/ranking_provider.dart
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../models/RankingUserModel.dart';
import '../utils/date_utils.dart' as app_date_utils;
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import '../services/user_safety_service.dart';

enum RankingType { all, friend, month, week, daily, none }

class RankingProvider with ChangeNotifier {
  final FirebaseFirestore _firestore = FirebaseFirestore.instanceFor(
    app: Firebase.app('app'),
  );
  final FirebaseAuth _auth = FirebaseAuth.instanceFor(app: Firebase.app('app'));
  final UserSafetyService _userSafetyService = UserSafetyService();

  RankingProvider() {
    unawaited(loadBlockedUserIds(notify: false));
    _authSubscription = _auth.authStateChanges().listen((_) {
      unawaited(_handleAuthStateChanged());
    });
  }

  final Map<String, GlobalKey> _cardKeys = {};
  Rect? _selectedCardRect;

  // ★ 追加: publicなゲッター
  Rect? get selectedCardRect => _selectedCardRect;

  GlobalKey getCardKey(String uid) {
    if (!_cardKeys.containsKey(uid)) {
      _cardKeys[uid] = GlobalKey();
    }
    return _cardKeys[uid]!;
  }

  StreamSubscription<QuerySnapshot>? _rankingSubscription;
  StreamSubscription<User?>? _authSubscription;

  /// 現在のランキングを強制的に再読み込み（toggleせずに直接reload）
  Future<void> forceRefreshCurrentRanking() async {
    if (_currentView == RankingType.none) return;

    _isLoading = true;
    notifyListeners();

    try {
      await loadBlockedUserIds(notify: false);

      // 既存のStreamをキャンセル
      _rankingSubscription?.cancel();

      // 現在のビューに応じて再読み込み
      switch (_currentView) {
        case RankingType.all:
          await _loadAllRanking();
          break;
        case RankingType.friend:
          await _loadFriendRanking();
          break;
        case RankingType.month:
          await _loadMonthlyRanking();
          break;
        case RankingType.week:
          await _loadWeeklyRanking();
          break;
        case RankingType.daily:
          await _loadDailyRanking();
          break;
        default:
          break;
      }

      // Streamを再開
      startRankingStream();
    } catch (e) {
      debugPrint('ランキング再読み込みエラー: $e');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  // ★修正1：ページがアクティブになったときに呼ばれるメソッドを追加
  void onPageResumed() {
    if (_currentView != RankingType.none && _showRankingList) {
      debugPrint('🔄 ランキングページ再開: $_currentView');
      _restartStream();
    }
  }

  // ★修正2：Streamを再起動するメソッドを追加
  void _restartStream() {
    _rankingSubscription?.cancel();
    startRankingStream();
  }

  // ★追加：現在のランキングを再読み込み
  Future<void> refreshCurrentRanking() async {
    if (_currentView == RankingType.none || !_showRankingList) return;

    debugPrint('🔄 ランキング再読み込み: $_currentView');

    // ★ ローディング表示せずにバックグラウンドで更新
    try {
      await loadBlockedUserIds(notify: false);

      switch (_currentView) {
        case RankingType.all:
          await _loadAllRanking();
          break;
        case RankingType.friend:
          await _loadFriendRanking();
          break;
        case RankingType.month:
          await _loadMonthlyRanking();
          break;
        case RankingType.week:
          await _loadWeeklyRanking();
          break;
        case RankingType.daily:
          await _loadDailyRanking();
          break;
        default:
          break;
      }
      // ★Streamを再起動して、以降の変更も監視
      _restartStream();

      notifyListeners();
      debugPrint('✅ ランキング再読み込み完了');
    } catch (e) {
      debugPrint('❌ ランキング再読み込みエラー: $e');
    }
  }

  // ★追加：Streamでリアルタイム監視（推奨）
  void startRankingStream() {
    if (_currentView == RankingType.none) return;

    // 既存のStreamをキャンセル
    _rankingSubscription?.cancel();

    switch (_currentView) {
      case RankingType.all:
        _startAllRankingStream();
        break;
      case RankingType.friend:
        _startFriendRankingStream();
        break;
      case RankingType.month:
        _startMonthlyRankingStream();
        break;
      case RankingType.week:
        _startWeeklyRankingStream();
        break;
      case RankingType.daily:
        _startDailyRankingStream();
        break;
      default:
        break;
    }
  }

  void _startAllRankingStream() {
    _rankingSubscription = _firestore
        .collection('users')
        .where('totalCalories', isGreaterThan: 0)
        .orderBy('totalCalories', descending: true)
        .limit(5)
        .snapshots()
        .listen((snapshot) {
          _rankingUsers = _applyBlockFilter(
            snapshot.docs
                .map((doc) => RankingUser.fromFirestore(doc.id, doc.data()))
                .toList(),
          );
          notifyListeners();
        });
  }

  void _startFriendRankingStream() async {
    final uid = currentUserId;
    if (uid == null) return;

    final userDoc = await _firestore.collection('users').doc(uid).get();
    final friends = List<String>.from(userDoc.data()?['friends'] ?? []);

    if (friends.isEmpty) {
      _rankingUsers = [];
      notifyListeners();
      return;
    }

    final allUids = [uid, ...friends];

    _rankingSubscription = _firestore
        .collection('users')
        .where(FieldPath.documentId, whereIn: allUids)
        .snapshots()
        .listen((snapshot) {
          final users =
              snapshot.docs
                  .map((doc) => RankingUser.fromFirestore(doc.id, doc.data()))
                  .toList()
                ..sort((a, b) {
                  final c = b.totalCalories.compareTo(a.totalCalories);
                  if (c != 0) return c;
                  return a.uid.compareTo(b.uid);
                });

          // ★ 修正：totalCaloriesが0より大きいユーザーのみを抽出
          _rankingUsers = _applyBlockFilter(
            users
                .where((user) => user.totalCalories > 0) // ★ この行を追加
                .take(5)
                .toList(),
          );

          notifyListeners();
        });
  }

  void _startMonthlyRankingStream() {
    _rankingSubscription = _firestore
        .collection('users')
        .snapshots(includeMetadataChanges: false)
        .listen((snapshot) {
          // ★修正: 毎回最新の日付を計算
          final now = DateTime.now();
          final yearMonth =
              '${now.year}-${now.month.toString().padLeft(2, '0')}';

          final rankingData = <RankingUser>[];

          for (var doc in snapshot.docs) {
            final data = doc.data();
            final monthlyCalories =
                data['monthlyCalories'] as Map<String, dynamic>?;
            final calories = monthlyCalories?[yearMonth] ?? 0.0;

            if (calories > 0) {
              final user = RankingUser.fromFirestore(doc.id, data);
              rankingData.add(
                RankingUser(
                  uid: user.uid,
                  nickname: user.nickname,
                  iconURL: user.iconURL,
                  totalCalories: calories.toDouble(),
                  comment: user.comment,
                  trainingDays: user.trainingDays,
                  friends: user.friends,
                  friendRequests: user.friendRequests,
                  friendRequestsSent: user.friendRequestsSent,
                  friendId: user.friendId,
                  level: user.level,
                  questProgress: user.questProgress,
                  currentEnemy: user.currentEnemy,
                ),
              );
            }
          }

          _rankingUsers = _applyBlockFilter(
            (rankingData
                  ..sort((a, b) => b.totalCalories.compareTo(a.totalCalories)))
                .take(5)
                .toList(),
          );
          notifyListeners();
        });
  }

  void _startWeeklyRankingStream() {
    _rankingSubscription = _firestore
        .collection('users')
        .snapshots(includeMetadataChanges: false)
        .listen((snapshot) {
          // ★修正: 毎回最新の週開始日を計算
          final now = DateTime.now();
          final weekStartStr = app_date_utils.DateUtils.getWeekStartString(now);

          final rankingData = <RankingUser>[];

          for (var doc in snapshot.docs) {
            final data = doc.data();
            final weeklyCalories =
                data['weeklyCalories'] as Map<String, dynamic>?;
            final calories = weeklyCalories?[weekStartStr] ?? 0.0;

            if (calories > 0) {
              final user = RankingUser.fromFirestore(doc.id, data);
              rankingData.add(
                RankingUser(
                  uid: user.uid,
                  nickname: user.nickname,
                  iconURL: user.iconURL,
                  totalCalories: calories.toDouble(),
                  comment: user.comment,
                  trainingDays: user.trainingDays,
                  friends: user.friends,
                  friendRequests: user.friendRequests,
                  friendRequestsSent: user.friendRequestsSent,
                  friendId: user.friendId,
                  level: user.level,
                  questProgress: user.questProgress,
                  currentEnemy: user.currentEnemy,
                ),
              );
            }
          }

          _rankingUsers = _applyBlockFilter(
            (rankingData
                  ..sort((a, b) => b.totalCalories.compareTo(a.totalCalories)))
                .take(5)
                .toList(),
          );
          notifyListeners();
        });
  }

  void _startDailyRankingStream() {
    _rankingSubscription = _firestore
        .collection('users')
        .snapshots(includeMetadataChanges: false) // ★明示的にメタデータ変更を除外
        .listen((snapshot) {
          final today = DateTime.now().toIso8601String().split('T')[0];

          debugPrint('📊 今日のランキング更新: ${snapshot.docs.length}人のデータ');

          final rankingData = <RankingUser>[];

          for (var doc in snapshot.docs) {
            final data = doc.data();
            final dailyCalories =
                data['dailyCalories'] as Map<String, dynamic>?;
            final calories = dailyCalories?[today] ?? 0.0;

            if (calories > 0) {
              final user = RankingUser.fromFirestore(doc.id, data);
              rankingData.add(
                RankingUser(
                  uid: user.uid,
                  nickname: user.nickname,
                  iconURL: user.iconURL,
                  totalCalories: calories.toDouble(),
                  comment: user.comment,
                  trainingDays: user.trainingDays,
                  friends: user.friends,
                  friendRequests: user.friendRequests,
                  friendRequestsSent: user.friendRequestsSent,
                  friendId: user.friendId,
                  level: user.level,
                  questProgress: user.questProgress,
                  currentEnemy: user.currentEnemy,
                ),
              );

              // ★デバッグ用
              if (user.nickname == 'まさる') {
                debugPrint('📊 まさるさんの今日のカロリー: ${calories}kcal');
              }
            }
          }

          _rankingUsers = _applyBlockFilter(
            (rankingData
                  ..sort((a, b) => b.totalCalories.compareTo(a.totalCalories)))
                .take(5)
                .toList(),
          );
          notifyListeners();
        });
  }

  @override
  void dispose() {
    _rankingSubscription?.cancel();
    _authSubscription?.cancel();
    super.dispose();
  }

  void closeUserDetail() {
    _selectedUser = null;
    _selectedItemRect = null;
    notifyListeners();
  }

  bool showSettingsMenu = false;

  bool _showRankingList = false;
  bool get showRankingList => _showRankingList;

  void showRanking() {
    _showRankingList = true;
    notifyListeners();
  }

  void hideRanking() {
    _showRankingList = false;
    _selectedUser = null;
    _currentView = RankingType.none;
    _rankingUsers = [];
    _rankingSubscription?.cancel();
    notifyListeners();
  }

  void toggleSettingsMenu() {
    showSettingsMenu = !showSettingsMenu;
    notifyListeners();
  }

  void closeSettingsMenu() {
    if (!showSettingsMenu) return;
    showSettingsMenu = false;
    notifyListeners();
  }

  RankingType _currentView = RankingType.none;
  List<RankingUser> _rankingUsers = [];
  Set<String> _blockedUserIds = {};
  RankingUser? _selectedUser;
  Rect? _selectedItemRect; // ★ 追加：タップされたカードの位置とサイズ
  bool _isLoading = false;
  String? _errorMessage;

  RankingType get currentView => _currentView;
  List<RankingUser> get rankingUsers => _rankingUsers;
  RankingUser? get selectedUser => _selectedUser;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  Rect? get selectedItemRect => _selectedItemRect;

  String? get currentUserId => _auth.currentUser?.uid;

  // ランキング表示の切り替え（統合版）
  Future<void> toggleRanking(RankingType type) async {
    if (_currentView == type) {
      hideRanking();
      _rankingSubscription?.cancel(); // ★追加
      return;
    }

    _currentView = type;
    _showRankingList = true;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      await loadBlockedUserIds(notify: false);

      // ★初回ロードは従来通り
      switch (type) {
        case RankingType.all:
          await _loadAllRanking();
          break;
        case RankingType.friend:
          await _loadFriendRanking();
          break;
        case RankingType.month:
          await _loadMonthlyRanking();
          break;
        case RankingType.week:
          await _loadWeeklyRanking();
          break;
        case RankingType.daily:
          await _loadDailyRanking();
          break;
        case RankingType.none:
          _rankingUsers = [];
          _showRankingList = false; // ★追加
          break;
      }
      // ★ロード完了後、Streamを開始
      startRankingStream();
    } catch (e) {
      _errorMessage = 'ランキングの取得に失敗しました: $e';
      debugPrint(_errorMessage);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  // 総累計ランキング
  Future<void> _loadAllRanking() async {
    final snapshot = await _firestore
        .collection('users')
        .where('totalCalories', isGreaterThan: 0)
        .orderBy('totalCalories', descending: true)
        .limit(5)
        .get();

    _rankingUsers = _applyBlockFilter(
      snapshot.docs
          .map((doc) => RankingUser.fromFirestore(doc.id, doc.data()))
          .toList(),
    );
  }

  // フレンドランキング
  Future<void> _loadFriendRanking() async {
    final uid = currentUserId;
    if (uid == null) {
      _rankingUsers = [];
      return;
    }

    final userDoc = await _firestore.collection('users').doc(uid).get();
    final friends = List<String>.from(userDoc.data()?['friends'] ?? []);

    if (friends.isEmpty) {
      _rankingUsers = [];
      return;
    }

    final allUids = [uid, ...friends];

    final userPromises = allUids.map((targetUid) async {
      final doc = await _firestore.collection('users').doc(targetUid).get();
      if (!doc.exists) return null;
      return RankingUser.fromFirestore(doc.id, doc.data()!);
    });

    final users = await Future.wait(userPromises);

    final sorted = users.whereType<RankingUser>().toList()
      ..sort((a, b) {
        final c = b.totalCalories.compareTo(a.totalCalories);
        if (c != 0) return c;
        return a.uid.compareTo(b.uid);
      });

    // ★ 修正：totalCaloriesが0より大きいユーザーのみを抽出
    _rankingUsers = _applyBlockFilter(
      sorted
          .where((user) => user.totalCalories > 0) // ★ この行を追加
          .take(5)
          .toList(),
    );
  }

  // 月間ランキング
  Future<void> _loadMonthlyRanking() async {
    final now = DateTime.now();
    final yearMonth = '${now.year}-${now.month.toString().padLeft(2, '0')}';

    // ★修正：サーバーから直接取得（キャッシュをバイパス）
    final snapshot = await _firestore
        .collection('users')
        .get(const GetOptions(source: Source.server)); // ★これを追加

    final rankingData = <RankingUser>[];
    for (var doc in snapshot.docs) {
      final data = doc.data();
      final monthlyCalories = data['monthlyCalories'] as Map<String, dynamic>?;
      final calories = monthlyCalories?[yearMonth] ?? 0.0;

      if (calories > 0) {
        final user = RankingUser.fromFirestore(doc.id, data);
        rankingData.add(
          RankingUser(
            uid: user.uid,
            nickname: user.nickname,
            iconURL: user.iconURL,
            totalCalories: calories.toDouble(),
            comment: user.comment,
            trainingDays: user.trainingDays,
            friends: user.friends,
            friendRequests: user.friendRequests,
            friendRequestsSent: user.friendRequestsSent,
            friendId: user.friendId,
            level: user.level,
            questProgress: user.questProgress,
            currentEnemy: user.currentEnemy,
          ),
        );
      }
    }

    _rankingUsers = _applyBlockFilter(
      rankingData..sort((a, b) => b.totalCalories.compareTo(a.totalCalories)),
    );
  }

  // 週間ランキング
  Future<void> _loadWeeklyRanking() async {
    final now = DateTime.now();
    final weekStartStr = app_date_utils.DateUtils.getWeekStartString(now);

    // ★修正：サーバーから直接取得
    final snapshot = await _firestore
        .collection('users')
        .get(const GetOptions(source: Source.server)); // ★これを追加

    final rankingData = <RankingUser>[];
    for (var doc in snapshot.docs) {
      final data = doc.data();
      final weeklyCalories = data['weeklyCalories'] as Map<String, dynamic>?;
      final calories = weeklyCalories?[weekStartStr] ?? 0.0;

      if (calories > 0) {
        final user = RankingUser.fromFirestore(doc.id, data);
        rankingData.add(
          RankingUser(
            uid: user.uid,
            nickname: user.nickname,
            iconURL: user.iconURL,
            totalCalories: calories.toDouble(),
            comment: user.comment,
            trainingDays: user.trainingDays,
            friends: user.friends,
            friendRequests: user.friendRequests,
            friendRequestsSent: user.friendRequestsSent,
            friendId: user.friendId,
            level: user.level,
            questProgress: user.questProgress,
            currentEnemy: user.currentEnemy,
          ),
        );
      }
    }

    _rankingUsers = _applyBlockFilter(
      rankingData..sort((a, b) => b.totalCalories.compareTo(a.totalCalories)),
    );
  }

  // 今日のランキング
  Future<void> _loadDailyRanking() async {
    final today = DateTime.now().toIso8601String().split('T')[0];

    // ★修正：サーバーから直接取得
    final snapshot = await _firestore
        .collection('users')
        .get(const GetOptions(source: Source.server)); // ★これを追加

    final rankingData = <RankingUser>[];
    for (var doc in snapshot.docs) {
      final data = doc.data();
      final dailyCalories = data['dailyCalories'] as Map<String, dynamic>?;
      final calories = dailyCalories?[today] ?? 0.0;

      if (calories > 0) {
        final user = RankingUser.fromFirestore(doc.id, data);
        rankingData.add(
          RankingUser(
            uid: user.uid,
            nickname: user.nickname,
            iconURL: user.iconURL,
            totalCalories: calories.toDouble(),
            comment: user.comment,
            trainingDays: user.trainingDays,
            friends: user.friends,
            friendRequests: user.friendRequests,
            friendRequestsSent: user.friendRequestsSent,
            friendId: user.friendId,
            level: user.level,
            questProgress: user.questProgress,
            currentEnemy: user.currentEnemy,
          ),
        );
      }
    }

    _rankingUsers = _applyBlockFilter(
      rankingData..sort((a, b) => b.totalCalories.compareTo(a.totalCalories)),
    );
  }

  Future<void> _handleAuthStateChanged() async {
    await loadBlockedUserIds(notify: false);

    if (_currentView != RankingType.none && _showRankingList) {
      await refreshCurrentRanking();
      return;
    }

    notifyListeners();
  }

  Future<void> loadBlockedUserIds({bool notify = true}) async {
    final uid = currentUserId;
    if (uid == null) {
      final hadBlockedUsers = _blockedUserIds.isNotEmpty;
      _blockedUserIds = {};
      if (notify && hadBlockedUsers) {
        notifyListeners();
      }
      return;
    }

    try {
      _blockedUserIds = await _userSafetyService.loadBlockedUserIds();
      _rankingUsers = _applyBlockFilter(_rankingUsers);
      if (notify) {
        notifyListeners();
      }
    } catch (e) {
      debugPrint('❌ block一覧の取得に失敗しました: $e');
    }
  }

  List<RankingUser> _applyBlockFilter(List<RankingUser> users) {
    if (_blockedUserIds.isEmpty) {
      return users;
    }

    return users.where((user) => !_blockedUserIds.contains(user.uid)).toList();
  }

  // ユーザー詳細の表示/非表示
  void selectUser(RankingUser user, GlobalKey itemKey) {
    // ★ カードの位置を取得
    final RenderBox? renderBox =
        itemKey.currentContext?.findRenderObject() as RenderBox?;

    if (renderBox != null) {
      final position = renderBox.localToGlobal(Offset.zero);
      final size = renderBox.size;
      _selectedItemRect = Rect.fromLTWH(
        position.dx,
        position.dy,
        size.width,
        size.height,
      );
    }

    _selectedUser = user;
    notifyListeners();
  }

  // フレンド申請送信
  Future<void> sendFriendRequest(String targetUid) async {
    if (currentUserId == null) {
      debugPrint('❌ currentUserId が null です');
      throw Exception('ログインしていません');
    }

    debugPrint('🔵 RankingProvider.sendFriendRequest 開始: targetUid=$targetUid');

    try {
      final functions = FirebaseFunctions.instanceFor(
        app: Firebase.app('app'),
        region: 'us-central1',
      );

      debugPrint('🔵 Firebase Functions呼び出し開始');

      final result = await functions.httpsCallable('sendFriendRequest').call({
        'toUid': targetUid,
      });

      debugPrint('✅ Functions 呼び出し成功: ${result.data}');

      await refreshCurrentRanking();
    } on FirebaseFunctionsException catch (e) {
      debugPrint(
        '❌ FirebaseFunctionsException: code=${e.code}, message=${e.message}',
      );
      rethrow; // ★ エラーを再スローして、呼び出し側でキャッチさせる
    } catch (e, stackTrace) {
      debugPrint('❌ 予期しないエラー: $e');
      debugPrint('StackTrace: $stackTrace');
      rethrow;
    }
  }
}
