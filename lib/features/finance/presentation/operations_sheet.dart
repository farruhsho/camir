import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import 'finance_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../auth/application/auth_controller.dart';
import '../../patients/presentation/open_patient_card.dart';
import '../application/finance_providers.dart';
import '../data/finance_load.dart' show unnamedStaffLabel;
import '../domain/ledger_operation.dart';
import 'finance_states.dart';

/// Ширина, с которой расшифровка открывается диалогом, а не листом снизу.
const double kOperationsDialogBreakpoint = 720;

/// Расшифровка среза [drill] до операций: итоги сверху, поиск, список.
///
/// Открывается по нажатию на столбец, точку, сектор, строку отчёта. Итоги
/// считает сам [Drilldown] из тех же операций, что легли в столбец, — сумма
/// строк всегда равна тому, по чему нажали.
///
/// На телефоне — лист снизу во всю высоту, на широком экране — диалог.
/// [subtitle] — пояснение под заголовком («Поступило · декабрь 2026»).
Future<void> showOperations(
  BuildContext context,
  Drilldown drill, {
  String? subtitle,
}) {
  final size = MediaQuery.sizeOf(context);
  if (size.width >= kOperationsDialogBreakpoint) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(24),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppColors.rCard),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 900,
            maxHeight: size.height * 0.88,
          ),
          child: OperationsView(drill: drill, subtitle: subtitle),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => FractionallySizedBox(
      heightFactor: 0.94,
      child: OperationsView(drill: drill, subtitle: subtitle),
    ),
  );
}

/// Группы видов операций для фильтра расшифровки.
enum OperationFilter { all, income, refunds, expenses, other }

const Map<OperationFilter, String> kOperationFilterLabels =
    <OperationFilter, String>{
      OperationFilter.all: 'Все',
      OperationFilter.income: 'Поступления',
      OperationFilter.refunds: 'Возвраты',
      OperationFilter.expenses: 'Расходы',
      OperationFilter.other: 'Прочее',
    };

/// Попадает ли операция [op] в группу [f].
bool operationMatchesFilter(LedgerOperation op, OperationFilter f) =>
    switch (f) {
      OperationFilter.all => true,
      OperationFilter.income => op.isIncome,
      OperationFilter.refunds => op.type == LedgerOpType.refund,
      OperationFilter.expenses => op.type == LedgerOpType.expense,
      OperationFilter.other =>
        !op.isIncome &&
            op.type != LedgerOpType.refund &&
            op.type != LedgerOpType.expense,
    };

/// Подходит ли операция под поисковую строку [query]: пациент, автор
/// (по имени из [names]), статья/комментарий или сумма.
///
/// Сумму ищут так, как её видят и диктуют: «12500», «12 500», «12500,5».
bool operationMatchesQuery(
  LedgerOperation op,
  String query,
  Map<String, String> names,
) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  bool has(String? s) => s != null && s.toLowerCase().contains(q);
  if (has(op.patientName) ||
      has(operationAuthor(op, names)) ||
      has(op.category) ||
      has(op.note)) {
    return true;
  }
  final digits = q.replaceAll(RegExp(r'\s'), '').replaceAll(',', '.');
  if (digits.isEmpty || !RegExp(r'^\d+(\.\d*)?$').hasMatch(digits)) {
    return false;
  }
  String plain(num v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();
  return plain(op.effectiveAmount).contains(digits) ||
      plain(op.amount).contains(digits);
}

/// Кто провёл операцию — по имени; без имени — честно «без имени», а не uid.
String operationAuthor(LedgerOperation op, Map<String, String> names) {
  final uid = op.by;
  if (uid == null || uid.isEmpty) return 'Автор не указан';
  return names[uid] ?? unnamedStaffLabel(uid);
}

/// Знак суммы операции для деньги «в кассу/из кассы»: поступление — плюс,
/// возврат, расход, изъятие и корректировка в минус — минус; счёт в долг и
/// внесение — без знака (не выручка и не затрата).
int operationSign(LedgerOperation op) => switch (op.type) {
  LedgerOpType.sale || LedgerOpType.debtPayment => 1,
  LedgerOpType.correctionIn => 1,
  LedgerOpType.refund ||
  LedgerOpType.expense ||
  LedgerOpType.withdrawal ||
  LedgerOpType.correctionOut => -1,
  LedgerOpType.invoice || LedgerOpType.deposit => 0,
};

