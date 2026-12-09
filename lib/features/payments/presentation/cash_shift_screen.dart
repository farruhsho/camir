import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/export/xlsx_export.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../finance/domain/cash_adjustment.dart';
import '../../finance/domain/finance_ledger.dart' show kSecPayments;
import '../../finance/domain/ledger_operation.dart';
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/staff_member.dart';
import '../application/cash_providers.dart';
import '../data/cash_adjustments_repository.dart';
import '../data/cash_register_repository.dart' show kShiftInvoicesMedClosedNote;
import '../domain/cash_shift.dart';
import '../domain/payment.dart';
import 'cash_dialogs.dart';
import 'cash_operation_tile.dart';
import 'cash_refund_action.dart';
import 'cash_report_pdf.dart';
import 'cash_ui_logic.dart';
import 'shift_report_view.dart';

/// Открывает карточку смены поверх текущего экрана.
///
/// Одна карточка на кассу, историю кассы и вкладку «Смены» в «Финансах»:
/// раньше закрытую смену можно было увидеть только тремя числами в строке
/// истории, а перепечатать — нигде.
Future<void> openShiftCard(BuildContext context, String shiftId) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => CashShiftScreen(shiftId: shiftId),
      ),
    );

/// Имена сотрудников для подписей «кто»: вошедший — всегда; остальные — из
/// зеркала `specialists`, если сотруднику его читать можно (иначе правила
/// отказали бы, и вместо имени была бы ошибка). Нет имени — хвост uid,
/// а не сырой uid.
Map<String, String> cashStaffNames(WidgetRef ref, AuthUser? user) {
  final canRead =
      user != null &&
      (user.can('payments.create') ||
          user.can('finance.view') ||
          user.can('payroll.manage') ||
          user.can('dashboard.view'));
  final list = canRead
      ? (ref.watch(specialistsProvider).valueOrNull ?? const <StaffMember>[])
      : const <StaffMember>[];
  return <String, String>{
    for (final s in list)
      if (s.fullName.trim().isNotEmpty) s.uid: s.fullName.trim(),
    if (user != null && user.fullName.trim().isNotEmpty)
      user.id: user.fullName.trim(),
  };
}

String _dmyHm(DateTime? d) {
  if (d == null) return '—';
  final l = d.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(l.day)}.${two(l.month)}.${l.year} ${two(l.hour)}:${two(l.minute)}';
}

String _dmy(String iso) {
  final p = iso.split('-');
  return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : iso;
}

/// Откуда числа отчёта — словами.
String shiftReportSource(ShiftDetails d) {
  if (d.isSnapshot) {
    return 'Снимок, сохранённый при закрытии смены (не меняется)';
  }
  if (d.shift.isOpen) return 'Промежуточный отчёт: смена ещё открыта';
  return 'Отчёт пересчитан по операциям (снимка нет — смена закрыта до '
      'появления снимков)';
}

/// Шапка и примечания печатного отчёта смены.
CashReportMeta shiftReportMeta(ShiftDetails d, Map<String, String> names) {
  final s = d.shift;
  final post = d.load.postClose
      .where((a) => a.targetShiftId == s.id)
      .map(
        (a) => CashReportAdjustmentLine(
          date: _dmyHm(a.createdAt),
          type: a.typeLabel,
          signedAmount: a.signedAmount,
          method: kPayMethodLabels[a.method] ?? a.method,
          reason: a.reason,
        ),
      )
      .toList();
  return CashReportMeta(
    title: s.isOpen ? 'Отчёт смены кассы (промежуточный)' : 'Отчёт смены кассы',
    periodLine:
        'Смена ${_dmy(s.day)} · открыта ${_dmyHm(s.openedAt)}'
        '${s.closedAt != null ? ' · закрыта ${_dmyHm(s.closedAt)}' : ''}',
    fileName: 'Смена_кассы_${s.day}',
    source: shiftReportSource(d),
    cashier: s.openedBy == null ? null : cashStaffName(s.openedBy, names),
    closedBy: s.closedBy == null ? null : cashStaffName(s.closedBy, names),
    openingReason: s.openingReason,
    differenceReason: s.differenceReason,
    postClose: post,
    postCloseLabel: postCloseLabel(d.postClose),
    drift: d.load.isComplete ? driftLabel(d.drift) : null,
    // Снимок печатается как есть; неполнота пересчёта на него не влияет.
    warnings: <String>[
      if (!d.isSnapshot) ...d.load.problems,
      if (!d.isSnapshot && d.load.invoicesMedClosed)
        kShiftInvoicesMedClosedNote,
    ],
  );
}

