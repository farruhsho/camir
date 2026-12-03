/// Чистая логика экранов кассы: разбор полей, проверки диалогов, строки
/// отчёта смены, тексты состояния кассы.
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ ВИДЖЕТОВ. Раньше расхождение при закрытии смены, лимит
/// возврата и обязательность причины жили внутри `build()` диалогов, и
/// проверить их можно было только руками у кассы. Ошибка в такой проверке —
/// это недостача, записанная навсегда, или возврат наличными за оплату
/// картой. Здесь всё это — функции без Flutter и без Firestore, и каждая
/// покрыта тестом (`test/cash_ui_logic_test.dart`).
///
/// Числа — только из домена: ожидаемый остаток считает `ShiftReport`
/// (одна формула), лимиты возврата — `refundableByMethod`/`validateRefund`,
/// причины — константы домена. Здесь их лишь склеивают с вводом.
library;

import '../../../core/utils/date_range.dart';
import '../../finance/domain/cash_adjustment.dart';
import '../../finance/domain/cash_register.dart';
import '../../finance/domain/finance_ledger.dart';
import '../../finance/domain/ledger_operation.dart';
import '../../finance/domain/payment_refund.dart';
import '../../finance/domain/shift_report.dart';
import '../application/cash_availability.dart';
import '../data/cash_docs.dart'
    show kWithdrawalReasonMinLength, moneyText, validateShiftClose;
import '../domain/cash_expense.dart' show validateVoidReason;
import '../domain/cash_shift.dart';
import '../domain/payment.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Ввод
// ─────────────────────────────────────────────────────────────────────────────

/// Сумма из поля ввода: «1 200,50» → 1200.5. Пусто или мусор — `null`
/// (не ноль: «не ввели» и «ввели 0» — разные вещи, и пересчёт ящика «0»
/// — законный ответ, а пустое поле — нет).
num? parseMoneyInput(String? text) {
  final t = (text ?? '').replaceAll(RegExp(r'[\s  ]'), '').replaceAll(',', '.');
  if (t.isEmpty) return null;
  final v = num.tryParse(t);
  if (v == null || v.isNaN || v.isInfinite) return null;
  return v;
}

/// Отказ суммы точнее тыйына.
const String kMoneyDecimalsMessage =
    'Сумма указывается с точностью до тыйына — не больше двух знаков после '
    'запятой (например, 1250,50).';

/// Ошибка точности суммы из поля ввода — или `null`, если её нет (пустое
/// поле и мусор — тоже `null`: о них говорит своя проверка).
///
/// ЗАЧЕМ. [parseMoneyInput] принимает любое число знаков, а денег мельче
/// тыйына не бывает. Оплата долга «100,555» молча округлялась до тыйына в
/// строках платежа и расходилась с введённой суммой, а «0,001» давала
/// платёж без единой строки — кассир читал «В чеке нет ни одной услуги.».
/// Нули в конце («100,500») — это те же тыйыны, их не считаем.
String? moneyDecimalsError(String? text) {
  final v = parseMoneyInput(text);
  if (v == null) return null;
  final t = (text ?? '').replaceAll(RegExp(r'[\s  ]'), '').replaceAll(',', '.');
  final m = RegExp(r'^[+-]?\d*\.(\d*)$').firstMatch(t);
  if (m != null) {
    final frac = m.group(1)!.replaceFirst(RegExp(r'0+$'), '');
    return frac.length > 2 ? kMoneyDecimalsMessage : null;
  }
  if (!t.contains('.') && !t.toLowerCase().contains('e')) return null;
  // Запись с порядком («1e-3»): сверяем само число с тыйынами.
  final cents = v * 100;
  return (cents - cents.round()).abs() > 1e-6 ? kMoneyDecimalsMessage : null;
}

/// Сумма для подстановки в поле: целые — без «.0», иначе два знака.
String moneyInputText(num v) => moneyText(v);

/// Деньги для экрана: «1 200 сом»; со знаком — «+1 200 сом» / «−300 сом»
/// (знак минус, а не дефис).
String cashMoney(num v) {
  final r = (v * 100).round() / 100;
  final abs = _group(r.abs());
  return r < 0 ? '−$abs сом' : '$abs сом';
}

String cashMoneySigned(num v) {
  final r = (v * 100).round() / 100;
  if (r > 0) return '+${_group(r)} сом';
  if (r < 0) return '−${_group(r.abs())} сом';
  return '0 сом';
}

String _group(num v) {
  final whole = v.truncate();
  final frac = ((v - whole) * 100).round();
  final digits = whole.toString();
  final buf = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buf.write(' ');
    buf.write(digits[i]);
  }
  if (frac != 0) buf.write(',${frac.toString().padLeft(2, '0')}');
  return buf.toString();
}

/// Русское число с существительным: 1 чек, 2 чека, 5 чеков.
String ruPlural(int n, String one, String few, String many) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return one;
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
  return many;
}

// ─────────────────────────────────────────────────────────────────────────────
// Исключение «без смены»
// ─────────────────────────────────────────────────────────────────────────────

/// Причина исключения «без смены» (право `cash.override`): `null` — годится.
///
/// Та же планка, что у правил (`override_reason` от 10 символов): иначе
/// кассир узнавал бы о требовании из отказа сервера.
String? overrideReasonError(String? reason) {
  final t = (reason ?? '').trim();
  if (t.length < kOverrideReasonMinLength) {
    return 'Касса закрыта: операция пройдёт как исключение — опишите причину '
        'не короче $kOverrideReasonMinLength символов (сейчас ${t.length}).';
  }
  return null;
}

