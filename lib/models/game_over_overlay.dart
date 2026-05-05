import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:audioplayers/audioplayers.dart';
import 'dart:async'; // ★ unawaited用

class GameOverOverlay extends StatefulWidget {
  final VoidCallback onBackToQuestSelect;
  final int enemyHP; // fail音の判定用

  const GameOverOverlay({
    super.key,
    required this.onBackToQuestSelect,
    required this.enemyHP,
  });

  @override
  State<GameOverOverlay> createState() => _GameOverOverlayState();
}

class _GameOverOverlayState extends State<GameOverOverlay>
    with SingleTickerProviderStateMixin {
  final AudioPlayer _gameOverBgmPlayer = AudioPlayer();
  late AnimationController _fadeController;
  late Animation<double> _fadeAnimation;
  bool _isNavigating = false;

  @override
  void initState() {
    super.initState();

    // フェードアニメーション
    _fadeController = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _fadeController,
      curve: Curves.easeIn,
    );

    // 表示開始
    _initializeOverlay();
  }

  Future<void> _initializeOverlay() async {
    // HTML版: showGameOverOverlayAndHideUI()

    // 1. フェードイン開始
    _fadeController.forward();

    // 2. fail音再生（enemyHPに応じて）
    await _playFailSound();

    // 3. GameOverBGMループ再生
    await _playGameOverBGM();
  }

  Future<void> _playFailSound() async {
    try {
      final failSound = widget.enemyHP <= 100
          ? 'sounds/failSound1.mp3'
          : 'sounds/failSound2.mp3';

      final player = AudioPlayer();
      player.setVolume(1.0);
      await player.play(AssetSource(failSound));

      // 再生完了を待つ
      await player.onPlayerComplete.first;
      player.dispose();
    } catch (e) {
      if (kDebugMode) debugPrint('[GameOver] Fail sound error: $e');
    }
  }

  Future<void> _playGameOverBGM() async {
    try {
      await _gameOverBgmPlayer.setReleaseMode(ReleaseMode.loop);
      await _gameOverBgmPlayer.setVolume(0.4); // HTML版のGAME_OVER_BASE_VOLUME
      await _gameOverBgmPlayer.play(AssetSource('sounds/gameOverSounds.mp3'));
    } catch (e) {
      if (kDebugMode) debugPrint('[GameOver] BGM error: $e');
    }
  }

  Future<void> _handleBackButton() async {
    if (_isNavigating) return;

    setState(() => _isNavigating = true);

    try {
      // 1. BGMを確実に停止
      await _gameOverBgmPlayer.stop();
      await _gameOverBgmPlayer.dispose();

      // 2. 少し待機してリソースを解放
      await Future.delayed(const Duration(milliseconds: 150));

      // ★★★ 削除：ここでhandleGameOverBackを呼ばない ★★★
      // final gameState = Provider.of<QuestGameState>(context, listen: false);
      // await gameState.handleGameOverBack();
      // ★★★ ここまで削除 ★★★

      // 3. 応援音声を非同期で再生（完了を待たない）
      final encouragePlayer = AudioPlayer();
      encouragePlayer.setVolume(1.0);

      unawaited(
        encouragePlayer.play(AssetSource('sounds/頑張って！.mp3')).then((_) async {
          try {
            await encouragePlayer.onPlayerComplete.first.timeout(
              const Duration(seconds: 3),
              onTimeout: () {
                encouragePlayer.dispose();
              },
            );
            encouragePlayer.dispose();
          } catch (e) {
            encouragePlayer.dispose();
          }
        }),
      );

      // 4. フェードアウト
      await _fadeController.reverse();

      // 5. 遷移実行（QuestPageのコールバック内でhandleGameOverBackが呼ばれる）
      if (mounted) {
        widget.onBackToQuestSelect(); // ←ここで間接的にNavigator.popが呼ばれる
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[GameOver] Navigation error: $e');
      if (mounted) {
        widget.onBackToQuestSelect();
      }
    }
  }

  @override
  void dispose() {
    // ★ 修正：disposeでも確実に停止
    _gameOverBgmPlayer.stop(); // ← pauseではなくstopを使用
    _gameOverBgmPlayer.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final screenHeight = MediaQuery.of(context).size.height;

    // HTML版のレスポンシブ計算
    final titleFontSize = _calculateTitleFontSize(screenWidth);
    final buttonHeight = _calculateButtonHeight(screenWidth);

    return FadeTransition(
      opacity: _fadeAnimation,
      child: Container(
        width: screenWidth,
        height: screenHeight,
        color: Colors.black.withValues(alpha: 0.8), // HTML版と同じ
        child: SafeArea(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.start,
            children: [
              SizedBox(height: screenHeight * 0.3), // HTML版のpadding-top: 30vh
              // タイトル「ゲームオーバー」
              _buildTitle(titleFontSize, screenWidth),

              SizedBox(height: screenHeight * 0.08), // gap: 8rem相当
              // 「クエスト選択画面に戻る」ボタン
              _buildBackButton(titleFontSize, screenWidth, buttonHeight),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTitle(double fontSize, double screenWidth) {
    return Container(
      width: screenWidth * 0.8, // HTML版のwidth: 80vw
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          'ゲームオーバー',
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            height: 1.0, // line-height: 1
          ),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.visible,
        ),
      ),
    );
  }

  Widget _buildBackButton(double fontSize, double screenWidth, double height) {
    return SizedBox(
      width: screenWidth * 0.7, // HTML版と同じ
      height: height,
      child: ElevatedButton(
        onPressed: _isNavigating ? null : _handleBackButton,
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFFFF4444), // HTML版のbackground
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            'クエスト選択画面に戻る',
            style: TextStyle(
              fontSize: _calculateButtonFontSize(screenWidth),
              fontWeight: FontWeight.normal,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }

  // HTML版のclamp(2rem, 10vw, 12rem)を再現
  double _calculateTitleFontSize(double screenWidth) {
    const minSize = 32.0; // 2rem = 32px
    const maxSize = 192.0; // 12rem = 192px
    final fluidSize = screenWidth * 0.1; // 10vw

    return fluidSize.clamp(minSize, maxSize);
  }

  // HTML版のclamp(1rem, 4vw, 8rem)を再現
  double _calculateButtonFontSize(double screenWidth) {
    const minSize = 16.0; // 1rem
    const maxSize = 128.0; // 8rem
    final fluidSize = screenWidth * 0.04; // 4vw

    return fluidSize.clamp(minSize, maxSize);
  }

  // HTML版のclamp(3rem, 10vw, 12rem)を再現
  double _calculateButtonHeight(double screenWidth) {
    const minSize = 48.0; // 3rem
    const maxSize = 192.0; // 12rem
    final fluidSize = screenWidth * 0.1; // 10vw

    return fluidSize.clamp(minSize, maxSize);
  }
}
