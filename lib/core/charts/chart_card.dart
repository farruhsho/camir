import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import 'chart_hatch.dart';
import 'chart_palette.dart';
import 'chart_text.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Легенда
// ─────────────────────────────────────────────────────────────────────────────

/// Вид метки в легенде.
enum ChartLegendKind {
  /// Квадрат цвета ряда (столбцы, полосы).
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

  /// Вертикальная полоса-диапазон (наличные в ящике: от открытия до
  /// закрытия смены) — уровень, не сумма.
  rangeBar,

  /// Пустое кольцо — точка, значение которой неизвестно (расхождение смены
  /// не посчитано): не ноль и не «всё в порядке».
  ring,

  /// Серая штриховка «перемещение» (изъятия, внесения) — та же, что у
  /// `ColumnSeriesStyle.move` и шага «перемещение» в «мосте». Не путать с
  /// [unknown]: у той белый фон и рамка.
  move,

  /// Одинокая точка с кольцом цвета фона, БЕЗ линии: «Результат» строки
  /// расходящихся полос, «Пересчитано» у уровней смены. Раньше они шли
  /// пунктом [dot] — «линия с точкой», — а на графике линии нет: метка
  /// легенды не совпадала с меткой графика.
  point,

  /// Короткая ВЕРТИКАЛЬНАЯ черта: отметка прошлого периода поперёк полосы
  /// рейтинга («По услугам»). Горизонтальная [line] здесь не годится — на
  /// графике такой линии нет, и метка легенды не совпала бы с меткой.
  tick,

  /// Штриховка цвета ряда с рамкой того же цвета — значение-граница («не
  /// более», «не менее»): вклад услуги, у которой часть затрат не учтена
  /// ([paintBoundHatch]). Состояние значения, а не отдельный ряд.
  bound,
}

/// С какой стороны известно значение: «не менее X» или «не более X».
///
/// ЗАЧЕМ В НАБОРЕ ГРАФИКОВ. До отчёта 15 у метки было два состояния: число
/// (сплошная заливка) или «неизвестно» (серая штриховка и «—»). Вклад
/// услуги, у которой у части позиций нормы нет цены, — ни то, ни другое:
/// верхняя граница известна и полезна, но нарисованная сплошной полосой
/// она выглядела бы точной суммой — как в старой «Марже по услугам».
enum ChartBound { atLeast, atMost }

/// «не менее» / «не более».
String chartBoundWord(ChartBound b) =>
    b == ChartBound.atLeast ? 'не менее' : 'не более';

/// Штриховка значения-границы: полосы цвета ряда по его светлой ступени и
/// рамка того же цвета. Рамка отличает её от штриховки «ещё идёт» (без
/// рамки), серый цвет «неизвестно» — от неё же: граница — это всё-таки
/// значение своего ряда.
void paintBoundHatch(Canvas canvas, RRect area, ChartPalette p, Color color) =>
    paintHatch(
      canvas,
      area,
      background: p.runningTint(color),
      stripe: color,
      border: color,
    );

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

  /// Метка ряда (квадрат, полоса-диапазон): у единственной такой метки
  /// легенда лишняя, если на графике нет меток другого вида.
  bool get isSeries =>
      kind == ChartLegendKind.swatch || kind == ChartLegendKind.rangeBar;

  /// Вид метки на графике для правила «квадраты — от двух»; `null` —
  /// состояние («ещё идёт», «не загрузилось»), а не отдельная метка.
  String? get markKind => switch (kind) {
    ChartLegendKind.swatch => 'bar',
    ChartLegendKind.rangeBar => 'range',
    ChartLegendKind.dot || ChartLegendKind.point => 'dot',
    ChartLegendKind.line => 'line',
    ChartLegendKind.tick => 'tick',
    ChartLegendKind.move => 'hatch',
    ChartLegendKind.ring => 'ring',
    ChartLegendKind.running ||
    ChartLegendKind.unknown ||
    ChartLegendKind.bound => null,
  };
}

/// Фон штриховки «перемещение» — как у шага «перемещение» в «мосте»
/// (`WaterfallRows`): [ChartPalette.moveBg] (`#E4EAE7` в светлой теме,
/// дорожка — в тёмной).
Color chartMoveBackground(ChartPalette p) => p.moveBg;

