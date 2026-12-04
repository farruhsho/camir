/// Процент врача — начисление от выработки.
///
/// ЗАЧЕМ. В частной клинике специалист чаще всего работает за процент от того,
/// что принёс. Считают это обычно в тетради или в Excel, и там же теряют:
/// возвраты забывают вычесть, «свои услуги» без исполнителя приписывают наугад,
/// а один и тот же месяц закрывают дважды.
///
/// Строим НЕ payroll с налогами (это работа бухгалтера), а ровно то, что
/// система знает достоверно: кто сколько оказал и сколько ему за это причитается
/// по ставке.
///
/// Процент считается от ВЫРУЧКИ по услугам, где специалист указан исполнителем,
/// а не от маржи: так принято, так проще договориться, и так это понимает сам
/// врач. Если услуга убыточна по расходникам, это видно в отчёте по марже —
/// смешивать две разные истории в одной цифре не нужно.
library;

import '../../payments/domain/payment.dart';

/// Выработка одного специалиста за период.
class PerformerEarnings {
  const PerformerEarnings({
    required this.performerId,
    required this.performerName,
    required this.revenue,
    required this.itemsCount,
    required this.percent,
    this.partialRefundChecks = 0,
    this.debtPayments = 0,
  });

  final String performerId;
  final String performerName;

  /// Выручка по услугам, где он исполнитель, за вычетом возвратов: полностью
  /// возвращённый чек не идёт вовсе, частично возвращённый — тем, что
  /// осталось у клиники (см. [retainedItemAmounts]).
  final num revenue;

  /// Сколько его чеков вернули ЧАСТИЧНО. Возврат такого чека разложен по
  /// строкам пропорционально их сумме: документ возврата не говорит, за
  /// какую услугу вернули деньги. У чека с одним исполнителем это точно, у
  /// чека с несколькими — допущение, и экран обязан его назвать, а не
  /// выдать за факт.
  final int partialRefundChecks;

  /// Сколько услуг оказано (с учётом количества в строке, у части
  /// разделённой строки K2 — `PaymentItem.units`) — по ПРЯМЫМ продажам.
  /// Оплаты долгов сюда не входят: долг платят частями, и каждая
  /// часть разложена по строкам счёта (`invoicePaymentItems`) — считать их
  /// услугами значило бы насчитать фиброскан, оплаченный в три приёма,
  /// трижды. Сколько оплат долгов вошло в выработку — [debtPayments].
  final int itemsCount;

  /// Сколько оплат долгов (платежей по счетам) вошло в выработку.
  final int debtPayments;

  /// Ставка в процентах. `null` — ставка не задана.
  final num? percent;

  /// Начислено к выплате. `null`, когда ставки нет.
  ///
  /// Ноль здесь был бы ложью: «ставка не задана» и «ставка ноль» — разные
  /// вещи, и во втором случае врач действительно работает на окладе, а в
  /// первом про него просто забыли.
  num? get accrued {
    final p = percent;
    return p == null ? null : revenue * p / 100;
  }

  bool get hasRate => percent != null;
}

/// Сколько по каждой строке чека [p] осталось у клиники после возвратов.
///
/// ЗАЧЕМ. Возврат был только полным, и выработка просто пропускала
/// возвращённые чеки. С частичными возвратами (документы `payment_refunds`,
/// `refunded_amount` на платеже) пропуск чека целиком недоплатил бы врачу,
/// а учёт чека целиком — переплатил бы за возвращённые деньги.
///
/// Без двойного учёта: сумма возвратов берётся из ОДНОГО места —
/// [Payment.retainedAmount] (`refunded_amount` новой схемы, а у старого
/// полного возврата — весь чек). Это то же правило, что у `refundEventsOf`:
/// статус `refunded` у платежа новой схемы — лишь вывод «вернули всё», и
/// второй раз он не вычитается.
///
/// Остаток делится между строками пропорционально их суммам, с точностью до
/// тыйына; копейка округления уходит в самую крупную строку, чтобы сумма
/// строк совпадала с остатком чека.
List<num> retainedItemAmounts(Payment p) {
  final subs = <num>[for (final i in p.items) i.subtotal];
  if (subs.isEmpty) return subs;
  if (p.isFullyRefunded || p.retainedAmount <= 0) {
    return List<num>.filled(subs.length, 0);
  }
  if (p.refundedTotal <= 0.005 || p.total <= 0) return subs;
  final factor = p.retainedAmount / p.total;
  final sum = subs.fold<num>(0, (a, b) => a + b);
  final target = _tyiyn(sum * factor);
  final out = <num>[for (final s in subs) _tyiyn(s * factor)];
  final diff = _tyiyn(target - out.fold<num>(0, (a, b) => a + b));
  if (diff != 0) {
    var big = 0;
    for (var i = 1; i < subs.length; i++) {
      if (subs[i] > subs[big]) big = i;
    }
    out[big] = _tyiyn(out[big] + diff);
  }
  return out;
}

