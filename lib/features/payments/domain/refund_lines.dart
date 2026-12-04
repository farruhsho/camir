/// Возврат по строкам платежа и отмена назначений возвращённых строк (фаза
/// 4б «Ибн Сина», K1).
///
/// ЗАЧЕМ. Посещение «Ибн Сина» — несколько анализов одним платежом. Пациент
/// отказывается от одного («Глюкозу не надо»), и деньги за него возвращают.
/// Раньше возврат знал только СУММУ: какие анализы возвращены, не было
/// записано нигде, назначение в лабораторию оставалось, лаборант брал кровь
/// на анализ, за который пациенту уже отдали деньги. Теперь:
///  * документ возврата несёт `items[]` — какие строки платежа и сколько
///    ([RefundLine]); сумма возврата равна сумме строк;
///  * назначения возвращённых строк, материал по которым ещё НЕ взят, тем
///    же действием отменяются с причиной «Возврат оплаты: <причина>»;
///    взятые и в работе — НЕ отменяются: это решает лаборатория, и экран
///    говорит это словами.
///
/// Всё здесь — чистые функции: проверяет тест, а экран показывает.
///
/// Граница денег — по-прежнему правила `payment_refunds` (сумма не больше
/// оставшегося, по способам); строки — пояснение к сумме, которое сверяет
/// клиент: правила без циклов сумму строк не пересчитают.
library;

import '../../../core/utils/formatters.dart';
import '../../orders/domain/lab_order.dart';
import 'payment.dart';

/// Строка возврата: какая строка платежа и сколько.
class RefundLine {
  const RefundLine({
    required this.lineIndex,
    required this.serviceId,
    required this.name,
    required this.qty,
    required this.amount,
  });

  /// Индекс строки в `items` платежа.
  final int lineIndex;
  final String? serviceId;
  final String name;

  /// Сколько единиц строки возвращено.
  final int qty;

  /// Сколько денег за них возвращено (после скидки строки).
  final num amount;

  /// Ключи — контракт K1 (`payment_refunds.items[]`).
  Map<String, dynamic> toMap() => <String, dynamic>{
    'line_index': lineIndex,
    'service_id': ?serviceId,
    'name': name,
    'qty': qty,
    'amount': amount,
  };

  /// `null` — строка не читается.
  static RefundLine? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final i = raw['line_index'];
    final q = raw['qty'];
    final a = raw['amount'];
    if (i is! int || q is! int || a is! num) return null;
    final sid = raw['service_id'];
    return RefundLine(
      lineIndex: i,
      serviceId: sid is String && sid.isNotEmpty ? sid : null,
      name: raw['name']?.toString() ?? '',
      qty: q,
      amount: a,
    );
  }
}

/// Строки прежних возвратов платежа: `null` у возврата без строк (возврат
/// суммой, оформленный до фазы 4б или в «Цадмир»).
typedef PreviousRefundLines = List<List<RefundLine>?>;

/// Состояние строки платежа для возврата.
class LineRefundState {
  const LineRefundState({
    required this.lineIndex,
    required this.item,
    required this.refundedQty,
    required this.refundedAmount,
  });

  final int lineIndex;
  final PaymentItem item;
  final int refundedQty;
  final num refundedAmount;

  int get leftQty => item.qty - refundedQty;

  /// Часть строки посещения, разделённой частичной оплатой (K2,
  /// `PaymentItem.isPart`), — по строке не возвращается
  /// ([kLineRefundPartLine]).
  bool get isPart => item.isPart;
  num get leftAmount => _money(item.subtotal - refundedAmount);

  /// Сколько вернуть за [qty] единиц: по цене единицы после скидки строки;
  /// последние единицы — ровно остаток строки (без накопленного округления).
  num amountFor(int qty) {
    if (qty <= 0) return 0;
    if (qty >= leftQty) return leftAmount;
    return _money(item.subtotal / item.qty * qty);
  }
}

num _money(num v) => (v * 100).round() / 100;

/// Почему вернуть по строкам нельзя (`null` — можно).
const String kLineRefundUnknownPrevious =
    'По этому платежу уже был возврат СУММОЙ, без указания строк: какие '
    'услуги возвращены, неизвестно, и вернуть по строкам нельзя. Верните '
    'суммой — выбор строк здесь недоступен.';

