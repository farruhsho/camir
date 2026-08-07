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

  /// Расход оплачен наличными — только такой уменьшает остаток в ящике.
  bool get isCash => method == kPayCash;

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
    );
  }
}
