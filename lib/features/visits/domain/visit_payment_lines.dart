/// Строки платежа за посещение — ОДИН источник для всех, кто оплачивает
/// приём (окно оплаты Регистратуры, «Зарегистрировать и оплатить», журнал
/// посещений).
///
/// ЗАЧЕМ ОТДЕЛЬНО. Раньше строка платежа собиралась прямо в экране
/// Регистратуры: одна услуга — одна строка. Посещение из нескольких услуг
/// должно платиться ОДНИМ платежом со строкой на каждую услугу (иначе чек
/// не совпадает с тем, что записали, а выручка по услугам схлопывается в
/// одну «сводку»). Второй экран, который оплачивает приём, собирал бы строки
/// своей копией — и копии разошлись бы на первой правке.
library;

import '../../../core/utils/formatters.dart';
import '../../payments/domain/payment.dart';
import 'visit.dart';

/// Строки посещения нельзя оплатить — с готовым текстом: `toString()` — само
/// сообщение, без «Bad state:», которое `StateError` вывел бы кассиру.
class VisitLinesException implements Exception {
  const VisitLinesException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Почему посещение [v] нельзя оплатить строками (`null` — можно).
///
/// Только для посещения со строками: у прежнего приёма с одной услугой
/// проверки те же, что и раньше (цена приёма — в экране оплаты).
///
/// * часть строк не читается — состав неизвестен, и платёж без них взял бы
///   не ту сумму;
/// * итог строк не равен цене посещения — правила сравнивают платёж с
///   `service_price` (`paysBack`), а чек обязан совпасть со строками. Такое
///   посещение записано с ошибкой: его отменяют и записывают заново, а не
///   «подгоняют» сумму у окна.
String? visitLinesProblem(Visit v) {
  if (!v.hasItems) return null;
  if (v.itemsUnreadable > 0) {
    return 'Часть услуг посещения не читается (${v.itemsUnreadable}) — '
        'состав неизвестен, и оплату строками провести нельзя. Отмените '
        'посещение с причиной «ошибка записи» и запишите пациента заново.';
  }
  final list = v.items ?? const <VisitItem>[];
  if (list.isEmpty) {
    return 'В посещении нет ни одной услуги — оплачивать нечего. Отмените '
        'его и запишите пациента заново.';
  }
  final total = visitItemsTotal(list);
  final price = v.servicePrice;
  if (price == null || !sameMoney(total, price)) {
    final p = price == null ? 'не указана' : formatMoney(price.toString());
    return 'Сумма услуг посещения (${formatMoney(total.toString())}) не '
        'совпадает с его ценой ($p) — посещение записано с ошибкой. Отмените '
        'его с причиной «ошибка записи» и запишите пациента заново.';
  }
  return null;
}

/// Строки платежа за посещение [v] — с исполнителем [performerId] на
/// каждой.
///
/// * Прежний приём — ОДНА строка, ровно как раньше: `service_id` из приёма
///   (без него выручка по услугам считалась бы совпадением названий), цена
///   приёма, название услуги или «Приём».
/// * Посещение со строками — строка на каждую услугу: её `service_id`,
///   название, цена одной единицы и количество, без скидки. Итог платежа
///   (`gross_total`) равен цене посещения — `paysBack` в правилах не
///   меняется.
///
/// Бросает [VisitLinesException] с текстом [visitLinesProblem], если строки
/// оплатить нельзя: экран проверяет это до окна оплаты, здесь — последний
/// рубеж.
List<PaymentItem> visitPaymentItems(
  Visit v, {
  String? performerId,
  String? performerName,
}) {
  if (!v.hasItems) {
    return <PaymentItem>[
      PaymentItem(
        serviceId: v.serviceId,
        service: v.serviceName ?? 'Приём',
        price: v.servicePrice ?? 0,
        performerId: performerId,
        performerName: performerName,
      ),
    ];
  }
  final problem = visitLinesProblem(v);
  if (problem != null) throw VisitLinesException(problem);
  return <PaymentItem>[
    for (final it in v.items!)
      PaymentItem(
        serviceId: it.serviceId,
        service: it.name,
        price: it.price,
        qty: it.qty,
        performerId: performerId,
        performerName: performerName,
      ),
  ];
}