num _tyiyn(num v) => (v * 100).round() / 100;

/// Считает выработку и начисление по специалистам.
///
/// [payments] — платежи периода. Возвраты вычитаются: врач не заработал на
/// деньгах, которые вернули пациенту, — полностью возвращённый чек не идёт
/// вовсе, частично возвращённый — остатком ([retainedItemAmounts]). Иначе
/// процент платился бы за отменённую услугу.
///
/// Строки без `performer_id` не приписываются никому и в расчёт не попадают —
/// угадывать исполнителя по времени или по кабинету значило бы платить деньги
/// по догадке.
List<PerformerEarnings> earningsByPerformer({
  required List<Payment> payments,
  required num? Function(String performerId) rateOf,
}) {
  final acc = <String, ({String name, num revenue, int count})>{};
  final partial = <String, Set<String>>{};
  final debts = <String, Set<String>>{};
  for (final p in payments) {
    if (p.isFullyRefunded) continue;
    final kept = retainedItemAmounts(p);
    final isPartial = p.isPartiallyRefunded;
    final isDebt = p.isDebtPayment;
    for (var k = 0; k < p.items.length; k++) {
      final item = p.items[k];
      final id = item.performerId;
      if (id == null || id.isEmpty) continue;
      final cur = acc[id];
      acc[id] = (
        name: item.performerName ?? cur?.name ?? id,
        revenue: _tyiyn((cur?.revenue ?? 0) + kept[k]),
        // units, а не qty (перепроверка фазы 4б): часть строки «2 × 900»,
        // разделённой частичной оплатой (K2), — строка с qty 1, и врачу
        // засчитывалась одна услуга из двух. У целых строк units == qty.
        count: (cur?.count ?? 0) + (isDebt ? 0 : item.units),
      );
      if (isPartial) (partial[id] ??= <String>{}).add(p.id);
      if (isDebt) (debts[id] ??= <String>{}).add(p.id);
    }
  }

  final out = <PerformerEarnings>[
    for (final e in acc.entries)
      PerformerEarnings(
        performerId: e.key,
        performerName: e.value.name,
        revenue: e.value.revenue,
        itemsCount: e.value.count,
        percent: rateOf(e.key),
        partialRefundChecks: partial[e.key]?.length ?? 0,
        debtPayments: debts[e.key]?.length ?? 0,
      ),
  ];
  // Самая большая выработка сверху — с неё начинается разговор о выплатах.
  out.sort((a, b) => b.revenue.compareTo(a.revenue));
  return out;
}

/// Начисление, зафиксированное за период (коллекция `payroll_runs`).
///
/// Существование документа означает, что за этот период этому специалисту уже
/// начислено. Идентификатор документа собирается из клиники, специалиста и
/// периода ([payoutDocId]), поэтому повторное начисление физически невозможно:
/// второй раз создать тот же документ Firestore не даст. Это дешевле и
/// надёжнее, чем проверять «а не платили ли уже» запросом.
class PayoutRun {
  const PayoutRun({
    required this.id,
    required this.performerId,
    required this.performerName,
    required this.fromIso,
    required this.toIso,
    required this.revenue,
    required this.percent,
    required this.amount,
    this.paidAt,
    this.paidByName,
  });

  final String id;
  final String performerId;
  final String performerName;

  final String fromIso;
  final String toIso;

  /// Выработка, от которой считали, — сохраняется вместе с начислением.
  ///
  /// Иначе через месяц сумму нельзя объяснить: платежи могли вернуть, ставку
  /// поменять, а расчёт обязан оставаться воспроизводимым.
  final num revenue;
  final num percent;
  final num amount;

  /// Момент выплаты. `null` — начислено, но расход кассы не прошёл.
  ///
  /// Именно по нему экран отличает «выплачено» от «посчитано, но деньги не
  /// ушли»: молчать о втором случае нельзя, иначе врач останется без денег, а
  /// система будет считать период закрытым.
  final DateTime? paidAt;
  final String? paidByName;

  bool get isPaid => paidAt != null;

  String get periodLabel => '$fromIso — $toIso';
}

/// Идентификатор начисления: клиника + специалист + период.
///
/// Одна выплата на «специалист × период» — и это не ограничение интерфейса, а
/// свойство идентификатора: повторное начисление за тот же месяц не пройдёт
/// даже в обход приложения.
String payoutDocId({
  required String clinicId,
  required String performerId,
  required String fromIso,
  required String toIso,
}) => '${clinicId}__${performerId}__${fromIso}_$toIso';

/// Можно ли начислить.
String? validatePayout(PerformerEarnings e) {
  if (!e.hasRate) {
    return 'У специалиста не задана ставка процента — начислять нечего. '
        'Укажите её в разделе «Сотрудники».';
  }
  final p = e.percent!;
  if (p < 0 || p > 100) {
    return 'Ставка должна быть от 0 до 100%.';
  }
  if (e.revenue <= 0) {
    return 'За период нет выработки по этому специалисту.';
  }
  final amount = e.accrued ?? 0;
  if (amount <= 0) {
    return 'Начисление получилось нулевым — проверять нечего.';
  }
  return null;
}

