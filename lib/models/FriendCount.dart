import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../main.dart';
import '../../models/userDetail.dart';
import '../widgets/speech_bubble.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import '../../services/analytics_service.dart';
import '../services/user_safety_service.dart';
import '../widgets/user_safety_actions.dart';

// models/FriendModel.dart
class FriendModel {
  final String uid;
  final String nickname;
  final String friendId;
  final String iconURL;
  final String comment;
  final int streak;
  final int level;
  final double totalCalories;
  final String questProgress;
  final String currentEnemy;
  final List<String> friends;

  FriendModel({
    required this.uid,
    required this.nickname,
    required this.friendId,
    required this.iconURL,
    required this.comment,
    required this.streak,
    required this.level,
    required this.totalCalories,
    required this.questProgress,
    required this.currentEnemy,
    required this.friends,
  });

  factory FriendModel.fromFirestore(String uid, Map<String, dynamic> data) {
    return FriendModel(
      uid: uid,
      nickname: data['nickname'] ?? '名前なし',
      friendId: data['friendId'] ?? '',
      iconURL: data['iconURL'] ?? 'images/icon1.png',
      comment: data['comment'] ?? '',
      streak: data['trainingDays'] ?? 0,
      level: data['level'] ?? 1,
      totalCalories: (data['totalCalories'] ?? 0).toDouble(),
      questProgress: data['questProgress'] ?? 'わがままボディーモード',
      currentEnemy: data['currentEnemy'] ?? '大虎',
      friends: List<String>.from(data['friends'] ?? []),
    );
  }

  String? getBadgeImage() {
    if (streak >= 500) return 'assets/images/redDiamondBadge.png';
    if (streak >= 400) return 'assets/images/blueDiamondBadge.png';
    if (streak >= 300) return 'assets/images/diamondBadge.png';
    if (streak >= 200) return 'assets/images/emeraldBadge.png';
    if (streak >= 100) return 'assets/images/rainbowBadge.png';
    if (streak >= 50) return 'assets/images/goldBadge.png';
    if (streak >= 10) return 'assets/images/silverBadge.png';
    if (streak >= 1) return 'assets/images/bronzeBadge.png';
    return null;
  }

  String getGlowClass() {
    if (streak >= 800) return 'gold';
    if (streak >= 700) return 'silver';
    if (streak >= 600) return 'bronze';
    return '';
  }
}

class FriendCountPage extends StatefulWidget {
  const FriendCountPage({super.key});

  @override
  State<FriendCountPage> createState() => _FriendCountPageState();
}

class _FriendCountPageState extends State<FriendCountPage> {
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

  final TextEditingController _searchController = TextEditingController();
  final UserSafetyService _userSafetyService = UserSafetyService();
  List<FriendModel> _allFriends = [];
  List<FriendModel> _filteredFriends = [];
  Set<String> _blockedUserIds = {};

  // ★ 修正：選択状態の管理
  FriendModel? _selectedFriend;
  Rect? _selectedItemRect;

