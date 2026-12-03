import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Штриховка 135° (полосы «/»), как `repeating-linear-gradient(135deg, A 0
/// 2px, B 2px 4px)` макета.
///
/// Два смысла, оба — «это не обычное значение»:
///  * «ещё идёт» (сегодня, текущая неделя) — цвет ряда по светлой ступени;
///  * «не загрузилось» — серая штриховка по фону с рамкой и «—» рядом.
/// Штриховка, а не бледная заливка: бледный столбец читался бы как «мало».
void paintHatch(
  Canvas canvas,
  RRect area, {
  required Color background,
  required Color stripe,
  double stripeWidth = 2,
  double period = 4,
  Color? border,
}) {
  final rect = area.outerRect;
  if (rect.width <= 0 || rect.height <= 0) return;
  canvas.save();
  canvas.clipRRect(area);
  canvas.drawRect(rect, Paint()..color = background);
  final paint = Paint()
    ..color = stripe
    ..strokeWidth = stripeWidth
    ..isAntiAlias = true;
  // Полосы «/» с шагом [period] ПОПЕРЁК полосы: по горизонтали — period·√2.
  final dx = period * math.sqrt2;
  final h = rect.height;
  for (var x = rect.left - h; x < rect.right + dx; x += dx) {
    canvas.drawLine(Offset(x, rect.bottom), Offset(x + h, rect.top), paint);
  }
  canvas.restore();
  if (border != null) {
    canvas.drawRRect(
      area.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = border,
    );
  }
}

/// Квадратик штриховки — для легенды и подписей состояний.
class HatchSwatch extends StatelessWidget {
  const HatchSwatch({
    super.key,
    required this.background,
    required this.stripe,
    this.border,
    this.size = const Size(10, 10),
    this.radius = 3,
  });

  final Color background;
  final Color stripe;
  final Color? border;
  final Size size;
  final double radius;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: size,
    painter: _HatchBoxPainter(background, stripe, border, radius),
  );
}

class _HatchBoxPainter extends CustomPainter {
  _HatchBoxPainter(this.background, this.stripe, this.border, this.radius);

  final Color background;
  final Color stripe;
  final Color? border;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    paintHatch(
      canvas,
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
      background: background,
      stripe: stripe,
      stripeWidth: 1.6,
      period: 3.2,
      border: border,
    );
  }

  @override
  bool shouldRepaint(_HatchBoxPainter old) =>
      old.background != background ||
      old.stripe != stripe ||
      old.border != border ||
      old.radius != radius;
}
