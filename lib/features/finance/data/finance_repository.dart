import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show immutable, listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../payments/data/open_shift.dart';
import '../../payments/domain/cash_shift.dart' show CashShift, kShiftOpen;
import '../../payments/domain/invoice.dart' show kInvoiceOpen;
import '../../visits/domain/visit.dart' show kVisitAwaitingPayment;
import '../domain/doc_parse.dart';
import 'finance_load.dart';

final financeRepositoryProvider = Provider<FinanceRepository>(
  (ref) => FinanceRepository(FirebaseFirestore.instance),
);

/// Что запрашивать по одной клинике.
///
/// Флаги — модули клиники и право сотрудника: модуль выключен — коллекции
/// его НЕ запрашиваются (правила отказали бы, и человек увидел бы ошибку
/// вместо «этой функции у вас нет»), а показатели, которые от них зависят,
/// объясняются словами.
@immutable
class FinanceSources {
  const FinanceSources({
    required this.clinicId,
    this.clinicName,
    this.payments = true,
    this.debts = true,
    this.reception = true,
    this.visitsRead = true,
    this.staffNames = true,
    this.medClosed = false,
  });

  final String clinicId;
  final String? clinicName;

  /// Модуль «Касса». Без него клиника в «Финансы» не входит вовсе.
  final bool payments;

  /// Модуль «Долги» — счета в долг.
  final bool debts;

  /// Модуль «Регистратура» — приёмы (пациенты, «ждёт оплаты»).
  final bool reception;

  /// Право сотрудника `visits.read`.
  final bool visitsRead;

  /// Правила откроют этому сотруднику справочник `specialists` (см.
  /// `canReadStaffNames`). Без права справочник НЕ запрашивается: отказ
  /// правил — не сбой, и писать его в журнал ошибок незачем.
  final bool staffNames;

  /// Владелец платформы без разрешения клиники на медданные (фаза 5ж,
  /// вопрос 5 ТЗ): её приёмы и счета правила ему не отдают — они НЕ
  /// запрашиваются, а показатели по ним объясняются словами. Платежи,
  /// возвраты, расходы и смены читаются как обычно.
  final bool medClosed;

  @override
  bool operator ==(Object other) =>
      other is FinanceSources &&
      other.medClosed == medClosed &&
      other.clinicId == clinicId &&
      other.clinicName == clinicName &&
      other.payments == payments &&
      other.debts == debts &&
      other.reception == reception &&
      other.visitsRead == visitsRead &&
      other.staffNames == staffNames;

  @override
  int get hashCode => Object.hash(
    clinicId,
    clinicName,
    payments,
    debts,
    reception,
    visitsRead,
    staffNames,
    medClosed,
  );

  @override
  String toString() => 'FinanceSources($clinicId)';
}

/// Ключ загрузки: период и клиники. Сравнивается по значению — это ключ
/// семейства провайдеров.
@immutable
class FinanceQuery {
  FinanceQuery(DateRange range, List<FinanceSources> clinics)
    : range = range.normalized(),
      clinics = List<FinanceSources>.unmodifiable(clinics);

  final DateRange range;
  final List<FinanceSources> clinics;

  List<String> get clinicIds => <String>[for (final c in clinics) c.clinicId];

  @override
  bool operator ==(Object other) =>
      other is FinanceQuery &&
      other.range == range &&
      listEquals(other.clinics, clinics);

  @override
  int get hashCode => Object.hash(range, Object.hashAll(clinics));

  @override
  String toString() => 'FinanceQuery($range, $clinicIds)';
}

typedef _Snap = QuerySnapshot<Map<String, dynamic>>;

/// Загрузчик «Финансов»: читает документы периода и состояние «сейчас» и
/// отдаёт их чистой сборке ([buildClinicLoad], [mergeClinicLoads]).
///
/// ПРАВИЛА ЧТЕНИЯ.
///  * Каждый запрос фильтруется `clinic_id` — правила отказывают в списке без
///    этого фильтра. У владельца платформы «все клиники» — это запрос на
///    каждую клинику и слияние, а не один запрос без фильтра.
///  * Каждый запрос — с потолком [ceiling] и запасом в один документ: упор в
///    потолок виден как усечение, а не выдаётся за «прочитали всё».
///  * Сбой запроса — сбой РАЗДЕЛА (`RawSection.failed`), а не всего экрана:
///    расходы, которые не прочитались, не должны прятать выручку.
///  * Каждый запрос — отдельным оператором: сторож индексов
///    (test/firestore_indexes_guard_test.dart) разбирает цепочку до «;» и
///    склеил бы запросы внутри одного `Future.wait([...])`.
class FinanceRepository {
  FinanceRepository(this._db, {this.ceiling = kPeriodScanCeiling});

