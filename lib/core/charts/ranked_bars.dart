import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_card.dart' show paintMoveHatch, paintUnknownHatch;
import 'chart_palette.dart';
import 'chart_text.dart';

/// Строка рейтинга.
@immutable
class RankedItem {
  const RankedItem({
    required this.label,
    required this.value,
    this.note,
    this.color,
    this.parts = const <num?>[],
    this.previous,
  });

  final String label;

  /// Значение прошлого периода — вертикальной чертой поперёк дорожки на той
  /// же шкале (как линия прошлого периода у столбцов); `null` — отметки
  /// нет. Шкала рейтинга учитывает и отметки: услуга, упавшая до нуля,
  /// показывает, откуда упала.
  final num? previous;

  /// `null` — сумма неизвестна: вместо полосы серая штриховка 28 px, вместо
  /// числа «—», и доли всего рейтинга не печатаются (см. [RankedBars]).
  final num? value;

  /// Части полосы (наличными | безналичными) — стопкой в длине [value],
  /// цветами [RankedBars.partColors]. Пусто — полоса одним цветом. Часть
  /// неизвестна — полоса одним цветом: делить её было бы нечем.
  final List<num?> parts;

  /// Приглушённая пометка после числа: «−1 200 возвраты», «ср. 2 500».
  final String? note;

  /// Свой цвет строки (цвет следует сущности); `null` — общий цвет рейтинга.
  final Color? color;
}

/// Разделитель групп перед строкой [beforeIndex]: «A — 82 % начисленного».
@immutable
class RankedDivider {
  const RankedDivider(this.beforeIndex, this.label);

  final int beforeIndex;
  final String label;
}

/// Строка под рейтингом — не в рейтинге и без полосы: остаток («Не
/// разложено по прайсу»), «Без исполнителя».
@immutable
class RankedResidual {
  const RankedResidual(this.label, this.valueText, {this.note});

  final String label;
  final String valueText;
  final String? note;
}

/// Сумма «Прочих» и неполнота её: свёрнутые строки с неизвестной суммой
/// делают итог «не менее».
@immutable
class RankedOthers {
  const RankedOthers(this.count, this.sum, this.partial);

  final int count;
  final num sum;
  final bool partial;
}

/// Свёртка хвоста рейтинга: первые [topN] строк и «Прочие (N)» из остальных.
/// Сумма показанных строк и «Прочих» равна сумме всех строк — свёртка ничего
/// не теряет.
///
/// Хвост из одной строки не сворачивается: «Прочие (1)» прятало бы одну
/// строку за безликой подписью — показывается она сама.
RankedOthers? rankedOthers(List<RankedItem> items, int topN) {
  if (items.length <= topN + 1) return null;
  num sum = 0;
  var partial = false;
  for (final i in items.skip(topN)) {
    if (i.value == null) {
      partial = true;
    } else {
      sum += i.value!;
    }
  }
  return RankedOthers(items.length - topN, sum, partial);
}

/// Рейтинг горизонтальными полосами: место, подпись, сумма и доля, полоса
/// 10 px на дорожке. Первые [topN] и «Прочие (N)» серым; «Показать все»
/// раскрывает список. Разделители групп (ABC) — тонкой линией с подписью.
///
/// Полосы одного цвета: длина уже показывает сумму, разные цвета здесь только
/// мешали бы. Строки упорядочены вызывающим (обычно по убыванию).
///
/// Сумма строки неизвестна (`null`) — на месте полосы серая штриховка
/// [unknownStubWidth] px с рамкой (как заглушка «не загрузилось» у
/// столбцов), справа «—», и доли НЕ печатаются ни у одной строки (суммы
/// остаются), а под рейтингом сказано почему. Раньше у такой строки было
/// пустое место — оно читалось как ноль, — а доли остальных считались от
/// известной суммы и молча завышались (как было у `SegmentedBar`).
class RankedBars extends StatefulWidget {
  const RankedBars({
    super.key,
    required this.items,
    required this.color,
    this.topN = 8,
    this.dividers = const <RankedDivider>[],
    this.residual = const <RankedResidual>[],
    this.total,
    this.format = chartMoney,
    this.othersComparable = true,
    this.onTap,
    this.semanticLabel,
    this.partColors,
    this.sharesHidden = false,
    this.hatched = false,
  });

  /// Полосы — серой штриховкой «перемещение» (изъятия, внесения), как шаг
  /// «моста» и ряд-перемещение столбцов, а не заливкой [color].
  final bool hatched;