  bool _isLoading = true;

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
    _loadFriends();
    _searchController.addListener(_onSearchChanged);
    _searchController.addListener(() {
      setState(() {});
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<FriendModel> _applySearchFilter(List<FriendModel> friends) {
    final query = _searchController.text.toLowerCase();
    if (query.isEmpty) {
      return List.from(friends);
    }

    return friends.where((friend) {
      return friend.nickname.toLowerCase().contains(query) ||
          friend.friendId.toLowerCase().contains(query);
    }).toList();
  }

  void _onSearchChanged() {
    setState(() {
      _filteredFriends = _applySearchFilter(_allFriends);
    });
  }

  Future<void> _loadBlockedUserIds() async {
    if (FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser ==
        null) {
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
          _selectedFriend != null &&
          blockedUserIds.contains(_selectedFriend!.uid);

      if (!mounted) return;

      setState(() {
        _blockedUserIds = blockedUserIds;
        _allFriends = visibleFriends;
        _filteredFriends = _applySearchFilter(visibleFriends);
        if (shouldCloseDetail) {
          _selectedFriend = null;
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
      if (_selectedFriend?.uid == blockedUid) {
        _selectedFriend = null;
        _selectedItemRect = null;
      }
    });
  }

  Future<void> _loadFriends() async {
    setState(() => _isLoading = true);

    try {
      await _loadBlockedUserIds();

      final user = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      if (user == null) return;

      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).get();

      final friendUids = List<String>.from(doc.data()?['friends'] ?? []);
      final friends = <FriendModel>[];

      for (final friendUid in friendUids) {
        if (_blockedUserIds.contains(friendUid)) {
          continue;
        }

        try {
          final friendDoc = await FirebaseFirestore.instanceFor(
            app: Firebase.app('app'),
          ).collection('users').doc(friendUid).get();

          if (friendDoc.exists) {
            friends.add(
              FriendModel.fromFirestore(friendUid, friendDoc.data()!),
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
      debugPrint('フレンド一覧取得エラー: $e');
      setState(() => _isLoading = false);
    }
  }

  // ★ 追加：ユーザー選択
  void _selectFriend(FriendModel friend, GlobalKey itemKey) {
    final RenderBox? renderBox =
        itemKey.currentContext?.findRenderObject() as RenderBox?;

    if (renderBox != null) {
      final position = renderBox.localToGlobal(Offset.zero);
      final size = renderBox.size;

      setState(() {
        _selectedFriend = friend;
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
      _selectedFriend = null;
      _selectedItemRect = null;
    });
  }

  Future<void> _removeFriend(String friendUid) async {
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
        if (_selectedFriend?.uid == friendUid) {
          _selectedFriend = null;
          _selectedItemRect = null;
        }
      });

      if (!mounted) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('needIconRecheck', true);
      if (!mounted) return;
      showTopPopup(context, 'フレンドを削除しました');

      if (_allFriends.isEmpty) {
        Future.delayed(const Duration(seconds: 1), () {
          if (mounted) Navigator.of(context).pop();
        });
      }
    } catch (e) {
      debugPrint('フレンド削除エラー: $e');
      if (mounted) showTopPopup(context, '削除に失敗しました');
    }
  }

  Color _getGlowColor(String glowClass) {
    switch (glowClass) {
      case 'gold':
        return const Color(0xFFFFD700);
      case 'silver':
        return const Color(0xFFC0C0C0);
      case 'bronze':
        return const Color(0xFFCD7F32);
      default:
        return Colors.transparent;
    }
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
                    Expanded(
                      child: _isLoading
                          ? const Center(child: CircularProgressIndicator())
                          : _filteredFriends.isEmpty
                          ? _buildEmptyState()
                          : _buildFriendList(),
                    ),
                  ],
                ),

                // ヘッダー（SafeArea内の最前面）
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: AppNameHeader(
                    title: 'フレンド数',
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
          if (_selectedFriend != null)
            Positioned.fill(
              child: _AnimatedUserDetailOverlay(
                friend: _selectedFriend!,
                startRect: _selectedItemRect,
                onClose: _closeUserDetail,
                onRemoveFriend: _removeFriend,
                currentUserId: FirebaseAuth.instanceFor(
                  app: Firebase.app('app'),
                ).currentUser?.uid,
                onBlocked: () {
                  if (_selectedFriend == null) {
                    return;
                  }
                  _handleBlockedUser(_selectedFriend!.uid);
                },
                onMessage: (message) => showTopPopup(context, message),
              ),
            ),
        ],
      ),
      bottomNavigationBar: AppBottomBarArea(
        currentIndex: -1,
        onTap: (index) async {
          if (index != -1) {
            Navigator.of(context).pushReplacement(
              NoAnimPageRoute(page: MainNavigationPage(initialIndex: index)),
            );
          }
        },
        showBanner: AppBannerVisibility.shouldShowForPageType(FriendCountPage),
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
                    FocusManager.instance.primaryFocus?.unfocus();
                  },
                )
              : null,
        ),
        onTapOutside: (_) {
          FocusManager.instance.primaryFocus?.unfocus();
        },
        onChanged: (value) {
          setState(() {});
        },
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Container(
        margin: const EdgeInsets.all(20),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.grey[200],
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          _searchController.text.isNotEmpty ? '該当するフレンドが見つかりません' : 'フレンドがいません',
          style: const TextStyle(fontSize: 16, color: Colors.grey),
        ),
      ),
    );
  }

  Widget _buildFriendList() {
    final size = MediaQuery.of(context).size;

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
        16,
        0,
        16,
        AppPageInsets.scrollBottomPadding(
          context,
          showBanner: AppBannerVisibility.shouldShowForPageType(
            FriendCountPage,
          ),
          extra: 24,
        ),
      ),
      itemCount: _filteredFriends.length,
      itemBuilder: (context, index) {
        final friend = _filteredFriends[index];
        final isSelected = _selectedFriend?.uid == friend.uid;
        final glowColor = _getGlowColor(friend.getGlowClass());
        final itemKey = GlobalKey();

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
                child: _buildFriendCard(friend, isSelected, glowColor, itemKey),
              ),
            ],
          ),
        );
      },
    );
  }

  // ★ この関数をクラス内に追加してください
  double _calculateUserCardWidth(Size size) {
    // FriendApplicationと完全に同じ計算式
    final horizontalPadding = size.width * 0.0256 * 2; // 左右のパディング
    final iconButtonWidth = _clamp(size.width * 0.0769, 30, 60); // IconButton幅
    return size.width - horizontalPadding - iconButtonWidth;
  }

  Widget _buildFriendCard(
    FriendModel friend,
    bool isSelected,
    Color glowColor,
    GlobalKey itemKey,
  ) {
    final size = MediaQuery.of(context).size;

    return GestureDetector(
      key: itemKey,
      onTap: () => _selectFriend(friend, itemKey),
      child: Container(
        width: _calculateUserCardWidth(size), // ★ FriendApplicationと同じ幅計算を使用
        margin: const EdgeInsets.only(bottom: 12),
        padding: EdgeInsets.all(size.width * 0.0308),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFFFD966) : Colors.grey[300],
          borderRadius: BorderRadius.circular(size.width * 0.0205),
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
                    spreadRadius: 4,
                  ),
                ]
              : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // ★ 1番目：ボタンとアイコンの列（FriendApplicationと同じ構造）
            Column(
              children: [
                _buildDeleteButton(friend.uid, size), // ★ sizeを渡す
                SizedBox(height: size.height * 0.005),
                ClipOval(
                  child: Image.asset(
                    friend.iconURL,
                    width: size.width * 0.2051,
                    height: size.width * 0.2051,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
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
                  // ★ 修正：常に同じ高さのSizedBoxを配置
                  SizedBox(
                    height: _clamp(30, size.width * 0.1026, 100),
                    child: friend.comment.trim().isNotEmpty
                        ? SpeechBubble(
                            text: friend.comment,
                            maxWidth: double.infinity,
                            bubbleHeight: _clamp(30, size.width * 0.1026, 100),
                            upwardOffset: 0,
                          )
                        : const SizedBox.shrink(), // ★ コメントなしでも同じ高さを確保
                  ),

                  SizedBox(height: size.height * 0.03),

                  // 名前表示（位置が固定される）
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
            backgroundColor: const Color(0xFFFF4D4D), // 赤色背景
            foregroundColor: Colors.white, // 白文字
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
}

// ★★★ 以下を追加 ★★★

// アニメーション付きオーバーレイ
class _AnimatedUserDetailOverlay extends StatefulWidget {
  final FriendModel friend;
  final Rect? startRect;
  final VoidCallback onClose;
  final Function(String) onRemoveFriend;
  final String? currentUserId;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;

  const _AnimatedUserDetailOverlay({
    required this.friend,
    required this.startRect,
    required this.onClose,
    required this.onRemoveFriend,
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
                        friend: widget.friend,
                        onRemoveFriend: widget.onRemoveFriend,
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
  final FriendModel friend;
  final Function(String) onRemoveFriend;
  final String? currentUserId;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;

  const _UserDetailCard({
    required this.friend,
    required this.onRemoveFriend,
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

      for (final friendUid in widget.friend.friends) {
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
    final showSafetyActions =
        widget.currentUserId != null &&
        widget.friend.uid != widget.currentUserId;

    // ★ 実際のフレンド数を使用
    final displayCount = _actualFriendCount ?? widget.friend.friends.length;
    final showButton = (_actualFriendCount ?? 0) > 0;

    // ★ 完全制覇の場合の特別スタイル用フラグ
    final isComplete = _isCompleteStatus(
      widget.friend.questProgress,
      widget.friend.currentEnemy,
    );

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
                              widget.friend.iconURL,
                              width: width * 0.2051,
                              height: width * 0.2051,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                        SizedBox(width: width * 0.0256),
                        if (widget.friend.comment.isNotEmpty)
                          Expanded(
                            child: SizedBox(
                              width: _clamp(150, width * 0.5128, 2000),
                              height: _clamp(30, width * 0.1026, 100),
                              child: SpeechBubble(
                                text: widget.friend.comment,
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
                                '${widget.friend.nickname} さんの詳細',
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
                            targetUid: widget.friend.uid,
                            targetDisplayName: widget.friend.nickname,
                            onBlocked: widget.onBlocked,
                            onMessage: widget.onMessage,
                          ),
                        ],
                      ],
                    ),
                    SizedBox(height: itemSpacing * 2),

                    Text(
                      'フレンドID：${widget.friend.friendId}',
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
                          Text('レベル：Lv.${widget.friend.level}'),
                          Text(
                            '累計消費カロリー：${widget.friend.totalCalories.toStringAsFixed(2)} kcal',
                          ),
                          // ★ 修正：完全制覇の場合は特別なスタイルを適用
                          _buildStatusText(
                            'クエスト戦闘状況：',
                            _getQuestProgressDisplay(
                              widget.friend.questProgress,
                            ),
                            isComplete,
                          ),

                          _buildStatusText(
                            '現在戦っている敵：',
                            _getCurrentEnemyDisplay(widget.friend.currentEnemy),
                            isComplete,
                          ),

                          // ★ 修正：継続日数 + バッジ画像
                          Row(
                            children: [
                              Text('筋トレ継続日数：${widget.friend.streak} 日'),
                              if (_getBadgeImage(
                                widget.friend.streak,
                              ).isNotEmpty) ...[
                                SizedBox(width: width * 0.0256),
                                Image.asset(
                                  'assets/${_getBadgeImage(widget.friend.streak)}',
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
                                            targetUserId: widget.friend.uid,
                                            targetNickname:
                                                widget.friend.nickname,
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
