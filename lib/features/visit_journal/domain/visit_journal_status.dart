/// Статус посещения для журнала и карты пациента — выводится при показе.
///
/// ЗАЧЕМ. Хранимых статусов пять (`awaiting_payment / paid / done /
/// cancelled / no_show`), и маршрут между ними покрыт тестами правил. Но
/// человеку нужны статусы этапа 3 требований (docs/ibn_sina/PLAN.md, 2.4):
/// «зарегистрирован», «ожидает оплаты», «оплачен», «возвращено», «завершён».
/// Самый опасный разрыв — возврат: у приёма перехода «возвращён» нет, деньги
/// возвращает ПЛАТЁЖ. Раньше полностью возвращённый визит показывал
/// «Оплачено» — экран утверждал, что деньги в кассе, когда их отдали
/// пациенту. Это нарушение главного принципа проекта.
///
/// Поэтому статус «оплачен/завершён» здесь — только когда платёж визита
/// прочитан и возвратов по нему нет. Не прочитан (нет права кассы, сбой,
/// платёж не найден) — так и написано: «возвраты не проверены», а не
/// «Оплачен».
///
/// «Ожидает результатов» / «Результаты готовы» выводятся НЕ из оплаты, а из
/// назначений посещения и их результатов (visit_lab_status.dart) — и только
/// у клиники с «Лабораторным процессом». Они уточняют «Оплачен» (PLAN 2.4:
/// «Оплачен» — материал ещё не взят), но не фильтр журнала и не итоги денег:
/// [VisitStatusView.status] остаётся [JournalStatus.paid].
library;

import '../../../core/widgets/koz_widgets.dart' show BadgeKind;
import '../../payments/domain/payment.dart';
import '../../visits/domain/visit.dart';
import 'visit_lab_status.dart';

/// Статус посещения на экране (PLAN 2.4) — он же фильтр журнала.
enum JournalStatus {
  /// Записан, оплачивать нечего: бесплатная услуга или у клиники нет
  /// «Кассы».
  registered,

  /// Ждёт оплаты (`awaiting_payment` платной услуги в клинике с кассой).
  awaitingPayment,

  /// Оплачен, возвратов нет (или их проверить не удалось — тогда со словами).
  paid,

  /// По платежу посещения оформлен возврат — полный или частичный.
  refunded,

  /// Хранимый `done` без возвратов.
  done,

  /// Отменён с причиной.
  cancelled,

  /// Пациент не явился.
  noShow,
}

/// Подписи фильтра (и статуса, когда уточнять нечего).
const Map<JournalStatus, String> kJournalStatusLabels = <JournalStatus, String>{
  JournalStatus.registered: 'Зарегистрирован',
  JournalStatus.awaitingPayment: 'Ожидает оплаты',
  JournalStatus.paid: 'Оплачен',
  JournalStatus.refunded: 'Возвращено',
  JournalStatus.done: 'Завершён',
  JournalStatus.cancelled: 'Отменён',
  JournalStatus.noShow: 'Не явился',
};

/// Какие ХРАНИМЫЕ статусы могут дать этот статус экрана — для серверного
/// отбора журнала. Отбор на сервере полный (запрос по `status`), а
/// уточнение («оплачен» без возврата, «возвращено» из оплаченных и
/// завершённых) — на клиенте по прочитанным платежам.
const Map<JournalStatus, Set<String>> kJournalStoredStatuses =
    <JournalStatus, Set<String>>{
      JournalStatus.registered: <String>{kVisitAwaitingPayment},
      JournalStatus.awaitingPayment: <String>{kVisitAwaitingPayment},
      JournalStatus.paid: <String>{kVisitPaid},
      JournalStatus.refunded: <String>{kVisitPaid, kVisitDone},
      JournalStatus.done: <String>{kVisitDone},
      JournalStatus.cancelled: <String>{kVisitCancelled},
      JournalStatus.noShow: <String>{kVisitNoShow},
    };

/// Что известно о возврате денег посещения.
enum VisitRefund {
  /// Деньги посещения не ходили через кассу: бесплатно, клиника без кассы,
  /// не оплачено, отменено.
  notApplicable,

  /// Платёж прочитан, возвратов нет.
  none,

  /// Возвращена часть.
  partial,

  /// Возвращено всё.
  full,

  /// Проверить не удалось — см. [VisitMoneyUnknown].
  unknown,
}

/// Почему возвраты посещения не проверены.
enum VisitMoneyUnknown {
  /// У сотрудника нет права читать кассу (регистратор): правила не отдадут
  /// платёж, и спрашивать незачем.
  noAccess,