/// Содержимое расшифровки — отдельно от способа показа (лист/диалог), чтобы
/// вкладки могли встроить его и в свою раскладку.
class OperationsView extends ConsumerStatefulWidget {
  const OperationsView({super.key, required this.drill, this.subtitle});

  final Drilldown drill;
  final String? subtitle;

  @override
  ConsumerState<OperationsView> createState() => _OperationsViewState();
}

class _OperationsViewState extends ConsumerState<OperationsView> {
  final TextEditingController _search = TextEditingController();
  String _query = '';
  OperationFilter _filter = OperationFilter.all;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final drill = widget.drill;
    final user = ref.watch(authControllerProvider).user;
    final canOpenCard = user?.can('patients.read') ?? false;
    // Имена — из той же загрузки, что и расчёт. Не загрузилась — «без
    // имени» с хвостом id, а не сырой uid.
    final names =
        ref.watch(currentFinanceLoadProvider).valueOrNull?.input.staffNames ??
        const <String, String>{};
    final filters = <OperationFilter>[
      OperationFilter.all,
      for (final f in OperationFilter.values.skip(1))
        if (drill.operations.any((o) => operationMatchesFilter(o, f))) f,
    ];
    final shown = <LedgerOperation>[
      for (final o in drill.operations)
        if (operationMatchesFilter(o, _filter) &&
            operationMatchesQuery(o, _query, names))
          o,
    ];

    return Material(
      color: context.fc.canvas,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(drill: drill, subtitle: widget.subtitle),
          _Totals(drill: drill),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
            child: TextField(
              controller: _search,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 20),
                hintText: 'Пациент, сотрудник или сумма',
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Очистить',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() {
                          _search.clear();
                          _query = '';
                        }),
                      ),
              ),
            ),
          ),
          if (filters.length > 2)
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final f in filters)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(kOperationFilterLabels[f]!),
                        selected: _filter == f,
                        onSelected: (_) => setState(() => _filter = f),
                      ),
                    ),
                ],
              ),
            ),
          if (_query.isNotEmpty || _filter != OperationFilter.all)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
              child: Text(
                'Показано ${shown.length} из ${drill.count}. Итоги выше — по '
                'всему срезу.',
                style: TextStyle(fontSize: 12, color: context.fc.sub),
              ),
            ),
          Expanded(
            child: drill.operations.isEmpty
                ? Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'В этом срезе операций нет.',
                        style: TextStyle(color: context.fc.sub),
                      ),
                    ),
                  )
                : shown.isEmpty
                ? Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'По запросу ничего не найдено среди операций среза.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: context.fc.sub),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                    itemCount: shown.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, i) {
                      final op = shown[i];
                      final card =
                          canOpenCard &&
                          op.patientId != null &&
                          op.patientId!.isNotEmpty;
                      return _OperationTile(
                        op: op,
                        author: operationAuthor(op, names),
                        onTap: card
                            ? () => openPatientCard(context, ref, op.patientId)
                            : null,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.drill, this.subtitle});

  final Drilldown drill;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  drill.title,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: context.fc.ink,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Text(
                    subtitle!,
                    style: TextStyle(fontSize: 13, color: context.fc.sub),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Закрыть',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    );
  }
}

class _Totals extends StatelessWidget {
  const _Totals({required this.drill});

  final Drilldown drill;

