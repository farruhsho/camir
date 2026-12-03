import 'package:cloud_firestore/cloud_firestore.dart';

/// Изъятие (расход) наличных из кассы «Цадмир» (коллекция Firestore
/// `cash_withdrawals`).
///
/// Простой immutable-класс. Валюта — KGS «сом». Запись append-only: изъятие
/// нельзя править/удалять (см. firestore.rules) — дневной отчёт кассы должен
/// сходиться. Уменьшает остаток «В кассе» за день.
///
/// Ошибочное изъятие гасится ([voided] + причина, право `cash.adjust`) и
/// выбывает из расчётов, оставаясь видимым — как и ошибочный расход.
class CashWithdrawal {
  const CashWithdrawal({
    required this.id,
    required this.amount,
    this.reason,
    required this.day,
    this.shiftId,
    this.createdBy,
    this.createdAt,
    this.clinicId,
    this.overrideReason,
    this.voided = false,
    this.voidReason,
    this.voidedBy,
    this.voidedAt,
  });

  final String id;

  /// Изъятая сумма (KGS «сом»).
  final num amount;

  /// Причина изъятия (инкассация, размен, хознужды и т.п.).
  final String? reason;

  /// День изъятия `YYYY-MM-DD` — для дешёвого запроса «за сегодня».
  final String day;

  /// Смена (`cash_shifts/{id}`), из кассы которой изъяли деньги. `null` —
  /// изъятие вне открытой смены либо запись, созданная до появления поля
  /// (к смене её относит общее правило `belongsToShift`).
  final String? shiftId;

  final String? createdBy;
  final DateTime? createdAt;

  /// Клиника документа — для разреза «по клиникам».
  final String? clinicId;

  /// Причина изъятия БЕЗ открытой смены (`override_reason`, право
  /// `cash.override`). Писалось и раньше, но не читалось — изъятие-исключение
  /// в отчётах выглядело обычным (PLAN §2.8 требует пометки).
  final String? overrideReason;

  /// Изъятие проведено вне смены по исключению.
  bool get isOverride => overrideReason != null;

  /// Изъятие погашено (сторно). Остаётся в списках, но не в суммах.
  final bool voided;
  final String? voidReason;
  final String? voidedBy;
  final DateTime? voidedAt;

  /// Участвует ли изъятие в расчётах: погашенное — нет.
  bool get counts => !voided;

  factory CashWithdrawal.fromMap(Map<String, dynamic> map) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    return CashWithdrawal(
      id: map['id']?.toString() ?? '',
      amount: (map['amount'] as num?) ?? 0,
      reason: str(map['reason']),
      day: map['day']?.toString() ?? '',
      shiftId: str(map['shift_id']),
      createdBy: str(map['created_by']),
      createdAt: ts(map['created_at']),
      clinicId: str(map['clinic_id']),
      overrideReason: str(map['override_reason']),
      voided: map['voided'] == true,
      voidReason: str(map['void_reason']),
      voidedBy: str(map['voided_by']),
      voidedAt: ts(map['voided_at']),
    );
  }
}
