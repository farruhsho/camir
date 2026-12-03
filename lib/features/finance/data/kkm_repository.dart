import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/server_ack.dart';
import '../../audit/data/audit_repository.dart';
import '../../payments/domain/fiscal.dart' show kFiscalNumberMaxLength;
import '../../payments/domain/payment.dart';
import '../domain/cash_register.dart';
import '../domain/doc_parse.dart';
import '../domain/kkm_shift.dart';
import '../domain/payment_refund.dart';
import 'finance_load.dart' show RawDoc;

final kkmRepositoryProvider = Provider<KkmRepository>(
  (ref) => KkmRepository(FirebaseFirestore.instance),
);

/// Сколько фискальных смен показывать списком. Смена ККМ — обычно одна в
/// день: полгода истории на экране, остальное — признаком усечения.
const int kKkmListLimit = 200;

/// Ошибка операции с ККМ с готовым русским текстом.
class KkmException implements Exception {
  const KkmException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Список фискальных смен кассы.
class KkmShiftList {
  const KkmShiftList({
    required this.items,
    this.truncated = false,
    this.unreadable = 0,
    this.fromCache = false,
  });

  /// Свежие сверху.
  final List<KkmShift> items;

  /// Смен больше, чем показано ([kKkmListLimit]).
  final bool truncated;

  /// Документов, которые не удалось прочитать (в список не вошли).
  final int unreadable;

  /// Ответ из памяти устройства (нет связи).
  final bool fromCache;

  /// Открытые фискальные смены. Новую смену правила открывают только с
  /// замком `kkm_locks` (одна на кассу), но смена, открытая ДО замка, может
  /// оставаться открытой рядом с новой — экран обязан показать каждую, а не
  /// первую попавшуюся.
  List<KkmShift> get open => <KkmShift>[
    for (final s in items)
      if (s.isOpen) s,
  ];
}

/// Сверка фискальной смены с тем, что провела система, и её полнота.
class KkmCheck {
  const KkmCheck({
    required this.shift,
    required this.reconciliation,
    this.truncated = const <String>{},
    this.unreadable = 0,
    this.fromCache = false,
  });

  final KkmShift shift;
  final KkmReconciliation reconciliation;

  /// Выборки, упёршиеся в потолок: суммы «по системе» не меньше показанных.
  final Set<String> truncated;

  /// Нечитаемых документов в окне смены — в суммы не вошли.
  final int unreadable;

  final bool fromCache;

  /// Окно смены неизвестно (момент открытия не подтверждён сервером) —
  /// сверять не с чем, и нули «по системе» были бы неправдой.
  bool get windowUnknown => shift.openedAt == null;

  bool get isComplete =>
      truncated.isEmpty && unreadable == 0 && !fromCache && !windowUnknown;

