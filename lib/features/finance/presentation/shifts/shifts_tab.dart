import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/utils/date_range.dart';
import '../../../auth/application/auth_controller.dart';
import '../../../payments/presentation/cash_shift_line_card.dart';
import '../../../payments/presentation/cash_shift_screen.dart';
import '../../../payments/presentation/cash_ui_logic.dart';
import '../../domain/finance_ledger.dart';
import '../finance_colors.dart';
import '../finance_states.dart';
import '../operations_sheet.dart';

/// Строка смены требует внимания: расхождение при закрытии, пересчёт не
/// сходится со снимком, были поправки после закрытия, смена открыта больше
/// суток или это операции вне смен.
bool shiftLineNeedsAttention(ShiftLine l, DateTime now) {
  final s = l.shift;
  if (s == null) return l.key.isEmpty && (l.bucket?.operations ?? 0) > 0;
  return l.hasDrift ||
      l.postCloseCount > 0 ||
      (s.difference ?? 0).abs() >= 0.005 ||
      (s.isLongOpen(now) ?? false);
}

/// Насколько полон раздел смен для сводки вкладки.
enum ShiftsCompleteness {
  /// Смены прочитаны целиком: счётчики точные.
  complete,

  /// Прочитана часть (потолок выборки, нечитаемые документы): счётчики —
  /// «не меньше».
  partial,

  /// Смены не прочитались: счётчиков нет — «—», а не 0.
  failed,
}

ShiftsCompleteness shiftsCompletenessOf(LedgerCompleteness c) =>
    c.isFailed(kSecShifts)
    ? ShiftsCompleteness.failed
    : (c.isPartial(kSecShifts)
          ? ShiftsCompleteness.partial
          : ShiftsCompleteness.complete);

/// Счётчик смен словами: точное число, «не меньше N» или «—».
///
/// ЗАЧЕМ. Раньше при упавшем чтении смен сводка утверждала «Смен в периоде
/// 0», «Открыто сейчас 0» — при открытой в эту минуту смене. Директор
/// читал «касса закрыта», хотя закрытой была только выборка.
String shiftCountText(int n, ShiftsCompleteness c) => switch (c) {
  ShiftsCompleteness.complete => '$n',
  ShiftsCompleteness.partial => 'не меньше $n',
  ShiftsCompleteness.failed => '—',
};

/// Подпись к числу «Требуют внимания»: при неполных сменах число — нижняя
/// граница (среди загруженного), при упавших — только операции вне смен.
String attentionLabel(int n, ShiftsCompleteness c) => switch (c) {
  ShiftsCompleteness.complete => 'Требуют внимания: $n',
  ShiftsCompleteness.partial => 'Требуют внимания: не меньше $n',
  ShiftsCompleteness.failed =>
    'Требуют внимания: не меньше $n — смены не загрузились',
};

/// Есть ли среди строк смены, у которых пересчёт не строился (данные
/// периода неполны, [ShiftLine.recomputeKnown]): расхождение пересчёта со
/// снимком у них не проверено.
bool shiftsDriftUnknown(List<ShiftLine> lines) =>
    lines.any((l) => l.shift != null && !l.recomputeKnown);

/// Полнота отбора «Требуют внимания»: к полноте смен добавляется
/// непроверенный пересчёт — смена с расхождением пересчёта и снимка могла
/// не попасть в отбор, и число тогда — «не меньше».
ShiftsCompleteness attentionCompletenessOf(
  List<ShiftLine> lines,
  LedgerCompleteness c,
) {
  final base = shiftsCompletenessOf(c);
  if (base != ShiftsCompleteness.complete) return base;
  return shiftsDriftUnknown(lines) ? ShiftsCompleteness.partial : base;
}

/// Что сказать, если в отборе «Требуют внимания» пусто.
String attentionEmptyText(List<ShiftLine> lines, LedgerCompleteness c) {
  if (shiftsCompletenessOf(c) != ShiftsCompleteness.complete) {
    return 'Среди загруженного таких смен нет — но смены загружены не все.';
  }
  if (shiftsDriftUnknown(lines)) {
    return 'Среди загруженного таких смен нет — но пересчёт со снимком не '
        'сверялся: данные периода неполные.';
  }
  return 'Смен с расхождением, поправками или открытых больше суток за '
      'период нет.';
}

