import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/auth/session_clock.dart' show ensureSessionAllowsMoney;
import '../../../core/auth/temp_rights.dart' show ensureTempRightAllowsMoney;
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/server_ack.dart';
import '../../audit/data/audit_repository.dart';
import '../../finance/domain/cash_adjustment.dart';
import '../../finance/domain/cash_register.dart';
import '../../finance/domain/doc_parse.dart';
import '../../finance/domain/finance_ledger.dart';
import '../../finance/domain/payment_refund.dart';
import '../../finance/domain/shift_report.dart';
import '../domain/cash_expense.dart';
import '../domain/cash_shift.dart';
import '../domain/cash_withdrawal.dart';
import '../domain/invoice.dart';
import '../domain/payment.dart';
import 'cash_docs.dart';
import 'open_shift.dart';

/// Пометка карточки смены, если счета закрыты вместе с медданными (5ж).
const String kShiftInvoicesMedClosedNote =
    'Счета смены (в долг) не показаны — медданные клиники закрыты для '
    'владельца платформы. Платежи, возвраты, расходы и остаток — полностью. '
    'Доступ открывает супер-админ клиники в «Настройках клиники».';

final cashRegisterRepositoryProvider = Provider<CashRegisterRepository>(
  (ref) => CashRegisterRepository(
    FirebaseFirestore.instance,
    // Счета читаются только при включённых «Долгах»: правила без модуля
    // откажут, и закрытие смены упало бы из-за раздела, которого у клиники
    // нет вовсе.
    debtsOn: () => ref.read(moduleOnProvider(kModDebts)),
    // Модуль «ККМ»: без него отчёт закрытия не считает «чеков без номера
    // ККМ», а снимок пишется без ключа `fiscal` (см. `ShiftReport`).
    kkmOn: () => ref.read(kkmEnabledProvider),
  ),
);

/// Касса после `ensureRegister`: такой, какой её прочитала или записала
/// транзакция, и записала ли её именно эта операция ([created]).
typedef _Ensured = ({CashRegister register, bool created});

/// Запись в журнал изменений — сигнатура [logAudit].
typedef CashAuditWriter =
    Future<void> Function({
      required String module,
      required String entity,
      String? entityId,
      required String action,
      String? summary,
      Map<String, dynamic>? changes,
      String? clinicId,
    });

/// Состояние документа кассы в подписке: сам документ, есть ли он, и не из
/// кэша ли ответ.
///
/// Равенство — по содержимому: подписка с метаданными присылает снимок и
/// тогда, когда изменился лишь признак «из кэша», и без сравнения каждый
/// такой снимок перезапускал бы подписку на смену.
class RegisterSnapshot {
  const RegisterSnapshot({this.register, this.fromCache = false});

  /// `null` — документа кассы нет (клиника до миграции или касса ещё не
  /// заводилась): это НЕ «касса закрыта», а «кассы нет».
  final CashRegister? register;
  final bool fromCache;

  bool get exists => register != null;

  @override
  bool operator ==(Object other) {
    if (other is! RegisterSnapshot) return false;
    final a = register, b = other.register;
    if (fromCache != other.fromCache) return false;
    if (a == null || b == null) return a == null && b == null;
    return a.id == b.id &&
        a.clinicId == b.clinicId &&
        a.name == b.name &&
        a.openShiftId == b.openShiftId &&
        a.lastCounted == b.lastCounted &&
        a.lastClosedShiftId == b.lastClosedShiftId &&
        a.updatedBy == b.updatedBy &&
        a.updatedAt == b.updatedAt;
  }

  @override
  int get hashCode => Object.hash(
    register?.id,
    register?.openShiftId,
    register?.lastCounted,
    register?.lastClosedShiftId,
    register?.updatedAt,
    fromCache,
  );
}

/// Открытая смена в живой подписке и признак «ответ из памяти устройства».
///
/// ЗАЧЕМ ПРИЗНАК. Без связи подписка не падает, а отдаёт кэш: «смены нет»
/// из кэша — это «по данным этого устройства», а не факт. Раньше признак
/// терялся по дороге, и экран говорил «Касса закрыта · откройте смену» про
/// смену, которую на другом месте уже открыли (см. `kCashClosedFromCache`).
class OpenShiftSnapshot {
  const OpenShiftSnapshot({this.shift, this.fromCache = false});

  /// Открытая смена; `null` — смены нет (по этим данным).
  final CashShift? shift;

  /// Ответ — из кэша устройства, а не с сервера.
  final bool fromCache;
}

/// Документы смены, прочитанные для отчёта, с признаками полноты.
///
/// Полнота названа явно: отчёт смены по неполным данным — это ложная
/// недостача, записанная навсегда (закрытая смена неизменна).
class ShiftDocsLoad {
  const ShiftDocsLoad({
    required this.docs,
    this.postClose = const <CashAdjustment>[],
    this.completeness = const LedgerCompleteness(),
    this.fromCache = false,
    this.invoicesMedClosed = false,
  });

  /// Документы смены (по ссылке на смену и старые без ссылки — из окна её
  /// дней; к смене их относит `belongsToShift` внутри `ShiftReport.compute`).
  final ShiftDocs docs;

  /// Поправки ЭТОЙ смены после её закрытия (`target_shift_id`).
  final List<CashAdjustment> postClose;

  final LedgerCompleteness completeness;

  /// Хоть один раздел пришёл из кэша устройства.
  final bool fromCache;

  /// Счета смены не запрашивались: владелец платформы в клинике без её
  /// разрешения на медданные (фаза 5ж, ревью 5ж) — счета закрыты вместе с
  /// медданными. Не сбой: пометка [kShiftInvoicesMedClosedNote].
  final bool invoicesMedClosed;

  bool get isComplete => completeness.isComplete && !fromCache;

  /// Что не так с полнотой — словами, для экрана и для отказа в закрытии.
  List<String> get problems => <String>[
    for (final s in completeness.failed)
      '${kLedgerSectionLabels[s] ?? s}: не загрузилось',
    for (final s in completeness.truncated)
      '${kLedgerSectionLabels[s] ?? s}: прочитано не всё (упор в потолок '
          'выборки)',
    for (final e in completeness.unreadable.entries)
      if (e.value > 0)
        '${kLedgerSectionLabels[e.key] ?? e.key}: нечитаемых документов '
            '${e.value}',
    if (fromCache) 'часть данных — из памяти устройства, без связи с сервером',
  ];