  /// Неполнота словами — для экрана.
  List<String> get notes => <String>[
    if (windowUnknown)
      'Время открытия смены ККМ ещё не подтверждено сервером — сверка '
          'невозможна, пока не появится связь.',
    if (truncated.isNotEmpty)
      'Прочитаны не все операции окна смены (${truncated.join(', ')}) — '
          'суммы «по системе» не меньше показанных.',
    if (unreadable > 0)
      'Не удалось прочитать документов: $unreadable — они не вошли в сверку.',
    if (fromCache)
      'Нет связи с сервером: операции взяты из памяти устройства и могут '
          'быть устаревшими.',
    if (reconciliation.undatedCount > 0)
      'Операций, ещё не подтверждённых сервером: '
          '${reconciliation.undatedCount} — итог может сдвинуться.',
  ];
}

/// Проверка ввода Z-отчёта перед закрытием: `null` — можно закрывать.
///
/// Правила требуют номер Z-отчёта и ВСЕ три итога (`cash`, `card`,
/// `refunds`), каждый ≥ 0. Пустое поле — не ноль: «не ввёл» и «по карте
/// ноль» — разные факты, и сверка по пустому полю невозможна.
String? validateKkmClose({
  required String? zNumber,
  required num? cash,
  required num? card,
  required num? refunds,
}) {
  final z = zNumber?.trim() ?? '';
  if (z.isEmpty) return 'Введите номер Z-отчёта.';
  if (z.length > kFiscalNumberMaxLength) {
    return 'Номер Z-отчёта длиннее $kFiscalNumberMaxLength символов — '
        'проверьте, не попал ли в поле лишний текст.';
  }
  if (cash == null || card == null || refunds == null) {
    return 'Введите все три итога Z-отчёта: наличные, карта и возвраты. Если '
        'операций не было, введите 0.';
  }
  if (cash < 0 || card < 0 || refunds < 0) {
    return 'Итоги Z-отчёта не могут быть отрицательными.';
  }
  return null;
}

/// Окно дней, в котором лежат операции фискальной смены: день операции пишет
/// устройство, а правила принимают его в окне [−3; +1] от серверного
/// времени — поэтому окно шире самой смены. Лишнее отсеет
/// `KkmShift.covers` по серверному времени операции.
DateRange kkmDayWindow(KkmShift shift, DateTime now) {
  final open = shift.openedAt ?? now;
  final close = shift.closedAt ?? now;
  return DateRange(
    DateTime(open.year, open.month, open.day - 3),
    DateTime(close.year, close.month, close.day + 1),
  );
}

/// Нет связи с сервером — открыть или закрыть фискальную смену нельзя:
/// замок проверяется на сервере, а из памяти устройства не видно, что смену
/// уже открыли или закрыли на другом рабочем месте.
const String kKkmOfflineMessage =
    'Нет связи с сервером. Фискальную смену открывают и закрывают при '
    'связи: замок «одна открытая смена на кассу» проверяется на сервере. '
    'Z-отчёт с ленты сохраните и введите, когда связь появится.';

/// Документ открываемой фискальной смены — только пакетом с замком.
Map<String, dynamic> buildKkmShiftOpenDoc({
  required String clinicId,
  required String registerId,
  required String? by,
  String? note,
  required Object serverTime,
}) {
  final n = note?.trim() ?? '';
  return <String, dynamic>{
    'clinic_id': clinicId,
    'register_id': registerId,
    'status': kKkmOpen,
    'opened_at': serverTime,
    'opened_by': by,
    if (n.isNotEmpty) 'note': n,
  };
}

/// Замок фискальной смены кассы (`kkm_locks/{касса}`): [shiftId] — смена,
/// которую он держит (`null` — замок свободен). Ровно эти ключи пропускает
/// правило `kkm_locks` (kkmLockKeys); пишется целиком (`set`), поэтому
/// годится и для первого создания замка, и для его правки.
Map<String, dynamic> buildKkmLockDoc({
  required String clinicId,
  required String? shiftId,
  required String? by,
  required Object serverTime,
}) => <String, dynamic>{
  'clinic_id': clinicId,
  'open_kkm_shift_id': shiftId,
  'updated_at': serverTime,
  'updated_by': by,
};

/// Держит ли замок (данные `kkm_locks/{касса}`, `null` — замка нет) смену
/// [shiftId]. Только тогда закрытие обязано освободить замок тем же пакетом:
/// смену, открытую до замка, правила закрывают без него.
bool kkmLockHolds(Map<String, dynamic>? lock, String shiftId) =>
    lock != null && lock['open_kkm_shift_id'] == shiftId;

/// Правка закрытия фискальной смены (Z-отчёт).
Map<String, dynamic> buildKkmCloseUpdate({
  required String zNumber,
  required KkmZTotals totals,
  required String? by,
  String? note,
  required Object serverTime,
}) {
  final n = note?.trim() ?? '';
  return <String, dynamic>{
    'status': kKkmClosed,
    'closed_at': serverTime,
    'closed_by': by,
    'z_number': zNumber.trim(),
    'z_totals': <String, dynamic>{
      'cash': totals.cash,
      'card': totals.card,
      'refunds': totals.refunds,
    },
    if (n.isNotEmpty) 'note': n,
  };
}

/// Фискальные смены ККМ (коллекция `kkm_shifts`, PLAN.md §2.4).
///
/// Независимы от внутренней смены кассы: внутреннюю закрывают по деньгам в
/// ящике, фискальную — по Z-отчёту, каждую в своё время. Интеграции с
/// аппаратом нет: Z-отчёт вводится вручную, а сверка «по системе — по
/// Z-отчёту» считается тут же ([KkmReconciliation]).
class KkmRepository {
  KkmRepository(this._db, {this.ceiling = kPeriodScanCeiling});

  final FirebaseFirestore _db;
  final int ceiling;

  CollectionReference<Map<String, dynamic>> get _kkm =>
      _db.collection('kkm_shifts');
  CollectionReference<Map<String, dynamic>> get _payments =>
      _db.collection('payments');
  CollectionReference<Map<String, dynamic>> get _refundDocs =>
      _db.collection('payment_refunds');
  CollectionReference<Map<String, dynamic>> get _locks =>
      _db.collection('kkm_locks');

