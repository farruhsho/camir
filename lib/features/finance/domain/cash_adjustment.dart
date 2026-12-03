import 'package:cloud_firestore/cloud_firestore.dart';

import '../../payments/domain/payment.dart';

/// Типы записей `cash_adjustments`.
///
/// Внесение — это размен, принесённый в ящик; корректировки — исправление
/// остатка или ошибки. Раньше ни того, ни другого не было: размен в ящике
/// выглядел излишком при закрытии, а найденную ошибку исправить было нечем,
/// кроме фиктивного возврата с новой продажей.
const String kAdjDeposit = 'deposit';
const String kAdjCorrectionIn = 'correction_in';
const String kAdjCorrectionOut = 'correction_out';

const List<String> kAdjTypes = <String>[
  kAdjDeposit,
  kAdjCorrectionIn,
  kAdjCorrectionOut,
];

const Map<String, String> kAdjTypeLabels = <String, String>{
  kAdjDeposit: 'Внесение',
  kAdjCorrectionIn: 'Корректировка +',
  kAdjCorrectionOut: 'Корректировка −',
};

/// Минимальная длина причины корректировки (PLAN.md §2.6).
const int kAdjustmentReasonMinLength = 10;

/// Внесению хватает короткой причины («размен»): это штатная операция, а не
/// исправление учёта.
const int kDepositReasonMinLength = 3;

/// Корректировка или внесение наличных (коллекция `cash_adjustments`).
///
/// Неизменна после создания. Поправка ЗАКРЫТОЙ смены не трогает документ
/// смены (снимок отчёта заморожен): она живёт здесь с [targetShiftId], а
/// отчёты показывают «скорректировано после закрытия: ±N».
class CashAdjustment {
  const CashAdjustment({
    required this.id,
    required this.type,
    required this.amount,
    required this.method,
    required this.reason,
    required this.day,
    this.clinicId,
    this.registerId,
    this.shiftId,
    this.targetShiftId,
    this.createdBy,
    this.createdAt,
  });

  final String id;

  /// [kAdjDeposit] / [kAdjCorrectionIn] / [kAdjCorrectionOut].
  final String type;

  /// Сумма, всегда положительная; направление задаёт [type].
  final num amount;

  /// Способ ([kPayMethods]). Ящик меняют только наличные (см. [affectsDrawer]).
  final String method;

  final String reason;

  /// День операции `YYYY-MM-DD`.
  final String day;

  final String? clinicId;
  final String? registerId;

  /// Смена, в которой оформлена запись.
  final String? shiftId;

  /// Закрытая смена, которую поправляют задним числом. `null` — запись
  /// относится к открытой смене и меняет её ожидаемый остаток.
  final String? targetShiftId;

  final String? createdBy;
  final DateTime? createdAt;

  bool get isDeposit => type == kAdjDeposit;
  bool get isCorrection =>
      type == kAdjCorrectionIn || type == kAdjCorrectionOut;

  /// Деньги приходят (внесение, корректировка +).
  bool get isIn => type == kAdjDeposit || type == kAdjCorrectionIn;

  /// Деньги уходят (корректировка −).
  bool get isOut => type == kAdjCorrectionOut;

  /// Поправка закрытой смены (после её закрытия).
  bool get isPostClose => targetShiftId != null;

  /// Тип записи распознан. Нераспознанный тип в расчёт не берётся, но
  /// показывается: угадывать направление денег по незнакомому слову нельзя.
  bool get isKnownType => kAdjTypes.contains(type);

  /// Меняет ли запись ожидаемый остаток ящика открытой смены.
  ///
  /// Поправка закрытой смены — нет: деньги того ящика уже пересчитаны и
  /// сданы, текущий ящик она не трогает. Безналичная корректировка — тоже
  /// нет: в ящик она не кладёт и из него не берёт. Внесение — по определению
  /// наличные.
  bool get affectsDrawer =>
      isKnownType && !isPostClose && (isDeposit || method == kPayCash);