/// Вкладка «Смены» — смены кассы выбранного периода из единого расчёта
/// (`ledger.shiftLines`): итоги из СНИМКА закрытия, пересчёт по операциям,
/// расхождение снимка с пересчётом, поправки после закрытия и строка
/// «вне смен». Тап — карточка смены (та же, что в истории кассы: полный
/// отчёт, операции, перепечатка, корректировка закрытой смены);
/// «Операции» — расшифровка строки до операций.
class FinanceShiftsTab extends ConsumerStatefulWidget {
  const FinanceShiftsTab({super.key});

  @override
  ConsumerState<FinanceShiftsTab> createState() => _FinanceShiftsTabState();
}

class _FinanceShiftsTabState extends ConsumerState<FinanceShiftsTab>
    with AutomaticKeepAliveClientMixin {
  bool _onlyAttention = false;

  // Отбор «Требуют внимания» не сбрасывается при переходе на соседнюю
  // вкладку «Финансов» и обратно.
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final user = ref.watch(authControllerProvider).user;
    final canOpenCard = user?.can('payments.read') ?? false;
    final fc = context.fc;
    return FinanceLedgerScope(
      errorTitle: 'Смены',
      skeleton: const FinanceSkeleton(tiles: 4, chart: false, rows: 6),
      builder: (context, v) {
        final now = DateTime.now();
        final lines = v.current.shiftLines;
        final completeness = shiftsCompletenessOf(v.current.completeness);
        final shifts = lines.where((l) => l.shift != null).toList();
        final attention = lines
            .where((l) => shiftLineNeedsAttention(l, now))
            .toList();
        final shown = _onlyAttention ? attention : lines;
        // Карточка смены читает документы ТЕКУЩЕЙ клиники сессии: у
        // владельца в режиме «все клиники» смена другой клиники открылась
        // бы с чужими (пустыми) операциями — это была бы неправда.
        final multi = v.load.isMultiClinic;
        final width = MediaQuery.sizeOf(context).width;
        final cols = width >= 1200 ? 2 : 1;

        Widget card(ShiftLine l) => ShiftLineCard(
          line: l,
          kkm: v.kkm,
          now: now,
          onOpen: (l.shift == null || multi || !canOpenCard)
              ? null
              : () => openShiftCard(context, l.shift!.id),
          onOperations: () => showOperations(
            context,
            v.current.drill(LedgerGroup.shift, l.key),
            subtitle: l.shift?.closedAt != null
                ? 'Закрыта ${DateRange.dmy(l.shift!.closedAt!)}'
                : shiftLineSource(l),
          ),
        );

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1400),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FinanceIncompleteBanner(
                      ledger: v.current,
                      notes: v.load.allNotes,
                      info: v.load.info,
                    ),
                    const SizedBox(height: 12),
                    ShiftsSummary(
                      lines: lines,
                      shifts: shifts.length,
                      completeness: completeness,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilterChip(
                          label: Text(
                            attentionLabel(
                              attention.length,
                              attentionCompletenessOf(
                                lines,
                                v.current.completeness,
                              ),
                            ),
                          ),
                          selected: _onlyAttention,
                          onSelected: (x) => setState(() => _onlyAttention = x),
                        ),
                        if (multi)
                          Text(
                            'Режим «все клиники»: карточка смены открывается '
                            'в режиме «эта клиника».',
                            style: TextStyle(fontSize: 12, color: fc.sub),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (shown.isEmpty)
                      _onlyAttention
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: Center(
                                child: Text(
                                  attentionEmptyText(
                                    lines,
                                    v.current.completeness,
                                  ),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: fc.sub),
                                ),
                              ),
                            )
                          : FinanceEmpty(
                              completeness: v.current.completeness,
                              sections: const <String>{kSecShifts},
                              text: 'За период смен кассы нет',
                            )
                    else if (cols == 1)
                      for (final l in shown) ...[
                        card(l),
                        const SizedBox(height: 10),
                      ]
                    else
                      _Grid(children: [for (final l in shown) card(l)]),
                    const SizedBox(height: 8),
                    Text(
                      'Итоги закрытых смен — из снимка, сохранённого при '
                      'закрытии; пересчёт по текущим данным показан только '
                      'как расхождение. Поправки после закрытия снимок не '
                      'меняют.',
                      style: TextStyle(fontSize: 11.5, color: fc.muted),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Две колонки на широком экране без растягивания по высоте.
class _Grid extends StatelessWidget {
  const _Grid({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final left = <Widget>[];
    final right = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      (i.isEven ? left : right).addAll(<Widget>[
        children[i],
        const SizedBox(height: 10),
      ]);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: Column(children: left)),
        const SizedBox(width: 12),
        Expanded(child: Column(children: right)),
      ],
    );
  }
}

/// Сводка вкладки «Смены»: плитки-счётчики.
///
/// Счётчики смен зависят от раздела смен: не загрузился — «—» и подпись
/// «смены не загрузились», загружен не весь — «не меньше N». «Операций вне
/// смен» считается по операциям, а не по сменам, и от раздела смен не
/// зависит.
class ShiftsSummary extends StatelessWidget {
  const ShiftsSummary({
    super.key,
    required this.lines,
    required this.shifts,
    this.completeness = ShiftsCompleteness.complete,
  });

  final List<ShiftLine> lines;
  final int shifts;
  final ShiftsCompleteness completeness;

  @override
  Widget build(BuildContext context) {
    final fc = context.fc;
    num diffSum = 0;
    var withDiff = 0, withDrift = 0, withPost = 0, open = 0, postUnknown = 0;
    // Пересчёт не строился (данные периода неполны): «Пересчёт ≠ снимок 0»
    // утверждало бы, что всё сошлось, а это не проверялось.
    var driftUnknown = false;
    for (final l in lines) {
      final s = l.shift;
      if (s == null) continue;
      if (!l.recomputeKnown) driftUnknown = true;
      if (s.isOpen) open++;
      // Поправки, внесённые после конца периода, не дочитаны: «С
      // поправками» — нижняя граница, а не итог.
      if (s.isClosed && !l.postCloseKnown) postUnknown++;
      final d = s.difference;
      if (s.isClosed && d != null && d.abs() >= 0.005) {
        withDiff++;
        diffSum += d;
      }
      if (l.hasDrift) withDrift++;
      if (l.postCloseCount > 0) withPost++;
    }
    final outside = lines
        .where((l) => l.shift == null && l.key.isEmpty)
        .fold<int>(0, (n, l) => n + (l.bucket?.operations ?? 0));
    final failed = completeness == ShiftsCompleteness.failed;
    String count(int n) => shiftCountText(n, completeness);
    final note = switch (completeness) {
      ShiftsCompleteness.failed => 'смены не загрузились',
      ShiftsCompleteness.partial => 'загружены не все смены',
      ShiftsCompleteness.complete => null,
    };
    Color tone(int n, Color hot) => (!failed && n > 0) ? hot : fc.ink;
    final tiles = <(String, String, Color, String?)>[
      ('Смен в периоде', count(shifts), fc.ink, note),
      ('Открыто сейчас', count(open), tone(open, AppColors.green), note),
      (
        'С расхождением',
        failed
            ? '—'
            : (withDiff == 0
                  ? count(0)
                  : '${count(withDiff)} · ${cashMoneySigned(diffSum)}'),
        tone(withDiff, AppColors.red),
        note,
      ),
      (
        'Пересчёт ≠ снимок',
        driftUnknown ? '—' : count(withDrift),
        tone(withDrift, AppColors.red),
        driftUnknown ? 'не посчитан: данные неполные' : note,
      ),
      (
        'С поправками',
        (postUnknown > 0 && !failed) ? 'не меньше $withPost' : count(withPost),
        fc.ink,
        note ??
            (postUnknown > 0
                ? 'поправки после периода не проверены у $postUnknown'
                : null),
      ),
      (
        'Операций вне смен',
        '$outside',
        outside > 0 ? AppColors.amber : fc.ink,
        null,
      ),
    ];
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final (label, value, color, hint) in tiles)
          Container(
            constraints: const BoxConstraints(minWidth: 150),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: fc.surface,
              borderRadius: BorderRadius.circular(AppColors.rField),
              border: Border.all(color: fc.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: TextStyle(fontSize: 11.5, color: fc.sub)),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                    color: value == '—' ? fc.muted : color,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (hint != null)
                  Text(hint, style: TextStyle(fontSize: 11, color: fc.muted)),
              ],
            ),
          ),
      ],
    );
  }
}
