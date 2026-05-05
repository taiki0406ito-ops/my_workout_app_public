import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../main.dart';
import '../models/RankingUserModel.dart';
import '../widgets/speech_bubble.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import '../../services/analytics_service.dart';
import '../services/user_safety_service.dart';
import '../widgets/user_safety_actions.dart';

class UserFriendsDetailPage extends StatefulWidget {
  final String targetUserId;
  final String? targetNickname;

  const UserFriendsDetailPage({
    super.key,
    required this.targetUserId,
    this.targetNickname,
  });

  @override
  State<UserFriendsDetailPage> createState() => _UserFriendsDetailPageState();
}

class _UserFriendsDetailPageState extends State<UserFriendsDetailPage> {
  double _clamp(double value, double min, double max) {
    return value.clamp(min, max);
  }

  double _calculateUserCardWidth(Size size) {
    // FriendApplicationと完全に同じ計算式
    final horizontalPadding = size.width * 0.0256 * 2; // 左右のパディング
    final iconButtonWidth = _clamp(size.width * 0.0769, 30, 60); // IconButton幅
    return size.width - horizontalPadding - iconButtonWidth;
  }

  // ===== グローバルヘルパー関数 =====
  /// TopPopupを表示する共通関数
  void showTopPopup(
    BuildContext context,
    String message, {
    Duration duration = const Duration(milliseconds: 5000),
  }) {
    final w = MediaQuery.of(context).size.width;
    final popupWidth = w - 48;

    TopPopup.show(
      context,
      message,
      duration: duration,
      width: popupWidth,
      margin: const EdgeInsets.symmetric(horizontal: 24),
    );
  }

  final FirebaseFirestore _firestore = FirebaseFirestore.instanceFor(
    app: Firebase.app('app'),
  );
  final FirebaseAuth _auth = FirebaseAuth.instanceFor(app: Firebase.app('app'));
  final TextEditingController _searchController = TextEditingController();
  final UserSafetyService _userSafetyService = UserSafetyService();

  List<RankingUser> _allFriends = [];
  List<RankingUser> _filteredFriends = [];
  Set<String> _blockedUserIds = {};

  // ★ 追加：選択状態の管理
  RankingUser? _selectedUser;
  Rect? _selectedItemRect;

  bool _isLoading = true;
  String _targetNickname = '';