  /// Доли не печатать: база — нижняя граница (раздел прочитан не весь).
  ///
  /// Раньше доли прятались только при строке с неизвестной суммой. При
  /// усечённом разделе у строк с операциями суммы есть, и полосы печатали
  /// «6 500 · 71 %» от неполной суммы — а таблица под графиком в колонке
  /// «Доля» писала «—» и предупреждала, что по части операций долю не
  /// посчитать. Доля от нижней границы может оказаться и больше, и меньше.
  final bool sharesHidden;

  /// Подпись под рейтингом при [sharesHidden].
  static const String partialSharesNote =
      'Доли не посчитаны: данные прочитаны не все — доля от неполной суммы '
      'могла бы оказаться и больше, и меньше.';

  final List<RankedItem> items;
  final Color color;

  /// Цвета частей [RankedItem.parts]; `null` — [color] и его светлая
  /// ступень (как «оплата долгов» к «Поступило»): одна величина — один тон.
  final List<Color>? partColors;

  /// Ширина заглушки «сумма неизвестна».
  static const double unknownStubWidth = 28;

  /// Цвета частей по умолчанию: тон и его светлая ступень.
  ///
  /// У «Поступило» и «Начислено» — утверждённые ступени палитры
  /// ([ChartPalette.debtPayments], [ChartPalette.accruedInvoices]): раньше
  /// здесь считалась своя (`#7BC9C1` вместо `#7CCBBF`), и «безналичными» в
  /// рейтинге кассиров было не того цвета, что «оплата долгов» на графике.
  /// У остальных — светлее основного в обеих темах (на тёмной карточке
  /// ступень к фону сливалась с линией прошлого периода; проверено
  /// validate_palette.js: расходы, результат, перевод — ΔE ≥ 16 к основному).
  static List<Color> defaultPartColors(Color color, ChartPalette p) {
    if (color == p.income) return <Color>[color, p.debtPayments];
    if (color == p.accrued) return <Color>[color, p.accruedInvoices];
    return <Color>[
      color,
      Color.lerp(color, const Color(0xFFFFFFFF), p.dark ? 0.5 : 0.45)!,
    ];
  }

  /// Подпись под рейтингом, когда доли не печатаются.
  static String sharesHiddenNote(int unknown) {
    final word = unknown % 10 == 1 && unknown % 100 != 11 ? 'строки' : 'строк';
    return 'Доли не посчитаны: сумма неизвестна у $unknown $word («—» — не '
        'ноль), а доля от неполной суммы была бы завышена.';
  }

  final int topN;
  final List<RankedDivider> dividers;
  final List<RankedResidual> residual;

  /// База долей; `null` — сумма известных строк.
  final num? total;
  final String Function(num v) format;

  /// «Прочие» можно сравнить полосой с остальными (та же величина). Нет —
  /// строка «Прочие» только текстом.
  final bool othersComparable;
  final void Function(int index)? onTap;
  final String? semanticLabel;

  @override
  State<RankedBars> createState() => _RankedBarsState();
}