  String get _clinic {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) {
      throw const KkmException(
        'Клиника сессии не определена — войдите заново.',
      );
    }
    return c;
  }

  /// Фискальные смены основной кассы клиники, свежие сверху.
  Future<KkmShiftList> list({int limit = kKkmListLimit}) async {
    final c = _clinic;
    final snap = await _kkm
        .where('clinic_id', isEqualTo: c)
        .where('register_id', isEqualTo: cashRegisterId(c))
        .orderBy('opened_at', descending: true)
        .limit(limit + 1)
        .get();
    final docs = snap.docs;
    final cut = docs.length > limit;
    final parsed = parseDocs<KkmShift>(<RawDoc>[
      for (final d in cut ? docs.take(limit) : docs) (id: d.id, data: d.data()),
    ], KkmShift.fromMap);
    return KkmShiftList(
      items: parsed.items,
      truncated: cut,
      unreadable: parsed.unreadable,
      fromCache: snap.metadata.isFromCache,
    );
  }

  /// Одна смена по id (если её нет в списке — старше лимита).
  Future<KkmShift?> byId(String id) async {
    final doc = await _kkm.doc(id).get();
    final data = doc.data();
    if (!doc.exists || data == null) return null;
    return KkmShift.fromMap(<String, dynamic>{...data, 'id': doc.id});
  }

  /// Открытые фискальные смены кассы [rid] — С СЕРВЕРА: из кэша устройство
  /// без связи не увидело бы смену, открытую коллегой.
  Future<QuerySnapshot<Map<String, dynamic>>> _openOnServer(
    String c,
    String rid,
  ) => _kkm
      .where('clinic_id', isEqualTo: c)
      .where('register_id', isEqualTo: rid)
      .where('status', isEqualTo: kKkmOpen)
      .limit(5)
      .get(const GetOptions(source: Source.server));

