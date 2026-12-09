import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/server_ack.dart';
import '../../audit/data/audit_repository.dart';
import '../../auth/application/auth_controller.dart';
import '../../finance/domain/cash_register.dart';
import '../../orders/domain/visit_lab_orders.dart';
import '../../finance/domain/payment_refund.dart' show kOverrideReasonMinLength;
import '../../payments/application/cash_providers.dart'
    show cashAvailabilityProvider;
import '../../payments/data/cash_docs.dart' show PaymentException;
import '../../payments/data/cash_register_repository.dart';
import '../../payments/data/open_shift.dart';
import '../../payments/domain/payment.dart';
import '../domain/visit.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/auth/platform_med_access.dart';

/// Почему операция с приёмом не прошла — для экрана: решение принимается по
/// ТИПУ, а не по началу текста.
///
/// РАНЬШЕ регистратура сравнивала текст отказа с «Касса закрыта» по
/// префиксу, чтобы подменить его своим: любая переформулировка в слое
/// данных молча ломала подмену, и регистратор читал совет, который ему не
/// подходил («запишите приём без услуги» — а в клинике с кассой услуга в
/// форме обязательна).
enum VisitFailure {
  /// Сервер не принял платную запись: смена кассы не открыта.
  cashClosed,

  /// Сервер не принял платную запись: касса ещё не заведена в системе
  /// (выкатка без миграции — кассу заводит первая операция в кассе).
  cashNotSetUp,

  /// Сервер не принял платную запись, а кассу этот сотрудник не видит
  /// (нет права кассы, нет связи): закрыта она или не заведена — неизвестно,
  /// и текст называет обе причины.
  cashUnknown,

  /// Прочее — текст говорит сам за себя.
  other,
}

/// Ошибка операции с приёмом с готовым русским текстом: `toString()` —
/// сообщение как есть, без «Bad state:», которое `StateError` добавил бы в
/// снэк регистратуры. [failure] — причина для экрана (см. [VisitFailure]).
class VisitException implements Exception {
  const VisitException(this.message, {this.failure = VisitFailure.other});

  final String message;
  final VisitFailure failure;

  @override
  String toString() => message;
}

/// Платная запись не принята: смена кассы не открыта.
const String kVisitCashClosedMessage =
    'Касса закрыта: платную запись можно сделать только при открытой смене '
    'кассы. Попросите кассира открыть смену в Кассе. Приёмы врача, анализы и '
    'карты от кассы не зависят.';

/// Платная запись не принята: касса ещё не заведена в системе.
const String kVisitCashNotSetUpMessage =
    'Касса ещё не заведена в системе (после обновления): её заводит первая '
    'операция в Кассе — открытие смены, оплата или расход. Попросите кассира '
    'провести её и повторите запись. Приёмы врача, анализы и карты от кассы '
    'не зависят.';

/// Платная запись не принята, а состояние кассы сотруднику не видно.
const String kVisitCashUnknownMessage =
    'Сервер не принял платную запись: смена кассы не открыта или касса ещё не '
    'заведена в системе после обновления. Попросите кассира открыть смену в '
    'Кассе. Приёмы врача, анализы и карты от кассы не зависят.';

/// Отказ сервера в записи посещения с назначениями в лабораторию, когда
/// кассы в записи нет (бесплатное посещение или клиника без «Кассы»):
/// отклонить могли только назначения (фаза 3 «Ибн Сина»).
const String kVisitLabOrdersRefusedMessage =
    'Сервер не принял назначения в лабораторию — посещение не записано. '
    'Проверьте, что у клиники включён модуль «Назначения» и у вас есть право '
    '«Назначения: оформление»; иначе сообщите администратору.';

/// Хвост к тексту отказа кассы, когда в пакете были и назначения.
const String kVisitLabOrdersRefusalTail =
    'Если смена кассы открыта, сервер мог не принять назначения в '
    'лабораторию (модуль «Назначения», право «Назначения: оформление»).';

/// Отказ правил в платной записи — словами и с причиной.
///
/// [cash] — касса, какой её видел этот сотрудник перед записью; `null` — не
/// видел (нет права кассы или связи), и тогда причина неизвестна. Касса
/// «открыта», а сервер отказал — смену, скорее всего, только что закрыли.
VisitException visitCashRefusal(OpenCash? cash) {
  if (cash == null) {
    return const VisitException(
      kVisitCashUnknownMessage,
      failure: VisitFailure.cashUnknown,
    );
  }
  if (!cash.registerExists) {
    return const VisitException(
      kVisitCashNotSetUpMessage,
      failure: VisitFailure.cashNotSetUp,
    );
  }
  return const VisitException(
    kVisitCashClosedMessage,
    failure: VisitFailure.cashClosed,
  );
}

