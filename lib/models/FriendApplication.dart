import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../main.dart';
import '../../models/userDetail.dart';
import '../widgets/speech_bubble.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:provider/provider.dart';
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

// 2. メインページ
class FriendApplicationPage extends StatefulWidget {
  const FriendApplicationPage({super.key});

  @override
  State<FriendApplicationPage> createState() => _FriendApplicationPageState();
}

class _FriendApplicationPageState extends State<FriendApplicationPage> {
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

  void _checkAndNavigateIfEmpty() {
    Future.delayed(const Duration(milliseconds: 800), () {
      if (!mounted) return;

      // リストが空になったかチェック
      if (_allUsers.isEmpty) {
        // ★ NavIndexを0（IndexPage）に設定
        context.read<NavIndex>().setIndex(0);

        // ★ rootまで戻る（MainNavigationPageまで）
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    });
  }

  // 選択されたユーザー情報
  String? _selectedUserUid;
  Rect? _selectedItemRect;
  GlobalKey? _selectedItemKey;

  final TextEditingController _searchController = TextEditingController();
  final UserSafetyService _userSafetyService = UserSafetyService();

  List<FriendApplicationUser> _allUsers = [];
  List<FriendApplicationUser> _filteredUsers = [];
  Set<String> _blockedUserIds = {};
  bool _isLoading = true;
  bool _isSearchActive = false;

  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _myUserSub;
  String _lastSentKey = ''; // 無駄な再取得を減らす用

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
    _restoreState();
    _searchController.addListener(_onSearchChanged);
    _startListeningMyUserDoc(); // ✅ ここでリアルタイム購読開始
  }

  @override
  void dispose() {
    _myUserSub?.cancel(); // ✅ 必須
    _searchController.dispose();
    super.dispose();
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

      if (!mounted) return;

      setState(() {
        _blockedUserIds = blockedUserIds;
        _allUsers = _allUsers
            .where((user) => !blockedUserIds.contains(user.uid))
            .toList();
        _applySearchFilter();
        if (_selectedUserUid != null &&
            blockedUserIds.contains(_selectedUserUid)) {
          _selectedUserUid = null;
          _selectedItemRect = null;
          _selectedItemKey = null;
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
      _allUsers.removeWhere((u) => u.uid == blockedUid);
      _filteredUsers.removeWhere((u) => u.uid == blockedUid);
      if (_selectedUserUid == blockedUid) {
        _selectedUserUid = null;
        _selectedItemRect = null;
        _selectedItemKey = null;
      }
    });
  }

  /// ✅ 自分の users/{uid} を購読して friendRequestsSent が変わったら一覧更新
  void _startListeningMyUserDoc() {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) {
      setState(() => _isLoading = false);
      return;
    }

    setState(() => _isLoading = true);

    _myUserSub = FirebaseFirestore.instanceFor(app: Firebase.app('app'))
        .collection('users')
        .doc(user.uid)
        .snapshots()
        .listen(
          (snap) async {
            final data = snap.data();
            if (data == null) {
              if (!mounted) return;
              setState(() {
                _allUsers = [];
                _filteredUsers = [];
                _isLoading = false;
              });
              return;
            }

            final sent = List<String>.from(
              data['friendRequestsSent'] ?? const [],
            );
            final sentKey = sent.join(',');

            // ✅ 変更が無いのに毎回 fetch しない（検索文字が変わった時は _onSearchChanged が動く）
            if (sentKey == _lastSentKey && !_isLoading) {
              return;
            }
            _lastSentKey = sentKey;

            await _loadBlockedUserIds();

            // ✅ 相手ユーザー情報を取得（順番保持したいなら sent の順で）
            final users = await _fetchUsersByUids(sent);

            if (!mounted) return;

            setState(() {
              _allUsers = users;
              _applySearchFilter(); // ✅ 検索状態を維持して filtered を再構築
              _isLoading = false;
            });

            // ✅ 選択中のユーザーが消えたら Overlay を閉じる
            if (_selectedUserUid != null &&
                !_filteredUsers.any((u) => u.uid == _selectedUserUid)) {
              setState(() {
                _selectedUserUid = null;
                _selectedItemRect = null;
                _selectedItemKey = null;
              });
            }
          },
          onError: (e) {
            debugPrint('users/{me} snapshots error: $e');
            if (!mounted) return;
            setState(() => _isLoading = false);
          },
        );
  }

  /// ✅ UID配列から users を取得して FriendApplicationUser を作る
  /// - ここで「存在しないユーザーを friendRequestsSent から消す」のは
  ///   rules的に弾かれやすいので、このページでは“スキップ”のみ推奨
  Future<List<FriendApplicationUser>> _fetchUsersByUids(
    List<String> uids,
  ) async {
    final List<FriendApplicationUser> users = [];

    for (final uid in uids) {
      if (_blockedUserIds.contains(uid)) {
        continue;
      }

      try {
        final doc = await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(uid).get();
        if (!doc.exists || doc.data() == null) {
          continue;
        }
        users.add(FriendApplicationUser.fromFirestore(uid, doc.data()!));
      } catch (e) {
        debugPrint('ユーザー取得エラー($uid): $e');
      }
    }

    return users;
  }

