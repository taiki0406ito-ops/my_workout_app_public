import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:audioplayers/audioplayers.dart';
import '../main.dart';

class ClearStampAnimation extends StatefulWidget {
  final Offset startPosition;
  final Offset targetPosition;
  final Size targetSize;
  final VoidCallback onComplete;
  final VoidCallback? onStampPressed; // ★ 追加
  final bool persist;
  final int? questId;

  const ClearStampAnimation({
    super.key,
    required this.startPosition,
    required this.targetPosition,
    required this.targetSize,
    required this.onComplete,
    this.onStampPressed, // ★ 追加
    this.persist = false,
    this.questId,
  });

  @override
  State<ClearStampAnimation> createState() => _ClearStampAnimationState();
}

class _ClearStampAnimationState extends State<ClearStampAnimation>
    with TickerProviderStateMixin {
  late AnimationController _flyController;
  late AnimationController _pressController;
  late AnimationController _liftController;
  late Animation<Offset> _positionAnimation;
  late Animation<double> _scaleAnimation;
  late Animation<double> _rotationAnimation;
  late Animation<double> _opacityAnimation;
  late Animation<double> _pressScaleAnimation;
  final AudioPlayer _audioPlayer = AudioPlayer();
  bool _isPressed = false;
  bool _isLifting = false;
  bool _isSoundInitialized = false;

  @override
  void initState() {
    super.initState();

    _flyController = AnimationController(
      duration: const Duration(milliseconds: 600),
      vsync: this,
    );
    _pressController = AnimationController(
      duration: const Duration(milliseconds: 780),
      vsync: this,
    );
    _liftController = AnimationController(
      duration: const Duration(milliseconds: 420),
      vsync: this,
    );
    _setupAnimations();

    // ★ 修正：音声初期化完了後にアニメーション開始
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initializeAndStartAnimation();
    });
  }

  // ★ 追加：初期化とアニメーション開始を統合
  Future<void> _initializeAndStartAnimation() async {
    // 1. 音声を初期化
    await _initializeStampSound();

    // 2. 初期化完了を待機（念のため）
    await Future.delayed(const Duration(milliseconds: 100));

    // 3. アニメーション開始
    if (mounted) {
      _startAnimation();
    }
  }

  Future<void> _initializeStampSound() async {
    try {
      if (kDebugMode) debugPrint('[StampSound] Initializing...');

      await _audioPlayer.setSource(AssetSource('sounds/peta.mp3'));
      await Future.delayed(const Duration(milliseconds: 50));

      await _audioPlayer.setReleaseMode(ReleaseMode.stop);
      await _audioPlayer.setVolume(1.0);

      _isSoundInitialized = true;
      if (kDebugMode) debugPrint('[StampSound] ✅ Initialized successfully');
    } catch (e, stackTrace) {
      if (kDebugMode) debugPrint('[StampSound] ❌ Failed to initialize: $e');
      if (kDebugMode) debugPrint('[StampSound] Stack trace: $stackTrace');
      _isSoundInitialized = false;
    }
  }

  void _setupAnimations() {
    // （既存のコードそのまま）
    _positionAnimation = Tween<Offset>(
      begin: widget.startPosition,
      end: widget.targetPosition,
    ).animate(CurvedAnimation(parent: _flyController, curve: Curves.easeInOut));

    _scaleAnimation = Tween<double>(
      begin: 1.0,
      end: 1.0,
    ).animate(_flyController);

    _rotationAnimation = Tween<double>(
      begin: 0.0,
      end: 0.0,
    ).animate(CurvedAnimation(parent: _flyController, curve: Curves.easeInOut));

    _opacityAnimation = Tween<double>(
      begin: 1.0,
      end: 1.0,
    ).animate(_flyController);

    _pressScaleAnimation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween<double>(begin: 1.0, end: 1.0), weight: 20),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.88,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 10,
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 0.88,
          end: 1.04,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 15,
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.04,
          end: 0.98,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 15,
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 0.98,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 40,
      ),
    ]).animate(_pressController);
  }

  Future<void> _startAnimation() async {
    // 1. 飛行アニメーション
    await _flyController.forward();

    // 2. 押し込みアニメーション開始
    setState(() => _isPressed = true);

    // ★ 修正：音声再生の完了を待つ
    await _playStampSound();

    await _pressController.forward();

    if (widget.onStampPressed != null) {
      widget.onStampPressed!();
    }

    // 3. 少し待機
    await Future.delayed(const Duration(milliseconds: 120));

    // 4. 持ち上げアニメーション
    setState(() => _isLifting = true);
    await _liftController.forward();

    widget.onComplete();
  }

  Future<void> _playStampSound() async {
    if (!_isSoundInitialized) {
      if (kDebugMode)
        debugPrint('[StampSound] ⚠️ Not initialized, skipping playback');
      return;
    }

    try {
      if (kDebugMode) debugPrint('[StampSound] 🔊 Playing stamp sound');
      await _audioPlayer.seek(Duration.zero);
      await _audioPlayer.resume();
      if (kDebugMode) debugPrint('[StampSound] ✅ Played successfully');
    } catch (e) {
      if (kDebugMode) debugPrint('[StampSound] ❌ Play failed: $e');
    }
  }

  // dispose()とbuild()は既存のまま
  @override
  void dispose() {
    _flyController.dispose();
    _pressController.dispose();
    _liftController.dispose();
    _audioPlayer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // （既存のコードそのまま）
    return AnimatedBuilder(
      animation: Listenable.merge([
        _flyController,
        _pressController,
        _liftController,
      ]),
      builder: (context, child) {
        Offset currentPosition = _positionAnimation.value;
        double currentScale = _scaleAnimation.value;
        double currentOpacity = _opacityAnimation.value;

        if (_isPressed && !_isLifting) {
          currentScale = _pressScaleAnimation.value;
        }

        if (_isLifting) {
          final liftProgress = _liftController.value;
          currentPosition = Offset(
            currentPosition.dx,
            currentPosition.dy - (120 * liftProgress),
          );
          currentScale = 1.0 - (0.06 * liftProgress);
          currentOpacity = 1.0 - liftProgress;
        }

        return Positioned(
          left: currentPosition.dx - (widget.targetSize.width / 2),
          top: currentPosition.dy - (widget.targetSize.height / 2),
          child: Opacity(
            opacity: currentOpacity,
            child: Transform.scale(
              scale: currentScale,
              alignment: Alignment.center,
              child: Transform.rotate(
                angle: _rotationAnimation.value,
                alignment: Alignment.center,
                child: CommonStampWidget(size: widget.targetSize),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ★ 共通のスタンプデザインWidget
class QuestStampDesign extends StatelessWidget {
  final Size size;
  const QuestStampDesign({super.key, required this.size});

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency, // 背景透過 & 黄色い下線防止
      child: SizedBox(
        width: size.width,
        height: size.height,
        // main.dartの _buildPersistentStamp と同じContainer構造
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0x1FED6262), // 背景色
            border: Border.all(
              color: const Color(0xF5B41414), // ボーダー色
              width: 10, // ボーダー幅
            ),
            borderRadius: BorderRadius.circular(10), // 角丸
          ),
          child: const Center(
            // main.dartと同じTextStyle（GoogleFontsではなく標準を使用）
            child: Text(
              'クリア',
              style: TextStyle(
                fontSize: 60,
                fontWeight: FontWeight.w900,
                color: Color(0xFFDC1E01),
                // heightやletterSpacingもmain.dartには無いため削除してデフォルトに合わせる
              ),
            ),
          ),
        ),
      ),
    );
  }
}
