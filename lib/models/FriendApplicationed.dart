import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../main.dart';
import '../../models/userDetail.dart';
import '../widgets/speech_bubble.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import '../../services/analytics_service.dart';
import '../services/user_safety_service.dart';
import '../widgets/user_safety_actions.dart';

// 1. データモデル
class FriendApplicationUser {
  final String uid;
  final String nickname;
  final String friendId;
  final String iconURL;
  final String comment;
  final int trainingDays;
  final String questProgress;
  final String currentEnemy;
  final int level;
  final double totalCalories;
  final List<String> friends;

  FriendApplicationUser({
    required this.uid,
    required this.nickname,
    required this.friendId,
    required this.iconURL,
    required this.comment,
    required this.trainingDays,
    required this.questProgress,
    required this.currentEnemy,
    required this.level,
    required this.totalCalories,
    required this.friends,
  });

  factory FriendApplicationUser.fromFirestore(
    String uid,
    Map<String, dynamic> data,
  ) {
    return FriendApplicationUser(
      uid: uid,
      nickname: data['nickname'] ?? '名無し',
      friendId: data['friendId'] ?? '',
      iconURL: data['iconURL'] ?? 'assets/images/icon1.png',
      comment: data['comment'] ?? '',
      trainingDays: data['trainingDays'] ?? 0,
      questProgress: data['questProgress'] ?? 'わがままボディーモード',
      currentEnemy: data['currentEnemy'] ?? '大虎',
      level: data['level'] ?? 1,
      totalCalories: (data['totalCalories'] ?? 0).toDouble(),
      friends: List<String>.from(data['friends'] ?? []),
    );
  }

  String get badgeImage {
    if (trainingDays >= 500) return 'assets/images/redDiamondBadge.png';
    if (trainingDays >= 400) return 'assets/images/blueDiamondBadge.png';
    if (trainingDays >= 300) return 'assets/images/diamondBadge.png';
    if (trainingDays >= 200) return 'assets/images/emeraldBadge.png';
    if (trainingDays >= 100) return 'assets/images/rainbowBadge.png';
    if (trainingDays >= 50) return 'assets/images/goldBadge.png';
    if (trainingDays >= 10) return 'assets/images/silverBadge.png';
    if (trainingDays >= 1) return 'assets/images/bronzeBadge.png';
    return '';
  }

  String get glowClass {
    if (trainingDays >= 800) return 'gold';
    if (trainingDays >= 700) return 'silver';
    if (trainingDays >= 600) return 'bronze';
    return '';
  }
}

class FriendApplicationedPage extends StatefulWidget {
  const FriendApplicationedPage({super.key});

  @override
  State<FriendApplicationedPage> createState() =>
      _FriendApplicationedPageState();
}

class _FriendApplicationedPageState extends State<FriendApplicationedPage> {
  final UserSafetyService _userSafetyService = UserSafetyService();
  Widget _buildApprovalButtons(VoidCallback onApprove, VoidCallback onDeny) {
    final w = MediaQuery.of(context).size.width;

    // ★ サイズを大きく調整
    final height = w * 0.10; // 0.0462 → 0.08 (約1.7倍)
    final totalWidth = w * 0.30; // 0.20 → 0.30 (1.5倍)
    final spacing = w * 0.02; // 0.015 → 0.02 (少し広く)
    final buttonSize = (totalWidth - spacing) / 2;
    final finalButtonSize = buttonSize > height ? height : buttonSize;
    final borderW = w * 0.00513;

    return SizedBox(
      width: totalWidth,
      height: height,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // 承認ボタン
          SizedBox(
            width: finalButtonSize,
            height: finalButtonSize,
            child: ElevatedButton(
              onPressed: onApprove,
              style: ElevatedButton.styleFrom(
                padding: EdgeInsets.zero,
                shape: CircleBorder(
                  side: BorderSide(color: Colors.black, width: borderW),
                ),
                backgroundColor: Colors.blue,
                foregroundColor: Colors.white,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '承認',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: w * 0.035, // 0.02 → 0.035 (フォントも大きく)
                    fontWeight: FontWeight.w600,
                    height: 1.2,
                  ),
                ),
              ),
            ),
          ),

          SizedBox(width: spacing),

