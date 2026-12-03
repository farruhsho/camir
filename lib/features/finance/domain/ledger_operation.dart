import '../../payments/domain/payment.dart';

/// Вид операции в расшифровке «Финансов».
enum LedgerOpType {
  /// Прямая продажа: платёж без счёта. Деньги пришли и начислено.
  sale,

  /// Оплата долга по счёту: деньги пришли, начисление было раньше — счётом.
  debtPayment,

  /// Возврат денег пациенту (полный или частичный).
  refund,

  /// Счёт, выставленный в долг: начислено, денег ещё нет.
  invoice,

  /// Расход кассы по статье.
  expense,

  /// Изъятие наличных (инкассация) — перемещение, не затрата.
  withdrawal,

  /// Внесение наличных в ящик (размен).
  deposit,

  /// Корректировка остатка в плюс.
  correctionIn,

  /// Корректировка остатка в минус.
  correctionOut,
}

const Map<LedgerOpType, String> kLedgerOpTypeLabels = <LedgerOpType, String>{
  LedgerOpType.sale: 'Оплата',
  LedgerOpType.debtPayment: 'Оплата долга',
  LedgerOpType.refund: 'Возврат',
  LedgerOpType.invoice: 'Счёт в долг',
  LedgerOpType.expense: 'Расход',
  LedgerOpType.withdrawal: 'Изъятие',
  LedgerOpType.deposit: 'Внесение',
  LedgerOpType.correctionIn: 'Корректировка +',
  LedgerOpType.correctionOut: 'Корректировка −',
};

/// Одна строка расшифровки: что, когда, сколько, каким способом, кто, по
/// какому пациенту — и ссылка на документ ([collection]/[docId]).
///
/// Расшифровка и итоги разрезов строятся из ОДНОГО списка операций одной и
/// той же функцией отнесения к срезу: поэтому сумма строк расшифровки всегда
/// равна столбцу графика, по которому нажали. Раньше графики считались
/// отдельно от таблиц, и «клик по столбцу» показал бы другие числа.
class LedgerOperation {
  const LedgerOperation({
    required this.type,
    required this.day,
    required this.amount,
    required this.collection,
    required this.docId,
    this.amounts = MethodAmounts.zero,
    this.at,
    this.patientId,
    this.patientName,
    this.by,
    this.shiftId,
    this.shiftInferred = false,
    this.clinicId,
    this.category,
    this.note,
    this.voided = false,
    this.voidReason,
    this.isOverride = false,
    this.legacy = false,
    this.items = const <PaymentItem>[],
    this.paymentId,
    this.sliceAmount,
    this.sliceAmounts,
    this.sliceQty,
  });

  final LedgerOpType type;

  /// День операции `YYYY-MM-DD` (день платежа, возврата, счёта, расхода).
  final String day;

  /// Момент операции (серверное время), если известен.
  final DateTime? at;

  /// Сумма документа целиком (положительная).
  final num amount;

  /// Сумма по способам. У счёта — пусто: счёт не деньги.
  final MethodAmounts amounts;

  final String? patientId;
  final String? patientName;

  /// Автор операции (uid): кассир платежа, оформивший возврат, автор расхода.
  final String? by;

  /// Смена, к которой операция отнесена; `null` — вне смены.
  final String? shiftId;

  /// Смена определена по времени операции (у документа нет ссылки на смену),
  /// а не ссылкой — показывается с оговоркой.
  final bool shiftInferred;

  final String? clinicId;

  /// Статья расхода.
  final String? category;

  /// Комментарий: состав чека, причина возврата, описание расхода.
  final String? note;

  /// Погашено (сторно расхода/изъятия, аннулированный счёт): видно, но в
  /// итоги не входит.
  final bool voided;
  final String? voidReason;

  /// Проведено вне смены по праву `cash.override`.
  final bool isOverride;

  /// Старый возврат без документа возврата.
  final bool legacy;

  /// Строки чека или счёта — для разрезов по услугам и исполнителям.
  final List<PaymentItem> items;

  /// Платёж, к которому относится возврат (для перехода к чеку).
  final String? paymentId;

  /// Доля операции в срезе (часть платежа по одной услуге или способу).
  /// `null` — операция входит в срез целиком.
  final num? sliceAmount;
  final MethodAmounts? sliceAmounts;

  /// Количество услуг в доле (для разрезов по услугам).
  final int? sliceQty;

  String get typeLabel => kLedgerOpTypeLabels[type]!;

  /// Сумма в срезе.
  num get effectiveAmount => sliceAmount ?? amount;

  /// Способы в срезе.
  MethodAmounts get effectiveAmounts => sliceAmounts ?? amounts;

  /// Участвует ли в итогах.
  bool get counts => !voided;

  /// Деньги пришли.
  bool get isIncome =>
      type == LedgerOpType.sale || type == LedgerOpType.debtPayment;

  /// Подпись способа: «Наличные», «Наличные+Карта», «—» у счёта.
  String get methodLabel {
    final parts = effectiveAmounts.toBreakdown().keys.toList();
    if (parts.isEmpty) return '—';
    return parts
        .map(
          (m) => m == kPayUnknownMethod
              ? kPayUnknownLabel
              : (kPayMethodLabels[m] ?? m),
        )
        .join('+');
  }

  /// Та же операция как доля среза.
  LedgerOperation slice({
    required num amount,
    MethodAmounts? amounts,
    int? qty,
  }) => LedgerOperation(
    type: type,
    day: day,
    amount: this.amount,
    collection: collection,
    docId: docId,
    amounts: this.amounts,
    at: at,
    patientId: patientId,
    patientName: patientName,
    by: by,
    shiftId: shiftId,
    shiftInferred: shiftInferred,
    clinicId: clinicId,
    category: category,
    note: note,
    voided: voided,
    voidReason: voidReason,
    isOverride: isOverride,
    legacy: legacy,
    items: items,
    paymentId: paymentId,
    sliceAmount: amount,
    sliceAmounts: amounts,
    sliceQty: qty,
  );

  /// Коллекция документа-источника.
  final String collection;

  /// id документа-источника.
  final String docId;
}

/// Расшифровка среза: операции и их итоги.
class Drilldown {
  const Drilldown({required this.title, required this.operations});

  /// Подпись среза: «02.12.2026», «Карта», «Фиброскан», «Смена 01.12».
  final String title;

  /// Операции среза, самые свежие сверху. Погашенные включены (их рисуют
  /// перечёркнутыми), но в итоги ниже не входят.
  final List<LedgerOperation> operations;

  num _sum(bool Function(LedgerOperation o) test) => operations
      .where((o) => o.counts && test(o))
      .fold<num>(0, (s, o) => s + o.effectiveAmount);

  /// Поступило (оплаты и оплаты долгов).
  num get received => _sum((o) => o.isIncome);

  /// Возвраты.
  num get refunds => _sum((o) => o.type == LedgerOpType.refund);

  /// Чистые поступления.
  num get net => received - refunds;

  /// Расходы.
  num get expenses => _sum((o) => o.type == LedgerOpType.expense);

  /// Начислено: прямые продажи и счета в долг.
  num get accrued => _sum(
    (o) => o.type == LedgerOpType.sale || o.type == LedgerOpType.invoice,
  );

  /// Изъятия.
  num get withdrawals => _sum((o) => o.type == LedgerOpType.withdrawal);

  int get count => operations.length;
  int get voidedCount => operations.where((o) => o.voided).length;
}
