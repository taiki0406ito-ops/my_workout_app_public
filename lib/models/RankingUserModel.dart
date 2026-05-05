class RankingUser {
  final String uid;
  final String nickname;
  final String iconURL;
  final double totalCalories;
  final String comment;
  final int trainingDays;
  final List<String> friends;
  final List<String> friendRequests;
  final List<String> friendRequestsSent;
  final String friendId;
  final int level;
  final String? questProgress;
  final String? currentEnemy;

  RankingUser({
    required this.uid,
    required this.nickname,
    required this.iconURL,
    required this.totalCalories,
    this.comment = '',
    this.trainingDays = 0,
    this.friends = const [],
    this.friendRequests = const [],
    this.friendRequestsSent = const [],
    required this.friendId,
    this.level = 1,
    this.questProgress,
    this.currentEnemy,
  });

  factory RankingUser.fromFirestore(String uid, Map<String, dynamic> data) {
    return RankingUser(
      uid: uid,
      nickname: data['nickname'] ?? '匿名ユーザー',
      iconURL: data['iconURL'] ?? 'assets/images/icon1.png',
      totalCalories: (data['totalCalories'] ?? 0).toDouble(),
      comment: data['comment'] ?? '',
      trainingDays: data['trainingDays'] ?? 0,
      friends: List<String>.from(data['friends'] ?? []),
      friendRequests: List<String>.from(data['friendRequests'] ?? []),
      friendRequestsSent: List<String>.from(data['friendRequestsSent'] ?? []),
      friendId: data['friendId'] ?? '',
      level: data['level'] ?? 1,
      questProgress: data['questProgress'] as String?,  // nullableで取得
      currentEnemy: data['currentEnemy'] as String?,    // nullableで取得
    );
  }

  // バッジ画像の取得
  String? getBadgeImage() {
    if (trainingDays >= 300) return 'assets/images/daiamondBadge.png';
    if (trainingDays >= 200) return 'assets/images/emeraldBadge.png';
    if (trainingDays >= 100) return 'assets/images/rainbowBadge.png';
    if (trainingDays >= 50) return 'assets/images/goldBadge.png';
    if (trainingDays >= 10) return 'assets/images/silverBadge.png';
    if (trainingDays >= 1) return 'assets/images/bronzeBadge.png';
    return null;
  }

  // グロー効果のクラス名
  String? getGlowClass() {
    if (trainingDays >= 800) return 'gold';
    if (trainingDays >= 700) return 'silver';
    if (trainingDays >= 600) return 'bronze';
    return null;
  }
}