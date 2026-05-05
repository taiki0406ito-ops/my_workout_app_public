import 'package:flutter/material.dart';

class FinalUnlockPopup {
  static OverlayEntry? _currentEntry;

  /// questIdOrNameをクエスト名に変換
  static String _getQuestName(dynamic questIdOrName, BuildContext context) {
    if (questIdOrName is int) {
      // クエストID → 名前の変換
      const questNames = {
        1: 'わがままボディーモード',
        2: 'ノーマルモード',
        3: '細マッチョモード',
        4: 'マッチョモード',
        5: 'ボディービルモード',
        6: '世紀末モード',
      };
      return questNames[questIdOrName] ?? 'クエスト';
    }
    return questIdOrName.toString();
  }

  /// HTML版のshowFinalUnlockPopupと同等の関数
  static void show(
    BuildContext context,
    dynamic questIdOrName, {
    int durationMs = 3000,
  }) {
    // 既存のポップアップがあれば削除
    _currentEntry?.remove();
    _currentEntry = null;

    final overlay = Overlay.of(context);
    final questName = _getQuestName(questIdOrName, context);

    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) => _FinalUnlockPopupWidget(
        questName: questName,
        durationMs: durationMs,
        onDismiss: () {
          entry.remove();
          _currentEntry = null;
        },
      ),
    );

    _currentEntry = entry;
    overlay.insert(entry);
  }

  /// 現在表示中のポップアップを強制的に閉じる
  static void hide() {
    _currentEntry?.remove();
    _currentEntry = null;
  }
}

class _FinalUnlockPopupWidget extends StatefulWidget {
  final String questName;
  final int durationMs;
  final VoidCallback onDismiss;

  const _FinalUnlockPopupWidget({
    required this.questName,
    required this.durationMs,
    required this.onDismiss,
  });

  @override
  State<_FinalUnlockPopupWidget> createState() =>
      __FinalUnlockPopupWidgetState();
}

class __FinalUnlockPopupWidgetState extends State<_FinalUnlockPopupWidget>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _fadeAnimation;
  late Animation<Offset> _slideAnimation;

  @override
  void initState() {
    super.initState();

    // アニメーションコントローラーの初期化
    _controller = AnimationController(
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 220),
      vsync: this,
    );

    // フェードアニメーション
    _fadeAnimation = Tween<double>(
      begin: 0.0,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    // スライドアニメーション（HTML版: translateY(8px) → translateY(0)）
    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.01), // 8px相当の微小な動き
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    // 表示開始
    _controller.forward();

    // 自動クローズタイマー
    Future.delayed(Duration(milliseconds: widget.durationMs), () {
      if (mounted) {
        _closePopup();
      }
    });
  }

  Future<void> _closePopup() async {
    await _controller.reverse();
    widget.onDismiss();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        // オーバーレイタップで閉じる
        _closePopup();
      },
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          return Container(
            color: Colors.black.withValues(alpha: 0.8 * _fadeAnimation.value),
            child: Center(
              child: SlideTransition(
                position: _slideAnimation,
                child: FadeTransition(opacity: _fadeAnimation, child: child),
              ),
            ),
          );
        },
        child: _buildPopupContent(context),
      ),
    );
  }

  Widget _buildPopupContent(BuildContext context) {
    // ここで Material でラップする
    return Material(
      type: MaterialType.transparency, // 背景を透明にしてデザインを崩さないようにする
      child: GestureDetector(
        onTap: () {}, // モーダル内のタップは伝播させない
        child: Container(
          width: MediaQuery.of(context).size.width,
          padding: EdgeInsets.symmetric(
            horizontal: 20,
            vertical: MediaQuery.of(context).size.width * 0.046,
          ),
          child: _FitTextWidget(text: '${widget.questName}が開放されました'),
        ),
      ),
    );
  }
}

/// HTML版のfitModalTitleToWidthを再現するウィジェット
class _FitTextWidget extends StatefulWidget {
  final String text;

  const _FitTextWidget({required this.text});

  @override
  State<_FitTextWidget> createState() => __FitTextWidgetState();
}

class __FitTextWidgetState extends State<_FitTextWidget> {
  double _fontSize = 28.0;
  bool _isAdjusted = false;

  @override
  void didUpdateWidget(_FitTextWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _isAdjusted = false;
    }
  }

  void _adjustFontSize(double availableWidth) {
    if (_isAdjusted) return;

    // 二分探索でフォントサイズを決定
    double low = 12.0;
    double high = 120.0;
    double best = 12.0;

    for (int i = 0; i < 12 && low <= high; i++) {
      final mid = (low + high) / 2;

      final textPainter = TextPainter(
        text: TextSpan(
          text: widget.text,
          style: TextStyle(fontSize: mid, fontWeight: FontWeight.w700),
        ),
        maxLines: 1,
        textDirection: TextDirection.ltr,
      )..layout();

      if (textPainter.width <= availableWidth) {
        best = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }

    if ((best - _fontSize).abs() > 0.1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {
            _fontSize = best;
            _isAdjusted = true;
          });
        }
      });
    } else {
      _isAdjusted = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 利用可能な幅を計算（LayoutBuilderのconstraintsから取得）
        final availableWidth = constraints.maxWidth;

        // フォントサイズ調整を実行
        _adjustFontSize(availableWidth);

        return Text(
          widget.text,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.clip, // clipに変更（縮小されるので溢れない）
          softWrap: false,
          style: TextStyle(
            fontSize: _fontSize,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        );
      },
    );
  }
}
