import 'package:flutter/material.dart';

import 'chart_hatch.dart';
import 'chart_palette.dart';
import 'chart_text.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Легенда
// ─────────────────────────────────────────────────────────────────────────────

/// Вид метки в легенде.
enum ChartLegendKind {
  /// Квадрат цвета ряда.
  swatch,

  /// Короткая линия (прошлый период).
  line,

  /// Штриховка «ещё идёт».
  running,

  /// Серая штриховка «не загрузилось».
  unknown,

  /// Точка с линией (сальдо дня, пересчитано): метка на той же оси, что и
  /// столбцы, — не отдельный ряд-столбец.
  dot,
}

/// Пункт легенды.
@immutable
class ChartLegendItem {
  const ChartLegendItem(
    this.label,
    this.color, {
    this.kind = ChartLegendKind.swatch,
  });

  final String label;
  final Color color;
  final ChartLegendKind kind;

  bool get isSeries => kind == ChartLegendKind.swatch;
}

/// Легенда графика.
///
/// Ряды (квадраты) — только когда их два и больше: у одного ряда легенда
/// лишняя, его называет заголовок. Состояния (линия прошлого периода,
/// штриховка «ещё идёт», «не загрузилось») показываются всегда, если
/// встречаются на графике: без подписи штриховку не прочитать.
class ChartLegend extends StatelessWidget {
  const ChartLegend({super.key, required this.items, this.compact = false});

  final List<ChartLegendItem> items;
  final bool compact;

  /// Пункты, которые легенда действительно покажет.
  static List<ChartLegendItem> visibleItems(List<ChartLegendItem> items) {
    final series = items.where((i) => i.isSeries).length;
    return <ChartLegendItem>[
      for (final i in items)
        if (!i.isSeries || series >= 2) i,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final shown = visibleItems(items);
    if (shown.isEmpty) return const SizedBox.shrink();
    final p = ChartPalette.of(context);
    final style = ChartText.body(compact ? 11.5 : 12.5, color: p.sub);
    return Wrap(
      spacing: compact ? 12 : 18,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final i in shown)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _mark(i, p),
              const SizedBox(width: 6),
              // Длинная подпись («Цена не указана — сумма неизвестна») на
              // телефоне переносится, а не вылезает за край карточки.
              Flexible(child: Text(i.label, style: style)),
            ],
          ),
      ],
    );
  }

  Widget _mark(ChartLegendItem i, ChartPalette p) {
    switch (i.kind) {
      case ChartLegendKind.swatch:
        return Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: i.color,
            borderRadius: BorderRadius.circular(3),
          ),
        );
      case ChartLegendKind.line:
        return Container(width: 16, height: 2, color: i.color);
      case ChartLegendKind.running:
        return HatchSwatch(background: p.runningTint(i.color), stripe: i.color);
      case ChartLegendKind.unknown:
        return HatchSwatch(
          background: p.unknownBg,
          stripe: p.unknownStripe,
          border: p.unknownStripe,
        );
      case ChartLegendKind.dot:
        return SizedBox(
          width: 16,
          height: 10,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(width: 16, height: 2, color: i.color),
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: i.color,
                  shape: BoxShape.circle,
                  border: Border.all(color: p.surface, width: 1.5),
                ),
              ),
            ],
          ),
        );
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Переключатель «пилюлями»
// ─────────────────────────────────────────────────────────────────────────────