  @override
  Widget build(BuildContext context) {
    final hasInvoices = drill.operations.any(
      (o) => o.type == LedgerOpType.invoice,
    );
    final hasWithdrawals = drill.operations.any(
      (o) => o.type == LedgerOpType.withdrawal,
    );
    final items = <(String, String, Color?)>[
      ('Поступило', financeMoney(drill.received), AppColors.green),
      ('Возвраты', financeMoney(drill.refunds), AppColors.red),
      ('Чистыми', financeMoney(drill.net), null),
      ('Расходы', financeMoney(drill.expenses), AppColors.amber),
      if (hasInvoices) ('Начислено', financeMoney(drill.accrued), null),
      if (hasWithdrawals) ('Изъятия', financeMoney(drill.withdrawals), null),
      ('Операций', '${drill.count}', null),
      ('Погашенных', '${drill.voidedCount}', null),
    ];
    // Переносом, а не прокруткой вбок: итоги среза должны быть видны сразу
    // целиком — на телефоне половина их иначе пряталась бы за краем.
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (label, value, color) in items)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: context.fc.surface,
                borderRadius: BorderRadius.circular(AppColors.rField),
                border: Border.all(color: context.fc.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    label,
                    style: TextStyle(fontSize: 11.5, color: context.fc.sub),
                  ),
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                      color: color ?? context.fc.ink,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _OperationTile extends StatelessWidget {
  const _OperationTile({required this.op, required this.author, this.onTap});

  final LedgerOperation op;
  final String author;
  final VoidCallback? onTap;

  static String _two(int v) => v.toString().padLeft(2, '0');

  String get _when {
    final at = op.at;
    if (at != null) {
      return '${DateRange.dmy(at)} ${_two(at.hour)}:${_two(at.minute)}';
    }
    final d = DateTime.tryParse(op.day);
    return d == null ? op.day : DateRange.dmy(d);
  }

  (IconData, Color) _look(BuildContext context) => switch (op.type) {
    LedgerOpType.sale ||
    LedgerOpType.debtPayment => (Icons.south_west, AppColors.green),
    LedgerOpType.refund => (Icons.undo, AppColors.red),
    LedgerOpType.invoice => (Icons.receipt_long_outlined, AppColors.blue),
    LedgerOpType.expense => (Icons.shopping_bag_outlined, AppColors.amber),
    LedgerOpType.withdrawal => (Icons.outbox_outlined, context.fc.sub),
    LedgerOpType.deposit => (Icons.move_to_inbox_outlined, context.fc.sub),
    LedgerOpType.correctionIn ||
    LedgerOpType.correctionOut => (Icons.tune, context.fc.sub),
  };

  @override
  Widget build(BuildContext context) {
    final (icon, color) = _look(context);
    final sign = operationSign(op);
    final value = op.effectiveAmount;
    final amountText = sign == 0
        ? financeMoney(value)
        : financeMoneySigned(sign * value);
    final isSlice =
        op.sliceAmount != null && (op.sliceAmount! - op.amount).abs() > 0.004;
    final title = (op.patientName != null && op.patientName!.trim().isNotEmpty)
        ? op.patientName!.trim()
        : (op.category?.trim().isNotEmpty ?? false)
        ? op.category!.trim()
        : op.typeLabel;
    // Погашенное видно, но перечёркнуто: из итогов среза оно уже выбыло
    // (Drilldown считает только `counts`).
    final strike = op.voided ? TextDecoration.lineThrough : null;
    final details = <String>[
      op.typeLabel,
      _when,
      if (op.methodLabel != '—') op.methodLabel,
      author,
    ];
    final tile = Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: context.fc.surface,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: context.fc.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: op.voided ? context.fc.muted : context.fc.ink,
                    decoration: strike,
                  ),
                ),
                Text(
                  details.join(' · '),
                  style: TextStyle(fontSize: 12, color: context.fc.sub),
                ),
                if (op.note != null &&
                    op.note!.trim().isNotEmpty &&
                    op.note!.trim() != title)
                  Text(
                    op.note!.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: context.fc.muted),
                  ),
                if (op.voided || op.isOverride || op.legacy || op.shiftInferred)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (op.voided)
                          _Tag(
                            op.voidReason == null || op.voidReason!.isEmpty
                                ? 'погашено'
                                : 'погашено: ${op.voidReason}',
                            AppColors.red,
                            context.fc.redBg,
                          ),
                        if (op.isOverride)
                          _Tag(
                            'исключение без смены',
                            AppColors.amber,
                            context.fc.amberBg,
                          ),
                        if (op.legacy)
                          _Tag(
                            'старая схема',
                            context.fc.sub,
                            context.fc.line2,
                          ),
                        if (op.shiftInferred)
                          _Tag(
                            'смена — по времени',
                            context.fc.sub,
                            context.fc.line2,
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                amountText,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: op.voided
                      ? context.fc.muted
                      : (sign > 0
                            ? AppColors.green
                            : sign < 0
                            ? AppColors.red
                            : context.fc.ink),
                  decoration: strike,
                ),
              ),
              if (isSlice)
                Text(
                  'из ${financeMoney(op.amount)}',
                  style: TextStyle(fontSize: 11, color: context.fc.muted),
                ),
              if (onTap != null)
                Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: context.fc.muted,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
    final semantics = Semantics(
      button: onTap != null,
      label: op.voided ? 'Погашенная операция' : null,
      child: tile,
    );
    if (onTap == null) return semantics;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppColors.rField),
        onTap: onTap,
        child: semantics,
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.label, this.fg, this.bg);

  final String label;
  final Color fg;
  final Color bg;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg),
    ),
  );
}
