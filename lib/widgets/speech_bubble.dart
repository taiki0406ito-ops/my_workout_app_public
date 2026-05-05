import 'package:flutter/material.dart';

class SpeechBubble extends StatelessWidget {
  const SpeechBubble({
    super.key,
    required this.text,
    this.maxWidth = 220,
    this.bubbleHeight = 100.0,
    this.upwardOffset = 0.0,
    this.showTail = true,
    this.padding,
  });

  final String text;
  final double maxWidth;
  final double bubbleHeight;
  final double upwardOffset;
  final bool showTail;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    
    // CSS: font-size: clamp(11px, 3.59vw, 50px);
    final fontSize = (w * 0.0359).clamp(11.0, 50.0);

    // CSS: border-radius: clamp(6px, 2.56vw, 30px);
    final borderRadiusVal = (w * 0.0256).clamp(6.0, 30.0);

    final effectivePadding = padding ?? EdgeInsets.symmetric(
      horizontal: fontSize * 1.0,
      vertical: fontSize * 0.8,
    );

    return CustomPaint(
      painter: showTail
          ? _SpeechBubblePainter(
              radius: borderRadiusVal,
              screenWidth: w,
              showTail: showTail,
            )
          : null,
      child: Container(
        width: maxWidth,
        constraints: BoxConstraints(
          minHeight: (w * 0.1026).clamp(30.0, 100.0),
        ),
        decoration: showTail ? null : BoxDecoration(
          color: const Color(0xFFF0F0F0),
          borderRadius: BorderRadius.circular(borderRadiusVal),
        ),
        padding: effectivePadding,
        child: Center(
          child: Text(
            text,
            style: TextStyle(
              fontSize: fontSize,
              height: 1.3,
              color: Colors.black,
              fontWeight: FontWeight.w400,
            ),
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}

class _SpeechBubblePainter extends CustomPainter {
  final double radius;
  final double screenWidth;
  final bool showTail;

  _SpeechBubblePainter({
    required this.radius,
    required this.screenWidth,
    required this.showTail,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFFF0F0F0)
      ..style = PaintingStyle.fill;

    // 本体（角丸長方形）
    final rRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, size.width, size.height),
      Radius.circular(radius),
    );
    canvas.drawRRect(rRect, paint);

    // しっぽ - showTailがtrueの時のみ描画
    if (showTail) {
      _drawCSSExactTail(canvas, size, paint);
    }
  }

  void _drawCSSExactTail(Canvas canvas, Size size, Paint paint) {
    final vw = screenWidth / 100.0;
    final path = Path();
    
    final startX = radius * 0.6; 
    final startY = size.height;

    path.moveTo(startX, startY);

    // 外側のカーブ（先端へ向かう）
    path.cubicTo(
      startX - (1.0 * vw), startY + (0.8 * vw), 
      startX - (2.2 * vw), startY + (1.8 * vw), 
      startX - (5.2 * vw), startY + (1.2 * vw), 
    );

    // 内側のカーブ（本体へ戻る）
    path.cubicTo(
      startX - (2.5 * vw), startY + (1.5 * vw), 
      0, size.height - (radius * 0.5),          
      0, size.height - radius,                  
    );

    path.lineTo(startX, startY);
    path.close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SpeechBubblePainter oldDelegate) {
    return oldDelegate.radius != radius || 
           oldDelegate.screenWidth != screenWidth ||
           oldDelegate.showTail != showTail;
  }
}