  /// Запрос платежей не выполнился (отказ, нечитаемый документ).
  failed,

  /// Ответ из офлайн-кэша устройства: возврат, оформленный на другом
  /// компьютере, в нём может не быть.
  offline,

  /// Платёж с этим посещением не найден (старый приём, отмеченный оплаченным
  /// до перевода оплаты на один пакет).
  notFound,
}

/// Что сказать о непроверенных возвратах.
const Map<VisitMoneyUnknown, String> kMoneyUnknownText =
    <VisitMoneyUnknown, String>{
      VisitMoneyUnknown.noAccess:
          'возвраты не проверены — касса вашей роли не видна',
      VisitMoneyUnknown.failed: 'возвраты не проверены — платёж не загрузился',
      VisitMoneyUnknown.offline: 'возвраты не проверены — нет связи',
      VisitMoneyUnknown.notFound: 'возвраты не проверены — платёж не найден',
    };

/// Платежи посещения, какими их удалось (или не удалось) прочитать.
class VisitMoneyFacts {
  /// Платежи прочитаны: [payments] — все платежи со ссылкой на посещение
  /// (проведённые и возвращённые), в том числе пустой список.
  const VisitMoneyFacts.known(this.payments) : unknown = null;

  /// Прочитать не удалось — причина [unknown].
  const VisitMoneyFacts.unknown(VisitMoneyUnknown this.unknown)
    : payments = const <Payment>[];

  final List<Payment> payments;
  final VisitMoneyUnknown? unknown;
}

/// Выведенный статус посещения.
class VisitStatusView {
  const VisitStatusView({
    required this.status,
    required this.refund,
    this.paid,
    this.refunded,
    this.unknown,
    this.lab,
  });

  final JournalStatus status;
  final VisitRefund refund;

  /// Сколько принято по платежам посещения (`null` — не читали).
  final num? paid;

  /// Сколько из этого возвращено (`null` — не читали).
  final num? refunded;

  /// Почему возвраты не проверены ([refund] == [VisitRefund.unknown]).
  final VisitMoneyUnknown? unknown;

  /// Этап результатов оплаченного посещения (клиника с «Лабораторным
  /// процессом»); `null` — назначений нет или они не читались.
  final VisitLabView? lab;

  /// Тот же статус с этапом результатов [view].
  VisitStatusView withLab(VisitLabView? view) => VisitStatusView(
    status: status,
    refund: refund,
    paid: paid,
    refunded: refunded,
    unknown: unknown,
    lab: view,
  );

  /// Подпись этапа результатов вместо «Оплачен»: только оплаченное без
  /// возврата посещение, у которого лаборатория уже начала работу.
  String? get _labShort =>
      status == JournalStatus.paid ? lab?.shortLabel : null;

  /// Этап результатов меняет подпись значка.
  bool get labShown => _labShort != null;

  /// Пояснение этапа результатов словами («Анализы: внесены 2 из 5») или
  /// `null`.
  String? get labNote => labShown ? lab!.note : null;

  /// Подпись статуса. «Оплачен» без оговорки — ТОЛЬКО когда возвраты
  /// проверены и их нет.
  String get label {
    final labShort = _labShort;
    if (labShort != null) {
      final money = refund == VisitRefund.unknown
          ? ' · ${kMoneyUnknownText[unknown]!}'
          : '';
      final why = lab!.note;
      return '$labShort${why == null ? '' : ' · $why'}$money';
    }
    switch (status) {
      case JournalStatus.refunded:
        return refund == VisitRefund.full
            ? 'Возвращено полностью'
            : 'Возвращено частично';
      case JournalStatus.paid:
      case JournalStatus.done:
        final base = kJournalStatusLabels[status]!;
        if (refund == VisitRefund.unknown) {
          return '$base · ${kMoneyUnknownText[unknown]!}';
        }
        return base;
      default:
        return kJournalStatusLabels[status]!;
    }
  }

  /// Короткая подпись для значка (без оговорки — она идёт строкой ниже).
  String get shortLabel => switch (status) {
    JournalStatus.paid when labShown => _labShort!,
    JournalStatus.refunded =>
      refund == VisitRefund.full ? 'Возвращено' : 'Возвр. частично',
    JournalStatus.paid when refund == VisitRefund.unknown => 'Оплачен?',
    JournalStatus.done when refund == VisitRefund.unknown => 'Завершён?',
    _ => kJournalStatusLabels[status]!,
  };

  /// Оговорка к статусу словами или `null`.
  String? get note => refund == VisitRefund.unknown && unknown != null
      ? kMoneyUnknownText[unknown]
      : null;

