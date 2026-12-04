/// Оплата посещения — один путь для Регистратуры и вкладки «К оплате»
/// «Кассы» (фаза 4б «Ибн Сина», K3).
///
/// ЗАЧЕМ. Оплата приёма жила внутри `_ReceptionScreenState` (`_pay` /
/// `_charge`): строки платежа, id попытки, ответ сервера, офлайн-очередь,
/// исключение «без смены». Вкладке «К оплате» для отдельного кассира нужно
/// ровно то же самое — и вторая копия этого кода разошлась бы с первой на
/// первой же правке (так уже было с оплатой при регистрации, см.
/// `_payAtRegistration`). Поэтому здесь:
///  * чистые решения ([planVisitPayment]) — что мешает оплатить и нужна ли
///    причина исключения; их проверяет тест без Flutter и Firestore;
///  * [VisitPaymentController.charge] — проведение: строки
///    (`visitPaymentItems` + опции окна K5 через `visitPayRequest`), id
///    попытки, ТОТ ЖЕ `PaymentsRepository.create` с `visitId` (платёж и
///    отметка «оплачен» одним пакетом), разбор ответа в [VisitChargeOutcome].
///
/// Окна (выбор способа, «Чек», «Оплата не подтверждена») остаются у экранов:
/// у Регистратуры они встроены в её слот занятости и счётчик окон, у вкладки
/// — свои. Деньги же проходят только здесь.
library;

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;

import '../../../core/utils/error_messages.dart';
import '../../../core/utils/server_ack.dart';
import '../../reception/domain/payment_attempts.dart';
import '../../reception/domain/reception_cash.dart';
import '../../reception/domain/reception_pay_options.dart';
import '../../visits/domain/visit.dart';
import '../../visits/domain/visit_payment_lines.dart';
import '../data/payments_repository.dart';
import '../data/pending_payment_attempts.dart';
import '../domain/payment.dart';
import 'cash_availability.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Выбор в окне
// ─────────────────────────────────────────────────────────────────────────────

/// Что выбрали в окне оплаты: способ, исполнитель, причина исключения и
/// опции окна (скидка, разбивка — K5, только клиники с `lab_reception`).
class VisitPayChoice {
  const VisitPayChoice({
    required this.method,
    required this.performerId,
    required this.performerName,
    this.overrideReason,
    this.options,
  });

  final String method;
  final String? performerId;
  final String? performerName;

  /// Причина оплаты «без смены» (исключение `cash.override`); `null` —
  /// обычная оплата в открытую смену.
  final String? overrideReason;

  /// Скидка и разбивка по способам из окна (K5, только клиники с
  /// `lab_reception`); `null` — прежняя оплата одним способом без скидки.
  final ReceptionPayOptions? options;