  final FirebaseFirestore _db;

  /// Потолок выборки одного запроса.
  final int ceiling;

  CollectionReference<Map<String, dynamic>> get _payments =>
      _db.collection('payments');
  CollectionReference<Map<String, dynamic>> get _refundDocs =>
      _db.collection('payment_refunds');
  CollectionReference<Map<String, dynamic>> get _invoices =>
      _db.collection('invoices');
  CollectionReference<Map<String, dynamic>> get _expenses =>
      _db.collection('cash_expenses');
  CollectionReference<Map<String, dynamic>> get _withdrawals =>
      _db.collection('cash_withdrawals');
  CollectionReference<Map<String, dynamic>> get _adjustments =>
      _db.collection('cash_adjustments');
  CollectionReference<Map<String, dynamic>> get _shifts =>
      _db.collection('cash_shifts');
  CollectionReference<Map<String, dynamic>> get _visits =>
      _db.collection('visits');
  CollectionReference<Map<String, dynamic>> get _specialists =>
      _db.collection('specialists');

  /// Загружает «Финансы» по [q]. Клиники без «Кассы» пропускаются с
  /// пояснением; если не осталось ни одной — [FinanceUnavailable].
  Future<FinanceLoad> load(FinanceQuery q, {DateTime? now}) async {
    final today = now ?? DateTime.now();
    final active = <FinanceSources>[];
    final info = <String>[];
    for (final c in q.clinics) {
      if (c.payments) {
        active.add(c);
      } else {
        info.add(
          '«${c.clinicName ?? c.clinicId}»: модуль «Касса» выключен — в '
          'сводку не входит.',
        );
      }
    }
    if (active.isEmpty) {
      throw const FinanceUnavailable(
        'У клиники выключен модуль «Касса» — финансовых данных в системе нет.',
      );
    }
    final loads = await Future.wait(<Future<ClinicLoad>>[
      for (final c in active) _clinicLoad(c, q.range, today),
    ]);
    return mergeClinicLoads(loads, range: q.range, today: today, info: info);
  }

  Future<ClinicLoad> _clinicLoad(
    FinanceSources src,
    DateRange range,
    DateTime today,
  ) async => buildClinicLoad(
    await readClinic(src, range, today),
    range: range,
    today: today,
  );

