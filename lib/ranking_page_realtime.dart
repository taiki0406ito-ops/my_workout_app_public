import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/RankingUserModel.dart';
import 'package:firebase_core/firebase_core.dart';

/// リアルタイム更新対応のRankingPage
class RankingPageRealtime extends StatefulWidget {
  const RankingPageRealtime({super.key});

  @override
  State<RankingPageRealtime> createState() => _RankingPageRealtimeState();
}

class _RankingPageRealtimeState extends State<RankingPageRealtime> {
  final FirebaseFirestore _firestore = FirebaseFirestore.instanceFor(app: Firebase.app('app'));
  final FirebaseAuth _auth = FirebaseAuth.instanceFor(app: Firebase.app('app'));
  
  String _currentView = 'none';
  String? _selectedUserId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ランキング（リアルタイム）'),
        centerTitle: true,
      ),
      body: Column(
        children: [
          _buildRankingButtons(),
          Expanded(
            child: _buildRankingStream(),
          ),
        ],
      ),
    );
  }

  Widget _buildRankingButtons() {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _toggleRanking('all'),
                  style: _getButtonStyle('all'),
                  child: const Text('総累計ランキング'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _toggleRanking('friend'),
                  style: _getButtonStyle('friend'),
                  child: const Text('フレンドランキング'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _toggleRanking('month'),
                  style: _getButtonStyle('month'),
                  child: const Text('月間ランキング'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _toggleRanking('week'),
                  style: _getButtonStyle('week'),
                  child: const Text('週間ランキング'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _toggleRanking('daily'),
                  style: _getButtonStyle('daily'),
                  child: const Text('今日のランキング'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  ButtonStyle _getButtonStyle(String view) {
    final isActive = _currentView == view;
    return ElevatedButton.styleFrom(
      backgroundColor: isActive ? const Color(0xFFFFF8DC) : const Color(0xFFF5F5F5),
      foregroundColor: Colors.black,
      side: BorderSide(
        color: isActive ? const Color(0xFFFFD700) : Colors.black,
        width: 2,
      ),
    );
  }

  void _toggleRanking(String view) {
    setState(() {
      if (_currentView == view) {
        _currentView = 'none';
        _selectedUserId = null;
      } else {
        _currentView = view;
        _selectedUserId = null;
      }
    });
  }

  Widget _buildRankingStream() {
    if (_currentView == 'none') {
      return const SizedBox.shrink();
    }

    return StreamBuilder<QuerySnapshot>(
      stream: _getRankingStream(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Text('エラー: ${snapshot.error}'),
          );
        }

        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(
            child: CircularProgressIndicator(),
          );
        }

        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return const Center(
            child: Text('データがありません'),
          );
        }

        // データを処理
        final users = _processRankingData(snapshot.data!.docs);

        return SingleChildScrollView(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Text(
                  _getRankingTitle(),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              ListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: users.length,
                itemBuilder: (context, index) {
                  final user = users[index];
                  return _buildRankingItem(user, index + 1);
                },
              ),
              if (_selectedUserId != null)
                _buildUserDetail(_selectedUserId!),
            ],
          ),
        );
      },
    );
  }

  Stream<QuerySnapshot> _getRankingStream() {
    switch (_currentView) {
      case 'all':
        // ✅ 修正: isDescending → descending
        return _firestore
            .collection('users')
            .where('totalCalories', isGreaterThan: 0)
            .orderBy('totalCalories', descending: true) // ← ここを修正！
            .limit(10)
            .snapshots();
      case 'daily':
      case 'week':
      case 'month':
      case 'friend':
        return _firestore.collection('users').snapshots();
      default:
        return const Stream.empty();
    }
  }

  List<RankingUser> _processRankingData(List<QueryDocumentSnapshot> docs) {
    final users = <RankingUser>[];
    final now = DateTime.now();
    
    String? filterKey;
    if (_currentView == 'daily') {
      filterKey = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    } else if (_currentView == 'month') {
      filterKey = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    } else if (_currentView == 'week') {
      filterKey = _getWeekStartDate(now);
    }

    for (var doc in docs) {
      final data = doc.data() as Map<String, dynamic>;
      double calories;

      if (_currentView == 'all') {
        calories = (data['totalCalories'] ?? 0).toDouble();
      } else if (_currentView == 'daily') {
        final dailyCalories = data['dailyCalories'] as Map<String, dynamic>?;
        calories = (dailyCalories?[filterKey] ?? 0).toDouble();
      } else if (_currentView == 'month') {
        final monthlyCalories = data['monthlyCalories'] as Map<String, dynamic>?;
        calories = (monthlyCalories?[filterKey] ?? 0).toDouble();
      } else if (_currentView == 'week') {
        final weeklyCalories = data['weeklyCalories'] as Map<String, dynamic>?;
        calories = (weeklyCalories?[filterKey] ?? 0).toDouble();
      } else {
        continue;
      }

      if (calories > 0) {
        final user = RankingUser.fromFirestore(doc.id, data);
        users.add(RankingUser(
          uid: user.uid,
          nickname: user.nickname,
          iconURL: user.iconURL,
          totalCalories: calories,
          comment: user.comment,
          trainingDays: user.trainingDays,
          friends: user.friends,
          friendRequests: user.friendRequests,
          friendRequestsSent: user.friendRequestsSent,
          friendId: user.friendId,
          level: user.level,
          questProgress: user.questProgress,
          currentEnemy: user.currentEnemy,
        ));
      }
    }

    users.sort((a, b) => b.totalCalories.compareTo(a.totalCalories));
    return users.take(10).toList();
  }

  String _getWeekStartDate(DateTime date) {
    final day = date.weekday;
    final diff = 1 - day;
    final weekStart = date.add(Duration(days: diff));
    return '${weekStart.year}-${weekStart.month.toString().padLeft(2, '0')}-${weekStart.day.toString().padLeft(2, '0')}';
  }

  String _getRankingTitle() {
    switch (_currentView) {
      case 'all':
        return '総累計消費カロリーランキング';
      case 'friend':
        return 'フレンド累計消費カロリーランキング';
      case 'month':
        return '月間累計消費カロリーランキング';
      case 'week':
        return '週間累計消費カロリーランキング';
      case 'daily':
        return '今日の累計消費カロリーランキング';
      default:
        return '';
    }
  }

  Widget _buildRankingItem(RankingUser user, int rank) {
    final myUid = _auth.currentUser?.uid;
    final isSelected = _selectedUserId == user.uid;
    final alreadySent = user.friendRequestsSent.contains(myUid);
    final isRequester = user.friendRequests.contains(myUid);
    final isFriend = user.friends.contains(myUid);
    final showButton = !alreadySent && !isRequester && !isFriend && user.uid != myUid;

    return GestureDetector(
      onTap: () {
        setState(() {
          if (_selectedUserId == user.uid) {
            _selectedUserId = null;
          } else {
            _selectedUserId = user.uid;
          }
        });
      },
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFFFD966) : Colors.grey[300],
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? const Color(0xFFFFD966) : Colors.grey[700]!,
            width: 2,
          ),
        ),
        child: Row(
          children: [
            _buildRankBadge(rank),
            const SizedBox(width: 12),
            Column(
              children: [
                if (showButton)
                  SizedBox(
                    height: 24,
                    child: ElevatedButton(
                      onPressed: () => _sendFriendRequest(user.uid),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: Size.zero,
                      ),
                      child: const Text(
                        'フレンド申請',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  )
                else
                  const SizedBox(height: 24),
                const SizedBox(height: 4),
                CachedNetworkImage(
                  imageUrl: user.iconURL,
                  width: 60,
                  height: 60,
                  imageBuilder: (context, imageProvider) => Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      image: DecorationImage(
                        image: imageProvider,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                  placeholder: (context, url) => const CircularProgressIndicator(),
                  errorWidget: (context, url, error) => const Icon(Icons.error),
                ),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (user.comment.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.all(8),
                      margin: const EdgeInsets.only(bottom: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0F0F0),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(user.comment),
                    ),
                  Text(
                    '名前：${user.nickname}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    '${user.totalCalories.toStringAsFixed(2)} kcal',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRankBadge(int rank) {
    String? crownImage;
    if (rank == 1) crownImage = 'assets/images/rankingIcon1.png';
    if (rank == 2) crownImage = 'assets/images/rankingIcon2.png';
    if (rank == 3) crownImage = 'assets/images/rankingIcon3.png';

    if (crownImage != null) {
      return Image.asset(crownImage, width: 30, height: 30);
    }

    return SizedBox(
      width: 30,
      height: 30,
      child: Center(
        child: Text(
          '$rank',
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget _buildUserDetail(String uid) {
    return StreamBuilder<DocumentSnapshot>(
      stream: _firestore.collection('users').doc(uid).snapshots(),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        // ✅ 修正: null チェックを追加
        final data = snapshot.data?.data() as Map<String, dynamic>?;
        
        if (data == null) {
          return const Center(child: Text('ユーザーデータが見つかりません'));
        }

        final user = RankingUser.fromFirestore(uid, data);

        return Container(
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFFC9C4C4),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.grey),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CachedNetworkImage(
                    imageUrl: user.iconURL,
                    width: 80,
                    height: 80,
                    imageBuilder: (context, imageProvider) => Container(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        image: DecorationImage(
                          image: imageProvider,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                    placeholder: (context, url) => const CircularProgressIndicator(),
                    errorWidget: (context, url, error) => const Icon(Icons.error),
                  ),
                  const SizedBox(width: 12),
                  if (user.comment.isNotEmpty)
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF0F0F0),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(user.comment),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '${user.nickname} さんの詳細',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text('ID：${user.friendId}'),
              const Divider(),
              Text('レベル：Lv.${user.level}'),
              Text('累計消費カロリー：${user.totalCalories} kcal'),
              Text('クエスト戦闘状況：${user.questProgress ?? "わがままボディーモード"}'),
              Text('現在戦っている敵：${user.currentEnemy ?? "大虎"}'),
              Text('継続日数：${user.trainingDays} 日'),
              if (user.friends.isNotEmpty)
                ElevatedButton(
                  onPressed: () {
                    // フレンド詳細ページへ遷移
                  },
                  child: Text('フレンド数：${user.friends.length} 人'),
                )
              else
                const Text('フレンド数：0 人'),
            ],
          ),
        );
      },
    );
  }

  Future<void> _sendFriendRequest(String friendUid) async {
    final myUid = _auth.currentUser?.uid;
    if (myUid == null) return;

    try {
      final myRef = _firestore.collection('users').doc(myUid);
      final friendRef = _firestore.collection('users').doc(friendUid);

      final myDoc = await myRef.get();
      final myNickname = myDoc.data()?['nickname'] ?? '名無し';

      await friendRef.collection('notifications').add({
        'message': '$myNicknameさんからフレンド承認依頼が届きました',
        'timestamp': DateTime.now().millisecondsSinceEpoch,
        'fromUid': myUid,
        'type': 'friend_request',
      });

      await myRef.update({
        'friendRequestsSent': FieldValue.arrayUnion([friendUid]),
      });

      await friendRef.update({
        'friendRequests': FieldValue.arrayUnion([myUid]),
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('フレンド申請を送信しました')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('エラー: $e')),
        );
      }
    }
  }
}