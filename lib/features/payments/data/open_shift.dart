import 'package:cloud_firestore/cloud_firestore.dart';

import '../domain/cash_shift.dart';

/// Идентификатор ОТКРЫТОЙ кассовой смены клиники за день [day] (или `null`,
/// если смена ещё не открыта / уже закрыта).
///
/// Отдельная функция, а не метод репозитория, намеренно: её зовут и касса
/// ([CashRepository]), и платежи ([PaymentsRepository]), и расходы
/// ([ExpensesRepository]) — чтобы штамповать `shift_id` на создаваемых
/// документах. Если бы она жила в `CashRepository`, получился бы цикл импортов
/// (`cash_repository` уже импортирует `payments_repository` ради `todayIso`).
///
/// Запрос идёт по `clinic_id` + `day` (составной индекс уже есть), выбор
/// открытой — на клиенте: смен за день единицы, обычно одна.
/// [fromServer] заставляет прочитать МИНУЯ локальный кэш. Нужно на повторе
/// после отказа правил: правила требуют, чтобы `shift_id` указывал на открытую
/// смену, и если отказ случился именно из-за закрытия смены, кэш по-прежнему
/// показывал бы её открытой — повтор ушёл бы в тот же отказ по кругу.
Future<String?> openShiftId(
  FirebaseFirestore db, {
  required String? clinicId,
  required String day,
  bool fromServer = false,
}) async {
  final snap = await db
      .collection('cash_shifts')
      .where('clinic_id', isEqualTo: clinicId)
      .where('day', isEqualTo: day)
      .get(fromServer ? const GetOptions(source: Source.server) : null);
  for (final d in snap.docs) {
    if (d.data()['status'] == kShiftOpen) return d.id;
  }
  return null;
}