  /// Пересчитанный из документов отчёт смены ([kkm] — модуль «ККМ», см.
  /// `ShiftDocs.reportFor`).
  ShiftReport reportFor(CashShift shift, {num? counted, bool kkm = true}) =>
      docs.reportFor(shift, counted: counted, kkm: kkm);
}

/// Страница истории смен.
class ShiftHistoryPage {
  const ShiftHistoryPage({
    required this.shifts,
    required this.hasMore,
    this.cursor,
    this.fromCache = false,
    this.unreadable = 0,
  });

  /// Смены, свежие сверху.
  final List<CashShift> shifts;

  /// Смен больше, чем показано: это НЕ вся история.
  final bool hasMore;

  /// Последний документ страницы — для следующей страницы.
  final DocumentSnapshot<Map<String, dynamic>>? cursor;

  final bool fromCache;

  /// Документов смен, которые не удалось разобрать (на экране — словами).
  final int unreadable;
}

/// Итог закрытия смены.
class ShiftCloseResult {
  const ShiftCloseResult({
    required this.shift,
    required this.report,
    required this.releasedLock,
  });

  /// Смена ДО закрытия (такой её видели при расчёте).
  final CashShift shift;

  /// Сохранённый снимок — ровно то, что ушло в `cash_shifts.report`.
  final ShiftReport report;

  /// Закрытие освободило замок кассы. `false` — закрыта старая смена вне
  /// замка («сирота»), касса при этом не менялась.
  final bool releasedLock;
}

/// Касса (кассовое место) и внутренняя смена: открытие, закрытие с отчётом,
/// история. Коллекции `cash_registers`, `cash_shifts`.
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ РЕПОЗИТОРИЙ. Раньше смена жила «по дню», открывалась
/// одиночной записью и закрывалась тремя числами, посчитанными экраном.
/// Правила теперь требуют замок кассы (одна открытая смена на кассу), пакет
/// «смена + замок» и снимок отчёта при закрытии (docs/finance/PLAN.md §2.1–
/// §2.3). Всё это — здесь, в одном месте; [CashRepository] оставлен как
/// совместимый вход для экранов прежнего вида.
class CashRegisterRepository {
  CashRegisterRepository(
    this._db, {
    bool Function()? debtsOn,
    bool Function()? kkmOn,
    String? Function()? uid,
    CashAuditWriter? audit,
  }) : _debtsOn = debtsOn ?? _always,
       _kkmOn = kkmOn ?? _always,
       _uidOf = uid ?? _authUid,
       _audit = audit ?? logAudit;

  final FirebaseFirestore _db;
  final bool Function() _debtsOn;

  /// Модуль «ККМ» клиники — для отчёта и снимка закрытия смены.
  final bool Function() _kkmOn;

  /// Кто пишет (`updated_by`, `opened_by`). По умолчанию — вошедший в
  /// Firebase Auth; тест подставляет своего, потому что без приложения
  /// Firebase `FirebaseAuth.instance` бросает.
  final String? Function() _uidOf;

  /// Журнал изменений. По умолчанию [logAudit]; тест подставляет свой,
  /// чтобы проверить, КОГДА журнал пишется: «Заведена касса» — только если
  /// кассу завела именно эта операция (раньше строка писалась и тогда, когда
  /// кассу в ту же секунду завело другое рабочее место).
  final CashAuditWriter _audit;

  static bool _always() => true;
  static String? _authUid() => FirebaseAuth.instance.currentUser?.uid;

  CollectionReference<Map<String, dynamic>> get _registers =>
      _db.collection('cash_registers');
  CollectionReference<Map<String, dynamic>> get _shifts =>
      _db.collection('cash_shifts');

  static const GetOptions _server = GetOptions(source: Source.server);