/// Заводить ли кассу перед платной записью.
///
/// ЗАЧЕМ. Сразу после выкатки, пока миграция не завела кассу, смена старой
/// схемы открыта, экран кассы честно показывает её открытой, а правило
/// записи читает документ кассы — его нет, и Ресепшен получал «Касса
/// закрыта… попросите кассира открыть смену» при ОТКРЫТОЙ смене. Деньги
/// (оплата, расход, изъятие) в этом окне заводили кассу сами
/// (`lockForMoney`), а запись приёма — нет. Теперь — тоже, если сотрудник
/// может завести кассу: это право `payments.create` (правило кассы).
///
/// [registerMissing] — по живому состоянию кассы экрана
/// (`CashAvailability.registerMissing`), а не отдельным чтением: в обычной
/// работе касса есть, и лишний запрос к серверу перед каждой платной записью
/// задерживал бы стойку.
bool visitShouldSetUpRegister({
  required bool registerMissing,
  required bool canCreatePayments,
}) => registerMissing && canCreatePayments;

/// Может ли приём «ждёт оплаты» уже иметь проведённый платёж — то есть
/// нужна ли перед его оплатой проверка [VisitRepository.findPaidPayments].
///
/// Только у приёмов СТАРОГО потока. С тех пор как платёж и отметка уходят
/// одним пакетом, а правило платежа требует, чтобы приём в итоге пакета был
/// оплачен им же (`payLinksOk`), «деньги взяты, приём ждёт» не возникает, а
/// из «оплачен» обратно в «ждёт оплаты» маршрута нет. Старый приём узнаётся
/// по отсутствию `register_id`: новый клиент пишет его каждому платному
/// приёму клиники с кассой (`visitCashFields`), а без «Кассы» оплаты в
/// регистратуре нет. Новые приёмы проверку не ждут — запрос к серверу перед
/// каждым окном оплаты задерживал бы стойку.
bool visitMayHavePaidPayment(Visit v) =>
    v.isAwaitingPayment && v.registerId == null;

/// Сколько ждать ответа сервера на проверку «нет ли уже оплаты» перед
/// окном оплаты приёма.
const Duration kVisitPaidCheckTimeout = Duration(seconds: 5);

/// Проведённые платежи приёма, найденные перед оплатой (см.
/// [VisitRepository.findPaidPayments]).
class VisitPaidPayments {
  const VisitPaidPayments(this.payments) : known = true;

  /// Проверить не удалось (нет связи, нет права, нечитаемый документ):
  /// «проведённых платежей нет» сказать НЕЛЬЗЯ.
  const VisitPaidPayments.unknown()
    : payments = const <Payment>[],
      known = false;

  /// Проведённые платежи этого приёма — старые сверху.
  final List<Payment> payments;

  /// Проверка состоялась.
  final bool known;

  bool get found => payments.isNotEmpty;

  /// Какой платёж привязывать: самый ранний — им и оплатили приём; поздние
  /// (если есть) — вероятно, повторно взятые деньги, их разбирают возвратом.
  Payment? get toLink => payments.isEmpty ? null : payments.first;

  /// Проведённых платежей больше одного — деньги, похоже, взяли дважды.
  bool get duplicated => payments.length > 1;
}

/// Платежи, которыми можно отметить приём [visitId]: своей клиники,
/// проведённые и со ссылкой на этот приём — ровно то, что примут правила
/// (`paysVisit`). Старые сверху (время неизвестно — в конце).
List<Payment> visitPaidPaymentsOf(
  Iterable<Payment> payments, {
  required String visitId,
  required String clinicId,
}) {
  final out = <Payment>[
    for (final p in payments)
      if (p.visitId == visitId &&
          p.status == kPayPaid &&
          p.clinicId == clinicId)
        p,
  ];
  out.sort((a, b) {
    final x = a.createdAt, y = b.createdAt;
    if (x == null && y == null) return a.id.compareTo(b.id);
    if (x == null) return 1;
    if (y == null) return -1;
    return x.compareTo(y);
  });
  return out;
}

/// Можно ли отметить приём [visit] уже проведённым платежом [payment]:
/// `null` — можно, иначе текст отказа (то же, что проверят правила).
String? visitLinkBlock(Visit visit, Payment payment) {
  if (!visit.isAwaitingPayment) {
    return 'Приём уже не ждёт оплаты — привязывать платёж не нужно.';
  }
  if (payment.visitId != visit.id) {
    return 'Этот платёж проведён за другой приём — привязать его нельзя.';
  }
  if (payment.status != kPayPaid) {
    return 'Платёж возвращён — им приём не оплатить. Проведите оплату заново.';
  }
  return null;
}

