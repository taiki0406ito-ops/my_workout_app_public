import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'dart:math';
import 'package:provider/provider.dart';
import '../main.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class QuestClearOverlay extends StatefulWidget {
  final VoidCallback onBackToQuestSelect;

  const QuestClearOverlay({super.key, required this.onBackToQuestSelect});

  @override
  State<QuestClearOverlay> createState() => _QuestClearOverlayState();
}

class _QuestClearOverlayState extends State<QuestClearOverlay>
    with TickerProviderStateMixin {
  late AnimationController _mainTextController;
  late AnimationController _subTextController;
  late AnimationController _buttonController;

  late Animation<double> _mainTextOpacity;
  late Animation<Offset> _mainTextPosition;

  late Animation<double> _subTextOpacity;
  late Animation<Offset> _subTextPosition;

  late Animation<double> _buttonOpacity;
  late Animation<Offset> _buttonPosition;

  bool _isSkipped = false;
  bool _showCrackers = false;
  final List<_Cracker> _crackers = [];

  // ★ 追加：音声プレイヤー
  final AudioPlayer _bgmPlayer = AudioPlayer();
  final AudioPlayer _sfxPlayer = AudioPlayer();

  @override
  void initState() {
    super.initState();

    _mainTextController = AnimationController(
      duration: const Duration(milliseconds: 1000),
      vsync: this,
    );

    _mainTextOpacity = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _mainTextController, curve: Curves.easeIn),
    );

    _mainTextPosition =
        Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero).animate(
          CurvedAnimation(parent: _mainTextController, curve: Curves.easeOut),
        );

    _subTextController = AnimationController(
      duration: const Duration(milliseconds: 1000),
      vsync: this,
    );

    _subTextOpacity = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _subTextController, curve: Curves.easeIn),
    );

    _subTextPosition =
        Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero).animate(
          CurvedAnimation(parent: _subTextController, curve: Curves.easeOut),
        );

    _buttonController = AnimationController(
      duration: const Duration(milliseconds: 1500),
      vsync: this,
    );

    _buttonOpacity = Tween<double>(
      begin: 0.0,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _buttonController, curve: Curves.easeIn));

    _buttonPosition =
        Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero).animate(
          CurvedAnimation(parent: _buttonController, curve: Curves.easeOut),
        );

    // ★ 追加：BGMを開始
    _startBGM();

    _startSequence();
  }

  // ★ 追加：BGM再生メソッド
  Future<void> _startBGM() async {
    try {
      await _bgmPlayer.setReleaseMode(ReleaseMode.loop);
      await _bgmPlayer.setVolume(0.4);
      await _bgmPlayer.play(AssetSource('sounds/battleAreaSounds2.mp3'));
      if (kDebugMode) debugPrint('[QuestClear] BGM started');
    } catch (e) {
      if (kDebugMode) debugPrint('[QuestClear] BGM error: $e');
    }
  }

  // ★ 追加：効果音再生メソッド
  Future<void> _playSFX(String soundPath) async {
    try {
      await _sfxPlayer.setVolume(1.0);
      await _sfxPlayer.play(AssetSource(soundPath));
      if (kDebugMode) debugPrint('[QuestClear] SFX played: $soundPath');
    } catch (e) {
      if (kDebugMode) debugPrint('[QuestClear] SFX error: $e');
    }
  }

  Future<void> _startSequence() async {
    if (_isSkipped) return;

    // 1. メインテキストをフェードイン
    _mainTextController.forward();

    // 2. HTML版と同じタイミングでサブテキストをフェードイン
    await Future.delayed(const Duration(milliseconds: 667));
    if (_isSkipped) return;
    _subTextController.forward();

    // 3. 両方のテキストが完了するまで待つ
    await Future.wait([
      _mainTextController.forward(),
      _subTextController.forward(),
    ]);

    if (_isSkipped) return;
    await Future.delayed(const Duration(milliseconds: 200));

    // 4. クラッカー演出開始
    if (_isSkipped) return;
    setState(() => _showCrackers = true);
    _generateCrackers();

    // 5. クラッカー演出の完了を待つ
    await Future.delayed(const Duration(milliseconds: 1200));

    // 6. ボタンをフェードイン
    if (!_isSkipped && mounted) {
      _buttonController.forward();
    }
  }

  void _skipToEnd() {
    if (_isSkipped) return;
    setState(() => _isSkipped = true);

    // 全てのアニメーションを即座に完了状態にする
    _mainTextController.value = 1.0;
    _subTextController.value = 1.0;
    _buttonController.value = 1.0;

    // Crackerがまだ表示されていない場合は生成して実行
    if (!_showCrackers) {
      setState(() {
        _showCrackers = true;
      });
      _generateCrackers();
    }
  }

  void _generateCrackers() {
    // ★ 追加：クラッカー生成と同時に効果音を再生
    _playSFX('sounds/congraSound1.mp3');

    final random = Random();
    final screenSize = MediaQuery.of(context).size;
    final radius = min(screenSize.width, screenSize.height) * 0.45;

    // HTML版と同じスケーリング計算
    const baseVw = 390.0;
    const baseVh = 844.0;
    final scaleW = screenSize.width / baseVw;
    final scaleH = screenSize.height / baseVh;
    final scaleAvg = (scaleW + scaleH) / 2;

    const baseMinWidth = 6.0;
    const baseMaxWidth = 16.0;
    const baseMinHeight = 8.0;
    const baseMaxHeight = 28.0;

    for (int i = 0; i < 32; i++) {
      final angle = (random.nextDouble() * 360) * pi / 180;
      final isStreamer = random.nextDouble() < 0.75;
      final baseSpeed = radius * (0.0008 + random.nextDouble() * 0.0008);
      final speed = isStreamer ? baseSpeed * 1.8 : baseSpeed;

      final width =
          (random.nextDouble() * (baseMaxWidth - baseMinWidth) + baseMinWidth) *
          scaleAvg;
      final height =
          (random.nextDouble() * (baseMaxHeight - baseMinHeight) +
              baseMinHeight) *
          scaleAvg;

      _crackers.add(
        _Cracker(
          angle: angle,
          speed: speed,
          isStreamer: isStreamer,
          color: _randomColor(random),
          size: Size(width, height),
          startTime: DateTime.now(),
        ),
      );
    }

    _animateCrackers();
  }

  Color _randomColor(Random random) {
    const colors = [
      Color(0xFFFFD700), // Gold
      Color(0xFFFF6B6B), // Red
      Color(0xFF4D96FF), // Blue
      Color(0xFF8BFF7F), // Green
      Color(0xFFFF8CDB), // Pink
      Color(0xFFFFB46B), // Orange
      Color(0xFFFFFFFF), // White
    ];
    return colors[random.nextInt(colors.length)];
  }

  void _animateCrackers() {
    const duration = Duration(milliseconds: 2600);
    final endTime = DateTime.now().add(duration);

    void update() {
      // ✅ 修正: _isSkippedのチェックを削除
      if (!mounted) return;

      final now = DateTime.now();
      if (now.isAfter(endTime)) {
        setState(() {
          _crackers.clear();
          _showCrackers = false;
        });
        return;
      }

      setState(() {});
      Future.delayed(const Duration(milliseconds: 16), update);
    }

    update();
  }

  @override
  void dispose() {
    // ★ 追加：音声プレイヤーを破棄
    _bgmPlayer.stop();
    _bgmPlayer.dispose();
    _sfxPlayer.dispose();
    _mainTextController.dispose();
    _subTextController.dispose();
    _buttonController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.of(context).size;

    return GestureDetector(
      // ★ 修正: 常にタップを受け付けるようにする（ただしスキップ済みは除く）
      onTap: _isSkipped ? null : _skipToEnd,
      child: Material(
        color: Colors.black.withValues(alpha: 0.8),
        child: Stack(
          children: [
            Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  FadeTransition(
                    opacity: _mainTextOpacity,
                    child: SlideTransition(
                      position: _mainTextPosition,
                      child: _buildResponsiveText('クエストクリア！', screenSize),
                    ),
                  ),

                  const SizedBox(height: 20),

                  FadeTransition(
                    opacity: _subTextOpacity,
                    child: SlideTransition(
                      position: _subTextPosition,
                      child: _buildResponsiveText('おめでとう！', screenSize),
                    ),
                  ),
                ],
              ),
            ),

            // クラッカーパーティクル
            if (_showCrackers)
              ..._crackers.map((cracker) => _buildCracker(cracker, screenSize)),

            // ボタン
            Positioned(
              left: 0,
              right: 0,
              bottom: screenSize.height * 0.1,
              child: FadeTransition(
                opacity: _buttonOpacity,
                child: SlideTransition(
                  position: _buttonPosition,
                  child: Center(
                    child: ElevatedButton(
                      onPressed: () async {
                        final gameState = Provider.of<QuestGameState>(
                          context,
                          listen: false,
                        );

                        gameState.clearAllEnemyEntrances();

                        // ★ quest6の場合のみ特別なフラグを立てる
                        if (gameState.currentQuestIdIndex == 6) {
                          await gameState.saveQuest6CompleteForOverlay();
                        } else {
                          await gameState.saveQuestClearForAnimation(
                            gameState.currentQuestIdIndex,
                          );
                        }

                        // リセットフラグを立てる
                        if (gameState.currentUserId != null) {
                          final prefs = await SharedPreferences.getInstance();
                          await prefs.setBool(
                            'questNeedsReset_${gameState.currentUserId}_quest${gameState.currentQuestIdIndex}',
                            true,
                          );
                        }

                        await Future.delayed(const Duration(milliseconds: 100));

                        if (context.mounted) {
                          Navigator.of(context).pop(true);
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF444444),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 32,
                          vertical: 16,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      child: const Text(
                        'クエスト選択へ戻る',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResponsiveText(String text, Size screenSize) {
    final baseFontSize = screenSize.width * 0.1333;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          text,
          style: TextStyle(
            color: Colors.amber,
            fontSize: baseFontSize,
            fontWeight: FontWeight.bold,
            letterSpacing: 2,
            shadows: const [
              Shadow(
                color: Colors.black54,
                blurRadius: 20,
                offset: Offset(0, 5),
              ),
            ],
          ),
          textAlign: TextAlign.center,
        ),
      ),
    );
  }

  Widget _buildCracker(_Cracker cracker, Size screenSize) {
    final now = DateTime.now();
    final elapsed = now.difference(cracker.startTime).inMilliseconds;
    const launchDuration = 800;
    const totalDuration = 2600;
    const airDrag = 0.99; // ✅ HTML版と同じ空気抵抗

    if (elapsed > totalDuration) return const SizedBox.shrink();

    final progress = elapsed / totalDuration;

    double x = 0;
    double y = 0;

    if (elapsed <= launchDuration) {
      // 初期飛散フェーズ（HTML版と同じ）
      x = cos(cracker.angle) * cracker.speed * elapsed;
      y = sin(cracker.angle) * cracker.speed * elapsed;
    } else {
      // 落下フェーズ（重力と空気抵抗を適用）
      final fallTime = (elapsed - launchDuration) / 1000.0;

      // 初期飛散距離
      final launchX = cos(cracker.angle) * cracker.speed * launchDuration;
      final launchY = sin(cracker.angle) * cracker.speed * launchDuration;

      // ✅ HTML版のフレームベース空気抵抗をシミュレート
      final frames = (elapsed - launchDuration) / 16.0;

      // 空気抵抗による減衰（幾何級数の和の公式を使用）
      // sum = a * (1 - r^n) / (1 - r), where a = vx, r = airDrag, n = frames
      final dragDecay = (1 - pow(airDrag, frames)) / (1 - airDrag);

      x = launchX + (cos(cracker.angle) * cracker.speed * dragDecay * 16);
      y = launchY + (sin(cracker.angle) * cracker.speed * dragDecay * 16);

      // 重力の影響
      y += 0.35 * pow(fallTime, 2) * 1000;
    }

    final centerX = screenSize.width / 2 + x;
    final centerY = screenSize.height / 2 + y;

    // ✅ HTML版と同じ不透明度計算
    final opacity = cracker.isStreamer
        ? max(0.0, 1.0 - progress)
        : (elapsed > launchDuration * 0.8 ? 0.0 : 1.0);

    if (opacity <= 0) return const SizedBox.shrink();

    return Positioned(
      left: centerX - cracker.size.width / 2,
      top: centerY - cracker.size.height / 2,
      child: Opacity(
        opacity: opacity,
        child: Transform.rotate(
          angle: progress * pi * 2,
          child: Container(
            width: cracker.size.width,
            height: cracker.size.height,
            decoration: BoxDecoration(
              color: cracker.color,
              borderRadius: cracker.isStreamer
                  ? BorderRadius.circular(3)
                  : BorderRadius.circular(cracker.size.width / 2),
              boxShadow: [
                BoxShadow(
                  color: cracker.color.withValues(alpha: 0.5 * opacity),
                  blurRadius: max(2.0, 6 * opacity),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Cracker {
  final double angle;
  final double speed;
  final bool isStreamer;
  final Color color;
  final Size size;
  final DateTime startTime;

  _Cracker({
    required this.angle,
    required this.speed,
    required this.isStreamer,
    required this.color,
    required this.size,
    required this.startTime,
  });
}

class CompleteVictoryOverlay extends StatefulWidget {
  final VoidCallback onComplete;

  const CompleteVictoryOverlay({super.key, required this.onComplete});

  @override
  State<CompleteVictoryOverlay> createState() => _CompleteVictoryOverlayState();
}

class _CompleteVictoryOverlayState extends State<CompleteVictoryOverlay>
    with TickerProviderStateMixin {
  late AnimationController _fadeController;
  late AnimationController _charController;
  final AudioPlayer _donPlayer = AudioPlayer();

  // ★ 修正：複数のプレイヤーを用意
  final List<AudioPlayer> _donPlayers = [];
  int _currentPlayerIndex = 0;

  final List<String> _titleChars = ['完', '全'];
  final List<String> _subChars = ['制', '覇'];
  final List<bool> _titleVisible = [false, false];
  final List<bool> _subVisible = [false, false];

  bool _showSub = false;

  @override
  void initState() {
    super.initState();

    _fadeController = AnimationController(
      duration: const Duration(milliseconds: 240),
      vsync: this,
    );

    _charController = AnimationController(
      duration: const Duration(milliseconds: 500),
      vsync: this,
    );

    // ★ 追加：4つのプレイヤーを初期化（4文字分）
    for (int i = 0; i < 4; i++) {
      _donPlayers.add(AudioPlayer());
    }

    _startSequence();
  }

  Future<void> _startSequence() async {
    // 1. フェードイン
    await _fadeController.forward();
    await Future.delayed(const Duration(milliseconds: 300));

    // 2. タイトル文字を1文字ずつ表示
    for (int i = 0; i < _titleChars.length; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
      _playDonSound();
      setState(() {
        _titleVisible[i] = true;
      });
    }

    // 3. サブ文字を表示
    await Future.delayed(const Duration(milliseconds: 500));
    setState(() {
      _showSub = true;
    });

    for (int i = 0; i < _subChars.length; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
      _playDonSound();
      setState(() {
        _subVisible[i] = true;
      });
    }

    // 4. 表示維持
    await Future.delayed(const Duration(milliseconds: 1600));

    // 5. フェードアウト
    await _fadeController.reverse();

    // 6. 完了通知
    widget.onComplete();
  }

  // ★ 修正：ラウンドロビン方式で再生
  void _playDonSound() {
    try {
      final player = _donPlayers[_currentPlayerIndex];
      player.play(AssetSource('sounds/wadaiko.mp3'));
      _currentPlayerIndex = (_currentPlayerIndex + 1) % _donPlayers.length;
      if (kDebugMode)
        debugPrint(
          '[CompleteVictory] Don sound played (player $_currentPlayerIndex)',
        );
    } catch (e) {
      if (kDebugMode) debugPrint('[CompleteVictory] Don sound play failed: $e');
    }
  }

  @override
  void dispose() {
    _fadeController.dispose();
    _charController.dispose();
    // ★ 修正：全てのプレイヤーを破棄
    for (final player in _donPlayers) {
      player.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fadeController,
      child: Material(
        color: Colors.black.withValues(alpha: 0.8),
        child: SizedBox.expand(
          child: Stack(
            // ★ 修正：StackでGestureDetectorを追加
            children: [
              // ★ 追加：全画面タップブロック（最背面）
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    // タップを吸収（何もしない）
                    if (kDebugMode)
                      debugPrint(
                        '[CompleteVictory] Tap blocked during animation',
                      );
                  },
                  child: Container(color: Colors.transparent),
                ),
              ),

              // ★ 既存のコンテンツ（前面）
              Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  children: [
                    SizedBox(height: MediaQuery.of(context).size.height * 0.12),
                    _buildPairedText(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPairedText() {
    return Column(
      children: [
        // タイトル行
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(_titleChars.length, (i) {
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: MediaQuery.of(context).size.width * 0.077,
              ),
              child: AnimatedOpacity(
                opacity: _titleVisible[i] ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 300),
                child: Text(
                  _titleChars[i],
                  style: TextStyle(
                    fontSize: MediaQuery.of(context).size.width * 0.308,
                    color: Colors.amber,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'YujiSyuku',
                  ),
                ),
              ),
            );
          }),
        ),

        SizedBox(height: MediaQuery.of(context).size.height * 0.047),

        // サブ行
        if (_showSub)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(_subChars.length, (i) {
              return Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: MediaQuery.of(context).size.width * 0.077,
                ),
                child: AnimatedOpacity(
                  opacity: _subVisible[i] ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 300),
                  child: Text(
                    _subChars[i],
                    style: TextStyle(
                      fontSize: MediaQuery.of(context).size.width * 0.308,
                      color: Colors.amber,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'YujiSyuku',
                    ),
                  ),
                ),
              );
            }),
          ),
      ],
    );
  }
}
