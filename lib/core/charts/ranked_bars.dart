import 'dart:math' as math;

import 'package:flutter/material.dart';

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
  });

  final String label;

  /// `null` — сумма неизвестна: полосы нет, вместо числа «—».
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
  });

  final List<RankedItem> items;
  final Color color;

  /// Цвета частей [RankedItem.parts]; `null` — [color] и его светлая
  /// ступень (как «оплата долгов» к «Поступило»): одна величина — один тон.
  final List<Color>? partColors;

  /// Цвета частей по умолчанию: тон и его светлая ступень к фону.
  static List<Color> defaultPartColors(Color color, ChartPalette p) => <Color>[
    color,
    Color.lerp(color, p.surface, p.dark ? 0.42 : 0.45)!,
  ];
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
    num maxV = 0;
    for (final i in shown) {
      if (i.value != null) maxV = math.max(maxV, i.value!);
    }
    // «Прочие» полосой — только если хвост не длиннее первой строки: сумма
    // десяти мелких строк длиннее лидера сжала бы весь рейтинг и читалась
    // бы как «главная строка». Тогда «Прочие» — только числом.
    final othersBar =
        others != null &&
        widget.othersComparable &&
        !others.partial &&
        others.sum <= maxV;
    String share(num? v) {
      if (v == null || base <= 0) return '';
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
              '${items.isEmpty ? 'нет' : items.first.label}.',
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
                _bar(p, frac, color, parts: parts, partColors: partColors),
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

  // Полосы нет (сумма неизвестна или «Прочие» только числом) — нет и
  // дорожки: пустая дорожка читалась бы как ноль.
  Widget _bar(
    ChartPalette p,
    double? frac,
    Color color, {
    List<num?> parts = const <num?>[],
    List<Color> partColors = const <Color>[],
  }) => frac == null
      ? const SizedBox(height: 4)
      : SizedBox(
          height: 10,
          child: LayoutBuilder(
            builder: (context, c) {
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
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: color,
                          borderRadius: const BorderRadius.horizontal(
                            right: Radius.circular(4),
                            left: Radius.circular(2),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        );
}