/// Правка приёма «оплачен уже проведённым платежом»: те же ключи, что у
/// пакета оплаты (`buildVisitPaidUpdate`), но момент оплаты — время самого
/// платежа (деньги взяли тогда); неизвестно — время отметки.
Map<String, dynamic> buildVisitLinkUpdate({
  required Payment payment,
  required String? by,
  required Object serverTime,
}) {
  final at = payment.createdAt;
  return <String, dynamic>{
    'status': kVisitPaid,
    'payment_id': payment.id,
    'paid_at': at == null ? serverTime : Timestamp.fromDate(at),
    'updated_by': by,
    'updated_at': serverTime,
  };
}

final visitRepositoryProvider = Provider<VisitRepository>(
  (ref) => VisitRepository(
    FirebaseFirestore.instance,
    // Модуль «Касса» САМОЙ клиники: от него зависит, нужна ли платному
    // приёму открытая касса (правило `visitCashOk`).
    cashModuleOn: () => ref.read(moduleOnProvider(kModPayments)),
    registers: ref.watch(cashRegisterRepositoryProvider),
    // Живое состояние кассы — в момент записи (см. visitShouldSetUpRegister).
    registerMissing: () => ref.read(cashAvailabilityProvider).registerMissing,
    // Права — в момент записи, а не при создании провайдера: сессия могла
    // смениться.
    can: (p) => ref.read(authControllerProvider).user?.can(p) ?? false,
  ),
);

/// Касса для записи платного приёма.
///
/// Правило `visits` create: приём с `service_price > 0` у клиники с
/// «Кассой» несёт `register_id` кассы своей клиники, и касса держит
/// открытую смену — либо у сотрудника есть `cash.override`. Иначе пациента
/// записывали на услугу, оплатить которую некому, и он стоял у закрытой
/// кассы.
///
/// [overrideReason] — причина записи при закрытой кассе (исключение). Без
/// неё исключение не объяснить в журнале и карточке приёма, и правило
/// `visitCashOk` пропускает запись по `cash.override` только с причиной от
/// [kOverrideReasonMinLength] символов (по trim); короче — ошибка здесь же.
/// Бесплатный приём и клиника без кассы — без полей кассы, как раньше.
Map<String, dynamic> visitCashFields({
  required String clinicId,
  required num? servicePrice,
  required bool cashModuleOn,
  String? overrideReason,
}) {
  final price = servicePrice ?? 0;
  if (price <= 0 || !cashModuleOn) return const <String, dynamic>{};
  final r = overrideReason?.trim() ?? '';
  if (r.isNotEmpty && r.length < kOverrideReasonMinLength) {
    throw ArgumentError.value(
      overrideReason,
      'overrideReason',
      'Причина записи при закрытой кассе — не короче '
          '$kOverrideReasonMinLength символов',
    );
  }
  return <String, dynamic>{
    'register_id': cashRegisterId(clinicId),
    if (r.isNotEmpty) 'override_reason': r,
  };
}

/// Приёмы клиники «Цадмир» в **Firestore** (коллекция `visits`) — без бэкенда,
/// клиент пишет/читает напрямую (по образцу `patients_repository`). Ключи
/// документов — snake_case, как ждёт [Visit]. Порядковый номер приёма
/// (`queue_number`) выдаётся последовательно из посуточного счётчика
/// `counters/{clinic_id}__queue-YYYY-MM-DD` в транзакции (счётчик — свой на
/// клинику и на день).
///
/// Мульти-клиничность: каждый приём штампуется `clinic_id` активной сессии
/// ([ClinicScope.current]); список за день дополнительно фильтруется по нему.
class VisitRepository {
  VisitRepository(
    this._db, {
    bool Function()? cashModuleOn,
    CashRegisterRepository? registers,
    bool Function(String permission)? can,
    bool Function()? registerMissing,
  }) : _cashModuleOn = cashModuleOn ?? _always,
       _registers = registers ?? CashRegisterRepository(_db),
       _can = can ?? _never,
       _registerMissing = registerMissing ?? _no;

  final FirebaseFirestore _db;
  final bool Function() _cashModuleOn;
  final CashRegisterRepository _registers;
  final bool Function(String permission) _can;
  final bool Function() _registerMissing;

  static bool _always() => true;
  static bool _no() => false;
  static bool _never(String _) => false;

  CollectionReference<Map<String, dynamic>> get _col =>
      platformMedDb(_db).collection('visits');

  /// День приёма `YYYY-MM-DD` — «сегодня» ПО БИШКЕКУ ([clinicTodayIso]).
  ///
  /// Раньше — по поясу устройства: компьютер регистратуры с чужим поясом
  /// около полуночи по Бишкеку датировал приём соседним днём, пациент
  /// пропадал из списка «Сегодня» у другого окна и с табло, а талон брался
  /// из очереди чужого дня. Этим же днём строятся счётчик талонов
  /// (`counters/{клиника}__queue-{день}`) и запрос [listToday]/[watchToday].
  static String todayIso([DateTime? now]) => clinicTodayIso(now);