  static String _clinic() {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) {
      throw const PaymentException('Клиника не выбрана — войдите заново.');
    }
    return c;
  }

  String? get _uid => _uidOf();

  /// Основная касса клиники текущей сессии.
  String get registerId => cashRegisterId(_clinic());

  // ───────────────────────────────── чтение ─────────────────────────────────

  /// Живая подписка на документ основной кассы.
  Stream<RegisterSnapshot> watchRegister() {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) return Stream.value(const RegisterSnapshot());
    return _registers
        .doc(cashRegisterId(c))
        .snapshots(includeMetadataChanges: true)
        .map((s) {
          final data = s.data();
          return RegisterSnapshot(
            register: data == null
                ? null
                : CashRegister.fromMap(<String, dynamic>{...data, 'id': s.id}),
            fromCache: s.metadata.isFromCache,
          );
        })
        .distinct();
  }

  /// Касса и её открытая смена (см. [readOpenCash]).
  ///
  /// [known] — касса, которую вызывающий только что получил от
  /// [ensureRegister]: её «нет» в ответе — устаревший вид подписки, а не
  /// факт (см. [readOpenCash]).
  Future<OpenCash> openCash({bool fromServer = false, CashRegister? known}) =>
      readOpenCash(
        _db,
        clinicId: _clinic(),
        fromServer: fromServer,
        known: known,
      );

  /// Живая подписка на одну смену; `null` — документа нет.
  Stream<CashShift?> watchShift(String id) =>
      _shifts.doc(id).snapshots().map((s) {
        final data = s.data();
        return data == null
            ? null
            : CashShift.fromMap(<String, dynamic>{...data, 'id': s.id});
      });

  /// Одна смена; `null` — документа нет.
  Future<CashShift?> shift(String id, {bool fromServer = false}) async {
    final s = await _shifts.doc(id).get(fromServer ? _server : null);
    final data = s.data();
    return data == null
        ? null
        : CashShift.fromMap(<String, dynamic>{...data, 'id': s.id});
  }

  /// Открытая смена старой схемы за сегодня — пока у клиники нет кассы
  /// (выкатка без миграции). Как только касса заведена, смену определяет её
  /// замок, и эта подписка не нужна.
  ///
  /// С метаданными: признак «из кэша» меняется без изменения документов, и
  /// без них экран не узнал бы, что связь пропала (или вернулась).
  Stream<OpenShiftSnapshot> watchLegacyOpenShift() {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) return Stream.value(const OpenShiftSnapshot());
    final rid = cashRegisterId(c);
    final q = _shifts
        .where('clinic_id', isEqualTo: c)
        .where('day', isEqualTo: localTodayIso());
    return q.snapshots(includeMetadataChanges: true).map((snap) {
      CashShift? open;
      for (final d in snap.docs) {
        final s = CashShift.fromMap(<String, dynamic>{...d.data(), 'id': d.id});
        if (!s.isOpen) continue;
        if (s.registerId != null && s.registerId != rid) continue;
        if (open == null ||
            (s.openedAt != null &&
                (open.openedAt == null ||
                    s.openedAt!.isAfter(open.openedAt!)))) {
          open = s;
        }
      }
      return OpenShiftSnapshot(
        shift: open,
        fromCache: snap.metadata.isFromCache,
      );
    });
  }

  /// Все открытые смены клиники (два равенства — составной индекс не нужен).
  Stream<List<CashShift>> watchOpenShifts() {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) return Stream.value(const <CashShift>[]);
    return _shifts
        .where('clinic_id', isEqualTo: c)
        .where('status', isEqualTo: kShiftOpen)
        .snapshots()
        .map(_parseShifts);
  }

  Future<List<CashShift>> openShifts({bool fromServer = false}) async {
    final snap = await _shifts
        .where('clinic_id', isEqualTo: _clinic())
        .where('status', isEqualTo: kShiftOpen)
        .get(fromServer ? _server : null);
    return _parseShifts(snap);
  }

  static List<CashShift> _parseShifts(QuerySnapshot<Map<String, dynamic>> s) =>
      <CashShift>[
        for (final d in s.docs)
          CashShift.fromMap(<String, dynamic>{...d.data(), 'id': d.id}),
      ]..sort((a, b) => a.day.compareTo(b.day));

  /// История смен клиники, свежие сверху, страницами по [limit].
  ///
  /// Запрос по `clinic_id` + `day`, а не по `register_id`: у смен, открытых
  /// до появления касс, `register_id` нет, и выборка по кассе молча
  /// потеряла бы всю старую историю. Касса у клиники одна.
  ///
  /// [hasMore] — честный признак усечения: берётся на один документ больше.
  Future<ShiftHistoryPage> shiftHistory({
    int limit = 30,
    DocumentSnapshot<Map<String, dynamic>>? after,
    bool fromServer = false,
  }) async {
    var q = _shifts
        .where('clinic_id', isEqualTo: _clinic())
        .orderBy('day', descending: true);
    if (after != null) q = q.startAfterDocument(after);
    final snap = await q.limit(limit + 1).get(fromServer ? _server : null);
    final more = snap.docs.length > limit;
    final page = more ? snap.docs.sublist(0, limit) : snap.docs;
    final parsed = parseDocs<CashShift>(
      page.map((d) => (id: d.id, data: d.data())),
      CashShift.fromMap,
    );
    final shifts = parsed.items
      ..sort((a, b) {
        final byDay = b.day.compareTo(a.day);
        if (byDay != 0) return byDay;
        final ax = a.openedAt, bx = b.openedAt;
        if (ax == null || bx == null) return 0;
        return bx.compareTo(ax);
      });
    return ShiftHistoryPage(
      shifts: shifts,
      hasMore: more,
      cursor: page.isEmpty ? null : page.last,
      fromCache: snap.metadata.isFromCache,
      unreadable: parsed.unreadable,
    );
  }

  // ───────────────────────────── документы смены ─────────────────────────────

  /// Все документы смены [shift] для отчёта.
  ///
  /// Две части:
  ///  1. по ссылке на смену (`shift_id`, у старых возвратов —
  ///     `refund_shift_id`) — точная выборка, каким бы днём ни был документ:
  ///     смена теперь живёт и через полночь;
  ///  2. документы БЕЗ ссылки за дни смены — старые записи и операции по
  ///     исключению «без смены»: к смене их относит время операции
  ///     (`belongsToShift`), ровно как на экране кассы.
  ///
  /// Каждый запрос — отдельный оператор (сторож индексов склеивает цепочку
  /// до «;»), каждый с потолком на документ больше, чтобы упор был виден.
  /// Сбой раздела не роняет остальные, а попадает в [ShiftDocsLoad.completeness].
  Future<ShiftDocsLoad> loadShiftDocs(
    CashShift shift, {
    bool fromServer = false,
    int ceiling = kPeriodScanCeiling,
  }) async {
    final c = _clinic();
    final sid = shift.id;
    final opt = fromServer ? _server : null;
    final acc = _Accumulator(ceiling);
    // Счета — медданные (5ж): владельцу платформы без разрешения клиники не
    // запрашиваются вовсе (правила откажут, а отказ выглядел бы сбоем).
    final medClosed = ClinicScope.medicalClosed;
    final debts = _debtsOn() && !medClosed;

    final endDay = shift.closedAt != null
        ? localTodayIso(shift.closedAt)
        : localTodayIso();
    var fromDay = shift.day.isEmpty ? endDay : shift.day;
    var toDay = endDay;
    if (fromDay.compareTo(toDay) > 0) {
      final t = fromDay;
      fromDay = toDay;
      toDay = t;
    }

    // 1. По ссылке на смену.
    final linkedPayments = _db
        .collection('payments')
        .where('clinic_id', isEqualTo: c)
        .where('shift_id', isEqualTo: sid);
    final linkedLegacyRefunds = _db
        .collection('payments')
        .where('clinic_id', isEqualTo: c)
        .where('refund_shift_id', isEqualTo: sid);
    final linkedRefunds = _db
        .collection('payment_refunds')
        .where('clinic_id', isEqualTo: c)
        .where('shift_id', isEqualTo: sid);
    final linkedExpenses = _db
        .collection('cash_expenses')
        .where('clinic_id', isEqualTo: c)
        .where('shift_id', isEqualTo: sid);
    final linkedWithdrawals = _db
        .collection('cash_withdrawals')
        .where('clinic_id', isEqualTo: c)
        .where('shift_id', isEqualTo: sid);
    final linkedAdjustments = _db
        .collection('cash_adjustments')
        .where('clinic_id', isEqualTo: c)
        .where('shift_id', isEqualTo: sid);
    final postCloseAdjustments = _db
        .collection('cash_adjustments')
        .where('clinic_id', isEqualTo: c)
        .where('target_shift_id', isEqualTo: sid);
    // Счета — только при [debts]: и запрос не строится (5ж).
    final linkedInvoices = debts
        ? _db
              .collection('invoices')
              .where('clinic_id', isEqualTo: c)
              .where('shift_id', isEqualTo: sid)
        : null;

    // 2. Без ссылки — за дни смены.
    final dayPayments = _db
        .collection('payments')
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: fromDay)
        .where('day', isLessThanOrEqualTo: toDay)
        .orderBy('day', descending: true)
        .orderBy('created_at', descending: true);
    final dayLegacyRefunds = _db
        .collection('payments')
        .where('clinic_id', isEqualTo: c)
        .where('refund_day', isGreaterThanOrEqualTo: fromDay)
        .where('refund_day', isLessThanOrEqualTo: toDay)
        .orderBy('refund_day', descending: true);
    final dayRefunds = _db
        .collection('payment_refunds')
        .where('clinic_id', isEqualTo: c)
        .where('refund_day', isGreaterThanOrEqualTo: fromDay)
        .where('refund_day', isLessThanOrEqualTo: toDay)
        .orderBy('refund_day', descending: true);
    final dayExpenses = _db
        .collection('cash_expenses')
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: fromDay)
        .where('day', isLessThanOrEqualTo: toDay)
        .orderBy('day', descending: true);
    final dayWithdrawals = _db
        .collection('cash_withdrawals')
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: fromDay)
        .where('day', isLessThanOrEqualTo: toDay)
        .orderBy('day', descending: true);
    final dayAdjustments = _db
        .collection('cash_adjustments')
        .where('clinic_id', isEqualTo: c)
        .where('day', isGreaterThanOrEqualTo: fromDay)
        .where('day', isLessThanOrEqualTo: toDay)
        .orderBy('day', descending: true);
    final dayInvoices = debts
        ? _db
              .collection('invoices')
              .where('clinic_id', isEqualTo: c)
              .where('day', isGreaterThanOrEqualTo: fromDay)
              .where('day', isLessThanOrEqualTo: toDay)
        : null;

    final payments = <String, Payment>{};
    final legacyRefunds = <String, Payment>{};
    final refunds = <String, PaymentRefund>{};
    final expenses = <String, CashExpense>{};
    final withdrawals = <String, CashWithdrawal>{};
    final adjustments = <String, CashAdjustment>{};
    final postClose = <String, CashAdjustment>{};
    final invoices = <String, Invoice>{};

    // Разделы читаются одновременно: ни один не нужен другому.
    await Future.wait<void>(<Future<void>>[
      acc.load(kSecPayments, linkedPayments, opt, Payment.fromMap, (p) {
        payments[p.id] = p;
      }),
      acc.load(kSecRefunds, linkedLegacyRefunds, opt, Payment.fromMap, (p) {
        if (p.isLegacyRefund) legacyRefunds[p.id] = p;
      }),
      acc.load(kSecRefunds, linkedRefunds, opt, PaymentRefund.fromMap, (r) {
        refunds[r.id] = r;
      }),
      acc.load(kSecExpenses, linkedExpenses, opt, CashExpense.fromMap, (e) {
        expenses[e.id] = e;
      }),
      acc.load(
        kSecWithdrawals,
        linkedWithdrawals,
        opt,
        CashWithdrawal.fromMap,
        (w) => withdrawals[w.id] = w,
      ),
      acc.load(
        kSecAdjustments,
        linkedAdjustments,
        opt,
        CashAdjustment.fromMap,
        (a) => adjustments[a.id] = a,
      ),
      acc.load(
        kSecAdjustments,
        postCloseAdjustments,
        opt,
        CashAdjustment.fromMap,
        (a) => postClose[a.id] = a,
      ),
      if (linkedInvoices != null)
        acc.load(kSecInvoices, linkedInvoices, opt, Invoice.fromMap, (i) {
          invoices[i.id] = i;
        }),
      acc.load(kSecPayments, dayPayments, opt, Payment.fromMap, (p) {
        if (p.shiftId == null) payments.putIfAbsent(p.id, () => p);
      }),
      acc.load(kSecRefunds, dayLegacyRefunds, opt, Payment.fromMap, (p) {
        if (p.isLegacyRefund && p.refundShiftId == null) {
          legacyRefunds.putIfAbsent(p.id, () => p);
        }
      }),
      acc.load(kSecRefunds, dayRefunds, opt, PaymentRefund.fromMap, (r) {
        if (r.shiftId == null) refunds.putIfAbsent(r.id, () => r);
      }),
      acc.load(kSecExpenses, dayExpenses, opt, CashExpense.fromMap, (e) {
        if (e.shiftId == null) expenses.putIfAbsent(e.id, () => e);
      }),
      acc.load(kSecWithdrawals, dayWithdrawals, opt, CashWithdrawal.fromMap, (
        w,
      ) {
        if (w.shiftId == null) withdrawals.putIfAbsent(w.id, () => w);
      }),
      acc.load(kSecAdjustments, dayAdjustments, opt, CashAdjustment.fromMap, (
        a,
      ) {
        if (a.shiftId == null && a.targetShiftId == null) {
          adjustments.putIfAbsent(a.id, () => a);
        }
      }),
      if (dayInvoices != null)
        acc.load(kSecInvoices, dayInvoices, opt, Invoice.fromMap, (i) {
          if (i.shiftId == null) invoices.putIfAbsent(i.id, () => i);
        }),
    ]);

    return ShiftDocsLoad(
      docs: ShiftDocs(
        payments: payments.values.toList(),
        refundedPayments: legacyRefunds.values.toList(),
        refunds: refunds.values.toList(),
        expenses: expenses.values.toList(),
        withdrawals: withdrawals.values.toList(),
        adjustments: adjustments.values.toList(),
        invoices: invoices.values.toList(),
      ),
      postClose: postClose.values.toList(),
      completeness: acc.completeness,
      fromCache: acc.fromCache,
      invoicesMedClosed: medClosed && _debtsOn(),
    );
  }

  /// Живая подписка на документы смены ПО ССЫЛКЕ (`shift_id`,
  /// `refund_shift_id`, `target_shift_id`).
  ///
  /// Для экрана кассы: смена теперь живёт и через полночь, и подписка «за
  /// сегодня» теряла бы вчерашние операции ещё открытой смены. Записи без
  /// ссылки (старые и «без смены») экран берёт из дневных подписок — сводка
  /// относит их к смене по времени (`CashSummary.of`).
  ///
  /// Ошибка раздела не обрывает подписку: раздел помечается несработавшим
  /// в [ShiftDocsLoad.completeness], остальные продолжают обновляться.
  Stream<ShiftDocsLoad> watchLinkedShiftDocs(String shiftId) {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) {
      return Stream.value(const ShiftDocsLoad(docs: ShiftDocs()));
    }
    // См. loadShiftDocs: счета закрыты вместе с медданными (5ж).
    final medClosed = ClinicScope.medicalClosed;
    final debts = _debtsOn() && !medClosed;
    final payments = _db
        .collection('payments')
        .where('clinic_id', isEqualTo: c)
        .where('shift_id', isEqualTo: shiftId);
    final legacyRefunds = _db
        .collection('payments')
        .where('clinic_id', isEqualTo: c)
        .where('refund_shift_id', isEqualTo: shiftId);
    final refunds = _db
        .collection('payment_refunds')
        .where('clinic_id', isEqualTo: c)
        .where('shift_id', isEqualTo: shiftId);
    final expenses = _db
        .collection('cash_expenses')
        .where('clinic_id', isEqualTo: c)
        .where('shift_id', isEqualTo: shiftId);
    final withdrawals = _db
        .collection('cash_withdrawals')
        .where('clinic_id', isEqualTo: c)
        .where('shift_id', isEqualTo: shiftId);
    final adjustments = _db
        .collection('cash_adjustments')
        .where('clinic_id', isEqualTo: c)
        .where('shift_id', isEqualTo: shiftId);
    final invoices = debts
        ? _db
              .collection('invoices')
              .where('clinic_id', isEqualTo: c)
              .where('shift_id', isEqualTo: shiftId)
        : null;

    final sections = <Stream<_LiveSection>>[
      _live(kSecPayments, payments),
      _live(kSecRefunds, legacyRefunds),
      _live(kSecRefunds, refunds),
      _live(kSecExpenses, expenses),
      _live(kSecWithdrawals, withdrawals),
      _live(kSecAdjustments, adjustments),
      if (invoices != null) _live(kSecInvoices, invoices),
    ];
    return combineLatestList(sections).map((s) {
      final acc = _Accumulator(1 << 30);
      final pays = acc.parse<Payment>(s[0], Payment.fromMap);
      final legacy = acc
          .parse<Payment>(s[1], Payment.fromMap)
          .where((p) => p.isLegacyRefund)
          .toList();
      final refs = acc.parse<PaymentRefund>(s[2], PaymentRefund.fromMap);
      final exps = acc.parse<CashExpense>(s[3], CashExpense.fromMap);
      final wds = acc.parse<CashWithdrawal>(s[4], CashWithdrawal.fromMap);
      final adjs = acc.parse<CashAdjustment>(s[5], CashAdjustment.fromMap);
      final invs = debts
          ? acc.parse<Invoice>(s[6], Invoice.fromMap)
          : const <Invoice>[];
      return ShiftDocsLoad(
        docs: ShiftDocs(
          payments: pays,
          refundedPayments: legacy,
          refunds: refs,
          expenses: exps,
          withdrawals: wds,
          adjustments: adjs,
          invoices: invs,
        ),
        completeness: acc.completeness,
        fromCache: acc.fromCache,
        invoicesMedClosed: medClosed && _debtsOn(),
      );
    });
  }

  static Stream<_LiveSection> _live(
    String section,
    Query<Map<String, dynamic>> q,
  ) => q
      .snapshots(includeMetadataChanges: true)
      .map(
        (s) => _LiveSection(
          section,
          docs: s.docs,
          fromCache: s.metadata.isFromCache,
        ),
      )
      .transform(
        StreamTransformer<_LiveSection, _LiveSection>.fromHandlers(
          handleError: (e, st, sink) =>
              sink.add(_LiveSection(section, error: e)),
        ),
      );

  // ───────────────────────────────── запись ─────────────────────────────────

  /// Заводит основную кассу клиники, если её ещё нет.
  ///
  /// Открытую сегодня смену старой схемы касса «усыновляет» (правило это
  /// разрешает): кассира не заставляют закрывать смену посреди дня из-за
  /// выкатки. Смены прошлых дней не усыновляются — их закрывают, как и раньше.
  ///
  /// Транзакция — потому что кассу могут заводить два устройства сразу: без
  /// неё второе получило бы отказ правил на «правке» уже созданной кассы.
  ///
  /// Ответ — касса такой, какой её ПРОЧИТАЛА транзакция (завело другое
  /// место) или какой её ЗАПИСАЛА эта операция, — без повторного чтения.
  /// Раньше здесь после транзакции стояло `ref.get(_server)`, и 05.12.2026 у
  /// «Ибн Сина» первое «Открыть смену» кончилось «Кассу завести не удалось»
  /// при кассе, заведённой этой же транзакцией: на web (Firebase JS SDK)
  /// чтение «с сервера» при живой подписке на тот же документ (экран кассы,
  /// [watchRegister]) отдаёт вид подписки, а транзакция его не обновляет —
  /// вид узнаёт о записи только по watch-потоку, позже. «Документа нет» из
  /// такого чтения — не факт. Смена при этом не открылась, а журнал уже
  /// сказал «Заведена касса».
  ///
  /// Журнал «Заведена касса» — только если кассу записала ЭТА операция:
  /// раньше строка уходила и тогда, когда транзакция нашла кассу,
  /// заведённую другим местом, и «принята кассой» — даже когда правила
  /// отказали в усыновлении и касса завелась пустой.
  Future<CashRegister> ensureRegister() async {
    final clinic = _clinic();
    final ref = _registers.doc(cashRegisterId(clinic));
    try {
      final existing = await ref.get(_server);
      final data = existing.data();
      if (data != null) {
        return CashRegister.fromMap(<String, dynamic>{...data, 'id': ref.id});
      }
      final today = localTodayIso();
      CashShift? adopt;
      for (final s in await openShifts(fromServer: true)) {
        if (s.day != today) continue;
        if (s.registerId != null && s.registerId != ref.id) continue;
        if (adopt == null ||
            (s.openedAt != null &&
                (adopt.openedAt == null ||
                    s.openedAt!.isAfter(adopt.openedAt!)))) {
          adopt = s;
        }
      }
      // «Кассы нет» выше могло быть и тем же устаревшим видом подписки —
      // решает чтение В транзакции: оно идёт на сервер мимо подписок.
      Future<_Ensured> create(String? shiftId) =>
          _db.runTransaction<_Ensured>((tx) async {
            final snap = await tx.get(ref);
            final now = snap.data();
            if (snap.exists && now != null) {
              return (
                register: CashRegister.fromMap(<String, dynamic>{
                  ...now,
                  'id': ref.id,
                }),
                created: false,
              );
            }
            final st = FieldValue.serverTimestamp();
            final doc = buildRegisterCreateDoc(
              clinicId: clinic,
              openShiftId: shiftId,
              by: _uid,
              serverTime: st,
            );
            tx.set(ref, doc);
            return (
              register: registerAsWritten(ref.id, doc, serverTime: st),
              created: true,
            );
          });
      _Ensured made;
      try {
        made = await create(adopt?.id);
      } on FirebaseException catch (e) {
        if (e.code != 'permission-denied' || adopt == null) rethrow;
        // Смену, которую собирались усыновить, успели закрыть — касса
        // заводится пустой, а закрытая смена остаётся в истории.
        made = await create(null);
      }
      final reg = made.register;
      if (made.created) {
        unawaited(
          _audit(
            module: 'payments',
            entity: 'cash_register',
            entityId: ref.id,
            action: 'create',
            summary: reg.openShiftId == null
                ? 'Заведена касса «$kMainRegisterName»'
                : 'Заведена касса «$kMainRegisterName» · открытая смена '
                      'принята кассой',
          ),
        );
      }
      return reg;
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') {
        throw const PaymentException(
          'Касса ещё не заведена в системе, а связи с сервером нет. Первая '
          'операция с кассой требует связи — проверьте интернет и повторите.',
        );
      }
      rethrow;
    }
  }

  /// Касса для денежной записи: открытая смена или исключение «без смены».
  ///
  /// Обычное чтение (не только с сервера): без связи денежная запись встанет
  /// в очередь, а правила проверят смену, когда она дойдёт. Смену старой
  /// схемы без кассы сначала «усыновляет» касса — без этого правила не
  /// пропустили бы ни одного платежа после выкатки.
  ///
  /// [rights] (фаза 5е, ТЗ 5.9) — коды, ЛЮБОГО из которых правила требуют
  /// для этой операции. Если ни один из них не постоянный, а временный
  /// кончается меньше чем через 15 минут, операция не начинается
  /// ([ensureTempRightAllowsMoney]): запись, дошедшая до сервера после
  /// срока, будет отклонена. Исключение «без смены» — то же для
  /// `cash.override`, но только когда смены нет и исключение правда
  /// понадобится.
  Future<CashLock> lockForMoney({
    String? overrideReason,
    bool fromServer = false,
    List<String> rights = const <String>[],
  }) async {
    // Фаза 5г (ТЗ 5.7): за 5 минут до конца сеанса денежная операция не
    // начинается — запись, долетевшая после срока, правила отклонят. Здесь,
    // а не в каждом экране: через этот замок идёт КАЖДАЯ денежная запись
    // (платёж, возврат, счёт, изъятие, расход, корректировка, выплата). Без
    // срока сеанса у клиники проверка ничего не делает.
    ensureSessionAllowsMoney();
    ensureTempRightAllowsMoney(rights);
    final clinic = _clinic();
    var cash = await readOpenCash(
      _db,
      clinicId: clinic,
      fromServer: fromServer,
    );
    if (cash.needsAdoption) {
      // Смена — по кассе, какой её отдал ensureRegister (записал или
      // прочитал в транзакции), а не по новому чтению кассы «с сервера»:
      // при живой подписке экрана такое чтение сразу после транзакции
      // отвечало «кассы нет», и деньги при ОТКРЫТОЙ усыновлённой смене
      // получали «Смена не открыта» — а с причиной исключения уходили «без
      // смены». Сама смена читается с сервера по замку: закрыта — значит
      // смены нет, как и у правил.
      final reg = await ensureRegister();
      cash = await openCashOf(_db, reg, fromServer: true);
    }
    final lock = cashLockFor(
      clinicId: clinic,
      openShiftId: cash.registerExists ? cash.shiftId : null,
      overrideReason: overrideReason,
    );
    if (lock.isOverride) {
      ensureTempRightAllowsMoney(const <String>['cash.override']);
    }
    return lock;
  }

  /// Открывает смену ОДНИМ пакетом «смена + замок кассы».
  ///
  /// [reason] обязательна (от [kOpeningReasonMinLength] символов), если
  /// остаток на начало не совпадает с пересчётом прошлой смены
  /// (`last_counted`): раньше остаток правили без следа, и разница между
  /// «пересчитано вчера» и «на начало сегодня» исчезала.
  ///
  /// Состояние кассы читается С СЕРВЕРА: решение «касса свободна» по кэшу
  /// устройства без связи открывало вторую смену. Без связи — отказ.
  Future<CashShift> openShift({required num opening, String? reason}) async {
    final clinic = _clinic();
    final OpenCash cash;
    try {
      cash = await readOpenCash(_db, clinicId: clinic, fromServer: true);
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') {
        throw const PaymentException(
          'Нельзя открыть смену без связи с сервером: нужно убедиться, что '
          'касса свободна. Проверьте интернет и повторите.',
        );
      }
      rethrow;
    }
    if (cash.shift != null) {
      throw PaymentException(
        'На кассе уже открыта смена (с ${_dmy(cash.shift!.day)}). Работайте '
        'в ней или сначала закройте её.',
      );
    }
    // Незакрытые смены вне замка (старая схема, «сироты»). Новая смена
    // поверх них ломает сверку: их деньги так и не пересчитаны.
    final orphans = (await openShifts(
      fromServer: true,
    )).where((s) => s.id != cash.register?.openShiftId).toList();
    if (orphans.isNotEmpty) {
      final days = orphans.map((s) => _dmy(s.day)).join(', ');
      throw PaymentException(
        'Не закрыта смена за $days. Сначала закройте её — пересчитайте '
        'деньги в кассе, — а затем откройте новую.',
      );
    }
    final reg = cash.register ?? await ensureRegister();
    // Замок, указывающий на закрытую или несуществующую смену, правила
    // считают свободным; проверка домена должна считать так же.
    final free = CashRegister(
      id: reg.id,
      clinicId: reg.clinicId,
      name: reg.name,
      lastCounted: reg.lastCounted,
      lastClosedShiftId: reg.lastClosedShiftId,
    );
    final open = normalizedOpening(free, opening);
    final error = validateShiftOpening(
      register: free,
      opening: open,
      reason: reason,
    );
    if (error != null) throw PaymentException(error);

    final uid = _uid;
    final st = FieldValue.serverTimestamp();
    final sref = _shifts.doc();
    // День смены — бишкекский, а не местный день устройства: правило
    // shiftOpenDayOk принимает только бишкекские сегодня или вчера, и
    // компьютер с поясом восточнее UTC+6 поздно вечером (у него уже
    // «завтра») получал отказ. Дни платежей смены остаются местными
    // (localTodayIso) — допуск dayFromShift «день смены − сутки» их
    // покрывает в любом поясе (см. shiftOpenDayIso).
    final day = shiftOpenDayIso();
    final batch = _db.batch()
      ..set(
        sref,
        buildShiftOpenDoc(
          clinicId: clinic,
          registerId: reg.id,
          day: day,
          opening: open,
          reason: reason,
          by: uid,
          serverTime: st,
        ),
      )
      ..update(
        _registers.doc(reg.id),
        buildRegisterOpenUpdate(shiftId: sref.id, by: uid, serverTime: st),
      );
    try {
      await awaitWriteConfirmed(
        batch.commit(),
        'открытие смены',
        kServerAckTimeout,
        (e) => unawaited(
          reportError(e, module: 'payments', operation: 'shift_open_rejected'),
        ),
      );
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      // Самая частая причина — смену только что открыли на другом рабочем
      // месте: замок уже занят. Скажем это, а не «недостаточно прав».
      final again = await readOpenCash(_db, clinicId: clinic, fromServer: true);
      if (again.shift != null) {
        throw const PaymentException(
          'Смену только что открыли на другом рабочем месте — работайте в ней.',
        );
      }
      // Клиника закрыта на запись (оплата платформы, приостановка) —
      // причину назовёт friendlyError; дату здесь не подсовываем.
      if (_clinicWriteLocked()) rethrow;
      // Касса свободна, право у кассира есть (кнопку видит только он) —
      // частая причина в дате: правила сверяют день смены с часами
      // сервера. Раньше здесь был голый rethrow, и кассир с неверными
      // часами или поясом читал «Недостаточно прав».
      throw PaymentException(
        shiftOpenDeniedMessage(shiftDay: day, deviceDay: localTodayIso()),
      );
    }
    final r = reason?.trim() ?? '';
    unawaited(
      _audit(
        module: 'payments',
        entity: 'cash_shift',
        entityId: sref.id,
        action: 'shift_open',
        summary:
            'Открыта смена · остаток на начало ${moneyText(open)} сом'
            '${r.isEmpty ? '' : ' · $r'}',
        changes: <String, dynamic>{
          'opening_amount': open,
          'last_counted': reg.lastCounted,
          if (r.isNotEmpty) 'opening_reason': r,
        },
      ),
    );
    final created = await shift(sref.id);
    return created ??
        CashShift(
          id: sref.id,
          day: day,
          openingAmount: open,
          status: kShiftOpen,
          registerId: reg.id,
          openingReason: r.isEmpty ? null : r,
          openedBy: uid,
        );
  }

  /// Закрывает смену [shiftId]: снимок отчёта из ВСЕХ документов смены,
  /// прочитанных С СЕРВЕРА, и освобождение замка — одним пакетом.
  ///
  /// Закрытие НЕ зависит от ККМ: пропущенные номера чеков уходят в снимок
  /// (`report.fiscal`), объяснять их здесь не нужно. У клиники без модуля
  /// «ККМ» их не считают вовсе: снимок без `fiscal`, в журнале о ККМ ни
  /// слова.
  ///
  /// [differenceReason] обязательна (от [kDifferenceReasonMinLength]
  /// символов), если пересчёт не совпал с ожидаемым остатком.
  ///
  /// Смена «сирота» (открытая смена старой схемы вне замка кассы)
  /// закрывается тем же методом: правило закрывает её одной записью, касса
  /// при этом не меняется.
  ///
  /// Без связи — честный отказ: отчёт смены должен быть полным, а по кэшу
  /// устройства в нём могло не оказаться чужих операций.
  ///
  /// [expectedSeen] — ожидаемый остаток, который кассир видел в окне
  /// закрытия (из [prepareClose]). Если за время пересчёта в смене появились
  /// операции и остаток стал другим — отказ с новой суммой, а не снимок с
  /// «недостачей», которой не было.
  Future<ShiftCloseResult> closeShift({
    required String shiftId,
    required num counted,
    String? differenceReason,
    num? expectedSeen,
  }) async {
    final clinic = _clinic();
    try {
      final prepared = await _prepare(shiftId, clinic);
      final current = prepared.shift;
      final holds = prepared.holds;
      final rid = prepared.registerId;
      final load = prepared.load;
      final report = load.reportFor(current, counted: counted, kkm: _kkmOn());
      if (expectedSeen != null &&
          !sameMoney(expectedSeen, report.expectedCash)) {
        throw PaymentException(
          'Пока шёл пересчёт, в смене появились операции: ожидаемый остаток '
          'теперь ${moneyText(report.expectedCash)} сом (было '
          '${moneyText(expectedSeen)}). Проверьте пересчёт и закройте снова.',
        );
      }
      final uid = _uid;
      final st = FieldValue.serverTimestamp();
      final update = buildShiftCloseUpdate(
        report: report,
        differenceReason: differenceReason,
        by: uid,
        serverTime: st,
      );
      final batch = _db.batch()..update(_shifts.doc(shiftId), update);
      if (holds) {
        batch.update(
          _registers.doc(rid),
          buildRegisterReleaseUpdate(
            shiftId: shiftId,
            counted: counted,
            by: uid,
            serverTime: st,
          ),
        );
      }
      await awaitWriteConfirmed(
        batch.commit(),
        'закрытие смены',
        kServerAckTimeout,
        (e) => unawaited(
          reportError(e, module: 'payments', operation: 'shift_close_rejected'),
        ),
      );
      final saved = ShiftReport.fromMap(update['report']) ?? report;
      final diff = saved.difference ?? 0;
      final diffLabel = diff == 0
          ? 'касса сходится'
          : diff > 0
          ? 'излишек ${moneyText(diff)} сом'
          : 'недостача ${moneyText(diff.abs())} сом';
      final r = (update['difference_reason'] as String?) ?? '';
      final gaps = saved.fiscalGapCount;
      unawaited(
        _audit(
          module: 'payments',
          entity: 'cash_shift',
          entityId: shiftId,
          action: 'shift_close',
          summary:
              'Закрыта смена${holds ? '' : ' (вне замка кассы)'} · '
              'пересчитано ${moneyText(counted)} сом · ожидалось '
              '${moneyText(saved.expectedCash)} сом · $diffLabel'
              '${r.isEmpty ? '' : ' · $r'}'
              '${(gaps ?? 0) > 0 ? ' · без чека ККМ: $gaps' : ''}',
          changes: <String, dynamic>{
            'opening': saved.opening,
            'income': saved.income.total,
            'income_cash': saved.income.cash,
            'refunds': saved.refunds.total,
            'expenses': saved.expenses.total,
            'withdrawals': saved.withdrawals.total,
            'deposits': saved.deposits.total,
            'adjustments_in': saved.adjustmentsIn,
            'adjustments_out': saved.adjustmentsOut,
            'expected_cash': saved.expectedCash,
            'counted': counted,
            'difference': diff,
            if (r.isNotEmpty) 'difference_reason': r,
            // Без модуля «ККМ» — ни ключа, ни нуля (см. ShiftReport).
            'fiscal_gap_count': ?gaps,
          },
        ),
      );
      return ShiftCloseResult(
        shift: current,
        report: saved,
        releasedLock: holds,
      );
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') {
        throw const PaymentException(
          'Нельзя закрыть смену без связи с сервером: отчёт смены должен быть '
          'полным, а без связи часть операций может быть не видна. Проверьте '
          'интернет и повторите.',
        );
      }
      rethrow;
    }
  }

  /// Отчёт смены ПЕРЕД закрытием: все документы смены с сервера и
  /// ожидаемый остаток — его кассир видит в окне закрытия и под него
  /// пересчитывает ящик. Неполные данные или нет связи — отказ словами
  /// (как и у [closeShift]): показывать «ожидается» по неполным данным
  /// нельзя — под это число кассир пересчитает ящик.
  Future<({CashShift shift, ShiftDocsLoad load, ShiftReport report})>
  prepareClose(String shiftId) async {
    try {
      final p = await _prepare(shiftId, _clinic());
      return (
        shift: p.shift,
        load: p.load,
        report: p.load.reportFor(p.shift, kkm: _kkmOn()),
      );
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') {
        throw const PaymentException(
          'Нельзя подготовить закрытие смены без связи с сервером: отчёт '
          'смены должен быть полным. Проверьте интернет и повторите.',
        );
      }
      rethrow;
    }
  }

  Future<({CashShift shift, String registerId, bool holds, ShiftDocsLoad load})>
  _prepare(String shiftId, String clinic) async {
    final current = await shift(shiftId, fromServer: true);
    if (current == null) {
      throw const PaymentException('Смена не найдена.');
    }
    if (!current.isOpen) {
      throw const PaymentException(
        'Смена уже закрыта — закрытая смена неизменна. Исправления вносят '
        'корректировкой.',
      );
    }
    final rid = current.registerId ?? cashRegisterId(clinic);
    final regSnap = await _registers.doc(rid).get(_server);
    final holds = regSnap.data()?['open_shift_id'] == shiftId;
    final load = await loadShiftDocs(current, fromServer: true);
    if (!load.isComplete) {
      throw PaymentException(
        'Нельзя закрыть смену: отчёт смены должен быть полным, а данные '
        'прочитаны не целиком (${load.problems.join('; ')}). Повторите, '
        'когда связь восстановится; если не помогает — сообщите '
        'администратору.',
      );
    }
    return (shift: current, registerId: rid, holds: holds, load: load);
  }

  static String _dmy(String iso) {
    final p = iso.split('-');
    return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : iso;
  }

  /// Клиника закрыта на запись целиком (только просмотр или приостановлена):
  /// отказ правил тогда — из-за режима клиники, и его словами назовёт
  /// `friendlyError`. Владельца платформы режим не ограничивает.
  static bool _clinicWriteLocked() =>
      !ClinicScope.isPlatformAdmin &&
      (ClinicScope.accessLevel == ClinicAccessLevel.readOnly ||
          ClinicScope.accessLevel == ClinicAccessLevel.suspended);
}

