import 'package:cloud_firestore/cloud_firestore.dart';

import '../../payments/domain/fiscal.dart';
import '../../payments/domain/payment.dart';
import 'payment_refund.dart';

/// Статусы фискальной смены ККМ.
const String kKkmOpen = 'open';
const String kKkmClosed = 'closed';

const Map<String, String> kKkmStatusLabels = <String, String>{
  kKkmOpen: 'Открыта',
  kKkmClosed: 'Закрыта',
};

/// Итоги Z-отчёта, переписанные с чека ККМ.
class KkmZTotals {
  const KkmZTotals({this.cash, this.card, this.refunds});

  /// `null` — поле Z-отчёта не введено. Это не ноль: сверка по нему
  /// невозможна и показывается как «не введено».
  final num? cash;
  final num? card;
  final num? refunds;

  bool get isComplete => cash != null && card != null && refunds != null;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'cash': cash,
    'card': card,
    'refunds': refunds,
  };

  static KkmZTotals? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    num? n(dynamic v) => v is num ? v : null;
    return KkmZTotals(
      cash: n(raw['cash']),
      card: n(raw['card']),
      refunds: n(raw['refunds']),
    );
  }
}

/// Фискальная смена ККМ (коллекция `kkm_shifts`, PLAN.md §2.4).
///
/// Независима от внутренней смены кассы: раньше их путали, и закрытие
/// внутренней смены требовало объяснять пропущенные номера чеков. Теперь
/// внутреннюю смену закрывают по деньгам в ящике, а фискальную — по Z-отчёту,
/// каждую в своё время. Интеграции с аппаратом нет: Z-отчёт вводится вручную
/// и сверяется с тем, что провела система ([KkmReconciliation]).
class KkmShift {
  const KkmShift({
    required this.id,
    required this.status,
    this.clinicId,
    this.registerId,
    this.openedAt,
    this.openedBy,
    this.closedAt,
    this.closedBy,
    this.zNumber,
    this.zTotals,
    this.note,
  });

  final String id;
  final String status;
  final String? clinicId;
  final String? registerId;
  final DateTime? openedAt;
  final String? openedBy;
  final DateTime? closedAt;
  final String? closedBy;

  /// Номер Z-отчёта.
  final String? zNumber;

  /// Итоги с Z-отчёта. `null` — Z-отчёт ещё не введён.
  final KkmZTotals? zTotals;

  final String? note;

  bool get isOpen => status == kKkmOpen;
  bool get isClosed => status == kKkmClosed;
  String get statusLabel => kKkmStatusLabels[status] ?? status;

  factory KkmShift.fromMap(Map<String, dynamic> map) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    return KkmShift(
      id: map['id']?.toString() ?? '',
      status: map['status']?.toString() ?? kKkmOpen,
      clinicId: str(map['clinic_id']),
      registerId: str(map['register_id']),
      openedAt: ts(map['opened_at']),
      openedBy: str(map['opened_by']),
      closedAt: ts(map['closed_at']),
      closedBy: str(map['closed_by']),
      zNumber: str(map['z_number']),
      zTotals: KkmZTotals.fromMap(map['z_totals']),
      note: str(map['note']),
    );
  }

  /// Поля для записи (без серверных `opened_at`/`closed_at`).
  Map<String, dynamic> toMap() => <String, dynamic>{
    if (clinicId != null) 'clinic_id': clinicId,
    if (registerId != null) 'register_id': registerId,
    'status': status,
    if (openedBy != null) 'opened_by': openedBy,
    if (closedBy != null) 'closed_by': closedBy,
    if (zNumber != null) 'z_number': zNumber,
    if (zTotals != null) 'z_totals': zTotals!.toMap(),
    if (note != null) 'note': note,
  };

  /// Попадает ли момент [at] в окно смены ККМ. Открытая смена — окно до
  /// «сейчас». Момент операции неизвестен — это запись, ещё не подтверждённая
  /// сервером, то есть сделанная сейчас: она в окне, только если смена
  /// открыта (то же соглашение, что у `belongsToShift`). Неизвестно начало
  /// окна — не попадает ничего: гадать нельзя.
  bool covers(DateTime? at) {
    final from = openedAt;
    if (from == null) return false;
    if (at == null) return isOpen;
    if (at.isBefore(from)) return false;
    final to = closedAt;
    return to == null ? isOpen : at.isBefore(to);
  }
}

/// Номер чека ККМ из сырого документа (`fiscal_number`): обрезанный,
/// пустой — `null` («номера нет»).
///
/// Документ возврата `payment_refunds` номер чека хранит, а модель
/// [PaymentRefund] его не читает — поэтому слой данных ККМ берёт номер прямо
/// из документа этой функцией.
String? kkmFiscalNumberOf(Map<String, dynamic>? raw) {
  final n = raw?['fiscal_number']?.toString().trim() ?? '';
  return n.isEmpty ? null : n;
}

/// Нужен ли возврату чек возврата ККМ: через аппарат идут наличные и карта
/// (`kFiscalRequiredMethods`), перевод — по банку.
bool refundNeedsFiscal(PaymentRefund r) =>
    r.amounts.cash != 0 || r.amounts.card != 0;

