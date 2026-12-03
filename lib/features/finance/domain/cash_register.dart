import 'package:cloud_firestore/cloud_firestore.dart';

import '../../payments/domain/payment.dart' show sameMoney;

/// Код основной кассы клиники. Интерфейс пока ведёт одну кассу, модель
/// допускает несколько (`{clinic}__{код}`).
const String kMainRegisterCode = 'main';

/// Название основной кассы по умолчанию.
const String kMainRegisterName = 'Основная касса';

/// Минимальная длина причины, когда остаток на начало смены не совпадает с
/// пересчётом прошлой смены.
const int kOpeningReasonMinLength = 10;

/// Идентификатор документа кассы: `{clinicId}__{code}`.
///
/// Детерминированный id — это и есть замок «одна открытая смена на кассу»:
/// правила читают ровно этот документ через `getAfter` и сверяют
/// `open_shift_id`. При случайном id две кассы одной клиники были бы
/// неотличимы от двух замков одной кассы.
String cashRegisterId(String clinicId, [String code = kMainRegisterCode]) =>
    '${clinicId}__$code';

/// Касса — кассовое место клиники (коллекция `cash_registers`).
///
/// Появилась, потому что смена была привязана к календарному дню, а правила
/// не запрещали две открытые смены одновременно: два устройства, нажавшие
/// «Открыть смену» в одну секунду, открывали две смены, остаток на начало
/// учитывался дважды, а платежи уходили в ту, что нашлась первой. Касса
/// держит ЗАМОК [openShiftId]: открытие смены и запись замка идут одним
/// пакетом, и правило второй записи без первой не пропустит.
class CashRegister {
  const CashRegister({
    required this.id,
    required this.clinicId,
    this.name = kMainRegisterName,
    this.openShiftId,
    this.lastCounted,
    this.lastClosedShiftId,
    this.updatedAt,
    this.updatedBy,
  });

  final String id;
  final String clinicId;
  final String name;

  /// Открытая внутренняя смена этой кассы; `null` — касса закрыта.
  final String? openShiftId;

  /// Пересчитанный остаток последней закрытой смены. `null` — смен ещё не
  /// закрывали (или касса создана миграцией без истории): это НЕ ноль, и
  /// подсказка остатка на начало в таком случае не показывается.
  final num? lastCounted;

  final String? lastClosedShiftId;
  final DateTime? updatedAt;
  final String? updatedBy;

  bool get hasOpenShift => openShiftId != null;

  /// Нужна ли причина при открытии смены с остатком [opening].
  ///
  /// Причина нужна, когда остаток на начало расходится с пересчётом прошлой
  /// смены. Если прошлого пересчёта нет — сравнивать не с чем, и требовать
  /// объяснения «расхождения» с неизвестным нельзя.
  bool openingNeedsReason(num opening) =>
      lastCounted != null && !sameMoney(opening, lastCounted!);

  factory CashRegister.fromMap(Map<String, dynamic> map) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    final last = map['last_counted'];
    if (last != null && last is! num) {
      throw FormatException('cash_registers.last_counted — не число: $last');
    }
    return CashRegister(
      id: map['id']?.toString() ?? '',
      clinicId: map['clinic_id']?.toString() ?? '',
      name: str(map['name']) ?? kMainRegisterName,
      openShiftId: str(map['open_shift_id']),
      lastCounted: last as num?,
      lastClosedShiftId: str(map['last_closed_shift_id']),
      updatedAt: ts(map['updated_at']),
      updatedBy: str(map['updated_by']),
    );
  }

  /// Поля документа без служебных `updated_at` (его ставит слой данных
  /// серверным временем) и без `id`.
  Map<String, dynamic> toMap() => <String, dynamic>{
    'clinic_id': clinicId,
    'name': name,
    'open_shift_id': openShiftId,
    'last_counted': lastCounted,
    'last_closed_shift_id': lastClosedShiftId,
    if (updatedBy != null) 'updated_by': updatedBy,
  };
}

/// Проверка остатка на начало смены: `null` — можно открывать, иначе текст
/// ошибки.
String? validateShiftOpening({
  required CashRegister? register,
  required num opening,
  String? reason,
}) {
  if (opening < 0) return 'Остаток на начало не может быть отрицательным.';
  if (register != null && register.hasOpenShift) {
    return 'На этой кассе уже открыта смена — сначала закройте её.';
  }
  if (register != null && register.openingNeedsReason(opening)) {
    final text = (reason ?? '').trim();
    if (text.length < kOpeningReasonMinLength) {
      return 'Остаток на начало отличается от пересчёта прошлой смены '
          '(${register.lastCounted}). Укажите причину — не короче '
          '$kOpeningReasonMinLength символов.';
    }
  }
  return null;
}
