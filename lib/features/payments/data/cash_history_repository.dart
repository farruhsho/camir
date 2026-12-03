import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../finance/domain/cash_adjustment.dart';
import '../../finance/domain/doc_parse.dart';
import '../../finance/domain/finance_ledger.dart'
    show LedgerCompleteness, kSecPostClose;
import '../../finance/domain/payment_refund.dart';
import '../domain/cash_expense.dart';
import '../domain/cash_shift.dart';
import '../domain/cash_summary.dart';
import '../domain/cash_withdrawal.dart';
import '../domain/invoice.dart';
import '../domain/payment.dart';
import 'cash_adjustments_repository.dart';
import 'cash_repository.dart';
import 'expenses_repository.dart';
import 'invoices_repository.dart';
import 'payments_repository.dart';
import 'refunds_repository.dart';

/// История кассы за произвольный период.
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ СРЕЗ. Экран кассы умел ровно «сегодня»: все его провайдеры
/// назывались `today*`. Посмотреть, что было на прошлой неделе или сверить
/// закрытую смену, было НЕЧЕМ — ни на экране, ни в отчётах (там только
/// агрегаты, без самих операций и без смен). Директор, разбирающий расхождение
/// трёхдневной давности, не имел ни одного способа увидеть исходные движения.
///
/// Все выборки идут ОДНОВРЕМЕННО: ни одна не нужна другой, а
/// последовательно они складывали бы задержки на каждое открытие.
class CashHistory {
  const CashHistory({
    required this.range,
    required this.payments,
    required this.refunds,
    required this.withdrawals,
    required this.expenses,
    required this.shifts,
    required this.truncated,
    this.refundDocs = const <PaymentRefund>[],
    this.adjustments = const <CashAdjustment>[],
    this.invoices = const <Invoice>[],
    this.unreadable = const <String, int>{},
    this.postCloseAdjustments,
    this.postCloseFailed = false,
    this.postCloseTruncated = false,
    this.postCloseUnreadable = 0,
  });

  final DateRange range;

  /// Платежи, СОЗДАННЫЕ в периоде.
  final List<Payment> payments;

  /// Платежи, ВОЗВРАЩЁННЫЕ ЦЕЛИКОМ в периоде (по `refund_day`) — старая
  /// схема и полные возвраты новой. Это другая выборка, чем [payments]:
  /// вернуть могли платёж прошлого месяца, и деньги ушли из кассы ЭТОГО
  /// периода.
  final List<Payment> refunds;

  /// Документы возврата (`payment_refunds`) периода — частичные и полные
  /// возвраты новой схемы. Без них частичные возвраты в истории не видны.
  final List<PaymentRefund> refundDocs;

  /// Внесения и корректировки периода.
  final List<CashAdjustment> adjustments;

  /// Счета, выставленные в периоде (пусто без модуля «Долги»).
  final List<Invoice> invoices;

  final List<CashWithdrawal> withdrawals;
  final List<CashExpense> expenses;

  /// Смены периода — по ним и сверяют: ожидание, факт, расхождение.
  final List<CashShift> shifts;

  /// Разделы, прочитанные не целиком (упор в потолок выборки).
  final Set<String> truncated;

  /// Нечитаемые документы по разделам (подпись раздела → число).
  final Map<String, int> unreadable;

  /// Поправки закрытых смен периода по `target_shift_id` — внесённые после
  /// конца периода (их `day` — день внесения, и выборка по дням периода их
  /// не видит). Передаются в `LedgerInput.postCloseAdjustments`: в обороты
  /// периода не входят, только в «поправки после закрытия» у смен.
  ///
  /// `null` — не дочитывали: период доходит до сегодня (всё уже среди
  /// [adjustments]) или смены не прочитались. Раньше поправка 02.12 к смене
  /// 28.11 в истории за ноябрь не показывалась вовсе — у смены стояло «без
  /// поправок», хотя карточка той же смены показывала −70.
  final List<CashAdjustment>? postCloseAdjustments;

  /// Дочитка поправок не удалась / упёрлась в потолок — поправки после
  /// конца периода неизвестны (не 0).
  final bool postCloseFailed;
  final bool postCloseTruncated;