/// Сверка фискальной смены: «по системе за окно смены ККМ» против Z-отчёта.
class KkmReconciliation {
  const KkmReconciliation({
    required this.systemCash,
    required this.systemCard,
    required this.systemRefunds,
    required this.z,
    required this.unfiscalized,
    required this.undatedCount,
    this.unfiscalizedRefunds = const <PaymentRefund>[],
  });

  /// Наличные и карта по платежам системы в окне смены ККМ.
  final num systemCash;
  final num systemCard;

  /// Возвраты наличными и картой в окне смены ККМ (через ККМ идут именно они,
  /// см. `kFiscalRequiredMethods`).
  final num systemRefunds;

  /// Итоги Z-отчёта; `null` — не введён.
  final KkmZTotals? z;

  /// Платежи окна, которым нужен чек, а номера нет.
  final List<Payment> unfiscalized;

  /// Возвраты окна (документы `payment_refunds` — полные и частичные),
  /// которым нужен чек возврата ККМ, а номера нет.
  ///
  /// РАНЬШЕ сверка их не отдавала вовсе: номер чека частичного возврата
  /// можно было привязать только сразу при оформлении, а пропущенный не
  /// находился нигде — хотя на аппарате возврат пробит отдельным чеком, и
  /// его пропуск — отдельный разрыв фискализации.
  ///
  /// `null` — номера чеков у возвратов окна НЕ ПРОВЕРЕНЫ (сверке не дали
  /// [KkmReconciliation.compute] `fiscalizedRefundIds`). Это не «пусто»:
  /// экран говорит «не проверено», а не «всё привязано».
  final List<PaymentRefund>? unfiscalizedRefunds;

  /// Сколько операций окна ещё не подтверждены сервером (нет серверного
  /// времени). Они уже в суммах, но экран должен сказать, что итог может
  /// сдвинуться, если сервер какую-то из них отклонит.
  final int undatedCount;

  /// Расхождения «Z − система». `null` — соответствующее поле Z не введено.
  num? get cashDiff => z?.cash == null ? null : z!.cash! - systemCash;
  num? get cardDiff => z?.card == null ? null : z!.card! - systemCard;
  num? get refundsDiff =>
      z?.refunds == null ? null : z!.refunds! - systemRefunds;

  /// Всё введено и сошлось.
  bool get matches =>
      z != null &&
      z!.isComplete &&
      sameMoney(cashDiff!, 0) &&
      sameMoney(cardDiff!, 0) &&
      sameMoney(refundsDiff!, 0);

  /// Считает сверку по документам; документы можно передавать с запасом —
  /// берутся только попавшие в окно [shift].
  ///
  /// [fiscalizedRefundIds] — id документов возврата, у которых номер чека
  /// уже есть (см. [kkmFiscalNumberOf]). `null` — номера неизвестны: тогда
  /// [unfiscalizedRefunds] будет `null`, если в окне есть возвраты, которым
  /// чек нужен.
  static KkmReconciliation compute({
    required KkmShift shift,
    Iterable<Payment> payments = const <Payment>[],
    Iterable<Payment> refundedPayments = const <Payment>[],
    Iterable<PaymentRefund> refunds = const <PaymentRefund>[],
    Set<String>? fiscalizedRefundIds,
  }) {
    num cash = 0, card = 0, refundSum = 0;
    var undated = 0;
    final missing = <Payment>[];
    // Возвраты-документы окна, которым нужен чек. Дубли (один документ из
    // двух выборок) отсекаются по id — как в refundEventsOf.
    final needReceipt = <PaymentRefund>[];
    final seenRefunds = <String>{};
    for (final r in refunds) {
      if (r.id.isNotEmpty && !seenRefunds.add(r.id)) continue;
      if (!shift.covers(r.createdAt)) continue;
      if (refundNeedsFiscal(r)) needReceipt.add(r);
    }
    for (final p in payments) {
      if (!shift.covers(p.createdAt)) continue;
      if (p.createdAt == null) undated++;
      final a = p.amounts;
      cash += a.cash;
      card += a.card;
      if (paymentNeedsFiscal(p) && (p.fiscalNumber ?? '').trim().isEmpty) {
        missing.add(p);
      }
    }
    for (final r in refundEventsOf(
      refunds: refunds,
      refundedPayments: refundedPayments,
    )) {
      if (!shift.covers(r.at)) continue;
      if (r.at == null) undated++;
      refundSum += r.amounts.cash + r.amounts.card;
    }
    final known = fiscalizedRefundIds;
    return KkmReconciliation(
      systemCash: cash,
      systemCard: card,
      systemRefunds: refundSum,
      z: shift.zTotals,
      unfiscalized: missing,
      undatedCount: undated,
      unfiscalizedRefunds: known == null
          ? (needReceipt.isEmpty ? const <PaymentRefund>[] : null)
          : <PaymentRefund>[
              for (final r in needReceipt)
                if (!known.contains(r.id)) r,
            ],
    );
  }
}