  /// Тот же выбор с причиной исключения [reason] (или без неё).
  VisitPayChoice withOverride(String? reason) => VisitPayChoice(
    method: method,
    performerId: performerId,
    performerName: performerName,
    overrideReason: reason,
    options: options,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Решение «можно ли оплатить» — чистое
// ─────────────────────────────────────────────────────────────────────────────

/// Почему у посещения нечего оплачивать: цены нет или она не больше нуля.
const String kVisitNoPriceText = 'У приёма не указана цена услуги';

/// Что делать с оплатой посещения прямо сейчас.
class VisitPayPlan {
  const VisitPayPlan._({this.problem, this.cashClosed = false, this.gate});

  /// Оплатить нельзя по самому посещению (нет цены, строки не сходятся) —
  /// текст для кассира.
  final String? problem;

  /// Касса закрыта, исключения нет: окно оплаты не открывать.
  final bool cashClosed;

  /// Состояние кассы для оплаты ([ReceptionCashGate.allowed] или
  /// [ReceptionCashGate.needsOverride]); `null` — оплатить нельзя.
  final ReceptionCashGate? gate;

  /// Можно открыть окно оплаты.
  bool get canPay => gate != null;

  /// Оплата пойдёт исключением «без смены»: окно обязано спросить причину.
  bool get needsReason => gate == ReceptionCashGate.needsOverride;
}

/// Что делать с оплатой посещения [v] при кассе [cash].
///
/// Порядок — как был у кнопки «Оплатить» Регистратуры: сначала само
/// посещение (без цены и с несходящимися строками окно не открываем — в нём
/// нечего подтвердить), затем касса (закрыта без исключения — тоже нет).
VisitPayPlan planVisitPayment(Visit v, CashAvailability cash) {
  if ((v.servicePrice ?? 0) <= 0) {
    return const VisitPayPlan._(problem: kVisitNoPriceText);
  }
  // Посещение из нескольких услуг платится строками: если их не собрать
  // честно (строка не читается, итог не равен цене), окно оплаты не
  // открываем — говорим, что делать.
  final lines = visitLinesProblem(v);
  if (lines != null) return VisitPayPlan._(problem: lines);
  final gate = paymentGate(cash);
  if (gate == ReceptionCashGate.blocked) {
    return const VisitPayPlan._(cashClosed: true);
  }
  return VisitPayPlan._(gate: gate);
}

// ─────────────────────────────────────────────────────────────────────────────
// Итог проведения
// ─────────────────────────────────────────────────────────────────────────────

/// Чем кончилось проведение оплаты посещения.
sealed class VisitChargeOutcome {
  const VisitChargeOutcome();
}

/// Сервер подтвердил платёж (или он уже был проведён этой же попыткой).
final class VisitCharged extends VisitChargeOutcome {
  const VisitCharged(this.payment);
  final Payment payment;

  /// Частичная оплата (K2): остаток ушёл в долг счётом этим же пакетом —
  /// экран говорит это словами (чек печатает пометку платежа).
  bool get leftDebt => payment.leftVisitDebt;
}

/// Без связи: платёж (и отметка посещения тем же пакетом) в очереди и
/// уйдёт сам. Повторять НЕЛЬЗЯ — [error] это и говорит.
final class VisitChargeQueued extends VisitChargeOutcome {
  const VisitChargeQueued(this.error);
  final WriteNotConfirmed error;
}

/// Смену закрыли между окном и проведением.
final class VisitChargeNoShift extends VisitChargeOutcome {
  const VisitChargeNoShift();
}

/// Отказ — словами ([message]).
final class VisitChargeFailed extends VisitChargeOutcome {
  const VisitChargeFailed(this.message);
  final String message;
}

// ─────────────────────────────────────────────────────────────────────────────
// Контроллер
// ─────────────────────────────────────────────────────────────────────────────

/// Проведение оплаты посещения и id попыток.
///
/// Один на экран (Регистратура, вкладка «К оплате»): id попытки живёт,
/// пока оплата ЭТОГО посещения не подтверждена ([VisitPaymentAttempts]).
///
/// [persist] — K6: держать id отправленной и не подтверждённой попытки в
/// хранилище рабочего места ([store]), чтобы перезагрузка страницы не
/// начинала новую попытку. Спрашивается в момент оплаты (модуль клиники
/// мог смениться); `false` — ровно прежнее поведение (только память
/// экрана), без единого обращения к хранилищу.
class VisitPaymentController {
  VisitPaymentController({
    required String Function() newPaymentId,
    this.store,
    bool Function()? persist,
    String? Function()? clinicId,
  }) : _newPaymentId = newPaymentId,
       _persist = persist ?? _never,
       _clinicId = clinicId ?? _noClinic;

  final String Function() _newPaymentId;
  final PendingPaymentAttemptsStore? store;
  final bool Function() _persist;
  final String? Function() _clinicId;

  static bool _never() => false;
  static String? _noClinic() => null;

  /// Id, восстановленный из хранилища, — его отдаст генератор попыток
  /// вместо нового (см. [_attemptFor]).
  String? _seed;

  /// Id попыток оплаты посещений этого экрана.
  late final VisitPaymentAttempts attempts = VisitPaymentAttempts(() {
    final s = _seed;
    _seed = null;
    return s ?? _newPaymentId();
  });

  /// Оплата посещения [visitId] подтверждена другим путём (привязка уже
  /// проведённого платежа): следующая оплата — новая попытка.
  void finish(String visitId) {
    attempts.finish(visitId);
    final clinic = _clinicId();
    if (_persist() && clinic != null) store?.remove(clinic, visitId);
  }

  /// Id попытки посещения [v]. При [persist] — сначала незавершённая
  /// попытка из хранилища (перезагрузка страницы не начинает новую).
  Future<String> _attemptFor(Visit v, String? clinic) async {
    if (!attempts.isPending(v.id) && clinic != null && store != null) {
      final saved = await store!.find(clinic, v.id);
      if (saved != null) _seed = saved.attemptId;
    }
    return attempts.idFor(v.id);
  }

  /// Проводит оплату посещения [v] выбором [choice] через [payments] —
  /// ОДНИМ пакетом с отметкой «оплачен» (`PaymentsRepository.create` с
  /// `visitId`) — и возвращает итог. Окон не показывает.
  ///
  /// [onRejectedLater] — платёж из офлайн-очереди сервер ПОЗЖЕ отклонил;
  /// аргумент — взятая сумма (после скидки), чтобы экран сказал, что деньги
  /// уже взяты.
  ///
  /// [payments] берёт вызывающий ДО ожидания записи: пока платёж уходит,
  /// кассир может открыть другой раздел, и `ref` закрытого экрана бросает.
  Future<VisitChargeOutcome> charge({
    required PaymentsRepository payments,
    required Visit visit,
    required VisitPayChoice choice,
    void Function(num taken)? onRejectedLater,
  }) async {
    final v = visit;
    final persist = _persist() && store != null;
    final clinic = persist ? _clinicId() : null;
    // Id попытки — тот же, пока оплата ЭТОГО приёма не подтверждена: если
    // ответ сервера потерялся и кассир жмёт «Оплатить» снова, репозиторий
    // находит уже проведённый платёж с этим id и не пишет второй. Раньше id
    // не передавали (правило отказывало в чтении ещё не созданного
    // платежа — теперь `allow get` при `resource == null`), и повтор
    // заканчивался отказом «недостаточно прав» без ответа, взяты ли деньги.
    final attemptId = persist
        ? await _attemptFor(v, clinic)
        : attempts.idFor(v.id);
    try {
      // Строки — общей функцией (visitPaymentItems): у приёма с одной
      // услугой одна строка с service_id приёма (без него выручка по
      // услугам считалась бы совпадением названий; у приёмов до поля его
      // нет — строка честно останется без ссылки), у посещения из
      // нескольких услуг — строка на каждую. Исполнитель — вход расчёта
      // выработки: без него услуга попадает в «выручку без исполнителя», а
      // не теряется.
      //
      // Скидка и разбивка по способам из окна (K5, только `lab_reception`)
      // — visitPayRequest: без опций (вся «Цадмир») строки и способ ровно
      // прежние. Тот же репозиторий и тот же пакет — другого пути денег нет.
      // Частичная оплата (K2): visitPayRequest делит строки на платёж и
      // счёт на остаток ([VisitPayRequest.debt]), и счёт уходит ТЕМ ЖЕ
      // вызовом create (visitDebt) — одним пакетом с платежом и отметкой.
      final req = visitPayRequest(
        visitPaymentItems(
          v,
          performerId: choice.performerId,
          performerName: choice.performerName,
        ),
        method: choice.method,
        options: choice.options,
      );
      // K6: id уходящей попытки — в хранилище ДО записи. Отказ хранилища
      // оплату не останавливает: без записи она ведёт себя как раньше.
      if (persist && clinic != null) {
        await store!.put(
          PendingVisitPayment(
            clinicId: clinic,
            visitId: v.id,
            attemptId: attemptId,
            amount: req.total,
            patientName: v.patientName,
            queueNumber: v.queueNumber,
            day: v.day,
            startedAt: DateTime.now(),
          ),
        );
      }
      final payment = await payments.create(
        patientId: v.patientId,
        patientName: v.patientName,
        mrn: v.mrn,
        visitId: v.id,
        items: req.items,
        method: req.method,
        splits: req.splits,
        discountReason: req.discountReason,
        overrideReason: choice.overrideReason,
        paymentId: attemptId,
        visitDebt: req.debt == null ? null : VisitDebt(req.debt!),
        // Платёж из очереди сервер ПОЗЖЕ отклонил: экран снимает «в
        // очереди» и говорит, что деньги уже взяты. Сумма — взятая (после
        // скидки), а не цена приёма. Попытка в хранилище больше не
        // «незавершённая» — документа нет и не будет.
        onRejectedLater: (_) {
          if (persist && clinic != null) store!.remove(clinic, v.id);
          onRejectedLater?.call(req.total);
        },
      );
      // Оплата подтверждена: следующая оплата этого приёма (после возврата)
      // — уже новая попытка с новым id.
      attempts.finish(v.id);
      if (persist && clinic != null) await store!.remove(clinic, v.id);
      return VisitCharged(payment);
    } on WriteNotConfirmed catch (e) {
      // Платёж (и отметка посещения в том же пакете) в очереди и уйдёт сам.
      // Попытка остаётся и в памяти, и в хранилище: перезагрузка не начнёт
      // новую.
      return VisitChargeQueued(e);
    } on PaymentException catch (e) {
      // Записи не было или сервер её отклонил: «незавершённой» попытки в
      // хранилище нет; в памяти id остаётся (повтор — тем же id, как было).
      if (persist && clinic != null) await store!.remove(clinic, v.id);
      // Смену закрыли между открытием окна и проведением — экран отвечает,
      // куда идти, а не «ошибка».
      if (e.message == kNoShiftMessage) return const VisitChargeNoShift();
      return VisitChargeFailed(e.message);
    } on FirebaseException catch (e) {
      if (persist && clinic != null) await store!.remove(clinic, v.id);
      return VisitChargeFailed(friendlyError(e));
    } catch (e) {
      // Причина неизвестна — ушла ли запись, сказать нельзя: попытку в
      // хранилище не трогаем, «Проверить» спросит сервер.
      return VisitChargeFailed(friendlyError(e));
    }
  }
}