/// Сбор разделов с признаками полноты.
class _Accumulator {
  _Accumulator(this.ceiling);

  final int ceiling;
  final Set<String> _failed = <String>{};
  final Set<String> _truncated = <String>{};
  final Map<String, int> _unreadable = <String, int>{};
  bool fromCache = false;

  LedgerCompleteness get completeness => LedgerCompleteness(
    failed: _failed,
    truncated: _truncated,
    unreadable: _unreadable,
  );

  Future<void> load<T>(
    String section,
    Query<Map<String, dynamic>> query,
    GetOptions? options,
    T Function(Map<String, dynamic>) parse,
    void Function(T item) add,
  ) async {
    try {
      final snap = await query.limit(ceiling + 1).get(options);
      if (snap.metadata.isFromCache) fromCache = true;
      final docs = snap.docs.length > ceiling
          ? snap.docs.sublist(0, ceiling)
          : snap.docs;
      if (snap.docs.length > ceiling) _truncated.add(section);
      final parsed = parseDocs<T>(
        docs.map((d) => (id: d.id, data: d.data())),
        parse,
      );
      if (parsed.unreadable > 0) {
        _unreadable[section] = (_unreadable[section] ?? 0) + parsed.unreadable;
      }
      parsed.items.forEach(add);
    } on FirebaseException catch (e) {
      // Нет связи при чтении «только с сервера» — это не сбой раздела, а
      // отказ всей операции: пусть вызывающий скажет это словами.
      if (e.code == 'unavailable') rethrow;
      _failed.add(section);
    }
  }