class _RankedBarsState extends State<RankedBars> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final items = widget.items;
    final others = _all ? null : rankedOthers(items, widget.topN);
    final shown = others == null ? items : items.take(widget.topN).toList();
    final known = items.fold<num>(0, (s, i) => s + (i.value ?? 0));
    final base = widget.total ?? known;
    // Хоть одна сумма неизвестна (в том числе в свёрнутом хвосте) — долей
    // нет ни у кого: от известной суммы они завышены, а от заданной базы
    // [RankedBars.total] не сходятся с полосами, которых нет.
    final unknownCount = items.where((i) => i.value == null).length;
    final noShares = unknownCount > 0 || widget.sharesHidden;
    final hiddenNote = unknownCount > 0
        ? RankedBars.sharesHiddenNote(unknownCount)
        : RankedBars.partialSharesNote;
    num maxV = 0;
    for (final i in shown) {
      if (i.value != null) maxV = math.max(maxV, i.value!);
      if (i.previous != null) maxV = math.max(maxV, i.previous!);
    }
    final anyPrevious = items.any((i) => i.previous != null);
    // «Прочие» полосой — только если хвост не длиннее первой строки: сумма
    // десяти мелких строк длиннее лидера сжала бы весь рейтинг и читалась
    // бы как «главная строка». Тогда «Прочие» — только числом.
    final othersBar =
        others != null &&
        widget.othersComparable &&
        !others.partial &&
        others.sum <= maxV;
    String share(num? v) {
      if (v == null || base <= 0 || noShares) return '';
      return ' · ${chartPercent(v / base * 100)}';
    }

    final rows = <Widget>[];
    for (var i = 0; i < shown.length; i++) {
      for (final d in widget.dividers) {
        if (d.beforeIndex == i) rows.add(_divider(p, d.label));
      }
      final it = shown[i];
      rows.add(
        _row(
          p,
          rank: '${i + 1}',
          label: it.label,
          value: it.value == null ? '—' : widget.format(it.value!),
          share: share(it.value),
          note: it.note,
          frac: it.value == null || maxV <= 0 ? null : it.value! / maxV,
          previous: it.value == null || it.previous == null || maxV <= 0
              ? null
              : it.previous! / maxV,
          previousKey: ValueKey<String>('ranked-previous-$i'),
          unknown: it.value == null,
          color: it.color ?? widget.color,
          parts: it.parts,
          partColors:
              widget.partColors ??
              RankedBars.defaultPartColors(it.color ?? widget.color, p),
          onTap: widget.onTap == null ? null : () => widget.onTap!(i),
        ),
      );
    }
    if (others != null) {
      final text =
          '${others.partial ? 'не менее ' : ''}${widget.format(others.sum)}';
      rows.add(
        _row(
          p,
          rank: '',
          label: 'Прочие (${others.count})',
          value: text,
          share: others.partial ? '' : share(others.sum),
          frac: othersBar && maxV > 0 ? others.sum / maxV : null,
          color: p.other,
          muted: true,
        ),
      );
    }
    return Semantics(
      container: true,
      label:
          widget.semanticLabel ??
          'Рейтинг: ${items.length} строк, первое место — '
              '${items.isEmpty ? 'нет' : items.first.label}.'
              '${anyPrevious ? ' Черта поперёк полосы: отметка — прошлый период.' : ''}'
              '${noShares ? ' $hiddenNote' : ''}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...rows,
          if (rankedOthers(items, widget.topN) != null || _all)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                onPressed: () => setState(() => _all = !_all),
                child: Text(
                  _all ? 'Свернуть' : 'Показать все (${items.length})',
                ),
              ),
            ),
          if (noShares && base > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                hiddenNote,
                style: ChartText.body(11.5, color: p.sub, height: 1.35),
              ),
            ),
          if (widget.residual.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.only(top: 8),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: p.grid)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final r in widget.residual)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              r.note == null
                                  ? r.label
                                  : '${r.label} — ${r.note}',
                              style: ChartText.body(13, color: p.sub),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            r.valueText,
                            style: ChartText.number(13.5, color: p.ink),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // Линия — до правого края: подпись в ограниченной ширине, а не
  // Flexible (тот забирал половину строки, и линия обрывалась посередине).
  Widget _divider(ChartPalette p, String label) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 8, 0, 4),
    child: LayoutBuilder(
      builder: (context, c) => Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: c.maxWidth * 0.8),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ChartText.body(
                11.5,
                color: p.sub,
                weight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Container(height: 1, color: p.border)),
        ],
      ),
    ),
  );

  Widget _row(
    ChartPalette p, {
    required String rank,
    required String label,
    required String value,
    required String share,
    String? note,
    required double? frac,
    double? previous,
    Key? previousKey,
    bool unknown = false,
    required Color color,
    bool muted = false,
    VoidCallback? onTap,
    List<num?> parts = const <num?>[],
    List<Color> partColors = const <Color>[],
  }) {
    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 22,
            child: Text(
              rank,
              style: ChartText.body(12, color: p.muted, tabular: true),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ChartText.body(
                          14,
                          color: muted ? p.sub : p.ink,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: value,
                            style: ChartText.number(14, color: p.ink),
                          ),
                          if (share.isNotEmpty)
                            TextSpan(
                              text: share,
                              style: ChartText.body(
                                12.5,
                                color: p.sub,
                                weight: FontWeight.w500,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                if (unknown)
                  _unknownBar(p)
                else
                  _bar(
                    p,
                    frac,
                    color,
                    parts: parts,
                    partColors: partColors,
                    // «Прочие» — серым, как всегда; строки рейтинга
                    // перемещений — штриховкой «моста».
                    hatched: widget.hatched && !muted,
                    previous: previous,
                    previousKey: previousKey,
                  ),
                if (note != null) ...[
                  const SizedBox(height: 3),
                  Text(note, style: ChartText.body(11.5, color: p.sub)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return body;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: body,
      ),
    );
  }

  /// Сумма неизвестна: серая штриховка с рамкой у начала полосы, без
  /// дорожки (пустая дорожка читалась бы как ноль).
  Widget _unknownBar(ChartPalette p) => Align(
    alignment: Alignment.centerLeft,
    child: SizedBox(
      width: RankedBars.unknownStubWidth,
      height: 10,
      child: CustomPaint(painter: _RankedUnknownPainter(p)),
    ),
  );

  // «Прочие» только числом — нет ни полосы, ни дорожки: пустая дорожка
  // читалась бы как ноль.
  Widget _bar(
    ChartPalette p,
    double? frac,
    Color color, {
    List<num?> parts = const <num?>[],
    List<Color> partColors = const <Color>[],
    bool hatched = false,
    double? previous,
    Key? previousKey,
  }) => frac == null
      ? const SizedBox(height: 4)
      : SizedBox(
          height: 10,
          child: LayoutBuilder(
            builder: (context, c) {
              // Отметка прошлого периода: черта 2 px поперёк дорожки,
              // выше и ниже полосы на 3 px, с подложкой цвета фона — как
              // линия прошлого периода у столбцов (серая черта на светлой
              // заливке без подложки терялась бы).
              final mark = previous == null
                  ? null
                  : Positioned(
                      key: previousKey,
                      left: (c.maxWidth * previous.clamp(0.0, 1.0) - 2).clamp(
                        0.0,
                        math.max(0.0, c.maxWidth - 4),
                      ),
                      top: -3,
                      bottom: -3,
                      width: 4,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(1),
                        ),
                        child: Center(
                          child: Container(width: 2, color: p.previous),
                        ),
                      ),
                    );
              final w = math.max(2.0, c.maxWidth * frac);
              final full = math.min(w, c.maxWidth);
              // Части — стопкой в длине полосы, между ними 2 px фона; доли —
              // от суммы известных частей (она и есть длина полосы).
              final partSum = parts.fold<num>(0, (s, v) => s + (v ?? 0));
              final split =
                  parts.length > 1 &&
                  !parts.contains(null) &&
                  partSum > 0 &&
                  frac > 0;
              final segs = <Widget>[];
              if (split) {
                final shown = <int>[
                  for (var k = 0; k < parts.length; k++)
                    if (parts[k]! > 0) k,
                ];
                final gaps = (shown.length - 1) * 2.0;
                final avail = math.max(0.0, full - gaps);
                var x = 0.0;
                for (var j = 0; j < shown.length; j++) {
                  final k = shown[j];
                  final pw = math.max(1.5, avail * (parts[k]! / partSum));
                  final last = j == shown.length - 1;
                  segs.add(
                    Positioned(
                      left: x,
                      top: 0,
                      bottom: 0,
                      width: pw,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: partColors.isEmpty
                              ? color
                              : partColors[k % partColors.length],
                          borderRadius: BorderRadius.horizontal(
                            left: Radius.circular(j == 0 ? 2 : 0),
                            right: Radius.circular(last ? 4 : 0),
                          ),
                        ),
                      ),
                    ),
                  );
                  x += pw + 2;
                }
              }
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: p.track,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  ...segs,
                  if (frac > 0 && !split)
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: math.min(w, c.maxWidth),
                      child: hatched
                          ? CustomPaint(painter: _RankedMovePainter(p))
                          : DecoratedBox(
                              decoration: BoxDecoration(
                                color: color,
                                borderRadius: const BorderRadius.horizontal(
                                  right: Radius.circular(4),
                                  left: Radius.circular(2),
                                ),
                              ),
                            ),
                    ),
                  ?mark,
                ],
              );
            },
          ),
        );
}

/// Полоса-перемещение — штриховка «моста».
class _RankedMovePainter extends CustomPainter {
  _RankedMovePainter(this.p);

  final ChartPalette p;

  @override
  void paint(Canvas canvas, Size size) => paintMoveHatch(
    canvas,
    RRect.fromRectAndCorners(
      Offset.zero & size,
      topLeft: const Radius.circular(2),
      bottomLeft: const Radius.circular(2),
      topRight: const Radius.circular(4),
      bottomRight: const Radius.circular(4),
    ),
    p,
  );

  @override
  bool shouldRepaint(_RankedMovePainter old) => old.p != p;
}

/// Заглушка «сумма неизвестна» — та же серая штриховка с рамкой, что у
/// столбцов (`ColumnMarkKind.unknown`) и у части полосы (`SegmentedBar`).
class _RankedUnknownPainter extends CustomPainter {
  _RankedUnknownPainter(this.p);

  final ChartPalette p;

  @override
  void paint(Canvas canvas, Size size) => paintUnknownHatch(
    canvas,
    RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(3)),
    p,
  );

  @override
  bool shouldRepaint(_RankedUnknownPainter old) => old.p != p;
}
