import 'package:cloud_firestore/cloud_firestore.dart';

import 'payment.dart';

/// Расход наличных из кассы «Цадмир» по статье затрат (коллекция Firestore
/// `cash_expenses`).
///
/// Простой immutable-класс. Валюта — KGS «сом». Запись append-only: расход
/// нельзя править/удалять (см. firestore.rules) — дневной отчёт кассы должен
/// сходиться. В отличие от изъятия ([CashWithdrawal]) у расхода есть [category]
/// (статья) и [method] (способ оплаты).
///
/// ВАЖНО про [method]: наличный остаток кассы уменьшает только расход,
/// оплаченный НАЛИЧНЫМИ ([isCash]). Расход, проведённый картой или переводом,
/// физически не вынимает деньги из ящика — он уменьшает прибыль, но не остаток.
/// Раньше из кассы вычиталась вся сумма независимо от способа, и сверка смены
/// не сходилась на величину безналичных расходов.
///
/// ОШИБОЧНЫЙ РАСХОД гасится, а не удаляется и не правится ([voided] + причина,
/// право `cash.adjust`). До гашения исправить ошибку было нечем вообще: расход,
/// введённый дважды, навсегда занижал остаток смены. Погашенный расход остаётся
/// видимым (перечёркнутым), но выбывает из всех расчётов — см. [counts].
class CashExpense {
  const CashExpense({
    required this.id,
    required this.amount,
    required this.category,
    this.description,
    required this.method,
    required this.day,
    this.shiftId,
    this.createdBy,
    this.createdAt,
    this.clinicId,
    this.payrollRunId,
    this.overrideReason,
    this.voided = false,
    this.voidReason,
    this.voidedBy,
    this.voidedAt,
  });

  final String id;

  /// Сумма расхода (KGS «сом»).
  final num amount;

  /// Статья затрат (аренда, зарплата, реклама и т.п.).
  final String category;

  /// Необязательный комментарий к расходу.
  final String? description;

  /// Способ оплаты ([kPayMethods]). Наличный остаток уменьшают только расходы
  /// с [kPayCash] — см. [isCash].
  final String method;

  /// День расхода `YYYY-MM-DD` — для дешёвого запроса «за сегодня».
  final String day;

  /// Смена (`cash_shifts/{id}`), к которой отнесён расход. `null` — расход вне
  /// открытой смены либо запись, созданная до появления поля.
  final String? shiftId;

  final String? createdBy;
  final DateTime? createdAt;

  /// Клиника документа — для разреза «по клиникам».
  final String? clinicId;

  /// Начисление процента (`payroll_runs/{id}`), выплатой которого стал расход.
  final String? payrollRunId;

  /// Причина проведения расхода БЕЗ открытой смены (`override_reason`, право
  /// `cash.override`). Поле писалось и раньше (`CashLock.toFields`), но модель
  /// его не читала: расход-исключение в отчётах выглядел обычным, фильтр
  /// «Без смены (исключение)» его не находил, а PLAN §2.8 требует помечать
  /// такие операции в отчётах.
  final String? overrideReason;

  /// Расход проведён вне смены по исключению.
  bool get isOverride => overrideReason != null;

  /// Расход погашен (сторно). Остаётся в списках, но не в суммах.
  final bool voided;
  final String? voidReason;
  final String? voidedBy;
  final DateTime? voidedAt;

  /// Расход оплачен наличными — только такой уменьшает остаток в ящике.
  bool get isCash => method == kPayCash;

  /// Участвует ли расход в расчётах: погашенный — нет.
  bool get counts => !voided;

  /// Сумма по способам — в той же форме, что у платежей и возвратов.
  MethodAmounts get amounts => MethodAmounts.single(method, amount);

  factory CashExpense.fromMap(Map<String, dynamic> map) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    return CashExpense(
      id: map['id']?.toString() ?? '',
      amount: (map['amount'] as num?) ?? 0,
      category: map['category']?.toString() ?? '',
      description: str(map['description']),
      method: map['method']?.toString() ?? kPayCash,
      day: map['day']?.toString() ?? '',
      shiftId: str(map['shift_id']),
      createdBy: str(map['created_by']),
      createdAt: ts(map['created_at']),
      clinicId: str(map['clinic_id']),
      payrollRunId: str(map['payroll_run_id']),
      overrideReason: str(map['override_reason']),
      voided: map['voided'] == true,
      voidReason: str(map['void_reason']),
      voidedBy: str(map['voided_by']),
      voidedAt: ts(map['voided_at']),
    );
  }
}

/// Минимальная длина причины гашения расхода или изъятия.
///
/// Та же планка, что у корректировок кассы (`cash_adjustments`): «ошибка» в
/// одно слово ничего не объясняет тому, кто будет сверять смену через месяц.
const int kVoidReasonMinLength = 10;

/// Проверка причины гашения: `null` — годится, иначе текст ошибки.
String? validateVoidReason(String? reason) {
  final text = (reason ?? '').trim();
  if (text.length < kVoidReasonMinLength) {
    return 'Укажите причину сторно (не короче $kVoidReasonMinLength '
        'символов) — она остаётся в документе и в журнале.';
  }
  return null;
}