/// Печать или Excel отчёта смены (выбор формата).
Future<void> exportShiftReport(
  BuildContext context,
  WidgetRef ref,
  ShiftDetails d,
  Map<String, String> names,
) async {
  final format = await pickExportFormat(context);
  if (format == null || !context.mounted) return;
  final meta = shiftReportMeta(d, names);
  try {
    if (format == ExportFormat.printPdf) {
      await printCashReport(
        report: d.printable,
        meta: meta,
        brand: ref.read(pdfBrandProvider),
      );
    } else {
      await exportCashReportXlsx(report: d.printable, meta: meta);
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }
}

/// Карточка смены: полный отчёт (снимок или пересчёт — названо словами),
/// расхождение снимка с пересчётом, поправки после закрытия, все операции
/// смены, перепечатка и «Корректировка закрытой смены».
class CashShiftScreen extends ConsumerWidget {
  const CashShiftScreen({super.key, required this.shiftId});

  final String shiftId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('payments.read') ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Смена кассы')),
        body: const Center(
          child: Text(
            'Смены кассы видят сотрудники с правом на просмотр кассы.',
            style: TextStyle(color: AppColors.sub),
          ),
        ),
      );
    }
    final async = ref.watch(shiftDetailsProvider(shiftId));
    final names = cashStaffNames(ref, user);
    final d = async.valueOrNull;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: Text(d == null ? 'Смена кассы' : 'Смена ${_dmy(d.shift.day)}'),
        actions: [
          if (d != null)
            IconButton(
              tooltip: 'Печать / Excel',
              icon: const Icon(Icons.print_outlined, size: 20),
              onPressed: () => exportShiftReport(context, ref, d, names),
            ),
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(shiftDetailsProvider(shiftId)),
          ),
        ],
      ),
      body: SafeArea(
        child: async.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CashNote(
                    text: 'Смена не загрузилась: ${friendlyError(e)}',
                    tone: CashTone.error,
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () =>
                        ref.invalidate(shiftDetailsProvider(shiftId)),
                    child: const Text('Повторить'),
                  ),
                ],
              ),
            ),
          ),
          data: (d) => _ShiftBody(details: d, user: user, names: names),
        ),
      ),
    );
  }
}

class _ShiftBody extends ConsumerWidget {
  const _ShiftBody({
    required this.details,
    required this.user,
    required this.names,
  });

  final ShiftDetails details;
  final AuthUser? user;
  final Map<String, String> names;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = details;
    final s = d.shift;
    final ops = shiftOperations(shift: s, docs: d.load.docs);
    final canAdjust = user?.can('cash.adjust') ?? false;
    // Возврат платежа этой смены — и когда смена уже закрыта: пациент
    // приходит за деньгами на следующий день. Деньги выдаются из ТЕКУЩЕЙ
    // открытой смены (или исключением), решает `refundAccess`.
    final canRefund = user?.can('payments.refund') ?? false;
    final cash = ref.watch(cashAvailabilityProvider);
    final paymentsById = <String, Payment>{
      for (final p in d.load.docs.payments) p.id: p,
    };
    Widget? refundFor(LedgerOperation op) {
      if (!canRefund || !isPaymentOperation(op)) return null;
      final p = paymentsById[op.docId];
      if (p == null) return null;
      final access = refundAccess(payment: p, canRefund: canRefund, cash: cash);
      if (!access.visible) return null;
      return CashRefundButton(
        payment: p,
        access: access,
        onPressed: () async {
          final done = await startCashRefund(context, ref, p, access);
          // Возврат меняет «возвращено» у платежа — перечитываем карточку.
          if (done != null && context.mounted) {
            ref.invalidate(shiftDetailsProvider(s.id));
          }
        },
      );
    }