/// Штриховка «неизвестно» (не загрузилось, не посчитано): серые полосы по
/// фону карточки с рамкой. Одна на все графики набора.
///
/// Раньше один и тот же вызов `paintHatch(background: p.unknownBg, stripe:
/// p.unknownStripe, border: p.unknownStripe)` был переписан в девяти местах
/// (столбцы, полосы, рейтинг, клетки, уровни…): поправить вид «неизвестно»
/// значило найти все девять.
void paintUnknownHatch(
  Canvas canvas,
  RRect area,
  ChartPalette p, {
  double stripeWidth = 1.5,
  double period = 4,
  Color? stripe,
}) => paintHatch(
  canvas,
  area,
  background: p.unknownBg,
  stripe: stripe ?? p.unknownStripe,
  stripeWidth: stripeWidth,
  period: period,
  border: p.unknownStripe,
);

/// Штриховка «перемещение» (изъятия, внесения): полосы `p.muted` (`#8C9C97`)
/// по [chartMoveBackground], без рамки. Одна на столбцы (`ColumnSeriesStyle.move`)
/// и легенду ([ChartLegendKind.move]); у «неизвестно» — другая: белый фон и
/// рамка.
///
/// [stripe] — свой цвет полос у шага «моста» со своим тоном; по умолчанию
/// `p.muted`. Столбцы и легенда его не передают.
void paintMoveHatch(
  Canvas canvas,
  RRect area,
  ChartPalette p, {
  Color? stripe,
}) => paintHatch(
  canvas,
  area,
  background: chartMoveBackground(p),
  stripe: stripe ?? p.muted,
);

/// Легенда графика.
///
/// Квадраты рядов показываются, когда на графике две метки и больше: два
/// ряда ИЛИ метки разного вида (полоса-диапазон и точка, столбец и линия
/// прошлого периода). У одного ряда без других меток легенда лишняя — его
/// называет заголовок. Раньше считались только ряды: у «наличных в ящике»
/// легенда показывала точку «пересчитано», а полосу — нет. Состояния
/// (штриховка «ещё идёт», «не загрузилось») и метки не-рядов (линия,
/// точка, кольцо, перемещение) показываются всегда, если встречаются на
/// графике: без подписи их не прочитать.
///
/// Пункты переносятся на новые строки, длинная подпись — по словам; метка
/// стоит у ПЕРВОЙ строки подписи.
class ChartLegend extends StatelessWidget {
  const ChartLegend({super.key, required this.items, this.compact = false});

  final List<ChartLegendItem> items;
  final bool compact;