/// Строки этого платежа вернули на другом рабочем месте, пока окно
/// возврата было открыто.
const String kLineRefundStale =
    'Эти строки платежа уже возвращали на другом месте, пока окно было '
    'открыто, — откройте окно возврата заново.';

/// Строки прежних возвратов не покрывают сумму, уже возвращённую по
/// платежу.
///
/// Причин две, и текст называет обе (перепроверка фазы 4б): часть
/// документов возврата не дочиталась — или между чтением платежа и чтением
/// прежних строк на другом месте оформили ещё один возврат. Прежний текст
/// («не все прочитаны») называл только первую, и кассир искал сбой связи
/// там, где был чужой возврат. Отказ тот же: какие строки свободны,
/// неизвестно.
const String kLineRefundHistoryMismatch =
    'Прежние возвраты этого платежа изменились или прочитаны не все: какие '
    'строки ещё свободны, неизвестно. Закройте окно и откройте возврат '
    'заново — или верните суммой.';

/// Часть строки посещения, разделённой частичной оплатой (K2), по строке не
/// возвращается.
const String kLineRefundPartLine =
    'по строке не возвращается: это часть строки, остаток этой услуги — в '
    'счёте на долг (назначение отменилось бы, а счёт требовал бы оплатить '
    'другую часть той же услуги). Верните суммой, а счёт поправьте в '
    '«Долгах».';

/// Возврат по строкам доступен: платёж из нескольких строк.
bool lineRefundApplies(Payment p) => p.items.length > 1;

/// Состояние строк платежа [p] с учётом прежних возвратов [previous] —
/// или `null`, если среди прежних есть возврат без строк (тогда какие
/// строки возвращены, неизвестно: «0 возвращено» было бы догадкой).
///
/// Строка прежнего возврата с индексом вне платежа — тоже «неизвестно».
List<LineRefundState>? lineRefundStates(
  Payment p,
  PreviousRefundLines previous,
) {
  final qty = List<int>.filled(p.items.length, 0);
  final amount = List<num>.filled(p.items.length, 0);
  for (final r in previous) {
    if (r == null) return null;
    for (final l in r) {
      if (l.lineIndex < 0 || l.lineIndex >= p.items.length) return null;
      qty[l.lineIndex] += l.qty;
      amount[l.lineIndex] += l.amount;
    }
  }
  return <LineRefundState>[
    for (var i = 0; i < p.items.length; i++)
      LineRefundState(
        lineIndex: i,
        item: p.items[i],
        refundedQty: qty[i],
        refundedAmount: amount[i],
      ),
  ];
}

/// Строки возврата по выбору [picks] (индекс строки → сколько единиц).
/// Нулевые выборы пропускаются. Бросает [ArgumentError] на выбор больше
/// остатка строки — окно такой не пропускает ([refundLinesProblem]).
List<RefundLine> planRefundLines(
  List<LineRefundState> states,
  Map<int, int> picks,
) {
  final out = <RefundLine>[];
  for (final s in states) {
    final q = picks[s.lineIndex] ?? 0;
    if (q <= 0) continue;
    if (q > s.leftQty) {
      throw ArgumentError.value(q, 'qty', 'больше остатка строки');
    }
    out.add(
      RefundLine(
        lineIndex: s.lineIndex,
        serviceId: s.item.serviceId,
        name: s.item.service,
        qty: q,
        amount: s.amountFor(q),
      ),
    );
  }
  return out;
}

/// Сумма строк возврата.
num refundLinesTotal(Iterable<RefundLine> lines) =>
    _money(lines.fold<num>(0, (s, l) => s + l.amount));

/// Что не так с выбором строк (`null` — годится; пустой выбор — тоже
/// `null`: тогда возврат суммой, как раньше).
String? refundLinesProblem(List<LineRefundState> states, Map<int, int> picks) {
  for (final s in states) {
    final q = picks[s.lineIndex] ?? 0;
    if (q < 0) return 'Количество — не меньше нуля.';
    if (q > 0 && s.isPart) return '«${s.item.service}» $kLineRefundPartLine';
    if (q > s.leftQty) {
      return '«${s.item.service}»: вернуть можно не больше ${s.leftQty}.';
    }
  }
  return null;
}