  /// [referral] — ключ направления (`ReferralKind.key`), [referralName] — его
  /// название в этот момент (пишется снимком `referral_name`).
  ///
  /// Создаёт приём в статусе `awaiting_payment`: атомарно выдаёт `queue_number`
  /// из счётчика `counters/{clinic_id}__queue-{день}` и пишет документ с денорм.
  /// полями пациента и выбранной услугой (`service_name`/`service_price`).
  /// Штампует `created_by`/`created_at`.
  ///
  /// Платный приём у клиники с «Кассой» несёт `register_id` (см.
  /// [visitCashFields]): при закрытой кассе правила его не примут — кроме
  /// права `cash.override`. [overrideReason] — причина такой записи; экран
  /// спрашивает её, когда `cashAvailabilityProvider` говорит
  /// «закрыта, доступно исключение», и она уходит в документ и в журнал.
  ///
  /// [items] — посещение из нескольких услуг (модуль «Несколько услуг в
  /// посещении»): строки уходят в `items`, `service_price` — их итог,
  /// `service_name` — сводка «ОАК, Глюкоза крови +3», `service_id` не
  /// пишется (услуга не одна) — [serviceId]/[serviceName]/[servicePrice] при
  /// этом не передают. Правила сумму строк не считают (нет циклов), поэтому
  /// итог считает только эта функция, а расхождение ловит отчёт
  /// «отклонение от прайса». `null` — прежний приём с одной услугой, ровно
  /// как раньше.
  ///
  /// [labOrders] — назначения в лабораторию (фаза 3 «Ибн Сина», P1): каждое
  /// уходит в `orders` ТЕМ ЖЕ пакетом, что посещение, со ссылкой на него
  /// (см. [visitLabOrderDoc]). Посещение без своих назначений или назначения
  /// без посещения при сбое на середине не остаются. `null` или пусто — ни
  /// одной лишней записи: клиника без «Лабораторного процесса» и услуги без
  /// связи с видами анализов пишут ровно то же, что раньше.
  Future<Visit> create({
    String? patientId,
    required String mrn,
    required String patientName,
    required int birthYear,
    String? phone,
    String? referral,
    String? referralName,
    String? serviceId,
    String? serviceName,
    num? servicePrice,
    String? note,
    String? overrideReason,
    List<VisitItem>? items,
    List<LabOrderDraft>? labOrders,
  }) async {
    // Содержимое документа — общей чистой функцией: её форму (строки, итог,
    // сводка, отсутствие service_id) проверяет тест против контракта правил,
    // а не только подделка репозитория в тестах экрана.
    final content = visitContentFields(
      patientId: patientId,
      mrn: mrn,
      patientName: patientName,
      birthYear: birthYear,
      phone: phone,
      referral: referral,
      referralName: referralName,
      serviceId: serviceId,
      serviceName: serviceName,
      servicePrice: servicePrice,
      note: note,
      items: items,
    );
    servicePrice = content['service_price'] as num?;
    final day = todayIso();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final docRef = _col.doc();
    final orders = labOrders ?? const <LabOrderDraft>[];
    if (orders.isNotEmpty && (patientId == null || patientId.isEmpty)) {
      // Назначение без карты правила не примут, а лаборатория не нашла бы
      // его в истории пациента.
      throw const VisitException(
        'Назначения в лабораторию создаются только для карты пациента — '
        'посещение не записано.',
      );
    }
    if (orders.length > kVisitLabOrdersMax) {
      throw VisitException(
        'Слишком много назначений в одном посещении (${orders.length}, не '
        'больше $kVisitLabOrdersMax) — проверьте количество. Посещение не '
        'записано.',
      );
    }
    final cash = visitCashFields(
      clinicId: ClinicScope.current ?? '',
      servicePrice: servicePrice,
      cashModuleOn: _cashModuleOn(),
      overrideReason: overrideReason,
    );
    // Кассы ещё нет, а смена старой схемы открыта — заводим кассу ДО
    // записи (см. visitShouldSetUpRegister), иначе правило записи отказало
    // бы при открытой смене. Заведённая касса нужна и при отказе: см.
    // _cashAfterRefusal.
    CashRegister? ensured;
    if (cash.containsKey('register_id') &&
        visitShouldSetUpRegister(
          registerMissing: _registerMissing(),
          canCreatePayments: _can('payments.create'),
        )) {
      ensured = await _setUpRegister();
    }
    var queueNumber = 0;
    try {
      await _db.runTransaction((tx) async {
        final counterRef = _db
            .collection('counters')
            .doc('${ClinicScope.current}__queue-$day');
        final snap = await tx.get(counterRef);
        final current = (snap.data()?['seq'] as num?)?.toInt() ?? 0;
        final next = current + 1;
        queueNumber = next;
        tx.set(counterRef, <String, dynamic>{
          'seq': next,
        }, SetOptions(merge: true));
        tx.set(docRef, <String, dynamic>{
          ...content,
          'status': kVisitAwaitingPayment,
          'queue_number': next,
          'day': day,
          ...cash,
          'clinic_id': ClinicScope.current,
          'created_by': uid,
          'created_at': FieldValue.serverTimestamp(),
        });
        for (final o in orders) {
          tx.set(
            _db.collection('orders').doc(),
            visitLabOrderDoc(
              draft: o,
              visitId: docRef.id,
              clinicId: ClinicScope.current ?? '',
              patientId: patientId!,
              patientName: patientName,
              mrn: mrn,
              day: day,
              uid: uid,
              serverTime: FieldValue.serverTimestamp(),
            ),
          );
        }
      });
    } on FirebaseException catch (e) {
      // Отказ правил у платного приёма почти всегда означает кассу: смена не
      // открыта или касса ещё не заведена. Скажем это словами, а не
      // «недостаточно прав»: регистратор не видит кассу (у него нет права
      // кассы), и иначе он искал бы ошибку в своей роли. Причина — типом
      // (VisitFailure), экран решает по нему, а не по тексту.
      final level = ClinicScope.accessLevel;
      final denied =
          e.code == 'permission-denied' &&
          level != ClinicAccessLevel.readOnly &&
          level != ClinicAccessLevel.suspended;
      if (denied && cash.containsKey('register_id')) {
        if (orders.isNotEmpty) {
          // С назначениями в пакете отказ мог прийти и от них (модуль
          // «Назначения» выключен, правило назначений не приняло) — по
          // ответу сервера не узнать, какой документ отклонён. Называем обе
          // причины, а не уверенно «касса закрыта».
          final refusal = visitCashRefusal(await _cashAfterRefusal(ensured));
          throw VisitException(
            '${refusal.message} $kVisitLabOrdersRefusalTail',
          );
        }
        throw visitCashRefusal(await _cashAfterRefusal(ensured));
      }
      if (denied && orders.isNotEmpty) {
        throw const VisitException(kVisitLabOrdersRefusedMessage);
      }
      rethrow;
    }
    final doc = await docRef.get();
    final visit = Visit.fromMap({...?doc.data(), 'id': doc.id});
    final override = cash['override_reason'] as String?;
    if (override == null) {
      await logAudit(
        module: 'visits',
        entity: 'visit',
        entityId: docRef.id,
        action: 'create',
        summary: orders.isEmpty
            ? 'Регистрация приёма № $queueNumber — $patientName'
            : 'Регистрация приёма № $queueNumber — $patientName · '
                  'назначено анализов: ${orders.length}',
      );
    } else {
      // Запись платного приёма при закрытой кассе — исключение, и в журнале
      // она стоит своим кодом: директор разбирает исключения отдельно.
      await logAudit(
        module: 'visits',
        entity: 'visit',
        entityId: docRef.id,
        action: 'override',
        summary:
            'Регистрация платного приёма № $queueNumber при закрытой кассе '
            '(исключение) — $patientName · $override',
        changes: <String, dynamic>{'override_reason': override},
      );
    }
    return visit;
  }

