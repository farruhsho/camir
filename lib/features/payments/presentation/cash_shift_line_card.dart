import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../finance/domain/finance_ledger.dart';
import '../../finance/domain/ledger_operation.dart';
import 'cash_dialogs.dart' show CashNote, CashTone;
import 'cash_operation_tile.dart';
import 'cash_ui_logic.dart';

/// Подпись источника итогов строки смены.
String shiftLineSource(ShiftLine line) {
  final s = line.shift;
  if (s == null) {
    return line.key.isEmpty
        ? 'операции без смены (до открытия или по исключению)'
        : 'смена не загружена — только её операции в периоде';
  }
  if (line.snapshot != null) return 'итоги из снимка закрытия';
  if (s.isOpen) {
    if (line.partial) return 'смена открыта · операции в пределах периода';
    return line.recomputeKnown
        ? 'смена открыта · промежуточно, по операциям'
        : 'смена открыта · найденные операции, данные неполные';
  }
  if (line.partial) return 'снимка нет · операции в пределах периода';
  return line.recomputeKnown
      ? 'снимка нет · отчёт пересчитан по операциям'
      : 'снимка нет · найденные операции, данные неполные';
}

/// Значения строки смены: (подпись, сумма или `null` — «—»).
///
/// Итоги — из СНИМКА, если он есть: перепечатка и сверка закрытой смены
/// идут по тому, что сохранено при закрытии. Без снимка — пересчёт, но
/// только если смена целиком в периоде и данные полные; иначе — операции
/// периода, и это сказано подписью источника. «Ожидается сейчас» по
/// неполным данным не показывается: раньше при упавших платежах карточка
/// открытой смены писала остаток без прихода, хотя «Остаток наличных» в ту
/// же минуту честно говорил «не посчитан».
List<(String, num?)> shiftLineValues(ShiftLine line) {
  final s = line.shift;
  final b = line.bucket;
  final rep = line.snapshot ?? line.fullRecomputed;
  return <(String, num?)>[
    if (s != null) ('На начало', s.openingAmount),
    ('Приход', rep?.income.total ?? b?.received),
    ('Возвраты', rep?.refunds.total ?? b?.refunds),
    ('Расходы', rep?.expenses.total ?? b?.expenses),
    if (s != null && s.isClosed) ...[
      ('Ожидалось', line.storedExpected),
      ('Пересчитано', s.countedAmount),
    ],
    if (s != null && s.isOpen && rep != null)
      ('Ожидается сейчас', rep.expectedCash),
  ];
}

/// Пометка строки смены о чеках без номера ККМ; `null` — не показывать.
///
/// Только у клиники с модулем «ККМ» ([kkm], `kkmEnabledProvider`) и только
/// по снимку закрытия. Раньше ККМ была частью «Кассы», и снимок КАЖДОЙ
/// смены клиники без кассового аппарата нёс «без чека ККМ: N» — история
/// пестрела пометками об аппарате, которого нет.
String? shiftLineFiscalFlag(ShiftLine line, {required bool kkm}) {
  final gaps = line.snapshot?.forKkm(kkm).fiscalGapCount;
  return (gaps != null && gaps > 0) ? 'без чека ККМ: $gaps' : null;
}

/// Строка смены в истории кассы и во вкладке «Смены» «Финансов».
class ShiftLineCard extends StatelessWidget {
  const ShiftLineCard({
    super.key,
    required this.line,
    required this.kkm,
    this.onOpen,
    this.onOperations,
    this.now,
  });

  final ShiftLine line;

  /// У клиники есть модуль «ККМ» — см. [shiftLineFiscalFlag].
  final bool kkm;

  /// Открыть карточку смены (`null` — смены нет: строка «вне смены»).
  final VoidCallback? onOpen;