  BadgeKind get kind => switch (status) {
    JournalStatus.paid when labShown => lab!.kind,
    JournalStatus.registered => BadgeKind.neutral,
    JournalStatus.awaitingPayment => BadgeKind.warning,
    JournalStatus.paid =>
      refund == VisitRefund.unknown ? BadgeKind.warning : BadgeKind.info,
    JournalStatus.refunded => BadgeKind.danger,
    JournalStatus.done =>
      refund == VisitRefund.unknown ? BadgeKind.warning : BadgeKind.success,
    JournalStatus.cancelled => BadgeKind.neutral,
    JournalStatus.noShow => BadgeKind.danger,
  };
}

/// Цена посещения как деньги к оплате: `null` или не больше нуля — платить
/// нечего.
bool visitIsPriced(Visit v) => (v.servicePrice ?? 0) > 0;

/// Нужно ли читать платежи посещения, чтобы назвать его статус: оплачено или
/// завершено, платная услуга, у клиники есть «Касса».
bool visitNeedsMoneyFacts(Visit v, {required bool cashModuleOn}) =>
    cashModuleOn && visitIsPriced(v) && (v.isPaid || v.isDone);

/// Статус посещения [v] для экрана.
///
/// [cashModuleOn] — модуль «Касса» клиники: без него платить нечем, и
/// «ждёт оплаты» значит лишь «записан». [money] — платежи посещения; нужен
/// только когда [visitNeedsMoneyFacts], иначе не читается.
///
/// Возврат считается по ВСЕМ платежам со ссылкой на посещение: принято —
/// сумма их итогов, возвращено — сумма их возвратов (старая схема «статус
/// refunded» читается как полный возврат, см. [Payment.refundedTotal]).
///
/// [lab] — назначения посещения и их результаты (только клиника с
/// «Лабораторным процессом» и роль, которой видны назначения; иначе `null`, и
/// статус прежний). Уточняют лишь хранимый `paid` без возврата: возврат
/// важнее (деньги отданы), а `done` — уже «Завершён».
VisitStatusView deriveVisitStatus(
  Visit v, {
  required bool cashModuleOn,
  VisitMoneyFacts? money,
  VisitLabFacts? lab,
}) {
  final base = _deriveMoneyStatus(v, cashModuleOn: cashModuleOn, money: money);
  if (lab == null || !v.isPaid || base.status != JournalStatus.paid) {
    return base;
  }
  return base.withLab(deriveVisitLab(v.id, lab));
}

VisitStatusView _deriveMoneyStatus(
  Visit v, {
  required bool cashModuleOn,
  VisitMoneyFacts? money,
}) {
  if (v.isCancelled) {
    return const VisitStatusView(
      status: JournalStatus.cancelled,
      refund: VisitRefund.notApplicable,
    );
  }
  if (v.isNoShow) {
    return const VisitStatusView(
      status: JournalStatus.noShow,
      refund: VisitRefund.notApplicable,
    );
  }
  if (v.isAwaitingPayment) {
    return VisitStatusView(
      status: cashModuleOn && visitIsPriced(v)
          ? JournalStatus.awaitingPayment
          : JournalStatus.registered,
      refund: VisitRefund.notApplicable,
    );
  }
  // Хранимые paid / done (и незнакомый статус — как завершённый: так
  // читает его модель, а выдумывать «оплачен» нельзя).
  final stage = v.isPaid ? JournalStatus.paid : JournalStatus.done;
  if (!visitNeedsMoneyFacts(v, cashModuleOn: cashModuleOn)) {
    return VisitStatusView(status: stage, refund: VisitRefund.notApplicable);
  }
  final facts =
      money ?? const VisitMoneyFacts.unknown(VisitMoneyUnknown.failed);
  if (facts.unknown != null) {
    return VisitStatusView(
      status: stage,
      refund: VisitRefund.unknown,
      unknown: facts.unknown,
    );
  }
  final own = facts.payments.where((p) => p.visitId == v.id).toList();
  if (own.isEmpty) {
    return VisitStatusView(
      status: stage,
      refund: VisitRefund.unknown,
      unknown: VisitMoneyUnknown.notFound,
    );
  }
  final paid = own.fold<num>(0, (s, p) => s + p.total);
  final refunded = own.fold<num>(0, (s, p) => s + p.refundedTotal);
  if (refunded <= 0.005) {
    return VisitStatusView(
      status: stage,
      refund: VisitRefund.none,
      paid: paid,
      refunded: 0,
    );
  }
  return VisitStatusView(
    status: JournalStatus.refunded,
    refund: refunded >= paid - 0.005 ? VisitRefund.full : VisitRefund.partial,
    paid: paid,
    refunded: refunded,
  );
}
