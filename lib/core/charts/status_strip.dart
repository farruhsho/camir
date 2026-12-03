import 'package:flutter/material.dart';

import 'chart_card.dart';
import 'chart_hatch.dart';
import 'chart_palette.dart';
import 'chart_text.dart';

/// Состояние клетки ленты.
///
/// Цвета состояний (зелёный, янтарный, красный) — только здесь, где цвет
/// ЗНАЧИТ состояние, и всегда вместе со значком и словом в легенде:
/// дальтоник и печать на ч/б принтере читают значок.
enum StripStatus {
  /// Всё сошлось.
  ok,

  /// Проблема (недостача или излишек).
  problem,

  /// Предупреждение (пересчёт не сходится со снимком).
  warning,

  /// Внимание (смена открыта дольше суток).
  attention,

  /// Ещё идёт (смена открыта).
  running,

  /// Не посчитано — НЕ «всё хорошо»: штриховка и вопрос.
  unknown,
}

/// Клетка ленты.
@immutable
class StripCell {
  const StripCell({required this.label, required this.status, this.tip});

  /// Подпись под клеткой: «28.11».
  final String label;
  final StripStatus status;
  final ChartTip? tip;
}

/// Значок состояния.
IconData stripIcon(StripStatus s) => switch (s) {
  StripStatus.ok => Icons.check_rounded,
  StripStatus.problem => Icons.priority_high_rounded,
  StripStatus.warning => Icons.sync_problem_rounded,
  StripStatus.attention => Icons.schedule_rounded,
  StripStatus.running => Icons.more_horiz_rounded,
  StripStatus.unknown => Icons.question_mark_rounded,
};

/// Лента состояний по сменам: одна клетка на смену по времени, значок
/// внутри, подпись под ней; легенда со счётчиками сверху. Нажатие —
/// расшифровка смены.
class StatusStrip extends StatelessWidget {
  const StatusStrip({
    super.key,
    required this.cells,
    required this.labels,
    this.onTap,
    this.compact = false,
    this.semanticLabel,
  });

  final List<StripCell> cells;

  /// Подписи состояний для легенды («Сошлось», «Расхождение»…).
  final Map<StripStatus, String> labels;
  final void Function(int index)? onTap;
  final bool compact;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final counts = <StripStatus, int>{};
    for (final c in cells) {
      counts[c.status] = (counts[c.status] ?? 0) + 1;
    }
    // Месяц смен (31 клетка) — одной строкой на широком экране.
    final size = compact ? 24.0 : 28.0;
    final slot = compact ? 34.0 : 38.0;
    final legend = Wrap(
      spacing: compact ? 12 : 18,
      runSpacing: 6,
      children: [
        for (final s in StripStatus.values)
          if ((counts[s] ?? 0) > 0)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _StripBox(status: s, size: 16, palette: p),
                const SizedBox(width: 6),
                Text(
                  '${labels[s] ?? s.name}: ${counts[s]}',
                  style: ChartText.body(compact ? 11.5 : 12.5, color: p.sub),
                ),
              ],
            ),
      ],
    );
    final parts = <String>[
      for (final s in StripStatus.values)
        if ((counts[s] ?? 0) > 0) '${labels[s] ?? s.name}: ${counts[s]}',
    ];
    return Semantics(
      container: true,
      label:
          semanticLabel ??
          'Смен: ${cells.length}. ${parts.join('; ')}. Подробно — в таблице.',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            legend,
            const SizedBox(height: 14),
            Wrap(
              spacing: 0,
              runSpacing: 10,
              children: [
                for (var i = 0; i < cells.length; i++)
                  SizedBox(width: slot, child: _cell(context, p, i, size)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _cell(BuildContext context, ChartPalette p, int i, double size) {
    final c = cells[i];
    Widget box = _StripBox(status: c.status, size: size, palette: p);
    final tip = c.tip;
    if (tip != null) {
      box = Tooltip(
        richMessage: TextSpan(
          children: [
            TextSpan(
              text: tip.title,
              style: ChartText.body(12, color: p.tooltipSub),
            ),
            for (final l in tip.lines)
              TextSpan(
                text: '\n${l.text}',
                style: ChartText.body(
                  12,
                  color: l.strong ? p.tooltipFg : p.tooltipMuted,
                  weight: l.strong ? FontWeight.w700 : FontWeight.w400,
                  height: 1.4,
                ),
              ),
          ],
        ),
        decoration: BoxDecoration(
          color: p.tooltipBg,
          borderRadius: BorderRadius.circular(10),
        ),
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
        waitDuration: const Duration(milliseconds: 150),
        child: box,
      );
    }
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        box,
        const SizedBox(height: 4),
        Text(
          c.label,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.clip,
          style: ChartText.body(
            compact ? 9.5 : 10.5,
            color: p.sub,
            tabular: true,
          ),
        ),
      ],
    );
    if (onTap == null) return body;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onTap!(i),
        child: body,
      ),
    );
  }
}

class _StripBox extends StatelessWidget {
  const _StripBox({
    required this.status,
    required this.size,
    required this.palette,
  });

  final StripStatus status;
  final double size;
  final ChartPalette palette;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final radius = size >= 24 ? 8.0 : 4.0;
    final (Color? fill, Color icon, Color? border) = switch (status) {
      StripStatus.ok => (
        Color.lerp(p.goodText, p.surface, p.dark ? 0.75 : 0.86),
        p.goodText,
        null,
      ),
      StripStatus.problem => (
        p.dark ? p.badText : ChartHex.bad,
        p.dark ? const Color(0xFF1B0F0E) : const Color(0xFFFFFFFF),
        null,
      ),
      StripStatus.warning => (p.warn, ChartHex.ink, null),
      StripStatus.attention => (p.warnBg, p.warnText, p.warnBorder),
      StripStatus.running => (null, p.chipOnText, null),
      StripStatus.unknown => (null, p.sub, null),
    };
    final glyph = Icon(stripIcon(status), size: size * 0.6, color: icon);
    if (fill == null) {
      final hatch = status == StripStatus.running;
      return SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _HatchCell(
            radius: radius,
            background: hatch ? p.runningTint(p.income) : p.unknownBg,
            stripe: hatch ? p.income : p.unknownStripe,
            border: hatch ? null : p.unknownStripe,
          ),
          child: Center(
            child: Container(
              padding: const EdgeInsets.all(1),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(size),
              ),
              child: glyph,
            ),
          ),
        ),
      );
    }
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(radius),
        border: border == null ? null : Border.all(color: border),
      ),
      child: glyph,
    );
  }
}

class _HatchCell extends CustomPainter {
  _HatchCell({
    required this.radius,
    required this.background,
    required this.stripe,
    this.border,
  });

  final double radius;
  final Color background;
  final Color stripe;
  final Color? border;

  @override
  void paint(Canvas canvas, Size size) => paintHatch(
    canvas,
    RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
    background: background,
    stripe: stripe,
    stripeWidth: 1.6,
    period: 4,
    border: border,
  );

  @override
  bool shouldRepaint(_HatchCell old) =>
      old.radius != radius ||
      old.background != background ||
      old.stripe != stripe ||
      old.border != border;
}