          // 拒否ボタン
          SizedBox(
            width: finalButtonSize,
            height: finalButtonSize,
            child: ElevatedButton(
              onPressed: onDeny,
              style: ElevatedButton.styleFrom(
                padding: EdgeInsets.zero,
                shape: CircleBorder(
                  side: BorderSide(color: Colors.black, width: borderW),
                ),
                backgroundColor: const Color(0xFFFFDDDD),
                foregroundColor: Colors.red,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '拒否',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: w * 0.035, // 0.02 → 0.035 (フォントも大きく)
                    fontWeight: FontWeight.w600,
                    height: 1.2,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  List<FriendApplicationUser> _allRequests = [];
  List<FriendApplicationUser> _filteredRequests = [];
  Set<String> _blockedUserIds = {};

  // ★ 修正：選択状態の管理
  FriendApplicationUser? _selectedUser;
  Rect? _selectedItemRect;

  final Set<String> _processedUids = {};
  String _myNickname = '';

  double _clamp(double value, double min, double max) {
    return value.clamp(min, max);
  }

  OutlineInputBorder _profileLikeBorder(Color color, {double width = 2.5}) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(25),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadMyNickname();
    _loadBlockedUserIds();
    _searchController.addListener(() {
      setState(() {});
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadMyNickname() async {
    final doc = await FirebaseFirestore.instanceFor(app: Firebase.app('app'))
        .collection('users')
        .doc(
          FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser!.uid,
        )
        .get();
    setState(() {
      _myNickname = doc.data()?['nickname'] ?? '名無し';
    });
  }

  Future<List<FriendApplicationUser>> _loadFriendApplications(
    List<String> requestUids,
  ) async {
    final List<FriendApplicationUser> applications = [];

    for (final uid in requestUids) {
      if (_blockedUserIds.contains(uid)) {
        continue;
      }

      try {
        final doc = await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(uid).get();

        if (!doc.exists) continue;

        final data = doc.data()!;
        applications.add(FriendApplicationUser.fromFirestore(uid, data));
      } catch (e) {
        debugPrint('ユーザー読み込みエラー: $e');
      }
    }

    return applications;
  }

  Future<void> _loadBlockedUserIds() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) {
      if (!mounted) return;
      setState(() {
        _blockedUserIds = {};
      });
      return;
    }

    try {
      final blockedUserIds = await _userSafetyService.loadBlockedUserIds();
      final visibleRequests = _allRequests
          .where((request) => !blockedUserIds.contains(request.uid))
          .toList();
      final shouldCloseDetail =
          _selectedUser != null && blockedUserIds.contains(_selectedUser!.uid);

      if (!mounted) return;

      setState(() {
        _blockedUserIds = blockedUserIds;
        _allRequests = visibleRequests;
        _filteredRequests = _searchQuery.isEmpty
            ? visibleRequests
            : visibleRequests.where((req) {
                final nickname = req.nickname.toLowerCase();
                final friendId = req.friendId.toLowerCase();
                final searchLower = _searchQuery.toLowerCase();
                return nickname.contains(searchLower) ||
                    friendId.contains(searchLower);
              }).toList();
        if (shouldCloseDetail) {
          _selectedUser = null;
          _selectedItemRect = null;
        }
      });
    } catch (e) {
      debugPrint('❌ block一覧の取得に失敗しました: $e');
    }
  }

  void _handleBlockedUser(String blockedUid) {
    if (!mounted) return;

    setState(() {
      _blockedUserIds = {..._blockedUserIds, blockedUid};
      _allRequests.removeWhere((request) => request.uid == blockedUid);
      _filteredRequests.removeWhere((request) => request.uid == blockedUid);
      if (_selectedUser?.uid == blockedUid) {
        _selectedUser = null;
        _selectedItemRect = null;
      }
    });
  }

  void _performSearch(String query) {
    setState(() {
      _searchQuery = query;
      if (query.isEmpty) {
        _filteredRequests = _allRequests;
      } else {
        _filteredRequests = _allRequests.where((req) {
          final nickname = req.nickname.toLowerCase();
          final friendId = req.friendId.toLowerCase();
          final searchLower = query.toLowerCase();
          return nickname.contains(searchLower) ||
              friendId.contains(searchLower);
        }).toList();
      }
    });
  }

  // ★ 追加：ユーザー選択
  void _selectUser(FriendApplicationUser user, GlobalKey itemKey) {
    final RenderBox? renderBox =
        itemKey.currentContext?.findRenderObject() as RenderBox?;

    if (renderBox != null) {
      final position = renderBox.localToGlobal(Offset.zero);
      final size = renderBox.size;

      setState(() {
        _selectedUser = user;
        _selectedItemRect = Rect.fromLTWH(
          position.dx,
          position.dy,
          size.width,
          size.height,
        );
      });
    }
  }

  // ★ 追加：詳細を閉じる
  void _closeUserDetail() {
    setState(() {
      _selectedUser = null;
      _selectedItemRect = null;
    });
  }

  Future<void> _markFriendRequestNotifInactive({
    required String fromUid,
    required String toUid,
  }) async {
    try {
      final q = await FirebaseFirestore.instanceFor(app: Firebase.app('app'))
          .collection('notifications')
          .where('type', isEqualTo: 'friend_request')
          .where('fromUid', isEqualTo: fromUid)
          .where('toUid', isEqualTo: toUid)
          .where('active', isEqualTo: true)
          .get();

      final batch = FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).batch();
      for (final d in q.docs) {
        batch.update(d.reference, {
          'active': false,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
    } catch (e) {
      debugPrint('friend_request通知の既読化失敗: $e');
    }
  }

  Future<void> _handleApprove(String friendUid, String friendNickname) async {
    try {
      final fn = FirebaseFunctions.instanceFor(
        app: Firebase.app('app'),
        region: 'us-central1',
      ).httpsCallable('acceptFriendRequest');

      await fn.call({'fromUid': friendUid});

      _processedUids.add(friendUid);

      if (!mounted) return;

      await AnalyticsService().logFriendRequestSent(); // 実態は「承認」だがフレンド関係成立を記録
      // または専用イベントとして：
      await AnalyticsService().logEvent('friend_request_approved');
      if (!mounted) return;

      showTopPopup(context, '$friendNicknameさんとフレンドになりました');

      setState(() {
        _selectedUser = null;
        _selectedItemRect = null;
      });

      await _checkForIconUnlock();

      _checkAndNavigateIfEmpty();
    } on FirebaseFunctionsException catch (e) {
      debugPrint('承認エラー(Function): ${e.code} - ${e.message}');

      if (!mounted) return;

      // ★★★ エラーメッセージの分岐 ★★★
      if (e.message?.contains('フレンド数が上限に達しています') == true) {
        showTopPopup(context, '承認できませんでした');
      } else {
        showTopPopup(context, '承認に失敗しました');
      }
    } catch (e, st) {
      debugPrint('承認エラー(予期しない): $e\n$st');
      if (!mounted) return;
      showTopPopup(context, '承認に失敗しました');
    }
  }

  // ★★★ 新規追加：アイコン解放チェックメソッド ★★★
  Future<void> _checkForIconUnlock() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null || !mounted) return;

    try {
      // 最新のフレンド数を取得
      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).get();

      final friendUids = List<String>.from(doc.data()?['friends'] ?? []);

      // 実際に存在するフレンド数をカウント
      int actualFriendCount = 0;
      for (final friendUid in friendUids) {
        try {
          final friendDoc = await FirebaseFirestore.instanceFor(
            app: Firebase.app('app'),
          ).collection('users').doc(friendUid).get();
          if (friendDoc.exists) {
            actualFriendCount++;
          }
        } catch (e) {
          debugPrint('フレンド確認エラー: $e');
        }
      }

      debugPrint('📊 現在のフレンド数: $actualFriendCount');

      // アイコン解放チェック（icon3, icon6, icon7, icon8）
      String? iconToUnlock;
      if (actualFriendCount == 1) {
        iconToUnlock = 'icon3';
      } else if (actualFriendCount == 20) {
        iconToUnlock = 'icon6';
      } else if (actualFriendCount == 40) {
        iconToUnlock = 'icon7';
      } else if (actualFriendCount == 60) {
        iconToUnlock = 'icon8';
      }

      if (iconToUnlock != null && mounted) {
        debugPrint('🎉 アイコン解放条件達成: $iconToUnlock');

        // ★ 追加（既存の pendingIconUnlock 設定の前に記録）
        await AnalyticsService().logIconUnlocked(iconName: iconToUnlock);

        final prefs = await SharedPreferences.getInstance();

        // 既に表示済みかチェック
        final alreadyShown =
            prefs.getBool('iconUnlockShown:${user.uid}:$iconToUnlock') ?? false;

        if (!alreadyShown) {
          // pendingフラグを設定
          await prefs.setString('pendingIconUnlock', iconToUnlock);
          await prefs.setString('pendingIconUnlock_${user.uid}', iconToUnlock);
          await prefs.setInt(
            'iconUnlockTimestamp_${user.uid}',
            DateTime.now().millisecondsSinceEpoch,
          );
          if (!mounted) return;

          debugPrint('✅ pending設定完了: $iconToUnlock');

          // ProfileSettingsPageに遷移
          await Navigator.of(context).push(
            NoAnimPageRoute(
              page: ProfileSettingsPage(pendingIconUnlock: iconToUnlock),
            ),
          );

          // pendingをクリア
          await prefs.remove('pendingIconUnlock');
          await prefs.remove('pendingIconUnlock_${user.uid}');
        }
      }
    } catch (e) {
      debugPrint('❌ アイコン解放チェックエラー: $e');
    }
  }

  Future<void> _handleDeny(String friendUid) async {
    // ★ showDialogの代わりにアニメーション付きオーバーレイを使用
    final confirmed = await Navigator.of(context).push<bool>(
      PageRouteBuilder(
        opaque: false, // 透過背景
        barrierColor: Colors.transparent,
        pageBuilder: (context, animation, secondaryAnimation) {
          return const _AnimatedConfirmationOverlay(
            title: '確認',
            message: '本当に拒否してもいいですか？',
          );
        },
        transitionDuration: Duration.zero, // ページ遷移アニメーションは無効化
        reverseTransitionDuration: Duration.zero,
      ),
    );

    if (confirmed != true) return;

    try {
      final fn = FirebaseFunctions.instanceFor(
        app: Firebase.app('app'),
        region: 'us-central1',
      ).httpsCallable('denyFriendRequest');

      await fn.call({'fromUid': friendUid}); // ← 相手=申請者

      await AnalyticsService().logEvent('friend_request_denied');

      if (!mounted) return;

      TopPopup.hide(); // ← 後述（ポップアップが出ない対策）
      showTopPopup(context, '拒否しました');

      _processedUids.add(friendUid);
      setState(() {
        _selectedUser = null;
        _selectedItemRect = null;
      });
      _checkAndNavigateIfEmpty();
    } catch (e, st) {
      debugPrint('拒否エラー: $e\n$st');
      if (!mounted) return;
      TopPopup.hide();
      showTopPopup(context, '拒否に失敗しました');
    }
  }

  void _checkAndNavigateIfEmpty() {
    Future.delayed(const Duration(milliseconds: 800), () {
      if (!mounted) return;

      if (_allRequests.isEmpty ||
          _allRequests.every((r) => _processedUids.contains(r.uid))) {
        Navigator.pop(context, 2);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Stack(
        // ★ 最外側をStackに変更
        children: [
          // ★ メインコンテンツ
          SafeArea(
            child: Stack(
              children: [
                Column(
                  children: [
                    SizedBox(height: _calculateHeaderHeight(context)),
                    _buildSearchBox(),
                    Expanded(child: _buildRequestList()),
                  ],
                ),

                // ヘッダー（SafeArea内の最前面）
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: AppNameHeader(
                    title: 'フレンド依頼中のユーザー',
                    showMenu: false,
                    showSettings: false,
                    onTapSettings: () {},
                    onTapHowTo: () {},
                    onTapProfile: () {},
                    onTapLogout: () async {},
                    onTapDeleteAccount: () {},
                  ),
                ),
              ],
            ),
          ),

          // ★ 詳細オーバーレイ（SafeAreaの外側・画面全体）
          if (_selectedUser != null)
            Positioned.fill(
              child: _AnimatedUserDetailOverlay(
                user: _selectedUser!,
                startRect: _selectedItemRect,
                onClose: _closeUserDetail,
                onApprove: _handleApprove,
                onDeny: _handleDeny,
                currentUserId: FirebaseAuth.instanceFor(
                  app: Firebase.app('app'),
                ).currentUser?.uid,
                onBlocked: () {
                  if (_selectedUser == null) {
                    return;
                  }
                  _handleBlockedUser(_selectedUser!.uid);
                },
                onMessage: (message) => showTopPopup(context, message),
              ),
            ),
        ],
      ),
      bottomNavigationBar: AppBottomBarArea(
        currentIndex: -1,
        onTap: (index) async {
          if (index == -1) return;

          // ★ 共有タブindexを更新
          context.read<NavIndex>().setIndex(index);

          // ★ root（MainNavigationPage）まで戻る
          Navigator.of(context).popUntil((route) => route.isFirst);
        },
        showBanner: AppBannerVisibility.shouldShowForPageType(
          FriendApplicationedPage,
        ),
      ),
    );
  }

  double _calculateHeaderHeight(BuildContext context) {
    return AppNameHeader.calculateHeight(context, showSettings: false);
  }

  Widget _buildSearchBox() {
    final size = MediaQuery.of(context).size;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: TextField(
        controller: _searchController,
        decoration: InputDecoration(
          hintText: 'フレンドIDまたはニックネームを入力',
          contentPadding: EdgeInsets.symmetric(
            vertical: _clamp(size.width * 0.0308, 12, 100),
            horizontal: _clamp(size.width * 0.041, 16, 100),
          ),
          enabledBorder: _profileLikeBorder(
            const Color(0xFFCCCCCC),
            width: 2.5,
          ),
          focusedBorder: _profileLikeBorder(
            const Color(0xFF4CAF50),
            width: 2.5,
          ),
          border: _profileLikeBorder(const Color(0xFFCCCCCC), width: 2.5),
          suffixIcon: _searchController.text.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () {
                    _searchController.clear();
                    _performSearch('');
                    setState(() {
                      _searchQuery = '';
                    });
                    FocusManager.instance.primaryFocus?.unfocus();
                  },
                )
              : null,
        ),
        onTapOutside: (_) {
          FocusManager.instance.primaryFocus?.unfocus();
        },
        onChanged: (value) {
          _performSearch(value);
          setState(() {});
        },
      ),
    );
  }

  Widget _buildRequestList() {
    return StreamBuilder<DocumentSnapshot>(
      stream: FirebaseFirestore.instanceFor(app: Firebase.app('app'))
          .collection('users')
          .doc(
            FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser!.uid,
          )
          .snapshots(),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final friendRequests = List<String>.from(
          snapshot.data!.get('friendRequests') ?? [],
        );

        return FutureBuilder<List<FriendApplicationUser>>(
          future: _loadFriendApplications(friendRequests),
          builder: (context, appSnapshot) {
            if (!appSnapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }

            _allRequests = appSnapshot.data!
                .where((r) => !_processedUids.contains(r.uid))
                .toList();

            final displayList = _searchQuery.isEmpty
                ? _allRequests
                : _filteredRequests;

            if (displayList.isEmpty) {
              return Center(
                child: Container(
                  margin: const EdgeInsets.all(20),
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.grey[200],
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _searchQuery.isEmpty ? 'フレンド依頼はありません' : '該当するユーザーが見つかりません',
                    style: const TextStyle(fontSize: 16, color: Colors.grey),
                  ),
                ),
              );
            }

            return ListView.builder(
              padding: EdgeInsets.fromLTRB(
                16,
                0,
                16,
                AppPageInsets.scrollBottomPadding(
                  context,
                  showBanner: AppBannerVisibility.shouldShowForPageType(
                    FriendApplicationedPage,
                  ),
                  extra: 24,
                ),
              ), // ★ 修正1
              itemCount: displayList.length,
              itemBuilder: (context, index) {
                final itemKey = GlobalKey();
                final size = MediaQuery.of(context).size; // ★ 追加

                // ★ 修正2: FriendApplication.dartと同じラッパー構造
                return Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: size.width * 0.0256,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Flexible(
                        child: _buildRequestCard(
                          displayList[index],
                          itemKey,
                          size,
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  double _calculateUserCardWidth(Size size) {
    // FriendApplication.dartと完全に同じ計算式
    final horizontalPadding = size.width * 0.0256 * 2; // 左右のパディング
    final iconButtonWidth = _clamp(size.width * 0.0769, 30, 60); // IconButton幅
    return size.width - horizontalPadding - iconButtonWidth;
  }

  // ★ 追加：glowColor取得メソッド
  Color _getGlowColor(int trainingDays) {
    if (trainingDays >= 800) return const Color(0xFFFFD700);
    if (trainingDays >= 700) return const Color(0xFFC0C0C0);
    if (trainingDays >= 600) return const Color(0xFFCD7F32);
    return Colors.transparent;
  }

  Widget _buildRequestCard(
    FriendApplicationUser request,
    GlobalKey itemKey,
    Size size,
  ) {
    // ★ Sizeパラメータを追加
    final isSelected = _selectedUser?.uid == request.uid;
    final glowColor = _getGlowColor(request.trainingDays);

    return GestureDetector(
      key: itemKey,
      onTap: () => _selectUser(request, itemKey),
      child: Container(
        width: _calculateUserCardWidth(size), // ★ 追加：幅を明示的に指定
        margin: const EdgeInsets.only(
          bottom: 5,
        ), // ★ 修正：FriendApplication.dartと同じmargin
        // ★ paddingを非対称に変更
        padding: EdgeInsets.only(
          left: size.width * 0.001, // 左を小さく（0.005 → 0.002）
          right: size.width * 0.005,
          top: size.width * 0.005,
          bottom: size.width * 0.005,
        ),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFFFD966) : Colors.grey[400],
          borderRadius: BorderRadius.circular(
            size.width * 0.0205,
          ), // ★ 修正：動的なborderRadius
          border: Border.all(
            color: glowColor != Colors.transparent
                ? glowColor
                : Colors.grey[600]!,
            width: 2,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // ボタン列とアイコン
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildApprovalButtons(
                  () => _handleApprove(request.uid, request.nickname),
                  () => _handleDeny(request.uid),
                ),
                SizedBox(height: size.height * 0.005),
                ClipOval(
                  child: Image.asset(
                    request.iconURL,
                    width: size.width * 0.2051,
                    height: size.width * 0.2051,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      width: size.width * 0.2051,
                      height: size.width * 0.2051,
                      color: Colors.grey[300],
                      child: const Icon(Icons.person),
                    ),
                  ),
                ),
              ],
            ),

            SizedBox(width: size.width * 0.001),

            // ランクバッジスペーサー（FriendApplication.dartと同じ）
            SizedBox(width: size.width * 0.0769, height: size.width * 0.0769),
            SizedBox(width: size.width * 0.001),

            // テキスト部分
            Expanded(
              child: Transform.translate(
                offset: Offset(-size.width * 0.05, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // ★ 修正：常に同じSizedBoxを使用
                    SizedBox(
                      height: _clamp(30, size.width * 0.1026, 100),
                      child: request.comment.trim().isNotEmpty
                          ? SpeechBubble(
                              text: request.comment,
                              maxWidth: _clamp(150, size.width * 0.60, 2000),
                              bubbleHeight: _clamp(
                                30,
                                size.width * 0.1026,
                                100,
                              ),
                              upwardOffset: 0,
                            )
                          : const SizedBox.shrink(), // ★ 空のWidget
                    ),

                    SizedBox(height: size.height * 0.015),

                    // 名前表示（位置が固定される）
                    Container(
                      alignment: Alignment.center,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '名前：${request.nickname}',
                          style: TextStyle(
                            fontSize: size.width * 0.0385,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    SizedBox(height: size.height * 0.0047),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ★★★ 以下を追加 ★★★

// アニメーション付きオーバーレイ
class _AnimatedUserDetailOverlay extends StatefulWidget {
  final FriendApplicationUser user;
  final Rect? startRect;
  final VoidCallback onClose;
  final Future<void> Function(String, String) onApprove;
  final Future<void> Function(String) onDeny;
  final String? currentUserId;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;

  const _AnimatedUserDetailOverlay({
    required this.user,
    required this.startRect,
    required this.onClose,
    required this.onApprove,
    required this.onDeny,
    this.currentUserId,
    this.onBlocked,
    this.onMessage,
  });

  @override
  State<_AnimatedUserDetailOverlay> createState() =>
      _AnimatedUserDetailOverlayState();
}

class _AnimatedUserDetailOverlayState extends State<_AnimatedUserDetailOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;
  late Animation<double> _fadeAnimation;
  late Animation<Rect?> _rectAnimation;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    _scaleAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.5, curve: Curves.easeOut),
      ),
    );

    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final screenSize = MediaQuery.of(context).size;
    final targetWidth = screenSize.width * 0.9;
    final targetHeight = screenSize.height * 0.7;

    final targetRect = Rect.fromCenter(
      center: Offset(screenSize.width / 2, screenSize.height / 2),
      width: targetWidth,
      height: targetHeight,
    );

    _rectAnimation = RectTween(
      begin: widget.startRect ?? targetRect,
      end: targetRect,
    ).animate(_scaleAnimation);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _closeWithAnimation() async {
    await _controller.reverse();
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _closeWithAnimation,
      child: Stack(
        children: [
          FadeTransition(
            opacity: _fadeAnimation,
            child: Container(color: Colors.black54),
          ),

          AnimatedBuilder(
            animation: _rectAnimation,
            builder: (context, child) {
              final rect = _rectAnimation.value;
              if (rect == null) return const SizedBox.shrink();

              return Positioned(
                left: rect.left,
                top: rect.top,
                width: rect.width,
                height: rect.height,
                child: FadeTransition(
                  opacity: _scaleAnimation,
                  child: GestureDetector(
                    onTap: () {},
                    child: Material(
                      color: Colors.transparent,
                      elevation: 8,
                      borderRadius: BorderRadius.circular(
                        MediaQuery.of(context).size.width * 0.0256,
                      ),
                      child: _UserDetailCard(
                        user: widget.user,
                        onApprove: widget.onApprove,
                        onDeny: widget.onDeny,
                        currentUserId: widget.currentUserId,
                        onBlocked: widget.onBlocked,
                        onMessage: widget.onMessage,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

// 詳細カード
class _UserDetailCard extends StatefulWidget {
  final FriendApplicationUser user;
  final Future<void> Function(String, String) onApprove;
  final Future<void> Function(String) onDeny;
  final String? currentUserId;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;

  const _UserDetailCard({
    required this.user,
    required this.onApprove,
    required this.onDeny,
    this.currentUserId,
    this.onBlocked,
    this.onMessage,
  });

  @override
  State<_UserDetailCard> createState() => _UserDetailCardState();
}

class _UserDetailCardState extends State<_UserDetailCard> {
  int? _actualFriendCount;
  bool _isLoadingCount = false;

  @override
  void initState() {
    super.initState();
    _loadActualFriendCount();
  }

  // ★ 追加：バッジ画像取得メソッド
  String _getBadgeImage(int days) {
    if (days >= 500) return 'images/redDiamondBadge.png';
    if (days >= 400) return 'images/blueDiamondBadge.png';
    if (days >= 300) return 'images/diamondBadge.png';
    if (days >= 200) return 'images/emeraldBadge.png';
    if (days >= 100) return 'images/rainbowBadge.png';
    if (days >= 50) return 'images/goldBadge.png';
    if (days >= 10) return 'images/silverBadge.png';
    if (days >= 1) return 'images/bronzeBadge.png';
    return '';
  }

  // ★ 追加：完全制覇判定メソッド
  bool _isCompleteStatus(String? questProgress, String? currentEnemy) {
    // completeStatusフィールドをチェック（将来の拡張用）
    // または questProgress/currentEnemy が「完全制覇」かチェック
    return questProgress == '完全制覇' || currentEnemy == '完全制覇';
  }

  Future<void> _loadActualFriendCount() async {
    setState(() => _isLoadingCount = true);

    try {
      final firestore = FirebaseFirestore.instanceFor(app: Firebase.app('app'));
      int count = 0;

      for (final friendUid in widget.user.friends) {
        try {
          final friendDoc = await firestore
              .collection('users')
              .doc(friendUid)
              .get();

          if (friendDoc.exists) {
            count++;
          }
        } catch (e) {
          debugPrint('フレンド確認エラー: $e');
        }
      }

      if (mounted) {
        setState(() {
          _actualFriendCount = count;
          _isLoadingCount = false;
        });
      }
    } catch (e) {
      debugPrint('フレンド数取得エラー: $e');
      if (mounted) {
        setState(() => _isLoadingCount = false);
      }
    }
  }

  // ★ 修正：クエスト進捗の表示処理
  String _getQuestProgressDisplay(String? questProgress) {
    // 完全制覇チェック
    if (questProgress == '完全制覇') {
      return '完全制覇';
    }

    // 空の場合はデフォルト
    if (questProgress == null || questProgress.isEmpty) {
      return 'わがままボディーモード';
    }

    return questProgress;
  }

  // ★ 修正：現在の敵の表示処理
  String _getCurrentEnemyDisplay(String? currentEnemy) {
    // 完全制覇チェック
    if (currentEnemy == '完全制覇') {
      return '完全制覇';
    }

    // 空の場合はデフォルト
    if (currentEnemy == null || currentEnemy.isEmpty) {
      return '大虎';
    }

    return currentEnemy;
  }

  double _clamp(double min, double value, double max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final itemSpacing = MediaQuery.of(context).size.height * 0.015;

    // ★ 実際のフレンド数を使用
    final displayCount = _actualFriendCount ?? widget.user.friends.length;
    final showButton = (_actualFriendCount ?? 0) > 0;

    // ★ 完全制覇の場合の特別スタイル用フラグ
    final isComplete = _isCompleteStatus(
      widget.user.questProgress,
      widget.user.currentEnemy,
    );
    final showSafetyActions =
        widget.currentUserId != null && widget.user.uid != widget.currentUserId;

    return Container(
      margin: EdgeInsets.all(width * 0.041),
      padding: EdgeInsets.only(
        top: width * 0.001,
        left: width * 0.041,
        right: width * 0.041,
        bottom: width * 0.08,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFFC9C4C4),
        borderRadius: BorderRadius.circular(width * 0.0256),
        border: Border.all(color: Colors.grey),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Padding(
                          padding: EdgeInsets.only(top: width * 0.14),
                          child: ClipOval(
                            child: Image.asset(
                              widget.user.iconURL,
                              width: width * 0.2051,
                              height: width * 0.2051,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                        SizedBox(width: width * 0.0256),
                        if (widget.user.comment.isNotEmpty)
                          Expanded(
                            child: SizedBox(
                              width: _clamp(150, width * 0.5128, 2000),
                              height: _clamp(30, width * 0.1026, 100),
                              child: SpeechBubble(
                                text: widget.user.comment,
                                maxWidth: _clamp(150, width * 0.5128, 2000),
                                bubbleHeight: _clamp(30, width * 0.1026, 100),
                                upwardOffset: 0,
                              ),
                            ),
                          ),
                      ],
                    ),
                    SizedBox(height: itemSpacing),

                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: SizedBox(
                            width: double.infinity,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                '${widget.user.nickname} さんの詳細',
                                style: TextStyle(
                                  fontSize: width * 0.0492,
                                  fontWeight: FontWeight.bold,
                                ),
                                maxLines: 1,
                              ),
                            ),
                          ),
                        ),
                        if (showSafetyActions) ...[
                          SizedBox(width: width * 0.0205),
                          UserSafetyActions(
                            targetUid: widget.user.uid,
                            targetDisplayName: widget.user.nickname,
                            onBlocked: widget.onBlocked,
                            onMessage: widget.onMessage,
                          ),
                        ],
                      ],
                    ),
                    SizedBox(height: itemSpacing * 2),

                    Text(
                      'フレンドID：${widget.user.friendId}',
                      style: TextStyle(
                        fontSize: width * 0.040,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    SizedBox(height: itemSpacing),
                    const Divider(),
                    SizedBox(height: itemSpacing),

                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('レベル：Lv.${widget.user.level}'),
                          Text(
                            '累計消費カロリー：${widget.user.totalCalories.toStringAsFixed(2)} kcal',
                          ),
                          // ★ 修正：完全制覇の場合は特別なスタイルを適用
                          _buildStatusText(
                            'クエスト戦闘状況：',
                            _getQuestProgressDisplay(widget.user.questProgress),
                            isComplete,
                          ),

                          _buildStatusText(
                            '現在戦っている敵：',
                            _getCurrentEnemyDisplay(widget.user.currentEnemy),
                            isComplete,
                          ),

                          // ★ 修正：継続日数 + バッジ画像
                          Row(
                            children: [
                              Text('筋トレ継続日数：${widget.user.trainingDays} 日'),
                              if (_getBadgeImage(
                                widget.user.trainingDays,
                              ).isNotEmpty) ...[
                                SizedBox(width: width * 0.0256),
                                Image.asset(
                                  'assets/${_getBadgeImage(widget.user.trainingDays)}',
                                  width: width * 0.0821,
                                  height: width * 0.0821,
                                  errorBuilder: (_, _, _) =>
                                      const SizedBox.shrink(),
                                ),
                              ],
                            ],
                          ),

                          // ★ フレンド数表示部分を修正
                          SizedBox(
                            width: double.infinity,
                            child: _isLoadingCount
                                ? const Center(
                                    child: Padding(
                                      padding: EdgeInsets.all(8.0),
                                      child: CircularProgressIndicator(),
                                    ),
                                  )
                                : showButton
                                ? ElevatedButton(
                                    onPressed: () {
                                      Navigator.of(context).push(
                                        NoAnimPageRoute(
                                          page: UserFriendsDetailPage(
                                            targetUserId: widget.user.uid,
                                            targetNickname:
                                                widget.user.nickname,
                                          ),
                                        ),
                                      );
                                    },
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.white,
                                      foregroundColor: Colors.black,
                                      side: const BorderSide(
                                        color: Colors.black,
                                        width: 2.0,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          8.0,
                                        ),
                                      ),
                                    ),
                                    child: Text('フレンド数：$displayCount 人'),
                                  )
                                : const Text('フレンド数：0 人'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ★ 追加：ステータステキストを構築するヘルパーメソッド
  Widget _buildStatusText(String label, String value, bool isSpecial) {
    return RichText(
      text: TextSpan(
        style: DefaultTextStyle.of(context).style,
        children: [
          TextSpan(text: label),
          TextSpan(
            text: value,
            style: isSpecial
                ? TextStyle(
                    // 完全制覇の特別スタイル（HTML版のzenkai-badgeを再現）
                    fontWeight: FontWeight.w800,
                    fontSize:
                        DefaultTextStyle.of(context).style.fontSize! * 1.2,
                    foreground: Paint()
                      ..shader = const LinearGradient(
                        colors: [
                          Color(0xFFFFF6C9), // #fff6c9
                          Color(0xFFFFD44D), // #ffd44d
                          Color(0xFFC78C00), // #c78c00
                        ],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ).createShader(const Rect.fromLTWH(0, 0, 200, 70)),
                    shadows: [
                      Shadow(
                        color: Colors.yellow.withValues(alpha: 0.8),
                        blurRadius: 8,
                      ),
                    ],
                  )
                : null, // 通常スタイル
          ),
        ],
      ),
    );
  }
}

// ★★★ 確認ダイアログ用のアニメーション付きオーバーレイ ★★★

class _AnimatedConfirmationOverlay extends StatefulWidget {
  final String title;
  final String message;

  const _AnimatedConfirmationOverlay({
    required this.title,
    required this.message,
  });

  @override
  State<_AnimatedConfirmationOverlay> createState() =>
      _AnimatedConfirmationOverlayState();
}

class _AnimatedConfirmationOverlayState
    extends State<_AnimatedConfirmationOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;
  late Animation<double> _fadeAnimation;
  late Animation<Rect?> _rectAnimation;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    _scaleAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.5, curve: Curves.easeOut),
      ),
    );

    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final screenSize = MediaQuery.of(context).size;
    final targetWidth = screenSize.width * 0.8;
    final targetHeight = screenSize.height * 0.3;

    final targetRect = Rect.fromCenter(
      center: Offset(screenSize.width / 2, screenSize.height / 2),
      width: targetWidth,
      height: targetHeight,
    );

    _rectAnimation = RectTween(
      begin: targetRect, // ← widget.startRect ?? targetRect から変更
      end: targetRect,
    ).animate(_scaleAnimation);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _closeWithResult(bool result) async {
    await _controller.reverse();
    if (mounted) {
      Navigator.of(context).pop(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => _closeWithResult(false), // 背景タップで「いいえ」
      child: Stack(
        children: [
          FadeTransition(
            opacity: _fadeAnimation,
            child: Container(color: Colors.black54),
          ),

          AnimatedBuilder(
            animation: _rectAnimation,
            builder: (context, child) {
              final rect = _rectAnimation.value;
              if (rect == null) return const SizedBox.shrink();

              return Positioned(
                left: rect.left,
                top: rect.top,
                width: rect.width,
                height: rect.height,
                child: FadeTransition(
                  opacity: _scaleAnimation,
                  child: GestureDetector(
                    onTap: () {}, // カード自体のタップは閉じない
                    child: Material(
                      color: Colors.transparent,
                      elevation: 8,
                      borderRadius: BorderRadius.circular(
                        MediaQuery.of(context).size.width * 0.0256,
                      ),
                      child: _ConfirmationCard(
                        title: widget.title,
                        message: widget.message,
                        onConfirm: () => _closeWithResult(true),
                        onCancel: () => _closeWithResult(false),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

// 確認ダイアログのカード
class _ConfirmationCard extends StatelessWidget {
  final String title;
  final String message;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  const _ConfirmationCard({
    required this.title,
    required this.message,
    required this.onConfirm,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final height = MediaQuery.of(context).size.height; // ✅ 追加

    return Container(
      margin: EdgeInsets.all(width * 0.041),
      padding: EdgeInsets.all(width * 0.051),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(width * 0.0256),
        border: Border.all(color: Colors.grey, width: 2),
      ),
      child: SingleChildScrollView(
        // ✅ 追加
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min, // ✅ maxからminに変更
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: width * 0.05,
                fontWeight: FontWeight.bold,
              ),
            ),
            SizedBox(height: height * 0.015), // ✅ width→height基準

            Text(
              message,
              style: TextStyle(fontSize: width * 0.04),
              textAlign: TextAlign.center,
            ),

            SizedBox(height: height * 0.025), // ✅ width→height基準

            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: onConfirm,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFFDDDD),
                      foregroundColor: Colors.red,
                      padding: EdgeInsets.symmetric(
                        vertical: height * 0.012, // ✅ width→height基準
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: const BorderSide(color: Colors.red, width: 2),
                      ),
                    ),
                    child: Text(
                      'はい',
                      style: TextStyle(
                        fontSize: width * 0.04,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