  /// Нечитаемых документов среди дочитанных поправок.
  final int postCloseUnreadable;

  /// Неполнота дочитки поправок — для `LedgerInput.completeness` (раздел
  /// [kSecPostClose]): слить с полнотой истории через `merge`.
  LedgerCompleteness get postCloseCompleteness => LedgerCompleteness(
    failed: <String>{if (postCloseFailed) kSecPostClose},
    truncated: <String>{
      if (postCloseTruncated && !postCloseFailed) kSecPostClose,
    },
    unreadable: <String, int>{
      if (postCloseUnreadable > 0) kSecPostClose: postCloseUnreadable,
    },
  );

  bool get isComplete =>
      truncated.isEmpty && unreadable.values.every((n) => n == 0);

  /// Сводка за ВЕСЬ период: без сужения до смены — здесь смотрят период, а
  /// не текущую смену, и `shift: null` это и означает. Документы возврата,
  /// корректировки и счета передаются: без них частичные возвраты, размен и
  /// «выдано в долг» в итогах не видны.
  CashSummary get summary => CashSummary.of(
    shift: null,
    payments: payments,
    refunds: refunds,
    withdrawals: withdrawals,
    expenses: expenses,
    refundDocs: refundDocs,
    adjustments: adjustments,
    invoices: invoices,
  );

  /// Сколько смен закрыто с расхождением — первое, что хочет знать директор.
  List<CashShift> get shiftsWithDifference => [
    for (final s in shifts)
      if (!s.isOpen && (s.difference ?? 0) != 0) s,
  ];
}

final cashHistoryProvider = FutureProvider.autoDispose
    .family<CashHistory, DateRange>((ref, range) async {
      final payments = ref.read(paymentsRepositoryProvider);
      final cash = ref.read(cashRepositoryProvider);
      final expenses = ref.read(expensesRepositoryProvider);
      final refunds = ref.read(refundsRepositoryProvider);
      final adjustments = ref.read(cashAdjustmentsRepositoryProvider);
      final debtsOn = ref.read(moduleOnProvider(kModDebts));

      final res = await Future.wait<Object?>(<Future<Object?>>[
        payments.listForPeriod(range),
        payments.refundsForPeriod(range),
        cash.withdrawalsForPeriod(range),
        expenses.listForPeriod(range),
        cash.shiftsForPeriod(range),
        refunds.listForPeriod(range),
        adjustments.listForPeriod(range),
        // Счета — только при «Долгах»: без модуля правила откажут, и вся
        // история упала бы из-за раздела, которого у клиники нет.
        if (debtsOn)
          ref.read(invoicesRepositoryProvider).listForPeriod(range)
        else
          Future<Object?>.value(const <Invoice>[]),
      ]);

      final pays = res[0] as List<Payment>;
      final refs = res[1] as List<Payment>;
      final withdrawals = res[2] as List<CashWithdrawal>;
      final exps = res[3] as List<CashExpense>;
      final shifts = res[4] as List<CashShift>;
      final refundDocs = res[5] as RefundsPage;
      final adjs = res[6] as AdjustmentsPage;
      final invoices = res[7] as List<Invoice>;

      // Упор в потолок означает, что операций в периоде больше. Молчать об
      // этом нельзя: по неполной истории сводят кассу и делают выводы о
      // недостаче.
      final truncated = <String>{
        if (pays.length >= kPeriodScanCeiling) 'платежи',
        if (refs.length >= kPeriodScanCeiling) 'возвраты',
        if (refundDocs.truncated) 'документы возврата',
        if (adjs.truncated) 'внесения и корректировки',
        if (withdrawals.length >= kPeriodScanCeiling) 'изъятия',
        if (exps.length >= kPeriodScanCeiling) 'расходы',
        if (shifts.length >= kPeriodScanCeiling) 'смены',
        if (invoices.length >= kPeriodScanCeiling) 'счета',
      };

      // Поправки закрытых смен периода, внесённые после его конца (M1).
      final ids = postCloseShiftIds(shifts, range, DateTime.now());
      final post = ids == null
          ? null
          : await readPostCloseAdjustments(
              FirebaseFirestore.instance,
              clinicId: ClinicScope.current ?? '',
              shiftIds: ids,
            );

      return CashHistory(
        range: range,
        payments: pays,
        refunds: refs,
        withdrawals: withdrawals,
        expenses: exps,
        shifts: shifts,
        truncated: truncated,
        refundDocs: refundDocs.items,
        adjustments: adjs.items,
        invoices: invoices,
        unreadable: <String, int>{
          if (refundDocs.unreadable > 0)
            'документы возврата': refundDocs.unreadable,
          if (adjs.unreadable > 0) 'внесения и корректировки': adjs.unreadable,
        },
        postCloseAdjustments: post?.items,
        postCloseFailed: post?.failed ?? false,
        postCloseTruncated: post?.truncated ?? false,
        postCloseUnreadable: post?.unreadable ?? 0,
      );
    });