  /// Пункты, которые легенда действительно покажет.
  static List<ChartLegendItem> visibleItems(List<ChartLegendItem> items) {
    final series = items.where((i) => i.isSeries).length;
    final kinds = <String>{
      for (final i in items)
        if (i.markKind != null) i.markKind!,
    };
    final showSeries = series >= 2 || kinds.length >= 2;
    return <ChartLegendItem>[
      for (final i in items)
        if (!i.isSeries || showSeries) i,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final shown = visibleItems(items);
    if (shown.isEmpty) return const SizedBox.shrink();
    final p = ChartPalette.of(context);
    final style = DefaultTextStyle.of(
      context,
    ).style.merge(ChartText.body(compact ? 11.5 : 12.5, color: p.sub));
    // Высота первой строки подписи этим стилем и масштабом шрифта: метка
    // ставится по её середине, а не по середине перенесённого абзаца.
    final tp = TextPainter(
      text: TextSpan(text: 'Ag', style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final lineH = tp.height;
    tp.dispose();
    return Wrap(
      spacing: compact ? 12 : 18,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final i in shown)
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: lineH,
                child: Center(child: _mark(i, p)),
              ),
              const SizedBox(width: 6),
              // Длинная подпись («Прошлый период · 05.10.2026 – 03.11.2026»)
              // на телефоне переносится, а не вылезает за край карточки.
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
      case ChartLegendKind.rangeBar:
        return Container(
          width: 6,
          height: 13,
          decoration: BoxDecoration(
            color: i.color,
            borderRadius: BorderRadius.circular(3),
          ),
        );
      case ChartLegendKind.ring:
        return Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: i.color, width: 1.6),
          ),
        );
      case ChartLegendKind.move:
        return HatchSwatch(background: chartMoveBackground(p), stripe: p.muted);
      case ChartLegendKind.line:
        return Container(width: 16, height: 2, color: i.color);
      case ChartLegendKind.tick:
        return Container(width: 2, height: 13, color: i.color);
      case ChartLegendKind.running:
        return HatchSwatch(background: p.runningTint(i.color), stripe: i.color);
      case ChartLegendKind.unknown:
        return HatchSwatch(
          background: p.unknownBg,
          stripe: p.unknownStripe,
          border: p.unknownStripe,
        );
      case ChartLegendKind.bound:
        return HatchSwatch(
          background: p.runningTint(i.color),
          stripe: i.color,
          border: i.color,
        );
      case ChartLegendKind.point:
        return Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: i.color,
            shape: BoxShape.circle,
            border: Border.all(color: p.surface, width: 1.5),
          ),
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
    this.scroll = false,
  });

  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;
  final String? semanticLabel;
  final bool compact;

  /// Не помещается в ширину — листается вбок, подписи целиком. Раньше
  /// сегменты только сжимались с многоточием: три варианта отчёта
  /// «Возвраты» на телефоне читались «Кто оформ…».
  final bool scroll;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final track = Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: p.segTrack,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Flexible: в узкой карточке сегменты сжимаются с многоточием, а
          // не вылезают за край ([scroll] — листаются целиком).
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: 2),
            scroll
                ? _RevealWhenSelected(
                    selected: options[i].$1 == value,
                    child: _segment(context, p, options[i]),
                  )
                : Flexible(child: _segment(context, p, options[i])),
          ],
        ],
      ),
    );
    return Semantics(
      container: true,
      label: semanticLabel,
      child: scroll
          ? SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: track,
            )
          : track,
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

/// Выбранный сегмент листаемого переключателя — в окне прокрутки.
///
/// Переключатель открывался на начале, и выбранный вариант справа («Кто
/// оформил» в «Возвратах» на телефоне при крупном шрифте) был наполовину за
/// краем: какой вариант на экране — не видно. Листается только своя
/// прокрутка переключателя: [Scrollable.ensureVisible] листал бы и
/// страницу, и экран прыгал бы к графику.
class _RevealWhenSelected extends StatefulWidget {
  const _RevealWhenSelected({required this.selected, required this.child});

  final bool selected;
  final Widget child;

  @override
  State<_RevealWhenSelected> createState() => _RevealWhenSelectedState();
}

class _RevealWhenSelectedState extends State<_RevealWhenSelected> {
  @override
  void initState() {
    super.initState();
    if (widget.selected) _reveal(Duration.zero);
  }

  @override
  void didUpdateWidget(_RevealWhenSelected old) {
    super.didUpdateWidget(old);
    if (widget.selected && !old.selected) {
      _reveal(const Duration(milliseconds: 160));
    }
  }