  @override
  void initState() {
    super.initState();
    _loadData();
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<RankingUser> _applySearchFilter(List<RankingUser> friends) {
    final query = _searchController.text.toLowerCase().trim();
    if (query.isEmpty) {
      return friends;
    }

    return friends.where((friend) {
      return friend.nickname.toLowerCase().contains(query) ||
          friend.friendId.toLowerCase().contains(query);
    }).toList();
  }

  Future<void> _loadBlockedUserIds() async {
    if (_auth.currentUser == null) {
      if (!mounted) return;
      setState(() {
        _blockedUserIds = {};
      });
      return;
    }

    try {
      final blockedUserIds = await _userSafetyService.loadBlockedUserIds();
      final visibleFriends = _allFriends
          .where((friend) => !blockedUserIds.contains(friend.uid))
          .toList();
      final shouldCloseDetail =
          _selectedUser != null && blockedUserIds.contains(_selectedUser!.uid);

      if (!mounted) return;

      setState(() {
        _blockedUserIds = blockedUserIds;
        _allFriends = visibleFriends;
        _filteredFriends = _applySearchFilter(visibleFriends);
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
    final visibleFriends = _allFriends
        .where((friend) => friend.uid != blockedUid)
        .toList();

    if (!mounted) return;

    setState(() {
      _blockedUserIds = {..._blockedUserIds, blockedUid};
      _allFriends = visibleFriends;
      _filteredFriends = _applySearchFilter(visibleFriends);
      if (_selectedUser?.uid == blockedUid) {
        _selectedUser = null;
        _selectedItemRect = null;
      }
    });
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);

    try {
      await _loadBlockedUserIds();

      final targetDoc = await _firestore
          .collection('users')
          .doc(widget.targetUserId)
          .get();

      if (!targetDoc.exists) {
        if (mounted) {
          showTopPopup(context, 'ユーザーが見つかりません');
        }
        return;
      }

      final targetData = targetDoc.data()!;
      _targetNickname = widget.targetNickname ?? targetData['nickname'] ?? '不明';

      final friendUids = List<String>.from(targetData['friends'] ?? []);
      final List<RankingUser> friends = [];

      for (final friendUid in friendUids) {
        if (_blockedUserIds.contains(friendUid)) {
          continue;
        }

        try {
          final friendDoc = await _firestore
              .collection('users')
              .doc(friendUid)
              .get();

          if (friendDoc.exists) {
            friends.add(
              RankingUser.fromFirestore(friendUid, friendDoc.data()!),
            );
          }
        } catch (e) {
          debugPrint('フレンド取得エラー: $e');
        }
      }

      setState(() {
        _allFriends = friends;
        _filteredFriends = _applySearchFilter(friends);
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('データ読み込みエラー: $e');
      setState(() => _isLoading = false);
    }
  }

  void _onSearchChanged() {
    setState(() {
      _filteredFriends = _applySearchFilter(_allFriends);
    });
  }

  // ★ 修正：カードの位置を取得して選択
  void _selectUser(RankingUser user, GlobalKey itemKey) {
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

  Future<void> _removeFriend(String friendUid) async {
    final myUid = _auth.currentUser?.uid;
    if (myUid == null) return;

    final isOwnPage = myUid == widget.targetUserId;

    if (!isOwnPage) {
      showTopPopup(context, '他のユーザーのフレンドは削除できません');
      return;
    }

    final confirm = await Navigator.of(context).push<bool>(
      PageRouteBuilder(
        opaque: false,
        barrierColor: Colors.transparent,
        pageBuilder: (context, animation, secondaryAnimation) {
          return const _AnimatedConfirmationOverlay(
            title: '削除確認',
            message: 'このフレンドを削除しますか？',
          );
        },
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      ),
    );

    if (confirm != true) return;

    try {
      final callable = FirebaseFunctions.instanceFor(
        app: Firebase.app('app'),
        region: 'us-central1',
      ).httpsCallable('removeFriend');

      await callable.call({'otherUid': friendUid});

      await AnalyticsService().logEvent('friend_removed');

      setState(() {
        _allFriends.removeWhere((f) => f.uid == friendUid);
        _filteredFriends.removeWhere((f) => f.uid == friendUid);
        if (_selectedUser?.uid == friendUid) {
          _selectedUser = null;
          _selectedItemRect = null;
        }
      });

      if (!mounted) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('needIconRecheck', true);
      if (!mounted) return;
      showTopPopup(context, 'フレンドを削除しました');

      // ★ 修正箇所：フレンドが0人になった時の処理
      if (_allFriends.isEmpty) {
        Future.delayed(const Duration(seconds: 1), () {
          if (mounted) {
            // 方法2または3を選択
            Navigator.of(context).pushReplacement(
              NoAnimPageRoute(
                page: MainNavigationPage(initialIndex: 0), // 遷移先のインデックスを指定
              ),
            );
          }
        });
      }
    } catch (e) {
      debugPrint('フレンド削除エラー: $e');
      if (mounted) showTopPopup(context, '削除に失敗しました');
    }
  }

  Future<void> _sendFriendRequest(
    String friendUid,
    String targetNickname,
  ) async {
    debugPrint(
      '🔵 _sendFriendRequest 開始: targetUid=$friendUid, targetNickname=$targetNickname',
    );

    final myUid = _auth.currentUser?.uid;
    if (myUid == null) {
      debugPrint('🔴 _currentUid が null です');
      showTopPopup(context, 'ログインしていません');
      return;
    }

    debugPrint('✅ _currentUid=$myUid, 処理を続行します');

    try {
      // ✅ Cloud Functions経由で送信（main.dartと同じ）
      final functions = FirebaseFunctions.instanceFor(
        app: Firebase.app('app'),
        region: 'us-central1',
      );
      debugPrint('🔵 FirebaseFunctions インスタンス取得完了');

      final currentUser = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      debugPrint(
        '👤 currentUser=${currentUser?.uid}, email=${currentUser?.email}',
      );

      if (currentUser == null) {
        debugPrint('🔴 FirebaseAuth.currentUser が null です');
        showTopPopup(context, '認証エラー: ユーザー情報が取得できません');
        return;
      }

      // 本番呼び出し
      debugPrint('🔵 本番呼び出し開始: toUid=$friendUid');

      final result = await functions.httpsCallable('sendFriendRequest').call({
        'toUid': friendUid,
      });

      debugPrint('✅ Functions 呼び出し成功: ${result.data}');

      final data = result.data;
      final requestId = (data is Map) ? data['requestId']?.toString() : null;
      debugPrint('✅ sendFriendRequest success requestId=$requestId');

      if (!mounted) return;

      await AnalyticsService().logFriendRequestSent();
      if (!mounted) return;
      showTopPopup(context, '$targetNicknameさんにフレンド申請を送信しました');

      // データを再読み込み（main.dartの検索結果削除に相当）
      await _loadData();
    } on FirebaseFunctionsException catch (e) {
      debugPrint(
        '❌ FirebaseFunctionsException: code=${e.code}, message=${e.message}, details=${e.details}',
      );
      if (!mounted) return;

      // ★★★ エラーメッセージの分岐処理 ★★★
      // フレンド申請数またはフレンド数が上限に達している場合
      if (e.message?.contains('フレンド申請数が上限に達しています') == true ||
          e.message?.contains('フレンド数が上限に達しています') == true) {
        showTopPopup(context, '申請できませんでした');
      } else {
        // その他のエラーの場合
        showTopPopup(context, 'フレンド申請の送信に失敗しました');
      }
    } catch (e, stackTrace) {
      debugPrint('❌ 予期しないエラー: $e');
      debugPrint('StackTrace: $stackTrace');
      if (mounted) showTopPopup(context, 'フレンド申請の送信に失敗しました');
    }
  }

  Color _getGlowColor(int trainingDays) {
    if (trainingDays >= 800) return const Color(0xFFFFD700);
    if (trainingDays >= 700) return const Color(0xFFC0C0C0);
    if (trainingDays >= 600) return const Color(0xFFCD7F32);
    return Colors.transparent;
  }

  double _calculateHeaderHeight(BuildContext context) {
    return AppNameHeader.calculateHeight(context, showSettings: false);
  }

  OutlineInputBorder _profileLikeBorder(Color color, {double width = 2.5}) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(25),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  @override
  Widget build(BuildContext context) {
    final myUid = _auth.currentUser?.uid;
    final isOwnPage = myUid == widget.targetUserId;
    final size = MediaQuery.of(context).size;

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

                    // 検索バー
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: TextField(
                        controller: _searchController,
                        decoration: InputDecoration(
                          hintText: 'フレンドIDまたはニックネームを入力',
                          contentPadding: EdgeInsets.symmetric(
                            vertical: size.width * 0.0308,
                            horizontal: size.width * 0.041,
                          ),
                          enabledBorder: _profileLikeBorder(
                            const Color(0xFFCCCCCC),
                          ),
                          focusedBorder: _profileLikeBorder(
                            const Color(0xFF4CAF50),
                          ),
                          border: _profileLikeBorder(const Color(0xFFCCCCCC)),
                          suffixIcon: _searchController.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear),
                                  onPressed: () {
                                    _searchController.clear();
                                    FocusManager.instance.primaryFocus
                                        ?.unfocus();
                                  },
                                )
                              : null,
                        ),
                        onTapOutside: (_) {
                          FocusManager.instance.primaryFocus?.unfocus();
                        },
                      ),
                    ),

                    // リスト
                    Expanded(
                      child: _isLoading
                          ? const Center(child: CircularProgressIndicator())
                          : _filteredFriends.isEmpty
                          ? _buildEmptyState()
                          : _buildFriendList(isOwnPage, myUid),
                    ),
                  ],
                ),

                // ヘッダー（SafeArea内の最前面）
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: AppNameHeader(
                    title: isOwnPage ? 'あなたのフレンド' : '$_targetNicknameさんのフレンド',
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
                isOwnPage: isOwnPage,
                onRemoveFriend: _removeFriend,
                currentUserId: myUid,
                onBlocked: () {
                  if (_selectedUser == null) {
                    return;
                  }
                  _handleBlockedUser(_selectedUser!.uid);
                },
                onMessage: (message) => showTopPopup(context, message),
                // ★ 変更箇所：ラムダ式にして、IDと名前の両方を渡す
                onSendRequest: (uid) =>
                    _sendFriendRequest(uid, _selectedUser!.nickname),
              ),
            ),
        ],
      ),
      bottomNavigationBar: AppBottomBarArea(
        currentIndex: -1,
        onTap: (index) {
          if (index != -1) {
            Navigator.of(context).pushReplacement(
              NoAnimPageRoute(page: MainNavigationPage(initialIndex: index)),
            );
          }
        },
        showBanner: AppBannerVisibility.shouldShowForPageType(
          UserFriendsDetailPage,
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Text(
        _searchController.text.isNotEmpty ? '該当するフレンドが見つかりません' : 'フレンドがいません',
        style: const TextStyle(fontSize: 16, color: Colors.grey),
      ),
    );
  }

  Widget _buildFriendList(bool isOwnPage, String? myUid) {
    final size = MediaQuery.of(context).size;

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
        16,
        0,
        16,
        AppPageInsets.scrollBottomPadding(
          context,
          showBanner: AppBannerVisibility.shouldShowForPageType(
            UserFriendsDetailPage,
          ),
          extra: 24,
        ),
      ),
      itemCount: _filteredFriends.length,
      itemBuilder: (context, index) {
        final friend = _filteredFriends[index];
        final isSelected = _selectedUser?.uid == friend.uid;
        final glowColor = _getGlowColor(friend.trainingDays);
        final itemKey = GlobalKey();

        final shouldShowRequestButton =
            !isOwnPage &&
            myUid != null &&
            friend.uid != myUid &&
            !friend.friends.contains(myUid) &&
            !friend.friendRequestsSent.contains(myUid) &&
            !friend.friendRequests.contains(myUid);

        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: size.width * 0.0256,
            vertical: 4,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // ★ Flexibleで囲む
              Flexible(
                child: _buildFriendCard(
                  friend,
                  isSelected,
                  glowColor,
                  isOwnPage,
                  shouldShowRequestButton,
                  itemKey,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFriendCard(
    RankingUser friend,
    bool isSelected,
    Color glowColor,
    bool isOwnPage,
    bool shouldShowRequestButton,
    GlobalKey itemKey,
  ) {
    final size = MediaQuery.of(context).size;

    return GestureDetector(
      key: itemKey,
      onTap: () => _selectUser(friend, itemKey),
      child: Container(
        width: _calculateUserCardWidth(size), // ★ FriendCountと同じ幅計算
        margin: const EdgeInsets.only(bottom: 12),
        padding: EdgeInsets.all(size.width * 0.0308), // ★ 動的padding
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFFFD966) : Colors.grey[300],
          borderRadius: BorderRadius.circular(
            size.width * 0.0205,
          ), // ★ 動的borderRadius
          border: Border.all(
            color: glowColor != Colors.transparent
                ? glowColor
                : Colors.grey[600]!,
            width: 2,
          ),
          boxShadow: glowColor != Colors.transparent
              ? [
                  BoxShadow(
                    color: glowColor.withValues(alpha: 0.6),
                    blurRadius: 8,
                    spreadRadius: 4, // ★ FriendCountと同じ値
                  ),
                ]
              : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Column(
              children: [
                // ボタン部分
                if (isOwnPage)
                  _buildDeleteButton(friend.uid, size)
                else if (shouldShowRequestButton)
                  // ★ 変更箇所：friend.nickname を渡す
                  _buildFriendRequestButton(friend.uid, friend.nickname, size)
                else
                  SizedBox(
                    width: _clamp(size.width * 0.0769, 30, 60),
                    height: size.width * 0.0462,
                  ), // スペーサー

                SizedBox(height: size.height * 0.005),

                // アイコン
                ClipOval(
                  child: Image.asset(
                    // CachedNetworkImage → Image.asset
                    friend.iconURL,
                    width: size.width * 0.2051,
                    height: size.width * 0.2051,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      // errorWidget → errorBuilder
                      width: size.width * 0.2051,
                      height: size.width * 0.2051,
                      color: Colors.grey[300],
                      child: const Icon(Icons.person, size: 40),
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(width: size.width * 0.001),

            // ★ 2番目：ランクバッジスペーサー
            SizedBox(width: size.width * 0.0769, height: size.width * 0.0769),
            SizedBox(width: size.width * 0.001),

            // ★ 3番目：ユーザー情報（Expandedで自動調整）
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ★ 修正：常に同じ高さを確保
                  SizedBox(
                    height: _clamp(30, size.width * 0.1026, 100),
                    child: friend.comment.trim().isNotEmpty
                        ? SpeechBubble(
                            text: friend.comment,
                            maxWidth: double.infinity,
                            bubbleHeight: _clamp(30, size.width * 0.1026, 100),
                            upwardOffset: 0,
                          )
                        : const SizedBox.shrink(), // コメントがない場合は空のWidget
                  ),

                  SizedBox(height: size.height * 0.03),

                  // 名前表示
                  Container(
                    alignment: Alignment.center,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '名前：${friend.nickname}',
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
          ],
        ),
      ),
    );
  }

  Widget _buildDeleteButton(String friendUid, Size size) {
    final w = size.width;
    final fontSize = w * 0.0308;
    final height = w * 0.0462;
    final paddingH = w * 0.0205;
    final borderW = w * 0.00513;
    final radius = w * 0.0103;
    final minWidth = w * 0.20;

    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth, minHeight: height),
      child: SizedBox(
        height: height,
        child: OutlinedButton(
          onPressed: () => _removeFriend(friendUid),
          style: OutlinedButton.styleFrom(
            padding: EdgeInsets.symmetric(horizontal: paddingH, vertical: 0),
            minimumSize: Size(minWidth, height),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
            side: BorderSide(color: Colors.black, width: borderW),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
            ),
            backgroundColor: const Color(0xFFFF4D4D),
            foregroundColor: Colors.white,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              '削除',
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFriendRequestButton(
    String friendUid,
    String targetNickname,
    Size size,
  ) {
    final w = size.width;
    final fontSize = w * 0.0256; // 少し小さめ
    final height = w * 0.0462;
    final paddingH = w * 0.015;
    final borderW = w * 0.00513;
    final radius = w * 0.0103;
    final minWidth = w * 0.20;

    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth, minHeight: height),
      child: SizedBox(
        height: height,
        child: OutlinedButton(
          // ★ 変更箇所：引数で受け取った targetNickname を渡す
          onPressed: () => _sendFriendRequest(friendUid, targetNickname),
          style: OutlinedButton.styleFrom(
            padding: EdgeInsets.symmetric(horizontal: paddingH, vertical: 0),
            minimumSize: Size(minWidth, height),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
            side: BorderSide(color: Colors.black, width: borderW),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
            ),
            backgroundColor: Colors.white,
            foregroundColor: Colors.black,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              'フレンド申請',
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ),
    );
  }
}

// ★★★ 以下を追加 ★★★

// アニメーション付きオーバーレイ
class _AnimatedUserDetailOverlay extends StatefulWidget {
  final RankingUser user;
  final Rect? startRect;
  final VoidCallback onClose;
  final bool isOwnPage;
  final Function(String) onRemoveFriend;
  final Function(String) onSendRequest;
  final String? currentUserId;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;

  const _AnimatedUserDetailOverlay({
    required this.user,
    required this.startRect,
    required this.onClose,
    required this.isOwnPage,
    required this.onRemoveFriend,
    required this.onSendRequest,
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
                        isOwnPage: widget.isOwnPage,
                        onRemoveFriend: widget.onRemoveFriend,
                        onSendRequest: widget.onSendRequest,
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
class _UserDetailCard extends StatelessWidget {
  final RankingUser user;
  final bool isOwnPage;
  final Function(String) onRemoveFriend;
  final Function(String) onSendRequest;
  final String? currentUserId;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;

  const _UserDetailCard({
    required this.user,
    required this.isOwnPage,
    required this.onRemoveFriend,
    required this.onSendRequest,
    this.currentUserId,
    this.onBlocked,
    this.onMessage,
  });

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
    return questProgress == '完全制覇' || currentEnemy == '完全制覇';
  }

  // ★ 追加：ステータステキストを構築するヘルパーメソッド
  Widget _buildStatusText(
    BuildContext context,
    String label,
    String value,
    bool isSpecial,
  ) {
    return RichText(
      text: TextSpan(
        style: DefaultTextStyle.of(context).style,
        children: [
          TextSpan(text: label),
          TextSpan(
            text: value,
            style: isSpecial
                ? TextStyle(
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
                : null,
          ),
        ],
      ),
    );
  }

  // ★ 追加：クエスト進捗の表示テキストを取得
  String _getQuestProgressDisplay(String? questProgress) {
    if (questProgress == null || questProgress.isEmpty) {
      return 'わがままボディーモード';
    }
    return questProgress;
  }

  // ★ 追加：現在の敵の表示テキストを取得
  String _getCurrentEnemyDisplay(String? currentEnemy) {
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
    final showSafetyActions =
        currentUserId != null && user.uid != currentUserId;

    // ★ 完全制覇判定を build メソッドの先頭で行う
    final isComplete = _isCompleteStatus(user.questProgress, user.currentEnemy);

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
                              user.iconURL,
                              width: width * 0.2051,
                              height: width * 0.2051,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => Container(
                                width: width * 0.2051,
                                height: width * 0.2051,
                                color: Colors.grey[300],
                                child: const Icon(Icons.person, size: 40),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: width * 0.0256),
                        if (user.comment.isNotEmpty)
                          Expanded(
                            child: SizedBox(
                              width: _clamp(150, width * 0.5128, 2000),
                              height: _clamp(30, width * 0.1026, 100),
                              child: SpeechBubble(
                                text: user.comment,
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
                                '${user.nickname} さんの詳細',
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
                            targetUid: user.uid,
                            targetDisplayName: user.nickname,
                            onBlocked: onBlocked,
                            onMessage: onMessage,
                          ),
                        ],
                      ],
                    ),
                    SizedBox(height: itemSpacing * 2),

                    Text(
                      'フレンドID：${user.friendId}',
                      style: TextStyle(
                        fontSize: width * 0.040,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    SizedBox(height: itemSpacing),
                    const Divider(),
                    SizedBox(height: itemSpacing),

                    // ★ ここを修正：Builderを削除してFriendCount.dartと同じ構造に
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('レベル：Lv.${user.level}'),
                          Text(
                            '累計消費カロリー：${user.totalCalories.toStringAsFixed(2)} kcal',
                          ),

                          // ★ _buildStatusTextを直接配置
                          _buildStatusText(
                            context,
                            'クエスト戦闘状況：',
                            _getQuestProgressDisplay(user.questProgress),
                            isComplete,
                          ),

                          _buildStatusText(
                            context,
                            '現在戦っている敵：',
                            _getCurrentEnemyDisplay(user.currentEnemy),
                            isComplete,
                          ),

                          Row(
                            children: [
                              Text('筋トレ継続日数：${user.trainingDays} 日'),
                              if (_getBadgeImage(
                                user.trainingDays,
                              ).isNotEmpty) ...[
                                SizedBox(width: width * 0.0256),
                                Image.asset(
                                  'assets/${_getBadgeImage(user.trainingDays)}',
                                  width: width * 0.0821,
                                  height: width * 0.0821,
                                  errorBuilder: (_, _, _) =>
                                      const SizedBox.shrink(),
                                ),
                              ],
                            ],
                          ),

                          SizedBox(
                            width: double.infinity,
                            child: user.friends.isNotEmpty
                                ? ElevatedButton(
                                    onPressed: () {
                                      Navigator.of(context).push(
                                        NoAnimPageRoute(
                                          page: UserFriendsDetailPage(
                                            targetUserId: user.uid,
                                            targetNickname: user.nickname,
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
                                    child: Text(
                                      'フレンド数：${user.friends.length} 人',
                                    ),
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
    final height = MediaQuery.of(context).size.height; // ← 追加

    return Container(
      margin: EdgeInsets.all(width * 0.041),
      padding: EdgeInsets.all(width * 0.051),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(width * 0.0256),
        border: Border.all(color: Colors.grey, width: 2),
      ),
      // ✅ SingleChildScrollView でラップ
      child: SingleChildScrollView(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min, // ✅ min に変更
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: width * 0.05,
                fontWeight: FontWeight.bold,
              ),
            ),
            SizedBox(height: height * 0.015), // ✅ width→height基準に変更

            Text(
              message,
              style: TextStyle(fontSize: width * 0.04),
              textAlign: TextAlign.center,
            ),

            SizedBox(height: height * 0.025), // ✅ width→height基準に変更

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
                        vertical: height * 0.012, // ✅ width→height基準に変更
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: const BorderSide(color: Colors.red, width: 2),
                      ),
                    ),
                    child: Text(
                      '削除',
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