/// Строки возврата не из этого платежа (индекс вне строк, ноль или одна
/// строка дважды).
const String kRefundLinesNotOfPayment =
    'Строки возврата не совпадают со строками платежа — обновите данные и '
    'выберите заново.';

/// Последняя сверка строк возврата [picked] перед записью — `null`: годится,
/// иначе текст отказа.
///
/// ЗАЧЕМ (ревью фазы 4б). Окно возврата читает прежние строки ОДИН раз, при
/// открытии ([lineRefundStates] по `RefundsRepository.refundedLines`). Пока
/// оно открыто, ту же строку могли вернуть на другом рабочем месте. Запись
/// перечитывала с сервера платёж и сумму возвратов, а строки сверяла только с
/// самим платежом (`qty ≤ qty строки`) — и уже возвращённая «Глюкоза»
/// возвращалась второй раз: деньги за строку уходили дважды, а другие
/// строки оставались «оплаченными» с назначениями. Правила строки не
/// пересчитывают (циклов нет), поэтому сверка — здесь, по СВЕЖИМ [payment]
/// и [previous] с сервера. Возврат, записанный уже ПОСЛЕ этого чтения,
/// отклоняет правило платежа: `refunded_amount` пишется явным числом и
/// сверяется с прежним + сумма (`refundUpdate`).
///
/// Отказ, а не догадка, и когда прежние строки неизвестны: возврат суммой
/// без строк ([kLineRefundUnknownPrevious]) или строки прежних возвратов не
/// покрывают сумму, уже возвращённую по платежу
/// ([kLineRefundHistoryMismatch]: часть документов не дочиталась или между
/// чтениями платежа и строк прошёл чужой возврат).
String? refundLinesFreshProblem({
  required Payment payment,
  required PreviousRefundLines previous,
  required List<RefundLine> picked,
}) {
  final states = lineRefundStates(payment, previous);
  if (states == null) return kLineRefundUnknownPrevious;
  final before = _money(
    previous.fold<num>(0, (s, r) => s + refundLinesTotal(r ?? const [])),
  );
  if (!sameMoney(before, payment.refundedTotal)) {
    return kLineRefundHistoryMismatch;
  }
  final seen = <int>{};
  for (final l in picked) {
    if (l.lineIndex < 0 ||
        l.lineIndex >= states.length ||
        l.qty <= 0 ||
        !seen.add(l.lineIndex)) {
      return kRefundLinesNotOfPayment;
    }
    final s = states[l.lineIndex];
    if (s.isPart) return '«${s.item.service}» $kLineRefundPartLine';
    if (l.qty > s.leftQty || !sameMoney(l.amount, s.amountFor(l.qty))) {
      return kLineRefundStale;
    }
  }
  return null;
}

/// Сумма по способам должна совпасть с суммой выбранных строк.
String refundLinesMismatchText(num lines) =>
    'Сумма по способам должна равняться сумме выбранных строк: '
    '${formatMoney(lines.toString())}.';

// ─────────────────────────────────────────────────────────────────────────────
// Назначения возвращённых строк
// ─────────────────────────────────────────────────────────────────────────────

/// Что сделать с назначениями лаборатории после возврата строк.
class RefundOrdersPlan {
  const RefundOrdersPlan({
    required this.toCancel,
    required this.kept,
    required this.reason,
    this.refundLineOf = const <String, int>{},
  });

  /// Назначения «назначено» (материал не взят) — отменить с [reason].
  final List<LabOrder> toCancel;

  /// Для каждого назначения из [toCancel] (по id) — номер строки в
  /// `items` ДОКУМЕНТА ВОЗВРАТА (не платежа), услуга которой — услуга
  /// назначения: правило отмены возвратом (`orderRefundCancelOk`) сверяет
  /// по ней, что возвращена именно эта услуга этого посещения.
  final Map<String, int> refundLineOf;

  /// Назначения возвращённых строк, материал по которым уже взят (или идёт
  /// исследование, или есть результат), — НЕ отменяются автоматически.
  final List<LabOrder> kept;

  /// Причина отмены: «Возврат оплаты: <причина возврата>».
  final String reason;

