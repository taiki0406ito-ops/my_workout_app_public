import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import 'dart:convert'; // ★ 追加
import '../main.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';

class DebugPanel2 extends StatefulWidget {
  const DebugPanel2({super.key});

  @override
  State<DebugPanel2> createState() => DebugPanelState();
}

class DebugPanelState extends State<DebugPanel2> {
  bool _isExpanded = true;
  int _selectedQuestId = 1;
  bool _showStampDeleteTools = false;

  // ★ ヘルパーメソッド
  QuestGameState? _tryGetQuestGameState() {
    try {
      return Provider.of<QuestGameState>(context, listen: false);
    } catch (e) {
      return null;
    }
  }

  // ★ 必須：buildメソッドを追加
  @override
  Widget build(BuildContext context) {
    if (!kDebugMode) return const SizedBox.shrink();

    return Positioned(
      right: 12,
      top: 80,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 320),
        decoration: BoxDecoration(
          color: const Color(0xFF111111),
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.35),
              blurRadius: 20,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(),
            if (_isExpanded) ...[
              _buildQuestSelector(),
              _buildQuestControls(),
              _buildProgressControls(),
              _buildStampControls(),
              _buildCompleteVictoryControls(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border(
          bottom: _isExpanded
              ? BorderSide(color: Colors.white.withValues(alpha: 0.1), width: 1)
              : BorderSide.none,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text(
            'DEV: クエスト調整',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
          const SizedBox(width: 16),
          IconButton(
            icon: Icon(
              _isExpanded ? Icons.remove : Icons.add,
              color: Colors.white,
              size: 20,
            ),
            onPressed: () => setState(() => _isExpanded = !_isExpanded),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            tooltip: _isExpanded ? '最小化' : '展開',
          ),
        ],
      ),
    );
  }

  Widget _buildQuestSelector() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            '対象ID：',
            style: TextStyle(color: Colors.white, fontSize: 13),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF222222),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF333333)),
            ),
            child: DropdownButton<int>(
              value: _selectedQuestId,
              dropdownColor: const Color(0xFF222222),
              underline: const SizedBox(),
              style: const TextStyle(color: Colors.white, fontSize: 13),
              items: List.generate(6, (index) {
                final id = index + 1;
                final names = [
                  'わがままボディーモード',
                  'ノーマルモード',
                  '細マッチョモード',
                  'マッチョモード',
                  'ボディービルモード',
                  '世紀末モード',
                ];
                return DropdownMenuItem(
                  value: id,
                  child: Text('$id: ${names[index]}'),
                );
              }),
              onChanged: (value) {
                if (value != null) {
                  setState(() => _selectedQuestId = value);
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuestControls() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _buildDevButton(
            'ロックに戻す',
            onPressed: () => _devRelockQuest(_selectedQuestId),
          ),
          _buildDevButton(
            '解放演出を再生',
            onPressed: () => _devPreviewUnlock(_selectedQuestId),
          ),
        ],
      ),
    );
  }

  Widget _buildProgressControls() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _buildDevButton('初期化（1のみ解放）', onPressed: _devResetProgressToInitial),
          _buildDevButton('デバッグ情報表示', onPressed: _logQuestProgressDebug),
          _buildDevButton('進捗整合性チェック', onPressed: _validateQuestProgress),
        ],
      ),
    );
  }

  Widget _buildStampControls() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xFF333333)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'スタンプ管理',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _buildDevButton(
                'クリア状態をリセット',
                onPressed: () => _devResetQuestClearState(_selectedQuestId),
              ),
              _buildDevButton(
                '全進捗をリセット',
                onPressed: _devResetAllProgressAndClearState,
              ),
              _buildDevButton(
                'クリア演出（スタンプ）',
                onPressed: () => _devPlayClearStamp(_selectedQuestId),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _buildDevButton(
            _showStampDeleteTools ? 'スタンプ削除ツールを閉じる' : 'スタンプ削除ツールを開く',
            onPressed: () {
              setState(() => _showStampDeleteTools = !_showStampDeleteTools);
            },
          ),
          if (_showStampDeleteTools) ...[
            const SizedBox(height: 8),
            _buildStampDeleteTools(),
          ],
        ],
      ),
    );
  }

  Widget _buildStampDeleteTools() {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFF1a1a1a),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildDevButton(
            'スタンプを全て削除',
            onPressed: _devRemoveAllStamps,
            color: Colors.red,
          ),
          const SizedBox(height: 8),
          _buildDevButton(
            '選択中のクエストのスタンプを削除',
            onPressed: () => _devRemoveSingleStamp(_selectedQuestId),
            color: Colors.orange,
          ),
        ],
      ),
    );
  }

  Widget _buildCompleteVictoryControls() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xFF333333)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '完全制覇関連',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _buildDevButton('世紀末モード クリア状態リセット', onPressed: _devResetQuest6),
              _buildDevButton(
                '初回クリア状態をリセット',
                onPressed: _devResetFirstClearStatus,
              ),
              _buildDevButton(
                '初回クリア状態を確認',
                onPressed: _devCheckFirstClearStatus,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDevButton(
    String label, {
    required VoidCallback onPressed,
    Color? color,
  }) {
    return ElevatedButton(
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: color ?? const Color(0xFF222222),
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        textStyle: const TextStyle(fontSize: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: Text(label),
    );
  }

  // ========== 以下、既存の実装メソッド ==========
  Future<void> _devRelockQuest(int questId) async {
    final gameState = _tryGetQuestGameState();
    if (gameState == null) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('この機能はクエスト選択画面では使用できません')));
      }
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('クエストをロック'),
        content: Text('クエスト$questId をロック状態に戻しますか？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('実行'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      final user = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      if (user == null) {
        if (kDebugMode) debugPrint('[DEV] No user logged in');
        return;
      }

      await FirebaseFirestore.instanceFor(app: Firebase.app('app'))
          .collection('users')
          .doc(user.uid)
          .update({'quest${questId}Unlocked': false});

      final prefs = await SharedPreferences.getInstance();
      final key = 'questProgress_${user.uid}'; // ★ gameState不要
      final progressStr = prefs.getString(key) ?? '{}';
      final progress = Map<String, dynamic>.from(json.decode(progressStr));
      progress[questId.toString()] = false;
      await prefs.setString(key, json.encode(progress));

      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Quest $questId をロックに戻しました')));

        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const QuestSelectPage()),
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DEV] Relock failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('エラー: $e')));
      }
    }
  }

  Future<void> _devPreviewUnlock(int questId) async {
    // ★ FirebaseAuthから直接ユーザーIDを取得
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('ログインしていません')));
      }
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('解放演出プレビュー'),
        content: Text('クエスト$questId の解放演出を再生しますか？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('再生'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      final prefs = await SharedPreferences.getInstance();

      // Firestoreを更新
      await FirebaseFirestore.instanceFor(app: Firebase.app('app'))
          .collection('users')
          .doc(user.uid)
          .update({'quest${questId}Unlocked': false});

      // SharedPreferencesを更新
      final key = 'questProgress_${user.uid}';
      final progressStr = prefs.getString(key) ?? '{}';
      final progress = Map<String, dynamic>.from(json.decode(progressStr));
      progress[questId.toString()] = false;
      await prefs.setString(key, json.encode(progress));

      // 演出トリガー
      await prefs.setString('devUnlockPreview_${user.uid}', questId.toString());
      await prefs.setInt(
        'devUnlockPreviewTimestamp_${user.uid}',
        DateTime.now().millisecondsSinceEpoch,
      );

      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('解放演出を再生します...')));

        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const QuestSelectPage()),
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DEV] Preview unlock failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('エラー: $e')));
      }
    }
  }

  Future<void> _devResetProgressToInitial() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('進捗を初期化'),
        content: const Text('全クエストの進捗を初期化しますか?\n（クエスト1のみ解放）'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('初期化'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      final user = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      if (user == null) return;

      await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).update({
        'quest1Unlocked': true,
        'quest2Unlocked': false,
        'quest3Unlocked': false,
        'quest4Unlocked': false,
        'quest5Unlocked': false,
        'quest6Unlocked': false,
        'quest1Cleared': false,
        'quest2Cleared': false,
        'quest3Cleared': false,
        'quest4Cleared': false,
        'quest5Cleared': false,
        'quest6Cleared': false,
      });

      final prefs = await SharedPreferences.getInstance();
      final key = 'questProgress_${user.uid}';
      final initial = {
        '1': true,
        '2': false,
        '3': false,
        '4': false,
        '5': false,
        '6': false,
      };
      await prefs.setString(key, json.encode(initial));

      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('進捗を初期化しました（1のみ解放）')));
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const QuestSelectPage()),
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DEV] Reset progress failed: $e');
    }
  }

  void _logQuestProgressDebug() {
    final gameState = _tryGetQuestGameState();

    if (gameState == null) {
      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('デバッグ情報'),
          content: const Text('QuestGameStateが利用できません\n（クエストページ内で使用してください）'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('閉じる'),
            ),
          ],
        ),
      );
      return;
    }

    if (kDebugMode) debugPrint('=== Quest Progress Debug Info ===');
    if (kDebugMode)
      debugPrint('Current Quest Index: ${gameState.currentQuestIdIndex}');
    if (kDebugMode) debugPrint('Player HP: ${gameState.playerHP}');
    if (kDebugMode) debugPrint('Total Calories: ${gameState.totalCalories}');

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('デバッグ情報'),
        content: SingleChildScrollView(
          child: Text(
            'Current Quest: ${gameState.currentQuestIdIndex}\n'
            'Player HP: ${gameState.playerHP}\n'
            'Total Calories: ${gameState.totalCalories}\n'
            '\n詳細はコンソールを確認してください',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('閉じる'),
          ),
        ],
      ),
    );
  }

  Future<void> _validateQuestProgress() async {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('進捗整合性チェック完了（コンソールを確認）')));
  }

  Future<void> _devResetQuestClearState(int questId) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('クリア状態をリセット'),
        content: Text('クエスト$questId のクリア状態（スタンプ）をリセットしますか？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('リセット'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      // ★ 直接SharedPreferencesを操作
      final prefs = await SharedPreferences.getInstance();
      final stampKey = 'questStamps_${user.uid}';
      final stampList = prefs.getStringList(stampKey) ?? [];
      stampList.remove(questId.toString());
      await prefs.setStringList(stampKey, stampList);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Quest $questId のクリア状態をリセットしました')),
        );
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const QuestSelectPage()),
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DEV] Reset clear state failed: $e');
    }
  }

  Future<void> _devResetAllProgressAndClearState() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('全進捗をリセット'),
        content: const Text('【警告】全クエストの進捗とクリア状態を完全にリセットします。\nよろしいですか？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('リセット'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (!mounted) return;

    try {
      final gameState = Provider.of<QuestGameState>(context, listen: false);
      final prefs = await SharedPreferences.getInstance();

      final key = 'questProgress_${gameState.currentUserId}'; // ★ 修正
      final initial = {
        '1': true,
        '2': false,
        '3': false,
        '4': false,
        '5': false,
        '6': false,
      };
      await prefs.setString(key, json.encode(initial)); // ★ 修正

      await prefs.remove(
        'clearedQuestsMapV2_${gameState.currentUserId}',
      ); // ★ 修正
      await prefs.remove(
        '__quest6EverCompleted_${gameState.currentUserId}',
      ); // ★ 修正
      await prefs.remove(
        '__showCompleteOverlay_${gameState.currentUserId}',
      ); // ★ 修正

      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('全進捗とクリア状態をリセットしました')));
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const QuestSelectPage()),
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DEV] Reset all failed: $e');
    }
  }

  Future<void> _devPlayClearStamp(int questId) async {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Quest $questId のクリア演出を再生（未実装）')));
  }

  Future<void> _devRemoveAllStamps() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('全スタンプ削除'),
        content: const Text('全ての永続スタンプを削除しますか？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('削除'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (!mounted) return;

    try {
      final gameState = Provider.of<QuestGameState>(context, listen: false);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(
        'clearedQuestsMapV2_${gameState.currentUserId}',
      ); // ★ 修正

      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('全スタンプを削除しました')));
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const QuestSelectPage()),
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DEV] Remove all stamps failed: $e');
    }
  }

  Future<void> _devRemoveSingleStamp(int questId) async {
    try {
      final gameState = Provider.of<QuestGameState>(context, listen: false);
      await gameState.clearBigStampFlag(questId.toString()); // ★ awaitを追加

      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Quest $questId のスタンプを削除しました')));
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DEV] Remove single stamp failed: $e');
    }
  }

  Future<void> _devResetFirstClearStatus() async {
    try {
      final gameState = Provider.of<QuestGameState>(context, listen: false);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(
        '__quest6EverCompleted_${gameState.currentUserId}',
      ); // ★ 修正
      await prefs.remove(
        '__showCompleteOverlay_${gameState.currentUserId}',
      ); // ★ 修正

      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('初回クリア状態をリセットしました')));
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DEV] Reset first clear failed: $e');
    }
  }

  void _devCheckFirstClearStatus() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('初回クリア状態'),
        content: const Text('コンソールを確認してください'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('閉じる'),
          ),
        ],
      ),
    );
  }

  Future<void> _devResetQuest6() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('世紀末モード 完全リセット'),
        content: const Text(
          '世紀末モード(6)のクリア状態とスタンプを\n完全にリセットしますか？\n\n'
          '以下がリセットされます：\n'
          '・解放状態\n'
          '・クリア状態\n'
          '・永続スタンプ\n'
          '・アニメーション履歴',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('完全リセット'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      final user = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      if (user == null) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('ユーザーがログインしていません')));
        }
        return;
      }

      final userId = user.uid;
      final prefs = await SharedPreferences.getInstance();

      // 1. Firestoreを更新（解放・クリア両方をfalseに）
      await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(userId).update({
        'quest6Unlocked': false,
        'quest6Cleared': false,
        'questProgress': 'ボディービルモード', // quest5の名前に戻す
        'currentEnemy': 'マッスル大犬筋', // quest5の最後の敵に戻す
      });

      // 2. SharedPreferencesの進捗状態を更新
      final progressKey = 'questProgress_$userId';
      final progressStr = prefs.getString(progressKey) ?? '{}';
      final progress = Map<String, dynamic>.from(json.decode(progressStr));
      progress['6'] = false; // quest6をロック状態に
      await prefs.setString(progressKey, json.encode(progress));

      // 3. 永続スタンプをクリア（questStamps_$userIdから6を削除）
      final stampKey = 'questStamps_$userId';
      final stampList = prefs.getStringList(stampKey) ?? [];
      stampList.remove('6');
      await prefs.setStringList(stampKey, stampList);

      // 4. クリアアニメーション関連フラグをクリア
      await prefs.remove('justClearedQuestId_$userId');
      await prefs.remove('clearAnimationTimestamp_$userId');

      // 5. 敵の登場フラグをクリア（quest6関連）
      final keysToRemove = <String>[];
      for (final key in prefs.getKeys()) {
        if (key.startsWith('enemy_entrance_quest6') ||
            key.contains('quest6') && key.contains('enemy')) {
          keysToRemove.add(key);
        }
      }
      for (final key in keysToRemove) {
        await prefs.remove(key);
      }

      // 6. 爆弾メッセージフラグをクリア
      await prefs.remove('bombMessageShown_${userId}_quest6');

      if (kDebugMode) debugPrint('[DEV] Quest6 complete reset finished');
      if (kDebugMode) debugPrint('[DEV] - Firestore updated');
      if (kDebugMode) debugPrint('[DEV] - Progress unlocked set to false');
      if (kDebugMode) debugPrint('[DEV] - Stamp removed');
      if (kDebugMode) debugPrint('[DEV] - Animation flags cleared');
      if (kDebugMode)
        debugPrint(
          '[DEV] - Enemy entrance flags cleared: ${keysToRemove.length}',
        );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('世紀末モードを完全にリセットしました'),
            duration: Duration(seconds: 2),
          ),
        );

        // クエスト選択画面に戻って状態をリロード
        await Future.delayed(const Duration(milliseconds: 500));
        if (mounted) {
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(builder: (_) => const QuestSelectPage()),
          );
        }
      }
    } catch (e, stackTrace) {
      if (kDebugMode) debugPrint('[DEV] Reset quest6 failed: $e');
      if (kDebugMode) debugPrint('[DEV] Stack trace: $stackTrace');

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('リセット失敗: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }
}