  Future<void> _restoreState() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    final lastUid = prefs.getString('lastUserApplicationDetail_${user.uid}');
    final isVisible =
        prefs.getBool('userApplicationVisible_${user.uid}') ?? false;

    if (lastUid != null && isVisible) {
      setState(() => _selectedUserUid = lastUid);
    }
  }

  void _onSearchChanged() {
    setState(() {
      _applySearchFilter();
    });
  }

  void _applySearchFilter() {
    final query = _searchController.text.toLowerCase().trim();
    _isSearchActive = query.isNotEmpty;

    if (query.isEmpty) {
      _filteredUsers = _allUsers;
    } else {
      _filteredUsers = _allUsers.where((u) {
        return u.nickname.toLowerCase().contains(query) ||
            u.friendId.toLowerCase().contains(query);
      }).toList();
    }
  }

  void _toggleUserDetail(String uid, GlobalKey itemKey) {
    if (_selectedUserUid == uid) {
      setState(() {
        _selectedUserUid = null;
        _selectedItemRect = null;
        _selectedItemKey = null;
      });
      return;
    }

    final RenderBox? renderBox =
        itemKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;

    final position = renderBox.localToGlobal(Offset.zero);
    final size = renderBox.size;

    setState(() {
      _selectedUserUid = uid;
      _selectedItemRect = Rect.fromLTWH(
        position.dx,
        position.dy,
        size.width,
        size.height,
      );
      _selectedItemKey = itemKey;
    });
  }

  /// ✅ Functions cancelFriendRequest を呼ぶ（あなたのコードそのまま）
  Future<void> _cancelFriendRequest(String friendUid) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      final fn = FirebaseFunctions.instanceFor(
        app: Firebase.app('app'),
        region: 'us-central1',
      ).httpsCallable('cancelFriendRequest');

      await fn.call({'toUid': friendUid});

      // ✅ 体感のため即消す（最終的には snapshots が追随して整合する）
      if (mounted) {
        setState(() {
          _allUsers.removeWhere((u) => u.uid == friendUid);
          _applySearchFilter();
          if (_selectedUserUid == friendUid) _selectedUserUid = null;
        });
        showTopPopup(context, 'フレンド申請を取り消しました');

        // ★ 追加（特定のイベントはないのでカスタムイベントで記録）
        await AnalyticsService().logEvent('friend_request_cancelled');

        // ★★★ ここに追加 ★★★
        _checkAndNavigateIfEmpty();
      }
    } catch (e, st) {
      debugPrint('申請取消エラー: $e');
      debugPrint('$st');
      if (!mounted) return;
      showTopPopup(context, '申請の取り消しに失敗しました');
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
        children: [
          SafeArea(
            child: Stack(
              children: [
                Column(
                  children: [
                    SizedBox(height: _calculateHeaderHeight(context)),
                    _buildSearchBar(),
                    Expanded(
                      child: _isLoading
                          ? const Center(child: CircularProgressIndicator())
                          : _filteredUsers.isEmpty
                          ? _buildEmptyState()
                          : _buildUserList(),
                    ),
                  ],
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: AppNameHeader(
                    title: 'フレンド申請中のユーザー',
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
          if (_selectedUserUid != null)
            Positioned.fill(
              child: _AnimatedUserDetailOverlay(
                user: _filteredUsers.firstWhere(
                  (u) => u.uid == _selectedUserUid,
                ),
                startRect: _selectedItemRect,
                currentUserId: FirebaseAuth.instanceFor(
                  app: Firebase.app('app'),
                ).currentUser?.uid,
                onBlocked: () {
                  if (_selectedUserUid == null) {
                    return;
                  }
                  _handleBlockedUser(_selectedUserUid!);
                },
                onMessage: (message) => showTopPopup(context, message),
                onClose: () {
                  setState(() {
                    _selectedUserUid = null;
                    _selectedItemRect = null;
                  });
                },
              ),
            ),
        ],
      ),
      bottomNavigationBar: AppBottomBarArea(
        currentIndex: -1,
        onTap: (index) {
          if (index != -1) {
            Navigator.of(context).pop(index);
          }
        },
        showBanner: AppBannerVisibility.shouldShowForPageType(
          FriendApplicationPage,
        ),
      ),
    );
  }

  double _calculateUserCardWidth(Size size) {
    final horizontalPadding = size.width * 0.0256 * 2;
    final iconButtonWidth = _clamp(size.width * 0.0769, 30, 60);
    return size.width - horizontalPadding - iconButtonWidth;
  }

  double _calculateHeaderHeight(BuildContext context) {
    return AppNameHeader.calculateHeight(context, showSettings: false);
  }

  Widget _buildSearchBar() {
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
                    setState(() => _applySearchFilter());
                    FocusManager.instance.primaryFocus?.unfocus();
                  },
                )
              : null,
        ),
        onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        onChanged: (_) => setState(() => _applySearchFilter()),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Text(
        _isSearchActive ? '該当するユーザーが見つかりません' : 'フレンド申請中のユーザーはいません',
        style: const TextStyle(fontSize: 16, color: Colors.grey),
      ),
    );
  }

  Widget _buildUserList() {
    final size = MediaQuery.of(context).size;

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
        16,
        0,
        16,
        AppPageInsets.scrollBottomPadding(
          context,
          showBanner: AppBannerVisibility.shouldShowForPageType(
            FriendApplicationPage,
          ),
          extra: 24,
        ),
      ),
      itemCount: _filteredUsers.length,
      itemBuilder: (context, index) {
        final user = _filteredUsers[index];
        final isSelected = _selectedUserUid == user.uid;

        // ⚠️ 今のままだと毎buildで GlobalKey が新規生成され、rect取得がズレることがあります。
        // まずは最小変更としてこのまま。必要なら「uid→GlobalKey のMap」で安定化できます。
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
              Flexible(child: _buildUserCard(user, isSelected, itemKey, size)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCancelButton(VoidCallback onPressed) {
    final w = MediaQuery.of(context).size.width;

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
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            padding: EdgeInsets.symmetric(horizontal: paddingH, vertical: 0),
            minimumSize: Size(minWidth, height),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
            side: BorderSide(color: Colors.black, width: borderW),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
            ),
            backgroundColor: const Color(0xFFFFDDDD),
            foregroundColor: Colors.red,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              '申請取り消し',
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

  Widget _buildUserCard(
    FriendApplicationUser user,
    bool isSelected,
    GlobalKey itemKey,
    Size size,
  ) {
    final glowColor = _getGlowColor(user.glowClass);

    return GestureDetector(
      key: itemKey,
      onTap: () => _toggleUserDetail(user.uid, itemKey),
      child: Container(
        width: _calculateUserCardWidth(size),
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
            Column(
              children: [
                _buildCancelButton(() => _cancelFriendRequest(user.uid)),
                SizedBox(height: size.height * 0.005),
                ClipOval(
                  child: Image.asset(
                    user.iconURL,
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
            SizedBox(width: size.width * 0.0769, height: size.width * 0.0769),
            SizedBox(width: size.width * 0.001),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: _clamp(30, size.width * 0.1026, 100),
                    child: user.comment.trim().isNotEmpty
                        ? SpeechBubble(
                            text: user.comment,
                            maxWidth: double.infinity,
                            bubbleHeight: _clamp(30, size.width * 0.1026, 100),
                            upwardOffset: 0,
                          )
                        : const SizedBox.shrink(),
                  ),
                  SizedBox(height: size.height * 0.03),
                  Container(
                    alignment: Alignment.center,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '名前：${user.nickname}',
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
}

class _AnimatedUserDetailOverlay extends StatefulWidget {
  final FriendApplicationUser user;
  final Rect? startRect;
  final VoidCallback onClose;
  final String? currentUserId;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;

  const _AnimatedUserDetailOverlay({
    required this.user,
    required this.startRect,
    required this.onClose,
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

// 以降（_UserDetailCard など）はあなたのコードそのまま
class _UserDetailCard extends StatefulWidget {
  final FriendApplicationUser user;
  final String? currentUserId;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;

  const _UserDetailCard({
    required this.user,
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

  bool _isCompleteStatus(String? questProgress, String? currentEnemy) {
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

  String _getQuestProgressDisplay(String? questProgress) {
    if (questProgress == '完全制覇') return '完全制覇';
    if (questProgress == null || questProgress.isEmpty) return 'わがままボディーモード';
    return questProgress;
  }

  String _getCurrentEnemyDisplay(String? currentEnemy) {
    if (currentEnemy == '完全制覇') return '完全制覇';
    if (currentEnemy == null || currentEnemy.isEmpty) return '大虎';
    return currentEnemy;
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final itemSpacing = MediaQuery.of(context).size.height * 0.015;
    final showSafetyActions =
        widget.currentUserId != null && widget.user.uid != widget.currentUserId;

    final displayCount = _actualFriendCount ?? widget.user.friends.length;
    final showButton = (_actualFriendCount ?? 0) > 0;

    final isComplete = _isCompleteStatus(
      widget.user.questProgress,
      widget.user.currentEnemy,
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
                              width: width * 0.5128,
                              height: width * 0.1026,
                              child: SpeechBubble(
                                text: widget.user.comment,
                                maxWidth: width * 0.5128,
                                bubbleHeight: width * 0.1026,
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
                    fontWeight: FontWeight.w800,
                    fontSize:
                        DefaultTextStyle.of(context).style.fontSize! * 1.2,
                    foreground: Paint()
                      ..shader = const LinearGradient(
                        colors: [
                          Color(0xFFFFF6C9),
                          Color(0xFFFFD44D),
                          Color(0xFFC78C00),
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
}