  void _reveal(Duration duration) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = context.findRenderObject();
      final position = Scrollable.maybeOf(context)?.position;
      if (box == null || position == null || !position.hasContentDimensions) {
        return;
      }
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      // Наименьший сдвиг, при котором сегмент целиком в окне: между «конец
      // сегмента у правого края» и «начало у левого».
      final atEnd = viewport.getOffsetToReveal(box, 1).offset;
      final atStart = viewport.getOffsetToReveal(box, 0).offset;
      final target = position.pixels
          .clamp(math.min(atEnd, atStart), math.max(atEnd, atStart))
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((target - position.pixels).abs() < 0.5) return;
      if (duration == Duration.zero) {
        position.jumpTo(target);
      } else {
        position.animateTo(target, duration: duration, curve: Curves.easeOut);
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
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
  const ChartTooltipBox({
    super.key,
    required this.tip,
    this.maxWidth = 260,
    this.maxHeight,
    this.actionLabel,
    this.onAction,
  });

  final ChartTip tip;
  final double maxWidth;

  /// Не выше этого: строки подсказки прокручиваются внутри плашки, а полоса
  /// действия остаётся внизу, в границах графика.
  ///
  /// ЗАЧЕМ. Закреплённая подсказка стоит вверху графика и свисала ниже его
  /// низа, когда строк много (сегодняшний день с прошлым периодом и «не
  /// менее»). Касание за пределами графика до неё не доходит — Flutter не
  /// проверяет попадание вне рамки, — и «Подробнее ›» под графиком было не
  /// нажать, а касание мимо закрывало подсказку. `null` — во весь рост
  /// (подсказка мыши, она нажатий не принимает).
  final double? maxHeight;

  /// Действие внизу подсказки («Подробнее ›») — для касания: на телефоне
  /// первое касание показывает подсказку, а расшифровка открывается отсюда.
  /// Показывается, только если задан [onAction]; полоса во всю ширину и не
  /// ниже 36 px — чтобы попасть пальцем.
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final head = <Widget>[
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
    ];
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: maxWidth,
        maxHeight: maxHeight ?? double.infinity,
      ),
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
            if (maxHeight == null)
              ...head
            else
              Flexible(
                child: _TipScroll(color: p.tooltipSub, children: head),
              ),
            if (onAction != null) ...[
              // Черта отделяет действие от цифр: без неё «Подробнее ›»
              // читалось бы ещё одной строкой подсказки.
              Container(
                height: 1,
                margin: const EdgeInsets.only(top: 8),
                color: p.tooltipSub.withValues(alpha: 0.35),
              ),
              Semantics(
                button: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onAction,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: 36,
                      minWidth: double.infinity,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        actionLabel ?? 'Подробнее ›',
                        style: ChartText.body(
                          12.5,
                          color: p.tooltipFg,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Строки подсказки, которые не поместились в [ChartTooltipBox.maxHeight]:
/// прокручиваются, и полоса прокрутки видна — иначе обрезанный хвост
/// подсказки выглядел бы её концом.
class _TipScroll extends StatefulWidget {
  const _TipScroll({required this.color, required this.children});

  final Color color;
  final List<Widget> children;

  @override
  State<_TipScroll> createState() => _TipScrollState();
}

class _TipScrollState extends State<_TipScroll> {
  final ScrollController _ctrl = ScrollController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RawScrollbar(
    controller: _ctrl,
    thumbVisibility: true,
    thickness: 3,
    radius: const Radius.circular(2),
    thumbColor: widget.color.withValues(alpha: 0.7),
    child: SingleChildScrollView(
      controller: _ctrl,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: widget.children,
      ),
    ),
  );
}

/// Подсказка над точкой [x] области графика шириной [contentW] — слой для
/// `Stack` области.
///
/// Без прокрутки ([window] — `null`) подсказка прижимается к краям области,
/// как раньше. В прокрутке — к ВИДИМОМУ окну шириной [window] (сдвиг — из
/// [scroll]; прокрутка развёрнута: сдвиг 0 — правый край). Раньше и в
/// прокрутке она прижималась к краям всего содержимого: у столбцов у левого
/// края окна (после прокрутки — и у правого) плашка уходила за край, окно её
/// обрезало, и закреплённое касанием «Подробнее ›» было не прочитать и не
/// нажать — на телефоне это единственный путь к операциям дня.
Widget chartTooltipLayer({
  required double x,
  required double contentW,
  required double tipW,
  required Widget Function(double width) builder,
  double? window,
  ScrollController? scroll,
}) {
  if (window == null || scroll == null) {
    return Positioned(
      top: 0,
      left: (x - tipW / 2).clamp(0.0, math.max(0.0, contentW - tipW)),
      width: tipW,
      child: builder(tipW),
    );
  }
  return Positioned.fill(
    child: ListenableBuilder(
      listenable: scroll,
      builder: (context, _) {
        final off = scroll.hasClients ? scroll.offset : 0.0;
        final visR = contentW - off;
        final visL = visR - window;
        final w = math.min(tipW, window);
        final left = (x - w / 2)
            .clamp(visL, math.max(visL, visR - w))
            .toDouble();
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(top: 0, left: left, width: w, child: builder(w)),
          ],
        );
      },
    ),
  );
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