  /// Читает всё, что нужно расчёту по одной клинике.
  Future<ClinicRaw> readClinic(
    FinanceSources src,
    DateRange range,
    DateTime today,
  ) async {
    final c = src.clinicId;
    final r = range.normalized();
    final from = r.fromIso;
    final to = r.toIso;
    final todayIso = DateRange.iso(today);
    final reachesToday = to.compareTo(todayIso) >= 0;
    final shiftsFrom = DateRange.iso(
      DateTime(r.from.year, r.from.month, r.from.day - kShiftLookbackDays),
    );
    // Приёмы и счета клиники, закрытые для владельца платформы (5ж), не
    // запрашиваются вовсе — ни выборкой периода, ни для задолженности.
    final med = src.medClosed;
    final visitsOn = src.reception && src.visitsRead && !med;
    final visitsDenied = src.reception && !src.visitsRead && !med;
    final debtsOn = src.debts && !med;
    final fetch = ceiling + 1;

    // ── Фаза 1: документы периода и состояние «сейчас» — одновременно ────
    final paymentsQ = _payments
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: from)
        .where('day', isLessThanOrEqualTo: to)
        .orderBy('day', descending: true)
        .orderBy('created_at', descending: true)
        .limit(fetch)
        .get();
    // Возвращённые платежи — отдельно по дню ВОЗВРАТА: платёж прошлого
    // месяца, возвращённый в этом, — деньги, ушедшие из кассы этого периода.
    final refundedQ = _payments
        .where('clinic_id', isEqualTo: c)
        .where('refund_day', isGreaterThanOrEqualTo: from)
        .where('refund_day', isLessThanOrEqualTo: to)
        .orderBy('refund_day', descending: true)
        .limit(fetch)
        .get();
    final refundDocsQ = _refundDocs
        .where('clinic_id', isEqualTo: c)
        .where('refund_day', isGreaterThanOrEqualTo: from)
        .where('refund_day', isLessThanOrEqualTo: to)
        .orderBy('refund_day', descending: true)
        .limit(fetch)
        .get();
    final invoicesQ = debtsOn
        ? _invoices
              .where('clinic_id', isEqualTo: c)
              .where('day', isGreaterThanOrEqualTo: from)
              .where('day', isLessThanOrEqualTo: to)
              .limit(fetch)
              .get()
        : null;
    final expensesQ = _expenses
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: from)
        .where('day', isLessThanOrEqualTo: to)
        .orderBy('day', descending: true)
        .limit(fetch)
        .get();
    final withdrawalsQ = _withdrawals
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: from)
        .where('day', isLessThanOrEqualTo: to)
        .orderBy('day', descending: true)
        .limit(fetch)
        .get();
    final adjustmentsQ = _adjustments
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: from)
        .where('day', isLessThanOrEqualTo: to)
        .orderBy('day', descending: true)
        .limit(fetch)
        .get();
    final shiftsQ = _shifts
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: shiftsFrom)
        .where('day', isLessThanOrEqualTo: to)
        .orderBy('day', descending: true)
        .limit(fetch)
        .get();
    final visitsQ = visitsOn
        ? _visits
              .where('clinic_id', isEqualTo: c)
              .where('day', isGreaterThanOrEqualTo: from)
              .where('day', isLessThanOrEqualTo: to)
              .orderBy('day', descending: true)
              .orderBy('queue_number')
              .limit(fetch)
              .get()
        : null;
    // Имена — из справочника специалистов: его читают держатели
    // finance.view, а `staff` (с окладами) — нет. Без права на справочник
    // запрос не делается (K7): отказ правил лёг бы в журнал ошибок как сбой.
    final staffQ = src.staffNames
        ? _specialists.where('clinic_id', isEqualTo: c).limit(fetch).get()
        : null;
    // Открытая смена — величина «на сейчас»; за прошлый период не читается.
    final openCashF = reachesToday ? _readOpenCash(c) : null;
    final openShiftsQ = reachesToday
        ? _shifts
              .where('clinic_id', isEqualTo: c)
              .where('status', isEqualTo: kShiftOpen)
              .limit(fetch)
              .get()
        : null;
    // Задолженность «на сейчас»: все открытые счета (это и есть долги — их
    // немного по природе) и все приёмы «ждёт оплаты».
    final openInvoicesQ = debtsOn
        ? _invoices
              .where('clinic_id', isEqualTo: c)
              .where('status', isEqualTo: kInvoiceOpen)
              .limit(fetch)
              .get()
        : null;
    // Возвраты за всё время — чтобы найти оплаченные счета, долг по которым
    // вернулся (см. receivableExtraInvoiceIds). Возвраты редки; свежие
    // первыми — при упоре в потолок за бортом останутся самые старые.
    final legacyScanQ = debtsOn
        ? _payments
              .where('clinic_id', isEqualTo: c)
              .where('refund_day', isGreaterThan: '')
              .orderBy('refund_day', descending: true)
              .limit(fetch)
              .get()
        : null;
    final refundScanQ = debtsOn
        ? _refundDocs
              .where('clinic_id', isEqualTo: c)
              .where('refund_day', isGreaterThan: '')
              .orderBy('refund_day', descending: true)
              .limit(fetch)
              .get()
        : null;
    // Задолженность на конец ПРОШЛОГО периода: счета, оплаченные после него,
    // тогда ещё были долгом. Их находим по платежам после конца периода.
    final laterQ = (debtsOn && !reachesToday)
        ? _payments
              .where('clinic_id', isEqualTo: c)
              .where('day', isGreaterThan: to)
              .where('day', isLessThanOrEqualTo: todayIso)
              .orderBy('day', descending: true)
              .orderBy('created_at', descending: true)
              .limit(fetch)
              .get()
        : null;
    final awaitingQ = visitsOn
        ? _visits
              .where('clinic_id', isEqualTo: c)
              .where('status', isEqualTo: kVisitAwaitingPayment)
              .limit(fetch)
              .get()
        : null;

    final payments = _section(paymentsQ, 'period_payments');
    final refunded = _section(refundedQ, 'period_refunded_payments');
    final refundDocs = _section(refundDocsQ, 'period_refunds');
    final invoices = _optional(invoicesQ, 'period_invoices');
    final expenses = _section(expensesQ, 'period_expenses');
    final withdrawals = _section(withdrawalsQ, 'period_withdrawals');
    final adjustments = _section(adjustmentsQ, 'period_adjustments');
    final shifts = _section(shiftsQ, 'period_shifts');
    final visits = _optional(visitsQ, 'period_visits');
    final staff = _optional(staffQ, 'staff_names');
    final openShifts = _optional(openShiftsQ, 'open_shifts');
    final openInvoices = _optional(openInvoicesQ, 'open_invoices');
    final legacyScan = _optional(legacyScanQ, 'refunded_scan');
    final refundScan = _optional(refundScanQ, 'refund_docs_scan');
    final later = _optional(laterQ, 'later_payments');
    final awaiting = _optional(awaitingQ, 'awaiting_visits');
    final cash = _openCashResult(openCashF);

    final p1 = await payments;
    final p1r = await refunded;
    final p1d = await refundDocs;
    final ex = await expenses;
    final wd = await withdrawals;
    final ad = await adjustments;
    final sh = await shifts;
    final st = await staff;
    final inv = await invoices;
    final vis = await visits;
    final os = await openShifts;
    final oi = await openInvoices;
    final ls = await legacyScan;
    final rs = await refundScan;
    final lt = await later;
    final aw = await awaiting;
    final cashRead = await cash;

    // ── Фаза 2: платежи по id и документы открытой смены ────────────────
    // Платёж, на который ссылается возврат периода или возврат счёта, но
    // которого нет среди прочитанного (проведён раньше периода).
    final known = <String>{
      for (final d in p1.docs) d.id,
      for (final d in p1r.docs) d.id,
      for (final d in ls?.docs ?? const <RawDoc>[]) d.id,
    };
    final periodRefundPayIds = <String>{
      for (final d in p1d.docs)
        if ((d.data['payment_id']?.toString() ?? '').isNotEmpty)
          d.data['payment_id'].toString(),
    };
    final need = <String>{
      ...missingRefundPaymentIds(p1d.docs, known),
      if (rs != null) ...missingRefundPaymentIds(rs.docs, known),
    };
    final byIdF = _paymentsById(c, need.toList());

    final open = pickOpenShift(
      cash: cashRead.cash,
      cashError: cashRead.error,
    ).shift;
    final windowF = (open != null && needsOpenShiftDocs(open, r, today))
        ? _shiftWindow(src, openShiftWindow(open, today))
        : null;

    // Поправки закрытых смен периода, внесённые ПОСЛЕ его конца (M1):
    // поправка закрытой смены несёт день внесения, а не день смены, и
    // выборка по дням периода её не видит. Для периода, доходящего до
    // сегодня, дочитывать нечего — всё уже среди документов периода.
    final closedIds = reachesToday ? null : _closedShiftIds(sh, r, today);
    final postCloseF = closedIds == null
        ? null
        : _adjustmentsForShifts(c, closedIds);

    // Касса закрыта: пересчёт при закрытии последней смены (C7) — её момент
    // закрытия и поправки после закрытия.
    final reg = cashRead.cash?.register;
    final lastSid = (reachesToday && open == null && cashRead.error == null)
        ? reg?.lastClosedShiftId
        : null;
    final closedShiftF = lastSid == null
        ? null
        : _section(
            _shifts
                .where('clinic_id', isEqualTo: c)
                .where(FieldPath.documentId, whereIn: <String>[lastSid])
                .get(),
            'last_closed_shift',
          );
    final closedAdjF = lastSid == null
        ? null
        : _adjustmentsForShifts(c, <String>[lastSid]);

    // Платежи по приёмам «ждёт оплаты» (D4): приём, по которому платёж уже
    // проведён, — не долг.
    final awaitingIds = aw == null || aw.failed
        ? const <String>[]
        : <String>[for (final d in aw.docs) d.id];
    final visitPaysF = aw == null ? null : _paymentsForVisits(c, awaitingIds);

    final byId = await byIdF;
    final window = windowF == null ? null : await windowF;
    final postClose = postCloseF == null ? null : await postCloseF;
    final closedShift = closedShiftF == null ? null : await closedShiftF;
    final closedAdj = closedAdjF == null ? null : await closedAdjF;
    final visitPays = visitPaysF == null ? null : await visitPaysF;

    // Платежи, на которые ссылаются возвраты: дочитанные + уже известные из
    // выборки всех возвратов. Для расшифровки нужны только платежи возвратов
    // периода; для дебиторки — все, у которых есть счёт.
    final legacyById = <String, RawDoc>{
      for (final d in ls?.docs ?? const <RawDoc>[]) d.id: d,
    };
    final lookupDocs = <RawDoc>[
      for (final d in byId.docs)
        if (periodRefundPayIds.contains(d.id)) d,
      for (final id in periodRefundPayIds)
        if (legacyById[id] != null && !need.contains(id)) legacyById[id]!,
    ];
    final scanRefundIds = <String>{
      for (final d in rs?.docs ?? const <RawDoc>[])
        if ((d.data['payment_id']?.toString() ?? '').isNotEmpty)
          d.data['payment_id'].toString(),
    };
    // Платёж частично возвращённого счёта может лежать где угодно: среди
    // платежей периода, среди возвращённых, в выборке всех возвратов или
    // среди дочитанных по id — ищем во всех, иначе вернувшийся долг по
    // оплаченному в этом периоде счёту пропал бы из дебиторки.
    final anyById = <String, RawDoc>{
      for (final d in p1.docs) d.id: d,
      for (final d in p1r.docs) d.id: d,
      ...legacyById,
      for (final d in byId.docs) d.id: d,
    };
    final refundDocPayments = <RawDoc>[
      for (final id in scanRefundIds) ?anyById[id],
    ];

    // ── Фаза 3: счета дебиторки и платежи по ним ────────────────────────
    ReceivablesRaw? receivables;
    if (!med && (src.debts || src.reception)) {
      RawSection? invoicesNow;
      var invoicePayments = RawSection.empty;
      final scans = <RawSection>[?ls, ?rs, ?lt];
      if (rs != null) scans.add(byId);
      if (oi != null) {
        final extraIds = receivableExtraInvoiceIds(
          openInvoices: oi.docs,
          refundedPayments: ls?.docs ?? const <RawDoc>[],
          refundDocPayments: refundDocPayments,
          laterPayments: lt?.docs ?? const <RawDoc>[],
        );
        final extra = await _invoicesById(c, extraIds.toList());
        invoicesNow = RawSection.combine(<RawSection>[oi, extra]);
        final ids = <String>{for (final d in invoicesNow.docs) d.id}.toList();
        invoicePayments = await _paymentsForInvoices(c, ids);
      }
      // Документы возврата по платежам счетов — из выборки всех возвратов
      // (свежие первыми): для задолженности на дату в прошлом нужны именно
      // поздние возвраты, а при упоре в потолок за бортом — самые старые.
      RawSection? invoiceRefunds;
      if (rs != null) {
        final payIds = <String>{for (final d in invoicePayments.docs) d.id};
        invoiceRefunds = rs.failed
            ? rs
            : RawSection(
                <RawDoc>[
                  for (final d in rs.docs)
                    if (payIds.contains(d.data['payment_id']?.toString())) d,
                ],
                truncated: rs.truncated,
                fromCache: rs.fromCache,
              );
      }
      receivables = ReceivablesRaw(
        invoices: invoicesNow,
        payments: invoicePayments,
        awaitingVisits: aw,
        visitsDenied: visitsDenied,
        scans: scans,
        refunds: invoiceRefunds,
        visitPayments: visitPays,
      );
    }

    return ClinicRaw(
      clinicId: c,
      clinicName: src.clinicName,
      payments: p1,
      refundedPayments: p1r,
      refunds: p1d,
      invoices: inv,
      expenses: ex,
      withdrawals: wd,
      adjustments: ad,
      shifts: sh,
      visits: vis,
      visitsDenied: visitsDenied,
      medClosed: med,
      openCash: cashRead.cash,
      openCashError: cashRead.error,
      openShifts: os,
      openShiftWindow: window,
      receivables: receivables,
      lookup: byId.failed
          ? byId
          : RawSection(lookupDocs, fromCache: byId.fromCache),
      staff: st,
      staffDenied: !src.staffNames,
      postCloseAdjustments: postClose,
      closedShift: closedShift,
      closedShiftAdjustments: closedAdj,
    );
  }

  /// id ЗАКРЫТЫХ смен из выборки [shifts], пересекающих период [range].
  /// `null` — смены не прочитались (дочитывать не по чему; раздел смен уже
  /// помечен сбоем).
  List<String>? _closedShiftIds(
    RawSection shifts,
    DateRange range,
    DateTime today,
  ) {
    if (shifts.failed) return null;
    return <String>[
      for (final s in parseDocs<CashShift>(
        shifts.docs,
        CashShift.fromMap,
      ).items)
        if (s.isClosed && shiftOverlaps(s, range, today)) s.id,
    ];
  }

  /// Поправки закрытых смен [shiftIds] по `target_shift_id` — пачками по 30
  /// (предел `whereIn`). Равенство + `in` без сортировки: составной индекс
  /// не нужен (так же читает карточка смены, `loadShiftDocs`).
  Future<RawSection> _adjustmentsForShifts(
    String clinicId,
    List<String> shiftIds,
  ) async {
    if (shiftIds.isEmpty) return RawSection.empty;
    // Пачки — одновременно: друг от друга они не зависят.
    final parts = <Future<RawSection>>[];
    for (var i = 0; i < shiftIds.length; i += 30) {
      final end = i + 30 > shiftIds.length ? shiftIds.length : i + 30;
      final chunk = shiftIds.sublist(i, end);
      final q = _adjustments
          .where('clinic_id', isEqualTo: clinicId)
          .where('target_shift_id', whereIn: chunk)
          .limit(ceiling + 1)
          .get();
      parts.add(_section(q, 'post_close_adjustments'));
    }
    return RawSection.combine(await Future.wait(parts));
  }

  /// Платежи по приёмам [visitIds] (`visit_id`) — пачками по 30. Статус
  /// отбирается на клиенте: так запрос — равенство + `in` без составного
  /// индекса, а возвращённых платежей по приёмам единицы.
  Future<RawSection> _paymentsForVisits(
    String clinicId,
    List<String> visitIds,
  ) async {
    if (visitIds.isEmpty) return RawSection.empty;
    // Пачки — одновременно: «ждущих» приёмов старой схемы бывают сотни, и
    // по очереди это десяток последовательных запросов на каждое открытие.
    final parts = <Future<RawSection>>[];
    for (var i = 0; i < visitIds.length; i += 30) {
      final end = i + 30 > visitIds.length ? visitIds.length : i + 30;
      final chunk = visitIds.sublist(i, end);
      final q = _payments
          .where('clinic_id', isEqualTo: clinicId)
          .where('visit_id', whereIn: chunk)
          .limit(ceiling + 1)
          .get();
      parts.add(_section(q, 'awaiting_visit_payments'));
    }
    return RawSection.combine(await Future.wait(parts));
  }

  /// Документы окна открытой смены [w] — по дню операции; к смене их отнесёт
  /// `ShiftReport.compute` тем же правилом `belongsToShift`, что и касса.
  Future<ShiftWindowRaw> _shiftWindow(FinanceSources src, DateRange w) async {
    final c = src.clinicId;
    final from = w.fromIso;
    final to = w.toIso;
    final fetch = ceiling + 1;
    final paymentsQ = _payments
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: from)
        .where('day', isLessThanOrEqualTo: to)
        .orderBy('day', descending: true)
        .orderBy('created_at', descending: true)
        .limit(fetch)
        .get();
    final refundedQ = _payments
        .where('clinic_id', isEqualTo: c)
        .where('refund_day', isGreaterThanOrEqualTo: from)
        .where('refund_day', isLessThanOrEqualTo: to)
        .orderBy('refund_day', descending: true)
        .limit(fetch)
        .get();
    final refundDocsQ = _refundDocs
        .where('clinic_id', isEqualTo: c)
        .where('refund_day', isGreaterThanOrEqualTo: from)
        .where('refund_day', isLessThanOrEqualTo: to)
        .orderBy('refund_day', descending: true)
        .limit(fetch)
        .get();
    final expensesQ = _expenses
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: from)
        .where('day', isLessThanOrEqualTo: to)
        .orderBy('day', descending: true)
        .limit(fetch)
        .get();
    final withdrawalsQ = _withdrawals
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: from)
        .where('day', isLessThanOrEqualTo: to)
        .orderBy('day', descending: true)
        .limit(fetch)
        .get();
    final adjustmentsQ = _adjustments
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: from)
        .where('day', isLessThanOrEqualTo: to)
        .orderBy('day', descending: true)
        .limit(fetch)
        .get();
    final invoicesQ = (src.debts && !src.medClosed)
        ? _invoices
              .where('clinic_id', isEqualTo: c)
              .where('day', isGreaterThanOrEqualTo: from)
              .where('day', isLessThanOrEqualTo: to)
              .limit(fetch)
              .get()
        : null;
    final payments = _section(paymentsQ, 'shift_payments');
    final refunded = _section(refundedQ, 'shift_refunded_payments');
    final refunds = _section(refundDocsQ, 'shift_refunds');
    final expenses = _section(expensesQ, 'shift_expenses');
    final withdrawals = _section(withdrawalsQ, 'shift_withdrawals');
    final adjustments = _section(adjustmentsQ, 'shift_adjustments');
    final invoices = _optional(invoicesQ, 'shift_invoices');
    return ShiftWindowRaw(
      payments: await payments,
      refundedPayments: await refunded,
      refunds: await refunds,
      expenses: await expenses,
      withdrawals: await withdrawals,
      adjustments: await adjustments,
      invoices: await invoices,
    );
  }

  /// Платежи по id — пачками по 30 (предел `whereIn`). С фильтром клиники:
  /// без него правила отказали бы в списке.
  Future<RawSection> _paymentsById(String clinicId, List<String> ids) async {
    if (ids.isEmpty) return RawSection.empty;
    final parts = <RawSection>[];
    for (var i = 0; i < ids.length; i += 30) {
      final chunk = ids.sublist(i, i + 30 > ids.length ? ids.length : i + 30);
      final q = _payments
          .where('clinic_id', isEqualTo: clinicId)
          .where(FieldPath.documentId, whereIn: chunk)
          .get();
      parts.add(await _section(q, 'payments_by_id'));
    }
    return RawSection.combine(parts);
  }

  Future<RawSection> _invoicesById(String clinicId, List<String> ids) async {
    if (ids.isEmpty) return RawSection.empty;
    final parts = <RawSection>[];
    for (var i = 0; i < ids.length; i += 30) {
      final chunk = ids.sublist(i, i + 30 > ids.length ? ids.length : i + 30);
      final q = _invoices
          .where('clinic_id', isEqualTo: clinicId)
          .where(FieldPath.documentId, whereIn: chunk)
          .get();
      parts.add(await _section(q, 'invoices_by_id'));
    }
    return RawSection.combine(parts);
  }

  /// Все платежи по счетам [invoiceIds] — пачками по 30.
  Future<RawSection> _paymentsForInvoices(
    String clinicId,
    List<String> invoiceIds,
  ) async {
    if (invoiceIds.isEmpty) return RawSection.empty;
    final parts = <RawSection>[];
    for (var i = 0; i < invoiceIds.length; i += 30) {
      final end = i + 30 > invoiceIds.length ? invoiceIds.length : i + 30;
      final chunk = invoiceIds.sublist(i, end);
      final q = _payments
          .where('clinic_id', isEqualTo: clinicId)
          .where('invoice_id', whereIn: chunk)
          .limit(ceiling + 1)
          .get();
      parts.add(await _section(q, 'invoice_payments'));
    }
    return RawSection.combine(parts);
  }

  Future<OpenCash> _readOpenCash(String clinicId) =>
      readOpenCash(_db, clinicId: clinicId);

  Future<({OpenCash? cash, Object? error})> _openCashResult(
    Future<OpenCash>? f,
  ) async {
    if (f == null) return (cash: null, error: null);
    try {
      return (cash: await f, error: null);
    } catch (e, st) {
      unawaited(
        reportError(e, module: 'finance', operation: 'open_cash', stack: st),
      );
      return (cash: null, error: e);
    }
  }

  Future<RawSection?> _optional(Future<_Snap>? q, String op) =>
      q == null ? Future<RawSection?>.value() : _section(q, op);

  /// Выборка → раздел. Документ сверх потолка отбрасывается и превращается
  /// в признак усечения; ошибка — в сбой раздела (и в журнал ошибок — без
  /// сумм и ФИО, только код операции).
  Future<RawSection> _section(Future<_Snap> q, String op) async {
    try {
      final snap = await q;
      final docs = snap.docs;
      final cut = docs.length > ceiling;
      return RawSection(
        <RawDoc>[
          for (final d in cut ? docs.take(ceiling) : docs)
            (id: d.id, data: d.data()),
        ],
        truncated: cut,
        fromCache: snap.metadata.isFromCache,
      );
    } catch (e, st) {
      unawaited(reportError(e, module: 'finance', operation: op, stack: st));
      return RawSection.failed(e);
    }
  }
}