  /// Заводит кассу перед платной записью (см. [visitShouldSetUpRegister]).
  ///
  /// Не получилось (нет связи, смену только что закрыли) — запись всё равно
  /// уходит: решают правила, а отказ назовёт причину
  /// ([_cashAfterRefusal]). Ответ — касса, какой её отдал ensureRegister
  /// (`null` — не получилось).
  Future<CashRegister?> _setUpRegister() async {
    try {
      return await _registers.ensureRegister();
    } on FirebaseException {
      // см. выше
      return null;
    } on PaymentException {
      // ensureRegister без связи: запись приёма (транзакция) без связи тоже
      // не пройдёт и скажет это своей ошибкой.
      return null;
    }
  }

  /// Касса, какой её видит сотрудник ПОСЛЕ отказа правил в платной записи
  /// — чтобы назвать причину: смена закрыта или касса ещё не заведена.
  ///
  /// Читается только на отказе, с сервера: в обычной работе запроса нет.
  /// `null` — кассу сотрудник не видит (нет `payments.read`: регистратор) или
  /// прочитать её не удалось; тогда текст называет обе причины.
  ///
  /// [known] — касса, которую эта же запись только что завела
  /// ([_setUpRegister]). Без неё чтение «с сервера» при живой подписке
  /// стойки на кассу отвечало «кассы нет» (вид подписки транзакцию ещё не
  /// видел, см. `readOpenCash`), и регистратор читал «Касса ещё не заведена
  /// … попросите кассира провести её» про кассу, которую только что завёл
  /// сам.
  Future<OpenCash?> _cashAfterRefusal(CashRegister? known) async {
    if (!_can('payments.read')) return null;
    try {
      return await _registers.openCash(fromServer: true, known: known);
    } on FirebaseException {
      return null;
    } on PaymentException {
      return null;
    }
  }