  /// Открывает фискальную смену основной кассы. Право `kkm.manage`.
  ///
  /// ОДНА ОТКРЫТАЯ СМЕНА НА КАССУ держится сервером: смена пишется ОДНИМ
  /// пакетом с замком `kkm_locks/{касса}`, и правила пропускают пакет, только
  /// если замок свободен. Раньше единственность проверял только клиент
  /// схемой «прочитал, потом записал»: два устройства, нажавшие «Открыть
  /// смену ККМ» одновременно, открывали две, и одна продажа попадала в окна
  /// обеих — ни одна сверка не сходилась.
  ///
  /// Проверка «уже открыта?» с сервера остаётся — ради понятного текста и
  /// ради смены, открытой ДО замка: её замок не держит.
  Future<KkmShift> open({String? note}) async {
    final c = _clinic;
    final rid = cashRegisterId(c);
    final QuerySnapshot<Map<String, dynamic>> existing;
    try {
      existing = await _openOnServer(c, rid);
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') throw const KkmException(kKkmOfflineMessage);
      rethrow;
    }
    if (existing.docs.isNotEmpty) {
      throw const KkmException(
        'Фискальная смена уже открыта. Закройте её Z-отчётом, прежде чем '
        'открывать новую.',
      );
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = _kkm.doc();
    final st = FieldValue.serverTimestamp();
    final batch = _db.batch()
      ..set(
        ref,
        buildKkmShiftOpenDoc(
          clinicId: c,
          registerId: rid,
          by: uid,
          note: note,
          serverTime: st,
        ),
      )
      ..set(
        _locks.doc(rid),
        buildKkmLockDoc(clinicId: c, shiftId: ref.id, by: uid, serverTime: st),
      );
    try {
      await awaitWriteConfirmed(
        batch.commit(),
        'открытие смены ККМ',
        kServerAckTimeout,
        (e) => unawaited(reportKkmError(e, 'open_rejected')),
      );
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      // Самая частая причина — смену только что открыли на другом рабочем
      // месте: замок уже занят. Скажем это, а не «недостаточно прав».
      final again = await _openOnServer(c, rid);
      if (again.docs.isNotEmpty) {
        throw const KkmException(
          'Фискальную смену только что открыли на другом рабочем месте — '
          'работайте в ней.',
        );
      }
      rethrow;
    }
    await logAudit(
      module: 'payments',
      entity: 'kkm_shift',
      entityId: ref.id,
      action: 'create',
      summary: 'Открыта фискальная смена ККМ',
    );
    final doc = await ref.get();
    return KkmShift.fromMap(<String, dynamic>{...?doc.data(), 'id': doc.id});
  }

  /// Закрывает фискальную смену с Z-отчётом. Дальше смена неизменна
  /// (правила разрешают переход open→closed ровно один раз).
  ///
  /// Смену, которую держит замок, закрывают ТЕМ ЖЕ пакетом, что освобождает
  /// замок (правила иначе откажут: касса «держала» бы закрытую смену, и
  /// открыть следующую было бы нельзя). Замок читается с сервера: по
  /// устаревшему кэшу пакет собрался бы не тот. Смена, открытая до замка,
  /// закрывается одной правкой — как раньше.
  Future<void> close(
    KkmShift shift, {
    required String zNumber,
    required KkmZTotals totals,
    String? note,
  }) async {
    final error = validateKkmClose(
      zNumber: zNumber,
      cash: totals.cash,
      card: totals.card,
      refunds: totals.refunds,
    );
    if (error != null) throw KkmException(error);
    if (!shift.isOpen) {
      throw const KkmException('Эта фискальная смена уже закрыта.');
    }
    final c = _clinic;
    final z = zNumber.trim();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final lockRef = _locks.doc(shift.registerId ?? cashRegisterId(c));
    final DocumentSnapshot<Map<String, dynamic>> lock;
    try {
      lock = await lockRef.get(const GetOptions(source: Source.server));
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') throw const KkmException(kKkmOfflineMessage);
      rethrow;
    }
    final st = FieldValue.serverTimestamp();
    final batch = _db.batch()
      ..update(
        _kkm.doc(shift.id),
        buildKkmCloseUpdate(
          zNumber: z,
          totals: totals,
          by: uid,
          note: note,
          serverTime: st,
        ),
      );
    if (kkmLockHolds(lock.data(), shift.id)) {
      batch.set(
        lockRef,
        buildKkmLockDoc(clinicId: c, shiftId: null, by: uid, serverTime: st),
      );
    }
    try {
      await awaitWriteConfirmed(
        batch.commit(),
        'закрытие смены ККМ',
        kServerAckTimeout,
        (e) => unawaited(reportKkmError(e, 'close_rejected')),
      );
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      final now = await byId(shift.id);
      if (now != null && now.isClosed) {
        throw const KkmException(
          'Эту фискальную смену уже закрыли на другом рабочем месте. '
          'Проверьте её Z-отчёт в истории.',
        );
      }
      rethrow;
    }
    await logAudit(
      module: 'payments',
      entity: 'kkm_shift',
      entityId: shift.id,
      action: 'status_change',
      summary:
          'Закрыта фискальная смена ККМ · Z-отчёт № $z · наличные '
          '${formatMoney(totals.cash.toString())} · карта '
          '${formatMoney(totals.card.toString())} · возвраты '
          '${formatMoney(totals.refunds.toString())}',
      changes: <String, dynamic>{'z_number': z, 'z_totals': totals.toMap()},
    );
  }

  /// Сверка смены [shift]: операции системы за окно смены против Z-отчёта.
  ///
  /// Выборка — по дню операции с запасом ([kkmDayWindow]); в окно смены
  /// операции отбирает `KkmShift.covers` по серверному времени. Сбой любой
  /// выборки — исключение: сверка по части операций выглядела бы
  /// правдоподобной и была бы неверной.
  Future<KkmCheck> check(KkmShift shift, {DateTime? now}) async {
    final c = _clinic;
    final w = kkmDayWindow(shift, now ?? DateTime.now());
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
    // Future.wait, а не три await подряд: при сбое первого запроса ошибки
    // остальных иначе остались бы необработанными.
    final snaps = await Future.wait(
      <Future<QuerySnapshot<Map<String, dynamic>>>>[
        paymentsQ,
        refundedQ,
        refundDocsQ,
      ],
    );
    final payments = snaps[0];
    final refunded = snaps[1];
    final refundDocs = snaps[2];

    final truncated = <String>{
      if (payments.docs.length > ceiling) 'платежи',
      if (refunded.docs.length > ceiling) 'возвраты старой схемы',
      if (refundDocs.docs.length > ceiling) 'возвраты',
    };
    List<RawDoc> raw(QuerySnapshot<Map<String, dynamic>> s) => <RawDoc>[
      for (final d in s.docs.length > ceiling ? s.docs.take(ceiling) : s.docs)
        (id: d.id, data: d.data()),
    ];
    final p = parseDocs<Payment>(raw(payments), Payment.fromMap);
    final rp = parseDocs<Payment>(raw(refunded), Payment.fromMap);
    final refundRaw = raw(refundDocs);
    final rd = parseDocs<PaymentRefund>(refundRaw, PaymentRefund.fromMap);
    return KkmCheck(
      shift: shift,
      reconciliation: KkmReconciliation.compute(
        shift: shift,
        payments: p.items,
        refundedPayments: rp.items,
        refunds: rd.items,
        // Номер чека возврата модель PaymentRefund не читает — берём его из
        // самого документа: по нему экран отдаёт возвраты без номера.
        fiscalizedRefundIds: <String>{
          for (final d in refundRaw)
            if (kkmFiscalNumberOf(d.data) != null) d.id,
        },
      ),
      truncated: truncated,
      unreadable: p.unreadable + rp.unreadable + rd.unreadable,
      fromCache:
          payments.metadata.isFromCache ||
          refunded.metadata.isFromCache ||
          refundDocs.metadata.isFromCache,
    );
  }

  /// Привязывает номер чека ККМ к платежу — один раз и без перезаписи.
  ///
  /// Правила разрешают это по `payments.create` ИЛИ `kkm.manage`: бухгалтер
  /// закрывает «чеки без номера», не имея права принимать деньги.
  Future<void> attachFiscalNumber(String paymentId, String number) async {
    final n = _checkNumber(number);
    final ref = _payments.doc(paymentId);
    final snap = await ref.get(const GetOptions(source: Source.server));
    if (!snap.exists) throw const KkmException('Платёж не найден.');
    final existing = snap.data()?['fiscal_number']?.toString().trim() ?? '';
    if (existing.isNotEmpty) {
      throw KkmException(
        'У платежа уже есть чек № $existing. Переписать номер нельзя — если '
        'он ошибочный, оформите возврат и проведите платёж заново.',
      );
    }
    await updateConfirmed(ref, <String, dynamic>{
      'fiscal_number': n,
      'fiscal_attached_by': FirebaseAuth.instance.currentUser?.uid,
      'fiscal_attached_at': FieldValue.serverTimestamp(),
    }, what: 'номер чека');
    await logAudit(
      module: 'payments',
      entity: 'payment',
      entityId: paymentId,
      action: 'fiscalize',
      summary: 'Привязан чек ККМ № $n',
      changes: <String, dynamic>{'fiscal_number': n},
    );
  }

  /// Привязывает номер чека возврата к документу `payment_refunds` — один
  /// раз (правило: только при пустом `fiscal_number`).
  Future<void> attachRefundFiscalNumber(String refundId, String number) async {
    final n = _checkNumber(number);
    final ref = _refundDocs.doc(refundId);
    final snap = await ref.get(const GetOptions(source: Source.server));
    if (!snap.exists) throw const KkmException('Возврат не найден.');
    final existing = snap.data()?['fiscal_number']?.toString().trim() ?? '';
    if (existing.isNotEmpty) {
      throw KkmException('У возврата уже есть чек № $existing.');
    }
    await updateConfirmed(ref, <String, dynamic>{
      'fiscal_number': n,
      'fiscal_attached_by': FirebaseAuth.instance.currentUser?.uid,
      'fiscal_attached_at': FieldValue.serverTimestamp(),
    }, what: 'номер чека возврата');
    await logAudit(
      module: 'payments',
      entity: 'payment_refund',
      entityId: refundId,
      action: 'fiscalize',
      summary: 'Привязан чек возврата № $n',
      changes: <String, dynamic>{'fiscal_number': n},
    );
  }

  static String _checkNumber(String number) {
    final n = number.trim();
    if (n.isEmpty) throw const KkmException('Введите номер чека ККМ.');
    if (n.length > kFiscalNumberMaxLength) {
      throw const KkmException(
        'Номер чека длиннее $kFiscalNumberMaxLength символов — проверьте, не '
        'попал ли в поле лишний текст.',
      );
    }
    return n;
  }
}

/// Сбой, пережитый экраном ККМ, — в журнал ошибок без сумм и ФИО.
Future<void> reportKkmError(Object e, String operation, [StackTrace? st]) =>
    reportError(e, module: 'finance', operation: 'kkm_$operation', stack: st);