    final refundBlocked =
        canRefund &&
        cash.blocksMoney &&
        paymentsById.values.any(
          (p) => refundAccess(
            payment: p,
            canRefund: canRefund,
            cash: cash,
          ).visible,
        );
    final drift = d.load.isComplete ? driftLabel(d.drift) : null;
    final post = d.load.postClose.where((a) => a.targetShiftId == s.id).toList()
      ..sort((a, b) {
        final x = a.createdAt, y = b.createdAt;
        if (x == null || y == null) return 0;
        return y.compareTo(x);
      });
    final wide = MediaQuery.sizeOf(context).width >= 1000;

    final reportCard = AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Отчёт смены',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 15,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            shiftReportSource(d),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: d.isSnapshot ? AppColors.tealDark : AppColors.amber,
            ),
          ),
          const SizedBox(height: 12),
          ShiftReportTable(report: d.printable),
          if (!d.isSnapshot && s.isClosed && s.expectedAmount != null) ...[
            const SizedBox(height: 10),
            CashNote(
              tone: CashTone.warning,
              text:
                  'По документу смены при закрытии: ожидалось '
                  '${cashMoney(s.expectedAmount!)}, пересчитано '
                  '${s.countedAmount == null ? '—' : cashMoney(s.countedAmount!)}'
                  '${s.difference == null ? '' : ', ${differenceLabel(s.difference!).toLowerCase()}'}'
                  '. Пересчёт выше сделан по операциям сейчас и может '
                  'отличаться.',
            ),
          ],
        ],
      ),
    );

    final postCard = AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Поправки после закрытия',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: AppColors.ink,
                  ),
                ),
              ),
              if (canAdjust && s.isClosed)
                TextButton.icon(
                  onPressed: () => _correct(context, ref, s),
                  icon: const Icon(Icons.edit_note, size: 18),
                  label: const Text('Корректировка'),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (s.isOpen)
            const Text(
              'Смена открыта — исправления вносят обычной корректировкой в '
              'кассе.',
              style: TextStyle(fontSize: 12.5, color: AppColors.sub),
            )
          else if (post.isEmpty)
            Text(
              d.load.completeness.isFailed('adjustments')
                  ? 'Поправки не загрузились — есть ли они, неизвестно.'
                  : 'Поправок не было. Закрытая смена неизменна; исправления '
                        'вносят корректировкой с причиной.',
              style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
            )
          else ...[
            for (final a in post) _PostCloseRow(a: a, names: names),
            const SizedBox(height: 6),
            Text(
              postCloseLabel(d.postClose) ?? '',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
          ],
        ],
      ),
    );

    final opsBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          // Число — только если все разделы смены прочитаны: при сбое
          // «· 0» читалось бы как «операций не было».
          cashListTitle(
            'Операции смены',
            ops.length,
            d.load.completeness,
            <String>[kSecPayments, ...kCashOpsSections],
          ),
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 15,
            color: AppColors.ink,
          ),
        ),
        const SizedBox(height: 8),
        if (refundBlocked) ...[
          const CashNote(text: kRefundNeedsOpenShift, tone: CashTone.warning),
          const SizedBox(height: 8),
        ],
        if (ops.isEmpty)
          Text(
            d.load.completeness.isComplete
                ? 'В смене операций не было.'
                : 'Среди загруженных операций нет — но загружено не всё.',
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          )
        else
          for (final op in ops)
            CashOperationTile(op: op, names: names, action: refundFor(op)),
      ],
    );

    final header = _Header(details: d, names: names);
    final problems = d.load.problems;
    final notes = <Widget>[
      if (problems.isNotEmpty)
        CashNote(
          tone: CashTone.error,
          text:
              'Данные смены прочитаны не полностью: ${problems.join('; ')}. '
              'Пересчёт и список операций могут быть неполными — это не ноль.',
        ),
      if (drift != null) CashNote(tone: CashTone.error, text: drift),
      if (d.load.invoicesMedClosed)
        const CashNote(tone: CashTone.info, text: kShiftInvoicesMedClosedNote),
    ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: wide ? 1200 : 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                for (final n in notes) ...[const SizedBox(height: 10), n],
                const SizedBox(height: 12),
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 5,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            reportCard,
                            const SizedBox(height: 12),
                            postCard,
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(flex: 6, child: opsBlock),
                    ],
                  )
                else ...[
                  reportCard,
                  const SizedBox(height: 12),
                  postCard,
                  const SizedBox(height: 16),
                  opsBlock,
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _correct(
    BuildContext context,
    WidgetRef ref,
    CashShift s,
  ) async {
    final done = await showDialog<CashAdjustment>(
      context: context,
      builder: (_) => CashCorrectionDialog(
        targetShift: s,
        onSubmit: (type, amount, method, reason) => ref
            .read(cashAdjustmentsRepositoryProvider)
            .correction(
              type: type,
              amount: amount,
              method: method,
              reason: reason,
              targetShift: s,
            ),
      ),
    );
    ref.invalidate(shiftDetailsProvider(s.id));
    if (done != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Поправка проведена: ${cashMoneySigned(done.signedAmount)}. '
            'Снимок смены не изменился.',
          ),
        ),
      );
    }
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.details, required this.names});

  final ShiftDetails details;
  final Map<String, String> names;

  @override
  Widget build(BuildContext context) {
    final s = details.shift;
    // Без модуля «ККМ» отчёт приходит без сведений о чеках
    // (`ShiftDetails.kkm`), и шапка о ККМ молчит.
    final r = details.printable;
    final gaps = r.fiscalGapCount;
    final diff = s.difference ?? r.difference;
    final long = s.isLongOpen(DateTime.now()) ?? false;
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Смена ${_dmy(s.day)}',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 17,
                  color: AppColors.ink,
                ),
              ),
              StatusBadge(
                s.statusLabel,
                kind: s.isOpen ? BadgeKind.success : BadgeKind.neutral,
              ),
              if (s.isClosed && diff != null)
                StatusBadge(
                  differenceLabel(diff),
                  kind: diff.abs() < 0.005
                      ? BadgeKind.success
                      : BadgeKind.danger,
                ),
              if (long)
                const StatusBadge(
                  'открыта больше суток',
                  kind: BadgeKind.warning,
                ),
              if (gaps != null && gaps > 0)
                StatusBadge('без чека ККМ: $gaps', kind: BadgeKind.warning),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Открыта ${_dmyHm(s.openedAt)} · '
            '${cashStaffName(s.openedBy, names)}',
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
          if (s.closedAt != null || s.isClosed)
            Text(
              'Закрыта ${_dmyHm(s.closedAt)} · '
              '${cashStaffName(s.closedBy, names)}',
              style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
          if ((s.openingReason ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Остаток на начало отличался от пересчёта прошлой смены: '
                '${s.openingReason}',
                style: const TextStyle(fontSize: 12.5, color: AppColors.amber),
              ),
            ),
          if ((s.differenceReason ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Объяснение расхождения: ${s.differenceReason}',
                style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
              ),
            ),
          if (details.kkm && (s.fiscalGapReason ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Разрыв ККМ (старая схема): ${s.fiscalGapReason}',
                style: const TextStyle(fontSize: 12.5, color: AppColors.amber),
              ),
            ),
        ],
      ),
    );
  }
}

class _PostCloseRow extends StatelessWidget {
  const _PostCloseRow({required this.a, required this.names});

  final CashAdjustment a;
  final Map<String, String> names;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${a.typeLabel} · ${kPayMethodLabels[a.method] ?? a.method}',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              Text(
                '${_dmyHm(a.createdAt)} · ${cashStaffName(a.createdBy, names)}'
                ' · ${a.reason}',
                style: const TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            ],
          ),
        ),
        Text(
          cashMoneySigned(a.signedAmount),
          style: TextStyle(
            fontWeight: FontWeight.w800,
            color: a.isOut ? AppColors.red : AppColors.green,
          ),
        ),
      ],
    ),
  );
}