  /// Расшифровка операций строки.
  final VoidCallback? onOperations;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final s = line.shift;
    final snap = line.snapshot;
    final diff = s?.difference ?? snap?.difference;
    final fiscal = shiftLineFiscalFlag(line, kkm: kkm);
    final flags = <(String, Color)>[
      if (s == null && line.key.isEmpty) ('вне смен', AppColors.amber),
      if (s == null && line.key.isNotEmpty)
        ('смена не загружена', AppColors.amber),
      if (s != null && s.isOpen) ('открыта', AppColors.green),
      if (s != null && (s.isLongOpen(now ?? DateTime.now()) ?? false))
        ('открыта больше суток', AppColors.amber),
      if (s != null && s.isClosed && diff != null)
        (
          differenceLabel(diff).toLowerCase(),
          diff.abs() < 0.005 ? AppColors.green : AppColors.red,
        ),
      if (s != null && s.isClosed && snap == null)
        ('снимка нет', AppColors.sub),
      if (line.hasDrift)
        ('пересчёт ≠ снимок: ${cashMoneySigned(line.drift!)}', AppColors.red),
      // Данные периода неполны: пересчёта нет, и сверка со снимком не
      // проверена — сказать это, а не молчать, как будто расхождений нет.
      if (s != null && !line.recomputeKnown)
        ('пересчёт не посчитан: данные неполные', AppColors.amber),
      // Поправки после конца периода не дочитались: найденная сумма —
      // не итог, и молчать о них тоже нельзя.
      if (s != null && s.isClosed && !line.postCloseKnown)
        ('поправки после закрытия: не проверены', AppColors.amber),
      if (line.postCloseKnown && line.postCloseCount > 0)
        (
          'поправки после закрытия: ${cashMoneySigned(line.postCloseNet)}',
          AppColors.blue,
        ),
      if (line.partial && s != null)
        ('выходит за границы периода', AppColors.sub),
      if (fiscal != null) (fiscal, AppColors.amber),
    ];
    final values = shiftLineValues(line);
    final title = s == null && line.key.isEmpty
        ? 'Операции вне смен'
        : line.label;
    return Material(
      color: AppColors.card,
      borderRadius: BorderRadius.circular(AppColors.rCard),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppColors.rCard),
        onTap: onOpen ?? onOperations,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppColors.rCard),
            border: Border.all(
              color: line.hasDrift ? AppColors.red : AppColors.line,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink,
                      ),
                    ),
                  ),
                  if (onOperations != null)
                    TextButton(
                      onPressed: onOperations,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      child: const Text('Операции'),
                    ),
                  if (onOpen != null)
                    const Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: AppColors.muted,
                    ),
                ],
              ),
              Text(
                shiftLineSource(line),
                style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
              ),
              if (flags.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final (label, color) in flags)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: color,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 18,
                runSpacing: 6,
                children: [
                  for (final (label, value) in values)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          label,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.sub,
                          ),
                        ),
                        Text(
                          value == null ? '—' : cashMoney(value),
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Список операций листом снизу (телефон) или диалогом (широкий экран) —
/// для экранов кассы, где «Финансы» не загружены (лист «Финансов»
/// подтянул бы расчёт всего месяца ради имён сотрудников).
///
/// [actionFor] — кнопка у операции (например, «Возврат» у платежа прошлой
/// смены); [note] — пояснение над списком (например, почему возврат сейчас
/// недоступен: на телефоне подсказку неактивной кнопки видно только долгим
/// нажатием).
Future<void> showCashOperationsSheet(
  BuildContext context, {
  required String title,
  required List<LedgerOperation> operations,
  Map<String, String> names = const <String, String>{},
  Widget? Function(LedgerOperation op)? actionFor,
  String? note,
}) {
  final drill = Drilldown(title: title, operations: operations);
  Widget body(BuildContext ctx) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                  color: AppColors.ink,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Закрыть',
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Text(
          'Операций: ${drill.count}'
          '${drill.voidedCount > 0 ? ' (погашено ${drill.voidedCount})' : ''}'
          ' · поступило ${cashMoney(drill.received)} · возвраты '
          '${cashMoney(drill.refunds)} · расходы ${cashMoney(drill.expenses)}',
          style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
        ),
      ),
      if (note != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: CashNote(text: note, tone: CashTone.warning),
        ),
      const SizedBox(height: 8),
      Expanded(
        child: operations.isEmpty
            ? const Center(
                child: Text(
                  'Операций нет',
                  style: TextStyle(color: AppColors.sub),
                ),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  for (final op in operations)
                    CashOperationTile(
                      op: op,
                      names: names,
                      action: actionFor?.call(op),
                    ),
                ],
              ),
      ),
    ],
  );
  final size = MediaQuery.sizeOf(context);
  if (size.width >= 720) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 760,
            maxHeight: size.height * 0.85,
          ),
          child: body(ctx),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) =>
        FractionallySizedBox(heightFactor: 0.92, child: body(ctx)),
  );
}