  /// Живой документ приёма [id] — экран взятия материала показывает по нему,
  /// оплачено ли посещение назначения («не оплачено — взятие недоступно»).
  ///
  /// `null` — документа нет или он чужой клиники (точечное чтение чужого
  /// правила и так не пропустят; здесь — чтобы не показать его даже из
  /// кэша).
  Stream<Visit?> watchById(String id) => _col.doc(id).snapshots().map((doc) {
    final data = doc.data();
    if (!doc.exists || data == null) return null;
    if (data['clinic_id'] != ClinicScope.current) return null;
    return Visit.fromMap({...data, 'id': doc.id});
  });

  /// Запрос «приёмы за сегодня» (по возрастанию `queue_number`). Общий для
  /// разового чтения и для живой подписки, чтобы они не разошлись.
  Query<Map<String, dynamic>> _todayQuery() => _col
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: todayIso())
      .orderBy('queue_number');

  List<Visit> _parseVisits(
    QuerySnapshot<Map<String, dynamic>> snap,
    Set<String>? statuses,
  ) {
    var visits = snap.docs
        .map((d) => Visit.fromMap({...d.data(), 'id': d.id}))
        .toList();
    if (statuses != null && statuses.isNotEmpty) {
      visits = visits.where((v) => statuses.contains(v.status)).toList();
    }
    return visits;
  }

  /// Приёмы за сегодня, по возрастанию `queue_number`. [statuses] —
  /// опциональный фильтр по статусам (на клиенте), чтобы не плодить составные
  /// индексы.
  Future<List<Visit>> listToday({Set<String>? statuses}) async {
    final snap = await _todayQuery().get();
    return _parseVisits(snap, statuses);
  }

  /// Живая подписка на приёмы за сегодня — тот же запрос, что [listToday], но
  /// через `snapshots()`.
  ///
  /// Нужна потому, что регистратура — многопользовательский экран: два
  /// регистратора за соседними окнами видели рассинхронизированные списки до
  /// тех пор, пока кто-нибудь не нажмёт «Обновить». Подписка не требует ни
  /// сервера, ни новых зависимостей, ни изменения модели.
  Stream<List<Visit>> watchToday({Set<String>? statuses}) =>
      _todayQuery().snapshots().map((snap) => _parseVisits(snap, statuses));

  /// Приёмы за период (обе границы включительно) — источник журнала приёмов и
  /// отчёта стойки (записей / отменено / неявки). Индекс
  /// `(clinic_id, day, queue_number)` уже есть; порядок `orderBy` начинается с
  /// поля диапазона, как требует Firestore. [statuses] фильтруется на клиенте,
  /// чтобы не плодить индексы под каждую комбинацию.
  Future<List<Visit>> listForPeriod(
    DateRange range, {
    Set<String>? statuses,
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .orderBy('queue_number')
        .limit(limit)
        .get();
    return _parseVisits(snap, statuses);
  }

  /// Закрывает приём отменой ([kVisitCancelled]) или неявкой ([kVisitNoShow]).
  ///
  /// [reason] обязательна для отмены: без причины «отмена» становится способом
  /// молча убрать приём из отчётности. Для неявки причина необязательна.
  /// Отменить можно только НЕОПЛАЧЕННЫЙ приём ([Visit.canCancel]): по
  /// оплаченному деньги уже в кассе, и правильный путь — возврат, иначе отчёт
  /// кассы разойдётся со списком приёмов.
  Future<void> close(
    Visit visit, {
    required String status,
    String? reason,
  }) async {
    if (status != kVisitCancelled && status != kVisitNoShow) {
      throw ArgumentError.value(
        status,
        'status',
        'Недопустимый статус закрытия',
      );
    }
    if (!visit.canCancel) {
      throw StateError(
        'Приём в статусе «${visit.statusLabel}» закрыть нельзя. '
        'Для оплаченного приёма оформите возврат в кассе.',
      );
    }
    final r = reason?.trim();
    if (status == kVisitCancelled && (r == null || r.isEmpty)) {
      throw ArgumentError.value(reason, 'reason', 'Укажите причину отмены');
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    await _col.doc(visit.id).update(<String, dynamic>{
      'status': status,
      'closed_at': FieldValue.serverTimestamp(),
      if (r != null && r.isNotEmpty) 'cancel_reason': r,
      'clinic_id': ClinicScope.current,
      'updated_by': uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    final label = kVisitStatusLabels[status] ?? status;
    await logAudit(
      module: 'visits',
      entity: 'visit',
      entityId: visit.id,
      action: 'status_change',
      summary: r == null || r.isEmpty
          ? 'Приём закрыт: $label · талон №${visit.queueNumber}'
          : 'Приём закрыт: $label · талон №${visit.queueNumber} · $r',
      changes: <String, dynamic>{
        'status': status,
        if (r != null && r.isNotEmpty) 'cancel_reason': r,
      },
    );
  }

  /// Отметка «оплачен» — совместимый вход для экрана прежнего вида.
  ///
  /// Отдельной записью приём больше не оплачивается: правила пропускают
  /// `awaiting_payment → paid` только с `payment_id` платежа этого приёма, и
  /// отметка уходит ТЕМ ЖЕ пакетом, что и платёж
  /// (`PaymentsRepository.create(visitId: …)`). Раньше это были две записи:
  /// сбой между ними давал «деньги взяты, приём ждёт оплаты», и кассир брал
  /// деньги второй раз.
  ///
  /// Поэтому метод ничего не пишет: если приём уже оплачен (пакет платежа
  /// прошёл или стоит в очереди без связи) — молча возвращается; если нет —
  /// понятная ошибка «проведите оплату». Новый код его не вызывает.
  Future<void> markPaid(String id) async {
    final snap = await _col.doc(id).get();
    final data = snap.data();
    if (data == null) throw const VisitException('Приём не найден.');
    final status = data['status']?.toString();
    if (status == kVisitPaid || status == kVisitDone) return;
    throw const VisitException(
      'Приём отмечается оплаченным только вместе с платежом — проведите '
      'оплату в кассе или в окне оплаты регистратуры.',
    );
  }

  /// Проведённые платежи приёма [visitId] — проверка ПЕРЕД оплатой.
  ///
  /// ЗАЧЕМ. До перевода оплаты на один пакет платёж и отметка «оплачен» были
  /// двумя записями, и сбой между ними оставлял «деньги взяты, приём ждёт
  /// оплаты». Такой приём показывал кнопку «Оплатить», и правила принимали
  /// ВТОРОЙ платёж: пакет «платёж + отметка» для них ничем не отличается от
  /// первой оплаты. Пациента списывали дважды. Теперь регистратура сначала
  /// спрашивает, нет ли уже проведённого платежа по приёму, и предлагает
  /// привязать его ([linkExistingPayment]).
  ///
  /// С СЕРВЕРА: пустой кэш устройства не значит «платежей нет». Без связи или
  /// без права — [VisitPaidPayments.unknown]: «не нашли» здесь не говорят.
  /// Три равенства — составной индекс не нужен.
  Future<VisitPaidPayments> findPaidPayments(String visitId) async {
    final clinic = ClinicScope.current;
    if (clinic == null || clinic.isEmpty) {
      return const VisitPaidPayments.unknown();
    }
    try {
      final snap = await _db
          .collection('payments')
          .where('clinic_id', isEqualTo: clinic)
          .where('visit_id', isEqualTo: visitId)
          .where('status', isEqualTo: kPayPaid)
          .get(const GetOptions(source: Source.server))
          // Проверка стоит перед окном оплаты: на плохой связи кассир не
          // должен ждать её дольше нескольких секунд.
          .timeout(kVisitPaidCheckTimeout);
      final all = <Payment>[];
      for (final d in snap.docs) {
        try {
          all.add(Payment.fromMap(<String, dynamic>{...d.data(), 'id': d.id}));
        } on FormatException {
          // Нечитаемый документ платежа — не «платежа нет»: проверка неполна.
          return const VisitPaidPayments.unknown();
        }
      }
      return VisitPaidPayments(
        visitPaidPaymentsOf(all, visitId: visitId, clinicId: clinic),
      );
    } on FirebaseException {
      return const VisitPaidPayments.unknown();
    } on TimeoutException {
      return const VisitPaidPayments.unknown();
    }
  }

  /// Отмечает приём «оплачен» УЖЕ ПРОВЕДЁННЫМ платежом [payment] — без
  /// второго платежа.
  ///
  /// Правила это пропускают (`visitStatusOk` → `visitPaymentOk`): платёж
  /// своей клиники, проведённый, со ссылкой на ЭТОТ приём. Закреплённые поля
  /// приёма (день, талон, цена, пациент) не трогаются. Момент оплаты — время
  /// платежа: деньги взяли тогда, а не сейчас.
  Future<void> linkExistingPayment(Visit visit, Payment payment) async {
    final block = visitLinkBlock(visit, payment);
    if (block != null) throw VisitException(block);
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = _col.doc(visit.id);
    try {
      await updateConfirmed(
        ref,
        buildVisitLinkUpdate(
          payment: payment,
          by: uid,
          serverTime: FieldValue.serverTimestamp(),
        ),
        what: 'отметку приёма',
        onRejected: (e) => unawaited(
          reportError(e, module: 'visits', operation: 'link_payment_rejected'),
        ),
      );
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      throw const VisitException(
        'Сервер не принял отметку: приём уже изменили на другом месте или '
        'платёж больше не проведён (оформлен возврат). Обновите список и '
        'проверьте платёж в кассе.',
      );
    }
    final when = payment.day.isEmpty ? '' : ' от ${_dmy(payment.day)}';
    unawaited(
      logAudit(
        module: 'visits',
        entity: 'visit',
        entityId: visit.id,
        action: 'mark_paid',
        summary:
            'Приём № ${visit.queueNumber} отмечен оплаченным: привязан платёж, '
            'проведённый ранее (${formatMoney(payment.total.toString())}$when), '
            '— повторно деньги не брались',
        changes: <String, dynamic>{
          'status': kVisitPaid,
          'payment_id': payment.id,
        },
      ),
    );
  }

  static String _dmy(String iso) {
    final p = iso.split('-');
    return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : iso;
  }

  /// Завершает приём (`paid` → `done`) — напр. после направления к специалисту.
  /// Штампует `done_at` + `updated_by`/`updated_at`.
  Future<void> markDone(String id) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    await _col.doc(id).update(<String, dynamic>{
      'status': kVisitDone,
      'done_at': FieldValue.serverTimestamp(),
      'clinic_id': ClinicScope.current,
      'updated_by': uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'visits',
      entity: 'visit',
      entityId: id,
      action: 'mark_done',
      summary: 'Приём завершён',
      changes: <String, dynamic>{'status': kVisitDone},
    );
  }
}

String? _cleanText(String? v) {
  final t = v?.trim();
  return (t == null || t.isEmpty) ? null : t;
}

/// Содержимое нового приёма — пациент, направление, услуга или строки,
/// заметка — без статуса, талона, дня, полей кассы и автора (их добавляет
/// [VisitRepository.create]).
///
/// Вынесено из `create` чистой функцией ради одного: форма документа
/// посещения из нескольких услуг — это контракт с правилами (`visitItemsOk`:
/// `items` списком 1..40, `service_price` — итог, `service_name` — сводка
/// 1..200, `service_id` НЕТ). Раньше её проверяли только чтением кода:
/// тесты экрана подменяют репозиторий, а тест правил собирает документ сам.
///
/// [items] — строки (тогда [serviceId]/[serviceName]/[servicePrice] не
/// передают: итог и сводку считает эта функция — две правды о том, за что
/// платит пациент, в документе быть не должно). Строки, которые правила или
/// модель не примут, — [VisitException] словами ([visitItemsProblem]).
Map<String, dynamic> visitContentFields({
  String? patientId,
  required String mrn,
  required String patientName,
  required int birthYear,
  String? phone,
  String? referral,
  String? referralName,
  String? serviceId,
  String? serviceName,
  num? servicePrice,
  String? note,
  List<VisitItem>? items,
}) {
  if (items != null) {
    if (serviceId != null || serviceName != null || servicePrice != null) {
      throw ArgumentError(
        'Посещение со строками не несёт service_id/service_name/'
        'service_price от вызывающего: их считает create()',
      );
    }
    final problem = visitItemsProblem(items);
    if (problem != null) throw VisitException(problem);
    servicePrice = visitItemsTotal(items);
    serviceName = visitItemsSummary(items);
  }
  final ref = _cleanText(referral);
  return <String, dynamic>{
    if (_cleanText(patientId) != null) 'patient_id': _cleanText(patientId),
    'mrn': mrn,
    'patient_name': patientName,
    'birth_year': birthYear,
    if (_cleanText(phone) != null) 'phone': _cleanText(phone),
    'referral': ?ref,
    // Снимок названия направления на момент записи — как service_name и
    // service_price: переименование направления в справочнике не должно
    // переписывать историю приёмов. Без ключа снимок не пишется.
    if (ref != null && _cleanText(referralName) != null)
      'referral_name': _cleanText(referralName),
    if (_cleanText(serviceId) != null) 'service_id': _cleanText(serviceId),
    if (_cleanText(serviceName) != null)
      'service_name': _cleanText(serviceName),
    'service_price': ?servicePrice,
    if (items != null) 'items': [for (final it in items) it.toMap()],
    if (_cleanText(note) != null) 'note': _cleanText(note),
  };
}

/// Приёмы на сегодня (все статусы, по возрастанию номера) — ЖИВАЯ подписка.
///
/// `StreamProvider`, а не `FutureProvider`: список обновляется у всех
/// открытых регистратур сразу, без нажатия «Обновить». Сохранённые
/// `ref.invalidate(todayVisitsProvider)` остаются валидными (пересоздают
/// подписку) и нужны при смене клиники и при переходе суток.
final todayVisitsProvider = StreamProvider<List<Visit>>(
  (ref) => ref.watch(visitRepositoryProvider).watchToday(),
);