  /// Сумма со знаком: + приход в ящик, − уход.
  num get signedAmount => !isKnownType ? 0 : (isOut ? -amount : amount);

  String get typeLabel => kAdjTypeLabels[type] ?? type;

  factory CashAdjustment.fromMap(Map<String, dynamic> map) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    final amount = map['amount'];
    if (amount is! num) {
      // Документ без суммы — не «корректировка на ноль»: его нельзя ни
      // посчитать, ни молча выбросить. Слой данных считает такие документы
      // нечитаемыми и сообщает об этом (см. `parseDocs`).
      throw FormatException('cash_adjustments.amount — не число: $amount');
    }
    return CashAdjustment(
      id: map['id']?.toString() ?? '',
      type: map['type']?.toString() ?? '',
      amount: amount,
      method: str(map['method']) ?? kPayCash,
      reason: map['reason']?.toString() ?? '',
      day: map['day']?.toString() ?? '',
      clinicId: str(map['clinic_id']),
      registerId: str(map['register_id']),
      shiftId: str(map['shift_id']),
      targetShiftId: str(map['target_shift_id']),
      createdBy: str(map['created_by']),
      createdAt: ts(map['created_at']),
    );
  }

  /// Поля для записи. `created_at` ставит слой данных серверным временем.
  Map<String, dynamic> toMap() => <String, dynamic>{
    if (clinicId != null) 'clinic_id': clinicId,
    if (registerId != null) 'register_id': registerId,
    if (shiftId != null) 'shift_id': shiftId,
    if (targetShiftId != null) 'target_shift_id': targetShiftId,
    'type': type,
    'amount': amount,
    'method': method,
    'reason': reason,
    'day': day,
    if (createdBy != null) 'created_by': createdBy,
  };
}

/// Проверка корректировки/внесения до записи: `null` — годится.
String? validateAdjustment({
  required String type,
  required num amount,
  required String method,
  required String? reason,
}) {
  if (!kAdjTypes.contains(type)) return 'Неизвестный тип операции.';
  if (amount <= 0) return 'Сумма должна быть больше нуля.';
  if (!kPayMethods.contains(method)) return 'Выберите способ.';
  if (type == kAdjDeposit && method != kPayCash) {
    return 'Внесение — это наличные в ящик.';
  }
  final min = type == kAdjDeposit
      ? kDepositReasonMinLength
      : kAdjustmentReasonMinLength;
  if ((reason ?? '').trim().length < min) {
    return 'Укажите причину — не короче $min символов: она остаётся в '
        'документе и в журнале.';
  }
  return null;
}

/// Итог поправок закрытой смены [shiftId], сделанных после её закрытия.
///
/// Снимок отчёта смены заморожен; эти суммы показываются рядом с ним
/// («скорректировано после закрытия: ±N»), а не вписываются в него.
///
/// [method] — только поправки этим способом (`null` — все способы). Рядом с
/// НАЛИЧНЫМИ (кассовый отчёт, пересчёт закрытой кассы) нужны только
/// наличные поправки: раньше поправка картой на 500 («терминал провёл
/// лишнее») стояла в кассовом отчёте «только наличные» рядом с недостачей
/// ящика, будто объясняла её, — и только в разрезе «По сменам», а «По
/// дням» её не было.
({num inAmount, num outAmount, int count}) postCloseCorrections(
  String shiftId,
  Iterable<CashAdjustment> adjustments, {
  String? method,
}) {
  num inA = 0, outA = 0;
  var n = 0;
  for (final a in adjustments) {
    if (a.targetShiftId != shiftId || !a.isKnownType) continue;
    if (method != null && a.method != method) continue;
    n++;
    if (a.isOut) {
      outA += a.amount;
    } else {
      inA += a.amount;
    }
  }
  return (inAmount: inA, outAmount: outA, count: n);
}