/// Переключатель из сегментов-пилюль: «График | Таблица», «Поступило |
/// Начислено». Дорожка `#EEF3F1`, выбранный — белый с тёмно-бирюзовым
/// текстом.
class ChartSegmented<T> extends StatelessWidget {
  const ChartSegmented({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
    this.compact = false,
  });

  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;
  final String? semanticLabel;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    return Semantics(
      container: true,
      label: semanticLabel,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: p.segTrack,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Flexible: в узкой карточке сегменты сжимаются с многоточием,
            // а не вылезают за край.
            for (var i = 0; i < options.length; i++) ...[
              if (i > 0) const SizedBox(width: 2),
              Flexible(child: _segment(context, p, options[i])),
            ],
          ],
        ),
      ),
    );
  }

  Widget _segment(BuildContext context, ChartPalette p, (T, String) o) {
    final on = o.$1 == value;
    return Semantics(
      button: true,
      selected: on,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: on ? null : () => onChanged(o.$1),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: compact ? 28 : 30,
            padding: EdgeInsets.symmetric(horizontal: compact ? 11 : 14),
            decoration: BoxDecoration(
              color: on ? p.segSelected : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
              boxShadow: on && !p.dark
                  ? const <BoxShadow>[
                      BoxShadow(
                        color: Color(0x1F12201E),
                        blurRadius: 3,
                        offset: Offset(0, 1),
                      ),
                    ]
                  : null,
            ),
            // widthFactor: сегмент по ширине подписи — без него сегмент
            // растягивался на всю карточку.
            child: Align(
              widthFactor: 1,
              child: Text(
                o.$2,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: ChartText.body(
                  12.5,
                  color: on ? p.segSelectedText : p.sub,
                  weight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Пометки и состояния
// ─────────────────────────────────────────────────────────────────────────────

/// Вид пометки под графиком.
enum ChartNoteKind {
  /// Пояснение (как считается).
  info,

  /// Данные неполные: часть не прочитана, итог «не менее».
  partial,

  /// Раздел не загрузился — часть графика не нарисована.
  failed,
}

@immutable
class ChartNoteData {
  const ChartNoteData(this.text, {this.kind = ChartNoteKind.partial});

  final String text;
  final ChartNoteKind kind;
}

/// Пометка под графиком: значок + слова. Цвет состояния — только у значка,
/// текст — чернилами (цвет в одиночку смысла не несёт).
class ChartNote extends StatelessWidget {
  const ChartNote({super.key, required this.note});

  final ChartNoteData note;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final (icon, color) = switch (note.kind) {
      ChartNoteKind.info => (Icons.info_outline, p.muted),
      ChartNoteKind.partial => (Icons.error_outline, p.warn),
      ChartNoteKind.failed => (Icons.report_outlined, ChartHex.bad),
    };
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 15, color: color),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              note.text,
              style: ChartText.body(
                12,
                color: note.kind == ChartNoteKind.info ? p.sub : p.ink,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Состояние графика вместо осей.
enum ChartStateKind {
  /// Данных за период нет — и это правда, данные полные.
  empty,

  /// Данные неполные настолько, что график соврал бы.
  partial,

  /// Раздел не загрузился — вместо графика что не прочитано и «Повторить».
  failed,
}

/// Сообщение вместо графика: пустая ось на месте незагруженного раздела
/// читалась бы как «ничего не было», а это неправда.
class ChartStateMessage extends StatelessWidget {
  const ChartStateMessage({
    super.key,
    required this.kind,
    required this.title,
    this.message,
    this.onRetry,
  });

  final ChartStateKind kind;
  final String title;
  final String? message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final severe = kind != ChartStateKind.empty;
    final bg = severe ? p.warnBg : Colors.transparent;
    final border = severe ? p.warnBorder : p.border;
    final icon = switch (kind) {
      ChartStateKind.empty => Icons.bar_chart_outlined,
      ChartStateKind.partial => Icons.error_outline,
      ChartStateKind.failed => Icons.warning_amber_rounded,
    };
    return Semantics(
      container: true,
      liveRegion: severe,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: border),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              size: 22,
              color: severe ? const Color(0xFFB5701A) : p.muted,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: ChartText.body(
                      13.5,
                      color: p.ink,
                      weight: FontWeight.w700,
                    ),
                  ),
                  if (message != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      message!,
                      style: ChartText.body(
                        12.5,
                        color: severe ? p.warnText : p.sub,
                        height: 1.35,
                      ),
                    ),
                  ],
                  if (onRetry != null) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('Повторить'),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Подсказка
// ─────────────────────────────────────────────────────────────────────────────

/// Строка подсказки.
@immutable
class ChartTipLine {
  const ChartTipLine(this.text, {this.strong = false, this.swatch});

  final String text;

  /// Главная цифра строки — белым жирным.
  final bool strong;

  /// Метка ряда слева (цвет несёт метка, не текст).
  final Color? swatch;
}

/// Подсказка столбца/строки: заголовок (дата) и строки.
@immutable
class ChartTip {
  const ChartTip(this.title, this.lines);

  final String title;
  final List<ChartTipLine> lines;
}

/// Подсказка: тёмная плашка, радиус 10. Значение, видное только в
/// подсказке, есть ещё и в таблице — подсказка не единственный путь.
class ChartTooltipBox extends StatelessWidget {
  const ChartTooltipBox({super.key, required this.tip, this.maxWidth = 260});

  final ChartTip tip;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
        decoration: BoxDecoration(
          color: p.tooltipBg,
          borderRadius: BorderRadius.circular(10),
          boxShadow: const <BoxShadow>[
            BoxShadow(
              color: Color(0x4012201E),
              blurRadius: 24,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tip.title, style: ChartText.body(12, color: p.tooltipSub)),
            for (final l in tip.lines)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (l.swatch != null) ...[
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: l.swatch,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        l.text,
                        style: ChartText.body(
                          12,
                          color: l.strong ? p.tooltipFg : p.tooltipMuted,
                          weight: l.strong ? FontWeight.w700 : FontWeight.w400,
                          tabular: true,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Карточка графика
// ─────────────────────────────────────────────────────────────────────────────

/// Карточка графика: заголовок, подзаголовок (единица и как нажимать),
/// переключатели справа, легенда, сам график, пометки о неполноте и подпись
/// внизу.
///
/// [child] `null` — график свёрнут (выбрана «Таблица»): остаются заголовок
/// и переключатели, чтобы вернуть график одним нажатием.
class ChartCard extends StatelessWidget {
  const ChartCard({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const <Widget>[],
    this.legend = const <ChartLegendItem>[],
    this.child,
    this.notes = const <ChartNoteData>[],
    this.footer,
    this.semanticLabel,
    this.compact = false,
  });

  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final List<ChartLegendItem> legend;
  final Widget? child;

  /// Неполнота словами: что не загрузилось, что усечено.
  final List<ChartNoteData> notes;

  /// Пояснение внизу (как считается).
  final String? footer;

  /// Итог графика одной фразой — для чтения с экрана.
  final String? semanticLabel;

  /// Телефон: поля и шрифты меньше.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final head = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: ChartText.title(compact ? 16 : 18, color: p.ink)),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(
            subtitle!,
            style: ChartText.body(compact ? 12 : 12.5, color: p.sub),
          ),
        ],
      ],
    );
    final legendItems = ChartLegend.visibleItems(legend);
    return Semantics(
      container: true,
      label: semanticLabel,
      child: Container(
        width: double.infinity,
        padding: compact
            ? const EdgeInsets.fromLTRB(14, 14, 14, 12)
            : const EdgeInsets.fromLTRB(22, 20, 22, 18),
        decoration: p.cardDecoration(radius: compact ? 16 : 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (actions.isEmpty)
              head
            else
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.start,
                spacing: 12,
                runSpacing: 10,
                children: [
                  head,
                  Wrap(spacing: 8, runSpacing: 8, children: actions),
                ],
              ),
            if (child != null) ...[
              if (legendItems.isNotEmpty && !compact) ...[
                const SizedBox(height: 16),
                ChartLegend(items: legend),
              ],
              SizedBox(height: compact ? 10 : 14),
              child!,
              if (legendItems.isNotEmpty && compact) ...[
                const SizedBox(height: 10),
                ChartLegend(items: legend, compact: true),
              ],
              for (final n in notes) ChartNote(note: n),
              if (footer != null) ...[
                const SizedBox(height: 10),
                Text(
                  footer!,
                  style: ChartText.body(12, color: p.sub, height: 1.35),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
