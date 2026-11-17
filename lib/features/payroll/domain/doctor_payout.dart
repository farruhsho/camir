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
  });

  final String performerId;
  final String performerName;

  /// Выручка по услугам, где он исполнитель, за вычетом возвращённых чеков.
  final num revenue;

  /// Сколько услуг оказано (с учётом количества в строке).
  final int itemsCount;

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

/// Считает выработку и начисление по специалистам.
///
/// [payments] — платежи периода. Возвращённые НЕ учитываются: врач не заработал
/// на чеке, деньги по которому вернули пациенту. Иначе процент платился бы за
/// отменённую услугу.
///
/// Строки без `performer_id` не приписываются никому и в расчёт не попадают —
/// угадывать исполнителя по времени или по кабинету значило бы платить деньги
/// по догадке.
List<PerformerEarnings> earningsByPerformer({
  required List<Payment> payments,
  required num? Function(String performerId) rateOf,
}) {
  final acc = <String, ({String name, num revenue, int count})>{};
  for (final p in payments) {
    if (p.isRefunded) continue;
    for (final item in p.items) {
      final id = item.performerId;
      if (id == null || id.isEmpty) continue;
      final cur = acc[id];
      acc[id] = (
        name: item.performerName ?? cur?.name ?? id,
        revenue: (cur?.revenue ?? 0) + item.subtotal,
        count: (cur?.count ?? 0) + item.qty,
      );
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
/// же, что у [earningsByPerformer]: возвращённые чеки не участвуют, иначе
/// суммы нельзя было бы сложить и сверить с отчётом.
({num revenue, int checks}) unassignedRevenue(List<Payment> payments) {
  num revenue = 0;
  var checks = 0;
  for (final p in payments) {
    if (p.isRefunded) continue;
    var any = false;
    for (final i in p.items) {
      final id = i.performerId;
      if (id == null || id.isEmpty) {
        revenue += i.subtotal;
        any = true;
      }
    }
    if (any) checks++;
  }
  return (revenue: revenue, checks: checks);
}
