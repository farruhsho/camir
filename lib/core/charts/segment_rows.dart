import 'package:flutter/material.dart';

import 'chart_card.dart' show chartMoveBackground;
import 'chart_hatch.dart';
import 'chart_palette.dart';
import 'chart_text.dart';
import 'segmented_bar.dart';

/// Строки под полосой «целое из частей»: метка цвета, название, сумма,
/// доля и приглушённая пометка («возвраты −5 200 · чистыми 607 200»).
///
/// ЗАЧЕМ. На полосе подпись помещается не в каждый блок, а цвет без слова
/// не читается: строки под полосой заменяют легенду и несут сами числа, так
/// что подсказка — не единственный путь к значению.
///
/// Часть неизвестна или целое неполно ([sharesHidden]) — у всех строк нет
/// доли (она считалась бы от неполного целого), у неизвестной — «—».
class SegmentRows extends StatelessWidget {
  const SegmentRows({
    super.key,
    required this.segments,
    this.notes = const <String?>[],
    this.format = chartMoney,
    this.compact = false,
    this.sharesHidden = false,
  });

  /// Доли не печатать: целое — нижняя граница (раздел прочитан не весь),
  /// как [SegmentedBar.sharesHidden].
  final bool sharesHidden;

  final List<BarSegment> segments;

  /// Пометка к строке (по индексу части); `null` — без пометки.
  final List<String?> notes;
  final String Function(num v) format;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final unknown = segments.any((s) => s.value == null);
    final total = SegmentedBar.knownTotal(segments);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < segments.length; i++)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: p.grid)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  // Перемещение — той же штриховкой, что на полосе.
                  child: segments[i].move
                      ? HatchSwatch(
                          background: chartMoveBackground(p),
                          stripe: p.muted,
                        )
                      : Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: segments[i].color,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        segments[i].label,
                        style: ChartText.body(
                          compact ? 13 : 14,
                          color: p.ink,
                          weight: FontWeight.w600,
                        ),
                      ),
                      if (i < notes.length && notes[i] != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            notes[i]!,
                            style: ChartText.body(
                              compact ? 11.5 : 12.5,
                              color: p.sub,
                              tabular: true,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: segments[i].value == null
                            ? '—'
                            : format(segments[i].value!),
                        style: ChartText.number(
                          compact ? 13.5 : 14.5,
                          color: segments[i].value == null ? p.muted : p.ink,
                        ),
                      ),
                      if (!unknown &&
                          !sharesHidden &&
                          total > 0 &&
                          segments[i].value != null)
                        TextSpan(
                          text:
                              ' · ${chartPercent(segments[i].value! / total * 100)}',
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
          ),
      ],
    );
  }
}