  bool get isEmpty => toCancel.isEmpty && kept.isEmpty;
}

/// Причина отмены назначения возвратом.
String refundCancelReason(String refundReason) =>
    'Возврат оплаты: ${refundReason.trim()}';

/// Назначения посещения [visitId] из [orders], которые относятся к
/// возвращённым строкам [lines].
///
/// Назначения рождаются по ОДНОМУ на вид анализа и на единицу количества
/// строки (`visit_lab_orders.dart`). Поэтому на каждую возвращённую строку
/// услуги `s` и количество `q` — по `q` назначений каждого вида этой услуги:
/// сначала те, где материал не взят (их отменяем), а если таких не хватает
/// — взятые (их только называем). Уже отменённые не считаются: их
/// отменили прежним возвратом или руками.
RefundOrdersPlan planRefundOrderCancels({
  required String visitId,
  required List<LabOrder> orders,
  required List<RefundLine> lines,
  required String refundReason,
}) {
  final pool = <LabOrder>[
    for (final o in orders)
      if (o.visitId == visitId && o.status != kOrderCancelled) o,
  ];
  final cancel = <LabOrder>[];
  final kept = <LabOrder>[];
  final lineOf = <String, int>{};
  for (final (pos, l) in lines.indexed) {
    final sid = l.serviceId;
    if (sid == null) continue;
    final mine = pool.where((o) => o.serviceId == sid).toList();
    final byKind = <String, List<LabOrder>>{};
    for (final o in mine) {
      final k = o.analysisTypeId ?? o.analysisTypeName;
      byKind.putIfAbsent(k, () => <LabOrder>[]).add(o);
    }
    for (final group in byKind.values) {
      final open = group.where((o) => o.status == kOrderOrdered).toList();
      final taken = group.where((o) => o.status != kOrderOrdered).toList();
      var need = l.qty;
      for (final o in open) {
        if (need == 0) break;
        cancel.add(o);
        lineOf[o.id] = pos;
        pool.remove(o);
        need--;
      }
      for (final o in taken) {
        if (need == 0) break;
        kept.add(o);
        pool.remove(o);
        need--;
      }
    }
  }
  return RefundOrdersPlan(
    toCancel: cancel,
    kept: kept,
    reason: refundCancelReason(refundReason),
    refundLineOf: lineOf,
  );
}

/// Слова о взятом материале: такое назначение не отменяется само.
const String kRefundOrderKeptText =
    'материал уже взят — назначение не отменено, решает лаборатория';

/// Итог отмены назначений после возврата — словами для кассира и
/// лаборатории.
///
/// [cancelled] — отменено; [failed] — отменить не удалось (с причиной);
/// [blocked] — отменять не стали вовсе (нет права, назначения не
/// прочитаны) — с причиной.
String refundOrdersSummary({
  required RefundOrdersPlan plan,
  List<LabOrder> cancelled = const <LabOrder>[],
  List<LabOrder> failed = const <LabOrder>[],
  String? failedReason,
  String? blocked,
}) {
  String names(Iterable<LabOrder> os) =>
      os.map((o) => o.analysisTypeName).join(', ');
  final parts = <String>[];
  if (blocked != null) {
    parts.add(
      'Назначения лаборатории по возвращённым строкам НЕ отменены: $blocked. '
      'Сообщите в лабораторию'
      '${plan.toCancel.isEmpty ? '.' : ': ${names(plan.toCancel)}.'}',
    );
  } else {
    if (cancelled.isNotEmpty) {
      parts.add(
        'Отменено назначений лаборатории: ${cancelled.length} '
        '(${names(cancelled)}) — причина «${plan.reason}».',
      );
    }
    if (failed.isNotEmpty) {
      parts.add(
        'НЕ удалось отменить: ${names(failed)}'
        '${failedReason == null ? '' : ' — $failedReason'}. Сообщите в '
        'лабораторию.',
      );
    }
  }
  if (plan.kept.isNotEmpty) {
    parts.add('${names(plan.kept)}: $kRefundOrderKeptText.');
  }
  if (parts.isEmpty) {
    return 'Назначений лаборатории по возвращённым строкам нет.';
  }
  return parts.join('\n');
}