/// id закрытых смен [shifts], у которых могут быть поправки, внесённые
/// ПОСЛЕ конца периода [range]; `null` — дочитывать нечего: период доходит
/// до [today] (поправку «будущим» днём правила не принимают, значит все
/// поправки уже среди документов периода).
List<String>? postCloseShiftIds(
  List<CashShift> shifts,
  DateRange range,
  DateTime today,
) {
  final r = range.normalized();
  if (r.toIso.compareTo(DateRange.iso(today)) >= 0) return null;
  return <String>[
    for (final s in shifts)
      if (s.isClosed && s.id.isNotEmpty) s.id,
  ];
}

/// Прочитанные поправки закрытых смен.
class PostCloseRead {
  const PostCloseRead({
    this.items = const <CashAdjustment>[],
    this.failed = false,
    this.truncated = false,
    this.unreadable = 0,
  });

  /// `null` — чтение не удалось ([failed]).
  final List<CashAdjustment>? items;
  final bool failed;
  final bool truncated;
  final int unreadable;
}

/// Поправки закрытых смен [shiftIds] по `target_shift_id` — пачками по 30
/// (предел `whereIn`), с фильтром клиники (без него правила отказали бы в
/// списке). Сбой не роняет историю: он возвращается признаком [failed], и
/// поправки после периода показываются как неизвестные, а не как 0.
Future<PostCloseRead> readPostCloseAdjustments(
  FirebaseFirestore db, {
  required String clinicId,
  required List<String> shiftIds,
  int ceiling = kPeriodScanCeiling,
}) async {
  if (shiftIds.isEmpty) return const PostCloseRead();
  final items = <String, CashAdjustment>{};
  var truncated = false;
  var unreadable = 0;
  try {
    // Пачки — одновременно: друг от друга они не зависят.
    final snaps = <Future<QuerySnapshot<Map<String, dynamic>>>>[];
    for (var i = 0; i < shiftIds.length; i += 30) {
      final end = i + 30 > shiftIds.length ? shiftIds.length : i + 30;
      final q = db
          .collection('cash_adjustments')
          .where('clinic_id', isEqualTo: clinicId)
          .where('target_shift_id', whereIn: shiftIds.sublist(i, end))
          .limit(ceiling + 1)
          .get();
      snaps.add(q);
    }
    for (final snap in await Future.wait(snaps)) {
      final docs = snap.docs;
      if (docs.length > ceiling) truncated = true;
      final parsed = parseDocs<CashAdjustment>(
        (docs.length > ceiling ? docs.take(ceiling) : docs).map(
          (d) => (id: d.id, data: d.data()),
        ),
        CashAdjustment.fromMap,
      );
      unreadable += parsed.unreadable;
      for (final a in parsed.items) {
        items[a.id] = a;
      }
    }
  } catch (e, st) {
    unawaited(
      reportError(
        e,
        module: 'payments',
        operation: 'history_post_close',
        stack: st,
      ),
    );
    return const PostCloseRead(items: null, failed: true);
  }
  return PostCloseRead(
    items: items.values.toList(),
    truncated: truncated,
    unreadable: unreadable,
  );
}