  List<T> parse<T>(_LiveSection s, T Function(Map<String, dynamic>) parseOne) {
    if (s.error != null) {
      _failed.add(s.section);
      return <T>[];
    }
    if (s.fromCache) fromCache = true;
    final parsed = parseDocs<T>(
      s.docs.map((d) => (id: d.id, data: d.data())),
      parseOne,
    );
    if (parsed.unreadable > 0) {
      _unreadable[s.section] =
          (_unreadable[s.section] ?? 0) + parsed.unreadable;
    }
    return parsed.items;
  }
}

class _LiveSection {
  const _LiveSection(
    this.section, {
    this.docs = const <QueryDocumentSnapshot<Map<String, dynamic>>>[],
    this.fromCache = false,
    this.error,
  });

  final String section;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;
  final bool fromCache;
  final Object? error;
}

/// Последние значения нескольких потоков одним списком — когда каждый
/// прислал хотя бы одно значение.
///
/// Свой маленький комбинатор вместо зависимости: нужен ровно этот случай, а
/// новая библиотека ради него — лишняя поверхность обновлений.
Stream<List<T>> combineLatestList<T>(List<Stream<T>> streams) {
  if (streams.isEmpty) return Stream.value(<T>[]);
  late final StreamController<List<T>> out;
  final subs = <StreamSubscription<T>>[];
  final values = List<T?>.filled(streams.length, null);
  final has = List<bool>.filled(streams.length, false);
  var done = 0;
  out = StreamController<List<T>>(
    onListen: () {
      for (var i = 0; i < streams.length; i++) {
        subs.add(
          streams[i].listen(
            (v) {
              values[i] = v;
              has[i] = true;
              if (has.every((x) => x)) out.add(List<T>.from(values));
            },
            onError: out.addError,
            onDone: () {
              done++;
              if (done == streams.length) out.close();
            },
          ),
        );
      }
    },
    onPause: () {
      for (final s in subs) {
        s.pause();
      }
    },
    onResume: () {
      for (final s in subs) {
        s.resume();
      }
    },
    onCancel: () async {
      for (final s in subs) {
        await s.cancel();
      }
    },
  );
  return out.stream;
}