/// Выручка, у позиций которой НЕ указан исполнитель, и число таких чеков.
///
/// Чистая функция ради теста: прежний тест пересчитывал эту сумму своим
/// циклом и потому проверял сам себя, а не код экрана «Выработка». Правила те
/// же, что у [earningsByPerformer]: полностью возвращённые чеки не
/// участвуют, частично возвращённые — остатком ([retainedItemAmounts]),
/// иначе суммы нельзя было бы сложить и сверить с отчётом.
///
/// [debtRevenue]/[debtChecks] — та часть, что пришла ОПЛАТАМИ ДОЛГОВ. У неё
/// другая причина и другое лекарство: специалиста не «забыли выбрать при
/// оплате» (в окне оплаты долга выбора нет), а не указали в самом счёте —
/// или счёт выставлен до того, как исполнитель стал в него попадать.
({num revenue, int checks, num debtRevenue, int debtChecks}) unassignedRevenue(
  List<Payment> payments,
) {
  num revenue = 0;
  num debtRevenue = 0;
  var checks = 0;
  var debtChecks = 0;
  for (final p in payments) {
    if (p.isFullyRefunded) continue;
    final kept = retainedItemAmounts(p);
    var any = false;
    for (var k = 0; k < p.items.length; k++) {
      final id = p.items[k].performerId;
      if (id == null || id.isEmpty) {
        revenue = _tyiyn(revenue + kept[k]);
        if (p.isDebtPayment) debtRevenue = _tyiyn(debtRevenue + kept[k]);
        any = true;
      }
    }
    if (any) {
      checks++;
      if (p.isDebtPayment) debtChecks++;
    }
  }
  return (
    revenue: revenue,
    checks: checks,
    debtRevenue: debtRevenue,
    debtChecks: debtChecks,
  );
}

/// Пояснение к выручке без исполнителя на экране «Выработка».
///
/// Раньше экран всегда писал «при оплате специалист не был выбран» — и для
/// оплат долгов это неправда: в окне оплаты долга выбора специалиста нет
/// вовсе, исполнитель берётся из строк счёта. [debtRevenue]/[debtChecks] —
/// часть, пришедшая оплатами долгов (см. [unassignedRevenue]); `null` —
/// разбивка неизвестна, и текст называет обе причины, не выбирая за
/// руководителя. [nobodyAssigned] — у периода нет ни одной услуги с
/// исполнителем (текст вместо пустого списка).
String unassignedRevenueNote({
  required num revenue,
  required int checks,
  num? debtRevenue,
  int? debtChecks,
  bool nobodyAssigned = false,
  required String Function(num) money,
}) {
  final debtKnown = debtRevenue != null && debtChecks != null;
  final debtPart = debtKnown && debtChecks > 0 && debtRevenue > 0;
  final allDebt = debtPart && debtChecks == checks;
  final String why;
  if (!debtKnown) {
    why =
        'специалист не был выбран при оплате в Кассе или не указан в счёте, '
        'по которому оплачен долг';
  } else if (allDebt) {
    why = 'это оплаты долгов по счетам, где специалист не указан';
  } else if (debtPart) {
    why =
        'из них ${money(debtRevenue)} в ${_inChecks(debtChecks)} — оплаты долгов '
        'по счетам, где специалист не указан; остальное — оплаты, при которых '
        'специалист не был выбран';
  } else {
    why = 'при оплате специалист не был выбран';
  }
  final how =
      'Специалист указывается в окне платежа («Кто оказал услуги») — и при '
      '«Провести», и при «В долг»: тогда оплаты долга по такому счёту тоже '
      'зачтутся ему.';
  if (nobodyAssigned) {
    return 'Ни у одной услуги периода не указан исполнитель. Выручка за '
        'период — ${money(revenue)} (чеков: $checks), но кому её зачесть, '
        'система не знает: $why. $how';
  }
  return 'Без исполнителя: ${money(revenue)} в ${_inChecks(checks)} — $why. Эта '
      'выручка никому не зачтена, и суммы выше её НЕ включают. $how';
}

/// «в 1 чеке», «в 21 чеке», но «в 2 чеках», «в 11 чеках» — предложный
/// падеж после «в». Раньше было всегда «чеках», и плашка «Выработки»
/// писала «в 1 чеках».
String _inChecks(int n) =>
    '$n ${n % 10 == 1 && n % 100 != 11 ? 'чеке' : 'чеках'}';

/// Статья расхода, которой проводятся выплаты процента.
///
/// Отдельная и фиксированная: иначе выплаты растворятся среди «прочего», и
/// в отчёте по расходам нельзя будет отделить зарплату от аренды. Правило
/// выплаты (`payrollPayout` в firestore.rules) сверяет статью ровно с этой
/// строкой.
const String kPayrollExpenseCategory = 'Зарплата (процент)';
