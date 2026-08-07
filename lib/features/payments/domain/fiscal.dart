/// Фискализация, шаг 0 — «облачная ККМ рядом с кассой».
///
/// Своего сервера у системы нет, договора с оператором фискальных данных (ОФД)
/// тоже, поэтому чек пробивается на ОТДЕЛЬНОЙ облачной кассе, а сюда кассир
/// переносит его номер. Это не автоматизация фискализации, а её УЧЁТ: система
/// перестаёт быть слепой к тому, какая выручка проведена официально, а какая
/// нет, и умеет показать разрыв до того, как его найдёт проверка.
///
/// Автоматическая фискализация (callable `fiscalizeSale` → ОФД →
/// `fiscal_receipts/{payment_id}`) — следующий шаг и требует Cloud Functions.
library;

import 'payment.dart';

/// Способы оплаты, которые проводятся через ККМ.
///
/// Наличные и карта пробиваются на кассовом аппарате в момент расчёта с
/// клиентом; безналичный перевод на расчётный счёт проходит по банку и через
/// ККМ обычно не идёт.
///
/// ВНИМАНИЕ: это не юридическая норма, а распространённая практика. Точный
/// перечень для конкретной клиники подтверждает её бухгалтер — поэтому список
/// вынесен константой в одно место, а не размазан условиями по коду.
const Set<String> kFiscalRequiredMethods = <String>{kPayCash, kPayCard};

/// Максимальная длина номера фискального чека.
///
/// Формат у разных ОФД отличается (номер, серия, ФПД), поэтому строку не
/// валидируем по маске: отказать кассиру в корректном номере из-за нашей
/// догадки о формате хуже, чем принять любой непустой.
const int kFiscalNumberMaxLength = 40;

/// Нужен ли платежу фискальный чек.
///
/// У смешанного платежа смотрим КАЖДУЮ часть: оплата «часть картой, часть
/// переводом» всё равно проходит через ККМ карточной частью.
bool paymentNeedsFiscal(Payment p) => p.methodBreakdown().entries.any(
  (e) => e.value != 0 && kFiscalRequiredMethods.contains(e.key),
);

/// Разрыв фискализации по смене: какие платежи проведены без номера чека.
class FiscalGap {
  const FiscalGap({
    required this.missing,
    required this.missingRefunds,
    required this.checkedCount,
  });

  /// Платежи, которым чек нужен, но номера у них нет.
  final List<Payment> missing;

  /// Возвраты, оформленные без номера чека возврата. Отдельный список: на ККМ
  /// это отдельная операция, и её пропуск — отдельный разрыв.
  final List<Payment> missingRefunds;

  /// Сколько платежей вообще проверялось (для формулировки «3 из 27»).
  final int checkedCount;

  int get missingCount => missing.length + missingRefunds.length;

  bool get isClean => missingCount == 0;

  /// Сумма, оставшаяся без фискального чека, — то, что увидит проверка.
  num get missingAmount => missing.fold<num>(0, (s, p) => s + p.total);

  /// Человеческая формулировка для кассира и для журнала.
  String get label {
    if (isClean) return 'Все платежи смены фискализированы';
    final parts = <String>[
      if (missing.isNotEmpty) 'без чека: ${missing.length}',
      if (missingRefunds.isNotEmpty)
        'без чека возврата: ${missingRefunds.length}',
    ];
    return '${parts.join(', ')} (проверено $checkedCount)';
  }
}

/// Находит платежи смены без номера фискального чека.
///
/// [shiftId] — смена, которую закрывают. Платежи БЕЗ `shift_id` (созданные до
/// появления поля или вне смены) в проверку не берутся: приписать их к
/// закрываемой смене мы не можем, а показывать кассиру чужой разрыв — значит
/// требовать от него объяснения за то, чего он не делал.
///
/// Возвращённые платежи — только те, что реально требуют чека
/// ([paymentNeedsFiscal]): переводом на счёт ККМ не занимается.
FiscalGap findFiscalGaps(List<Payment> payments, {required String shiftId}) {
  final scoped = payments.where((p) => p.shiftId == shiftId).toList();
  final missing = <Payment>[];
  final missingRefunds = <Payment>[];

  for (final p in scoped) {
    if (!paymentNeedsFiscal(p)) continue;
    if (!_filled(p.fiscalNumber)) missing.add(p);
    // Возврат — отдельная операция на ККМ, у неё свой чек. Проверяем его
    // только у тех платежей, которые уже возвращены.
    if (p.isRefunded && !_filled(p.fiscalRefundNumber)) missingRefunds.add(p);
  }

  return FiscalGap(
    missing: missing,
    missingRefunds: missingRefunds,
    checkedCount: scoped.length,
  );
}

/// Причина закрытия смены с незакрытым фискальным разрывом.
///
/// Смену НЕ запираем намертво: ККМ ломается, интернет пропадает, а кассир не
/// может уйти домой с открытой сменой — иначе следующая смена откроется поверх
/// и сверка развалится. Но и закрыть молча нельзя: разрыв должен остаться
/// объяснённым в документе смены и в журнале.
///
/// Минимальная длина — чтобы «-» и «ок» не проходили за объяснение.
const int kFiscalGapReasonMinLength = 10;

bool isValidFiscalGapReason(String? reason) =>
    (reason ?? '').trim().length >= kFiscalGapReasonMinLength;

bool _filled(String? v) => v != null && v.trim().isNotEmpty;