// ─────────────────────────────────────────────────────────────────────────────
// Открытие смены
// ─────────────────────────────────────────────────────────────────────────────

/// Итог проверки окна открытия смены.
class OpeningCheck {
  const OpeningCheck({
    required this.opening,
    required this.needsReason,
    required this.error,
    required this.lastCounted,
  });

  /// Введённый остаток; `null` — не введён или введён неверно.
  final num? opening;

  /// Остаток расходится с пересчётом прошлой смены — причина обязательна.
  final bool needsReason;

  /// Что мешает открыть; `null` — можно.
  final String? error;

  /// Пересчитано при закрытии прошлой смены; `null` — неизвестно.
  final num? lastCounted;

  bool get canSubmit => error == null && opening != null;
}

/// Проверка открытия смены по кассе [register] (её `last_counted`).
///
/// Замок кассы здесь НЕ проверяется: диалог показывают при закрытой кассе,
/// а замок, указывающий на закрытую смену, правила считают свободным —
/// домен должен считать так же, иначе кассир увидел бы «уже открыта» там,
/// где открыть можно (так же поступает `CashRegisterRepository.openShift`).
OpeningCheck checkShiftOpening({
  required CashRegister? register,
  required String amountText,
  String? reason,
}) {
  final free = register == null
      ? null
      : CashRegister(
          id: register.id,
          clinicId: register.clinicId,
          name: register.name,
          lastCounted: register.lastCounted,
          lastClosedShiftId: register.lastClosedShiftId,
        );
  final opening = parseMoneyInput(amountText);
  if (opening == null) {
    return OpeningCheck(
      opening: null,
      needsReason: false,
      error: 'Введите сумму в ящике на начало смены.',
      lastCounted: free?.lastCounted,
    );
  }
  final needs = free?.openingNeedsReason(opening) ?? false;
  return OpeningCheck(
    opening: opening,
    needsReason: needs,
    error: validateShiftOpening(
      register: free,
      opening: opening,
      reason: reason,
    ),
    lastCounted: free?.lastCounted,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Закрытие смены
// ─────────────────────────────────────────────────────────────────────────────

/// Итог проверки окна закрытия смены.
class CloseCheck {
  const CloseCheck({
    required this.counted,
    required this.difference,
    required this.needsReason,
    required this.error,
  });

  /// Пересчитано; `null` — ещё не введено.
  final num? counted;

  /// Пересчитано − ожидалось; в пределах тыйына — ровно 0 (так же пишет
  /// слой данных). `null` — пересчёт не введён.
  final num? difference;

  /// Есть расхождение — объяснение обязательно.
  final bool needsReason;

  final String? error;

  bool get canSubmit => error == null && counted != null;
}

/// Проверка закрытия смены: [expected] — отчёт смены из `prepareClose`
/// (ожидаемый остаток посчитан доменом по документам с сервера).
CloseCheck checkShiftClose({
  required ShiftReport expected,
  required String countedText,
  String? reason,
}) {
  final counted = parseMoneyInput(countedText);
  if (counted == null) {
    return const CloseCheck(
      counted: null,
      difference: null,
      needsReason: false,
      error: 'Введите сумму, пересчитанную в ящике.',
    );
  }
  final r = expected.withCounted(counted);
  final raw = r.difference ?? 0;
  final num diff = sameMoney(raw, 0) ? 0 : raw;
  return CloseCheck(
    counted: counted,
    difference: diff,
    needsReason: diff != 0,
    // Та же проверка, что слой данных делает перед записью: текст отказа
    // на экране и в исключении — один.
    error: validateShiftClose(report: r, differenceReason: reason),
  );
}

/// «Касса сходится» / «Излишек 200 сом» / «Недостача 150 сом».
String differenceLabel(num diff) {
  if (sameMoney(diff, 0)) return 'Касса сходится';
  return diff > 0
      ? 'Излишек ${cashMoney(diff)}'
      : 'Недостача ${cashMoney(diff.abs())}';
}

/// Пояснение о чеках без номера ККМ. `null` — пропусков нет ИЛИ ККМ не
/// применяется ([count] = `null`: у клиники нет модуля «ККМ»).
///
/// Закрытию НЕ мешает: смена кассы больше не зависит от ККМ, пропуски
/// уходят в снимок (`report.fiscal`) и в реестр ККМ, где их и закрывают.
///
/// Без модуля «ККМ» отчёт смены приходит с `fiscalGapCount` = `null`, и
/// здесь молчание: раньше клиника без кассового аппарата при каждом
/// закрытии смены читала «N чеков без номера ККМ…» про аппарат, которого у
/// неё нет.
String? fiscalGapNote(int? count) {
  if (count == null || count <= 0) return null;
  return '$count ${ruPlural(count, 'чек', 'чека', 'чеков')} без номера ККМ — '
      'смену можно закрыть, ${count == 1 ? 'он попадёт' : 'они попадут'} в '
      'реестр ККМ.';
}

// ─────────────────────────────────────────────────────────────────────────────
// Возврат
// ─────────────────────────────────────────────────────────────────────────────

/// Способы, которыми был оплачен платёж (а значит — которыми можно
/// возвращать): возврат наличными за оплату картой — известный канал вывода
/// денег из ящика, и домен его по умолчанию запрещает.
List<String> refundMethodsOf(Payment p) => <String>[
  for (final m in kPayMethods)
    if (p.amounts.of(m) > 0.005) m,
];

/// Итог проверки формы возврата.
class RefundCheck {
  const RefundCheck({
    required this.amounts,
    required this.full,
    required this.error,
  });

  final MethodAmounts amounts;

  /// Возвращается весь остаток платежа — платёж станет «возвращён».
  final bool full;
  final String? error;

  bool get canSubmit => error == null;
}

/// Текст, когда разбивка остатка по способам неизвестна.
const String kRefundBreakdownUnknown =
    'Прежние возвраты по этому платежу прочитаны не все — сколько осталось '
    'по каждому способу, неизвестно. Обновите данные и повторите; угадывать '
    'остаток система не будет.';

/// Проверка формы возврата. [left] — остаток по способам
/// (`refundableByMethod`); `null` — неизвестен, и возврат не оформляется.
/// [inputs] — введённые суммы по способам ([kPayMethods]).
RefundCheck checkRefund({
  required Payment payment,
  required List<PaymentRefund> previous,
  required MethodAmounts? left,
  required Map<String, String> inputs,
  String? reason,
  bool needsOverride = false,
  String? overrideReason,
}) {
  var amounts = MethodAmounts.zero;
  String? parseError;
  for (final m in kPayMethods) {
    final raw = (inputs[m] ?? '').trim();
    if (raw.isEmpty) continue;
    final v = parseMoneyInput(raw);
    if (v == null) {
      parseError ??=
          'Сумма «${kPayMethodLabels[m] ?? m}» введена неверно — '
          'исправьте или очистите поле.';
      continue;
    }
    amounts = amounts + MethodAmounts.single(m, v);
  }
  final full =
      amounts.total > 0 && sameMoney(amounts.total, payment.retainedAmount);
  String? error;
  if (left == null) {
    error = kRefundBreakdownUnknown;
  } else {
    error =
        parseError ??
        validateRefund(
          payment: payment,
          amounts: amounts,
          reason: reason,
          previous: previous,
        );
    // Явная проверка по переданному остатку: форма показывает именно его,
    // и предел на экране обязан совпадать с тем, что проверяется.
    if (error == null) {
      for (final m in kPayMethods) {
        if (amounts.of(m) - left.of(m) > 0.005) {
          error =
              '«${kPayMethodLabels[m] ?? m}»: вернуть можно не больше '
              '${cashMoney(left.of(m))}.';
          break;
        }
      }
    }
    if (error == null && needsOverride) {
      error = overrideReasonError(overrideReason);
    }
  }
  return RefundCheck(amounts: amounts, full: full, error: error);
}

/// Подпись возврата у платежа в списке: «возвращено 500 сом из 2 000 сом»,
/// «возвращён полностью»; `null` — возвратов не было.
String? refundProgressLabel(Payment p) {
  if (p.isFullyRefunded) return 'возвращён полностью';
  final done = p.refundedTotal;
  if (done <= 0.005) return null;
  return 'возвращено ${cashMoney(done)} из ${cashMoney(p.total)}';
}

// ─────────────────────────────────────────────────────────────────────────────
// Изъятие, внесение, корректировка, сторно
// ─────────────────────────────────────────────────────────────────────────────

/// Изъятие: сумма, причина (обязательна) и — при закрытой кассе с правом
/// исключения — причина исключения.
String? checkWithdrawal({
  required String amountText,
  required String? reason,
  bool needsOverride = false,
  String? overrideReason,
}) {
  final a = parseMoneyInput(amountText);
  if (a == null || a <= 0) return 'Введите сумму изъятия больше нуля.';
  if ((reason ?? '').trim().length < kWithdrawalReasonMinLength) {
    return 'Укажите, куда и зачем изъяты деньги (не короче '
        '$kWithdrawalReasonMinLength символов) — без этого изъятие нельзя '
        'объяснить при сверке.';
  }
  if (needsOverride) return overrideReasonError(overrideReason);
  return null;
}

/// Внесение / корректировка: те же проверки, что в домене
/// (`validateAdjustment`), плюс разбор суммы.
String? checkAdjustment({
  required String type,
  required String amountText,
  required String method,
  required String? reason,
}) {
  final a = parseMoneyInput(amountText);
  if (a == null) return 'Введите сумму.';
  return validateAdjustment(
    type: type,
    amount: a,
    method: method,
    reason: reason,
  );
}

/// Расход: сумма, статья и — при закрытой кассе с правом исключения —
/// причина исключения.
String? checkExpense({
  required String amountText,
  required String? category,
  bool needsOverride = false,
  String? overrideReason,
}) {
  final a = parseMoneyInput(amountText);
  if (a == null || a <= 0) return 'Введите сумму расхода больше нуля.';
  if ((category ?? '').trim().isEmpty) return 'Выберите статью расхода.';
  if (needsOverride) return overrideReasonError(overrideReason);
  return null;
}

/// Сторно расхода или изъятия: причина от 10 символов (домен).
String? checkVoid(String? reason) => validateVoidReason(reason);

// ─────────────────────────────────────────────────────────────────────────────
// Строки отчёта смены — одни для экрана, PDF и Excel
// ─────────────────────────────────────────────────────────────────────────────

enum CashReportRowKind { section, item, subtotal, highlight }

/// Строка отчёта смены.
class CashReportRow {
  const CashReportRow({
    required this.label,
    this.value,
    this.text,
    this.kind = CashReportRowKind.item,
    this.sign = 0,
    this.count,
    this.indent = false,
  });

  final String label;

  /// Сумма; `null` у разделов и у строк с [text].
  final num? value;

  /// Готовый текст вместо суммы (например, число чеков).
  final String? text;
  final CashReportRowKind kind;

  /// Знак в цепочке наличных: +1 прибавляется, −1 вычитается, 0 — без знака.
  final int sign;

  /// Число документов за суммой (чеков, возвратов…).
  final int? count;

  /// Строка «в т.ч.» — с отступом.
  final bool indent;

  bool get isSection => kind == CashReportRowKind.section;
}

/// Текст значения строки отчёта: «− 300 сом», «+ 1 000 сом», «1 200 сом».
String cashReportValueText(CashReportRow row) {
  if (row.text != null) return row.text!;
  final v = row.value;
  if (v == null) return '';
  if (row.sign < 0) return '− ${cashMoney(v)}';
  if (row.sign > 0) return '+ ${cashMoney(v)}';
  return cashMoney(v);
}

/// Все строки отчёта смены (или дневного среза без смены, [hasShift] =
/// false) из ОДНОГО отчёта домена.
///
/// Цепочка «Наличные в ящике» сходится арифметически: остаток на начало
/// плюс строки со знаком дают «Ожидаемый остаток» — ровно
/// `ShiftReport.expectedCash` (формула `expectedCashOf`). Раньше печатный
/// отчёт смешивал оборот по всем способам с наличным ящиком, и строки не
/// складывались в итог.
List<CashReportRow> shiftReportRows(ShiftReport r, {bool hasShift = true}) {
  CashReportRow item(String l, num v, {int sign = 0, int? count}) =>
      CashReportRow(label: l, value: v, sign: sign, count: count);
  List<CashReportRow> byMethod(MethodTotals t) => <CashReportRow>[
    for (final m in kPayMethods)
      CashReportRow(label: kPayMethodLabels[m] ?? m, value: t.amounts.of(m)),
    if (t.other.abs() > 0.005)
      CashReportRow(label: kPayUnknownLabel, value: t.other),
  ];
  return <CashReportRow>[
    const CashReportRow(
      label: 'Наличные в ящике',
      kind: CashReportRowKind.section,
    ),
    if (hasShift) item('Остаток на начало смены', r.opening),
    item('Приход наличными', r.income.cash, sign: 1),
    item('Возвраты наличными', r.refunds.cash, sign: -1),
    item('Расходы наличными', r.expenses.cash, sign: -1),
    item('Изъятия', r.withdrawals.total, sign: -1, count: r.withdrawals.count),
    item('Внесения', r.deposits.total, sign: 1, count: r.deposits.count),
    item('Корректировки в ящик', r.adjustmentsIn, sign: 1),
    item('Корректировки из ящика', r.adjustmentsOut, sign: -1),
    CashReportRow(
      label: hasShift
          ? 'Ожидаемый остаток наличных'
          : 'Движение наличных за день (без остатка на начало)',
      value: r.expectedCash,
      kind: CashReportRowKind.highlight,
    ),
    if (r.counted != null) item('Пересчитано фактически', r.counted!),
    if (r.difference != null)
      CashReportRow(
        label: 'Расхождение',
        text: sameMoney(r.difference!, 0)
            ? 'нет — касса сходится'
            : '${cashMoneySigned(r.difference!)} · '
                  '${r.difference! > 0 ? 'излишек' : 'недостача'}',
        kind: CashReportRowKind.highlight,
      ),
    const CashReportRow(
      label: 'Приход по способам оплаты',
      kind: CashReportRowKind.section,
    ),
    ...byMethod(r.income),
    CashReportRow(
      label: 'Приход всего',
      value: r.income.total,
      count: r.income.count,
      kind: CashReportRowKind.subtotal,
    ),
    if (r.debtCollected > 0.005)
      CashReportRow(
        label: 'в т.ч. оплата долгов',
        value: r.debtCollected,
        indent: true,
      ),
    const CashReportRow(
      label: 'Возвраты по способам',
      kind: CashReportRowKind.section,
    ),
    ...byMethod(r.refunds),
    CashReportRow(
      label: 'Возвратов всего',
      value: r.refunds.total,
      count: r.refunds.count,
      kind: CashReportRowKind.subtotal,
    ),
    const CashReportRow(
      label: 'Расходы по способам',
      kind: CashReportRowKind.section,
    ),
    ...byMethod(r.expenses),
    CashReportRow(
      label: 'Расходов всего',
      value: r.expenses.total,
      count: r.expenses.count,
      kind: CashReportRowKind.subtotal,
    ),
    const CashReportRow(label: 'Долги', kind: CashReportRowKind.section),
    item('Выдано в долг (счета)', r.debtIssued),
    item('Получено в погашение долгов', r.debtCollected),
    // Раздел ККМ — только у клиники с модулем «ККМ». Без него
    // `fiscalGapCount` = `null` («не применяется»), и строки «Чеков без
    // номера ККМ — нет» на экране, в PDF и Excel быть не должно: это не
    // «ноль чеков», а аппарата нет вовсе.
    if (r.fiscalGapCount case final gaps?) ...[
      const CashReportRow(label: 'ККМ', kind: CashReportRowKind.section),
      CashReportRow(
        label: 'Чеков без номера ККМ',
        text: gaps == 0 ? 'нет' : '$gaps — попадут в реестр ККМ',
      ),
    ],
  ];
}

/// Подпись счётчика строки: «12 чеков», «3 возврата».
String? cashReportCountText(CashReportRow row) {
  final n = row.count;
  if (n == null) return null;
  if (row.label.startsWith('Приход')) {
    return '$n ${ruPlural(n, 'чек', 'чека', 'чеков')}';
  }
  if (row.label.startsWith('Возврат')) {
    return '$n ${ruPlural(n, 'возврат', 'возврата', 'возвратов')}';
  }
  return '$n ${ruPlural(n, 'операция', 'операции', 'операций')}';
}

// ─────────────────────────────────────────────────────────────────────────────
// Поправки после закрытия и расхождение снимка
// ─────────────────────────────────────────────────────────────────────────────

/// «Скорректировано после закрытия: +200 сом (2 поправки)»; `null` — поправок
/// не было.
String? postCloseLabel(({num inAmount, num outAmount, int count}) p) {
  if (p.count == 0) return null;
  return 'Скорректировано после закрытия: '
      '${cashMoneySigned(p.inAmount - p.outAmount)} '
      '(${p.count} ${ruPlural(p.count, 'поправка', 'поправки', 'поправок')})';
}

/// Расхождение снимка закрытия с пересчётом по текущим данным.
/// `null` — сравнивать не с чем (снимка нет или пересчёт неполон) или
/// расхождения нет.
String? driftLabel(num? drift) {
  if (drift == null || sameMoney(drift, 0)) return null;
  return 'Пересчёт по текущим данным расходится со снимком закрытия на '
      '${cashMoneySigned(drift)}: после закрытия в смену попали или были '
      'погашены операции. Снимок не меняется — разберитесь по операциям.';
}

// ─────────────────────────────────────────────────────────────────────────────
// Шапка кассы
// ─────────────────────────────────────────────────────────────────────────────

/// Текст шапки состояния кассы.
class CashHeaderText {
  const CashHeaderText({
    required this.title,
    this.subtitle,
    this.lines = const <String>[],
    this.warning,
  });

  final String title;
  final String? subtitle;
  final List<String> lines;

  /// Предупреждение (смена открыта больше суток и т.п.).
  final String? warning;
}

/// Что сейчас нельзя при закрытой кассе.
const String kCashClosedBlocked =
    'Сейчас нельзя: оплата, платный приём, возврат, расход, изъятие, выдача '
    'в долг.';

/// Что при закрытой кассе работает как обычно.
const String kCashClosedWorks =
    'Работает как обычно: приёмы врача и ЭМК, анализы, карты пациентов, '
    'расписание. Начатые приёмы данных не теряют.';

const CashHeaderText _closedHeader = CashHeaderText(
  title: 'Касса закрыта',
  subtitle: 'Смена не открыта',
  lines: <String>[kCashClosedBlocked, kCashClosedWorks],
);

/// Где у вошедшего действует исключение «без смены».
///
/// ЗАЧЕМ. Право `cash.override` само по себе денег не проводит: правила
/// пропускают операцию без смены, только если у сотрудника есть ещё и право
/// на САМУ операцию (`payments.create` — оплата, долг, изъятие, расход;
/// `payments.refund` — возврат; `payroll.manage` — выплата процента). Раньше
/// шапка кассы решала по одному `cash.override` и обещала директору «вам
/// доступно исключение», а на экране у него не было ни одной кнопки
/// исключения — пункт вёл в никуда.
class CashOverrideReach {
  const CashOverrideReach({
    this.money = false,
    this.refunds = false,
    this.payouts = false,
  });

  /// Оплата, выдача в долг, изъятие, расход: `cash.override` ∧
  /// `payments.create`.
  final bool money;

  /// Возврат платежа: `cash.override` ∧ `payments.refund`.
  final bool refunds;

  /// Выплата процента в «Выработке»: `cash.override` ∧ `payroll.manage` ∧
  /// модуль «Выработка» у клиники.
  final bool payouts;

  bool get any => money || refunds || payouts;
}

/// Где действует исключение у сотрудника с правами [can]. [hasOverride] —
/// право `cash.override` (то же, что `CashAvailability.canOverride`);
/// [payrollOn] — у клиники есть «Выработка» (без неё обещать выплату там
/// значило бы послать в раздел, которого нет).
CashOverrideReach cashOverrideReach({
  required bool hasOverride,
  required bool Function(String permission) can,
  bool payrollOn = true,
}) {
  if (!hasOverride) return const CashOverrideReach();
  return CashOverrideReach(
    money: can('payments.create'),
    refunds: can('payments.refund'),
    payouts: payrollOn && can('payroll.manage'),
  );
}

/// Шапка кассы по состоянию [a]. [cashierName] — кто открыл смену.
/// [reach] — где у вошедшего действует исключение (см. [cashOverrideReach]):
/// при закрытой кассе шапка обещает исключение только там, где у человека
/// есть кнопка.
CashHeaderText cashHeaderText(
  CashAvailability a, {
  required DateTime now,
  required CashOverrideReach reach,
  String? cashierName,
}) {
  final h = _cashHeaderText(
    a,
    now: now,
    reach: reach,
    cashierName: cashierName,
  );
  // «Закрыта» по памяти устройства: связи нет, и смену могли открыть на
  // другом месте. Раньше шапка говорила «Касса закрыта · Смена не открыта»
  // без оговорки, и смену шли открывать второй раз. Строка — первой: это
  // главное, что нужно знать, прежде чем читать «сейчас нельзя».
  final closed =
      a.status == CashStatus.closed ||
      a.status == CashStatus.closedWithOverride;
  if (!closed || !a.fromCache) return h;
  return CashHeaderText(
    title: h.title,
    subtitle: '${h.subtitle ?? 'Смена не открыта'} · нет связи с сервером',
    lines: <String>[kCashClosedFromCache, ...h.lines],
    warning: h.warning,
  );
}

CashHeaderText _cashHeaderText(
  CashAvailability a, {
  required DateTime now,
  required CashOverrideReach reach,
  String? cashierName,
}) {
  switch (a.status) {
    case CashStatus.open:
      final s = a.shift!;
      final at = s.openedAt;
      final when = at == null ? '' : ' с ${_whenText(at.toLocal(), now)}';
      final long = a.longOpen(now) ?? false;
      return CashHeaderText(
        title: 'Смена открыта$when',
        subtitle: [
          if (cashierName != null && cashierName.isNotEmpty)
            'кассир $cashierName',
          'на начало ${cashMoney(s.openingAmount)}',
        ].join(' · '),
        lines: <String>[
          if ((s.openingReason ?? '').isNotEmpty)
            'Остаток на начало отличался от пересчёта прошлой смены: '
                '${s.openingReason}',
          if (a.fromCache)
            'Нет связи с сервером — состояние смены по данным устройства.',
        ],
        warning: long
            ? 'Смена открыта больше суток. Закройте её — пересчитайте ящик — '
                  'и откройте новую: отчёт за несколько дней сверять '
                  'труднее.'
            : null,
      );
    case CashStatus.closed:
      // Право исключения у человека есть, а клиника его выключила (C6):
      // скажем это, иначе директор искал бы кнопку «без смены», которой
      // здесь нет по решению владельца.
      if (a.overrideOffByClinic) {
        return CashHeaderText(
          title: _closedHeader.title,
          subtitle: _closedHeader.subtitle,
          lines: <String>[..._closedHeader.lines, kCashOverrideOffByClinic],
        );
      }
      return _closedHeader;
    case CashStatus.closedWithOverride:
      // Право исключения без права на саму операцию — это «касса закрыта»:
      // кнопок исключения на экране нет, и обещать их нельзя.
      if (!reach.any) return _closedHeader;
      if (reach.money) {
        final where = <String>[
          'оплату',
          'выдачу в долг',
          'изъятие',
          'расход',
          if (reach.refunds) 'возврат',
          if (reach.payouts) 'выплату процента (в «Выработке»)',
        ];
        return CashHeaderText(
          title: 'Касса закрыта',
          subtitle: 'Смена не открыта · вам доступно исключение',
          lines: <String>[
            kCashClosedBlocked,
            kCashClosedWorks,
            'Без смены, как исключение, вы можете провести: '
                '${where.join(', ')} — с причиной не короче '
                '$kOverrideReasonMinLength символов. Она попадёт в отчёты и в '
                'журнал.',
          ],
        );
      }
      // Исключение есть, но не для оплаты: говорим, ГДЕ оно действует, а
      // не «вам доступно» на экране без единой кнопки исключения.
      final only = <String>[
        if (reach.refunds) 'возврата платежа (кнопка «Возврат» у платежа)',
        if (reach.payouts)
          'выплаты процента специалистам — в разделе «Выработка»',
      ];
      return CashHeaderText(
        title: 'Касса закрыта',
        subtitle: 'Смена не открыта',
        lines: <String>[
          kCashClosedBlocked,
          kCashClosedWorks,
          'Исключение «без смены» у вас действует только для '
              '${only.join(' и ')} — с причиной не короче '
              '$kOverrideReasonMinLength символов. Принимать оплату без '
              'смены вы не можете.',
        ],
      );
    case CashStatus.unknown:
      return CashHeaderText(title: a.label, lines: <String>[a.explanation]);
    case CashStatus.notUsed:
      return CashHeaderText(title: a.label, lines: <String>[a.explanation]);
  }
}

/// «09:12», «вчера 18:40», «02.12 09:12».
String _whenText(DateTime at, DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  final hm = '${two(at.hour)}:${two(at.minute)}';
  final day = DateTime(at.year, at.month, at.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return hm;
  if (diff == 1) return 'вчера $hm';
  return '${two(at.day)}.${two(at.month)} $hm';
}

// ─────────────────────────────────────────────────────────────────────────────
// Полнота истории
// ─────────────────────────────────────────────────────────────────────────────

/// Подписи разделов истории кассы (`CashHistory.truncated`/`unreadable`) →
/// разделы расчёта. Неизвестная подпись остаётся как есть: неполнота не
/// теряется, а называется своим словом.
const Map<String, String> _kHistorySections = <String, String>{
  'платежи': kSecPayments,
  'возвраты': kSecRefunds,
  'документы возврата': kSecRefunds,
  'внесения и корректировки': kSecAdjustments,
  'изъятия': kSecWithdrawals,
  'расходы': kSecExpenses,
  'смены': kSecShifts,
  'счета': kSecInvoices,
};

LedgerCompleteness historyCompleteness({
  required Set<String> truncated,
  Map<String, int> unreadable = const <String, int>{},
}) {
  final u = <String, int>{};
  for (final e in unreadable.entries) {
    final k = _kHistorySections[e.key] ?? e.key;
    u[k] = (u[k] ?? 0) + e.value;
  }
  return LedgerCompleteness(
    truncated: <String>{for (final t in truncated) _kHistorySections[t] ?? t},
    unreadable: u,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Операции смены
// ─────────────────────────────────────────────────────────────────────────────

/// Операции смены [shift] из её документов [docs] — тем же отнесением к
/// смене, что и в «Финансах» (`FinanceLedger`: явная ссылка, иначе окно
/// времени смены), свежие сверху. Погашенные — тоже (их показывают
/// перечёркнутыми).
///
/// Диапазон дней берётся по самим документам: смена живёт через полночь, и
/// операция второго дня не должна выпасть из списка из-за границы дат.
List<LedgerOperation> shiftOperations({
  required CashShift shift,
  required ShiftDocs docs,
  DateTime? now,
}) {
  final today = now ?? DateTime.now();
  final days = <String>[
    shift.day,
    if (shift.openedAt != null) DateRange.iso(shift.openedAt!.toLocal()),
    if (shift.closedAt != null) DateRange.iso(shift.closedAt!.toLocal()),
    if (shift.isOpen) DateRange.iso(today),
    for (final p in docs.payments) p.day,
    for (final p in docs.refundedPayments) ?p.refundDay,
    for (final r in docs.refunds) r.refundDay,
    for (final e in docs.expenses) e.day,
    for (final w in docs.withdrawals) w.day,
    for (final a in docs.adjustments) a.day,
    for (final i in docs.invoices) i.day,
  ].where((d) => RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(d)).toList()..sort();
  if (days.isEmpty) return const <LedgerOperation>[];
  final range = DateRange(
    DateTime.parse(days.first),
    DateTime.parse(days.last),
  );
  final ledger = FinanceLedger.compute(
    LedgerInput(
      range: range,
      payments: docs.payments,
      refundedPayments: docs.refundedPayments,
      refunds: docs.refunds,
      invoices: docs.invoices,
      expenses: docs.expenses,
      withdrawals: docs.withdrawals,
      adjustments: docs.adjustments,
      shifts: <CashShift>[shift],
      today: today,
    ),
  );
  final ops = List<LedgerOperation>.of(
    ledger.drill(LedgerGroup.shift, shift.id).operations,
  );
  ops.sort((a, b) {
    final x = a.at, y = b.at;
    if (x == null && y == null) return b.day.compareTo(a.day);
    if (x == null) return -1;
    if (y == null) return 1;
    return y.compareTo(x);
  });
  return ops;
}

/// Операции экрана кассы: [current] — операции открытой смены (без смены —
/// все операции за сегодня); [outside] — сегодняшние операции ВНЕ открытой
/// смены (до её открытия или по исключению «без смены»). Они не входят в
/// «В кассе», и экран обязан сказать о них словами, а не потерять.
({List<LedgerOperation> current, List<LedgerOperation> outside})
cashScreenOperations({
  required CashShift? shift,
  required ShiftDocs docs,
  DateTime? now,
}) {
  final today = now ?? DateTime.now();
  final day = FinanceLedger.compute(
    LedgerInput(
      range: DateRange.day(today),
      payments: docs.payments,
      refundedPayments: docs.refundedPayments,
      refunds: docs.refunds,
      invoices: docs.invoices,
      expenses: docs.expenses,
      withdrawals: docs.withdrawals,
      adjustments: docs.adjustments,
      shifts: <CashShift>[?shift],
      today: today,
    ),
  );
  if (shift == null) {
    return (current: day.operations, outside: const <LedgerOperation>[]);
  }
  return (
    current: shiftOperations(shift: shift, docs: docs, now: today),
    outside: day.drill(LedgerGroup.shift, kUnlinkedKey).operations,
  );
}

/// Неполнота данных словами, по разделам: «не загрузилось» (сбой) и
/// «прочитано не всё» (потолок выборки, нечитаемые документы) — разные
/// вещи, и кассир должен видеть, какая из них у него.
List<String> completenessProblems(LedgerCompleteness c) => <String>[
  for (final s in c.failed) '${kLedgerSectionLabels[s] ?? s}: не загрузилось',
  for (final s in c.truncated)
    '${kLedgerSectionLabels[s] ?? s}: прочитано не всё',
  for (final e in c.unreadable.entries)
    if (e.value > 0)
      '${kLedgerSectionLabels[e.key] ?? e.key}: нечитаемых документов ${e.value}',
];

// ─────────────────────────────────────────────────────────────────────────────
// Счётчики и пустые списки при неполных разделах
// ─────────────────────────────────────────────────────────────────────────────

/// Разделы списка «Операции кассы»: всё, кроме платежей (у них свой список).
const List<String> kCashOpsSections = <String>[
  kSecRefunds,
  kSecExpenses,
  kSecWithdrawals,
  kSecAdjustments,
  kSecInvoices,
];

/// Число для заголовка или счётчика кассы по разделам [sections].
///
/// ЗАЧЕМ. При сбое раздела сводка кладёт на его место пустой список, и экран
/// писал «Чеков: 0» и «Платежи смены · 0» рядом с суммами-прочерками —
/// кассир читал это как факт «чеков не было». Теперь: всё загружено — само
/// число; загружено не всё (сбой или потолок выборки) — «не меньше N»; раздел
/// не загрузился и ничего не прочитано — `null` (на экране «—» или заголовок
/// без числа).
String? cashCountText(int n, LedgerCompleteness c, Iterable<String> sections) {
  final failed = sections.any(c.isFailed);
  if (!failed && !sections.any(c.isPartial)) return '$n';
  if (failed && n == 0) return null;
  return 'не меньше $n';
}

/// Заголовок списка: «Платежи смены · 3», «… · не меньше 3» или без числа.
String cashListTitle(
  String base,
  int n,
  LedgerCompleteness c,
  Iterable<String> sections,
) {
  final t = cashCountText(n, c, sections);
  return t == null ? base : '$base · $t';
}

const String kCashOpsNone = 'Операций пока не было.';
const String kCashOpsFailed =
    'Операции не загрузились — есть ли они, неизвестно.';
const String kCashOpsPartial =
    'Среди загруженных операций нет — но загружено не всё.';

/// Текст пустого списка операций кассы: «не было» — только если ВСЕ его
/// разделы загружены целиком.
String cashOpsEmptyText(LedgerCompleteness c, Iterable<String> sections) {
  if (sections.any(c.isFailed)) return kCashOpsFailed;
  if (sections.any(c.isPartial)) return kCashOpsPartial;
  return kCashOpsNone;
}

// ─────────────────────────────────────────────────────────────────────────────
// Возврат платежа из любого экрана кассы
// ─────────────────────────────────────────────────────────────────────────────

/// Кнопка «Возврат» у платежа.
enum RefundButtonState {
  /// Кнопки нет: нет права, возвращать нечего или касса не ведётся.
  hidden,

  /// Можно оформлять.
  enabled,

  /// Видна, но неактивна — объяснение в [RefundAccess.note].
  disabled,
}

/// Почему возврат неактивен при закрытой кассе.
const String kRefundNeedsOpenShift =
    'Касса закрыта: возврат выдаётся из текущей смены кассы, а она не '
    'открыта. Откройте смену в «Кассе» — тогда вернуть платёж можно будет '
    'отсюда же.';

/// Пояснение к возврату платежа не из текущей смены.
const String kRefundFromCurrentShift =
    'Платёж не из текущей смены: деньги выдаются из ТЕКУЩЕЙ открытой смены и '
    'попадут в её отчёт. Смена, в которой платёж принят, не меняется.';

/// Пояснение к возврату исключением «без смены».
const String kRefundAsOverride =
    'Смена не открыта: возврат пройдёт как исключение «без смены» — с '
    'причиной не короче $kOverrideReasonMinLength символов. Он попадёт в '
    'отчёты и журнал.';

/// Пояснение, когда состояние кассы неизвестно.
const String kRefundCashUnknown =
    'Состояние кассы неизвестно — возврат проверит сервер: при закрытой '
    'кассе он не пройдёт.';

/// Что делать с кнопкой «Возврат» у платежа.
class RefundAccess {
  const RefundAccess(this.state, {this.needsOverride = false, this.note});

  static const RefundAccess hidden = RefundAccess(RefundButtonState.hidden);

  final RefundButtonState state;

  /// Возврат пойдёт исключением «без смены» — окно спросит причину.
  final bool needsOverride;

  /// Пояснение для окна возврата или причина неактивности кнопки.
  final String? note;

  bool get visible => state != RefundButtonState.hidden;
  bool get enabled => state == RefundButtonState.enabled;
}

/// Можно ли вернуть платёж [payment] и как — для кассы, карточки смены и
/// истории кассы.
///
/// ЗАЧЕМ ОДНО ПРАВИЛО. Раньше вернуть деньги можно было только со списка
/// платежей ТЕКУЩЕЙ смены: пациент, пришедший за возвратом на следующий
/// день, оставался без денег, а кассир — без кнопки. Возврат при этом
/// выдаётся всегда из текущей открытой смены (правила сверяют смену
/// документа возврата, а не платежа), поэтому решает состояние кассы
/// СЕЙЧАС, а не смена платежа:
///
/// * нет `payments.refund` или возвращать нечего (весь остаток уже
///   возвращён) — кнопки нет;
/// * касса открыта — можно; платёж из другой смены — с пояснением, что
///   деньги уходят из текущей;
/// * закрыта, есть `cash.override` — исключение с причиной (право на возврат
///   уже проверено выше, а значит, правила его пропустят);
/// * закрыта без исключения — кнопка неактивна с объяснением;
/// * неизвестно — можно, решит сервер (как у остальных денежных кнопок).
RefundAccess refundAccess({
  required Payment payment,
  required bool canRefund,
  required CashAvailability cash,
}) {
  if (!canRefund) return RefundAccess.hidden;
  if (payment.isFullyRefunded || payment.retainedAmount <= 0.005) {
    return RefundAccess.hidden;
  }
  switch (cash.status) {
    case CashStatus.notUsed:
      return RefundAccess.hidden;
    case CashStatus.open:
      final other = payment.shiftId == null || payment.shiftId != cash.shiftId;
      return RefundAccess(
        RefundButtonState.enabled,
        note: other ? kRefundFromCurrentShift : null,
      );
    case CashStatus.closedWithOverride:
      return const RefundAccess(
        RefundButtonState.enabled,
        needsOverride: true,
        note: kRefundAsOverride,
      );
    case CashStatus.closed:
      return const RefundAccess(
        RefundButtonState.disabled,
        note: kRefundNeedsOpenShift,
      );
    case CashStatus.unknown:
      return const RefundAccess(
        RefundButtonState.enabled,
        note: kRefundCashUnknown,
      );
  }
}

/// Платёж операции [op] — продажа или оплата долга (у возврата, расхода и
/// прочих операций платежа нет).
bool isPaymentOperation(LedgerOperation op) =>
    op.collection == 'payments' &&
    (op.type == LedgerOpType.sale || op.type == LedgerOpType.debtPayment);
