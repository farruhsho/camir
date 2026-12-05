import 'package:cloud_firestore/cloud_firestore.dart';

import '../../finance/domain/cash_register.dart';
import '../domain/cash_shift.dart';
import 'cash_docs.dart' show localTodayIso;

/// Касса клиники и её открытая смена — так, как их видят ПРАВИЛА.
///
/// ЗАЧЕМ. Раньше открытую смену искали запросом «смены за сегодня, статус
/// open» (`openShiftId`). Правила теперь пропускают деньги только в смену,
/// которую держит замок кассы (`cash_registers/{clinic}__main.open_shift_id`),
/// и смена больше не «кончается» в полночь. Запрос по дню после полуночи
/// терял открытую смену, а при двух открытых сменах (до замка это было
/// возможно) выбирал первую попавшуюся — то есть не ту, что примут правила.
class OpenCash {
  const OpenCash({
    required this.registerId,
    this.register,
    this.shift,
    this.fromCache = false,
  });

  /// `{clinic}__main` — касса, к которой относится запись.
  final String registerId;

  /// Документ кассы; `null` — кассы ещё нет (клиника до миграции).
  final CashRegister? register;

  /// Открытая смена: у кассы — та, что держит замок (и она действительно
  /// открыта), без кассы — открытая смена старой схемы за сегодня.
  final CashShift? shift;

  /// Ответ (хотя бы частично) из кэша устройства, а не с сервера.
  final bool fromCache;

  bool get registerExists => register != null;
  String? get shiftId => shift?.id;

  /// Открытая смена есть, а кассы нет: перед денежной записью касса должна
  /// «усыновить» смену (правила пропускают деньги только через замок).
  bool get needsAdoption => register == null && shift != null;

  /// Замок указывает на смену, которой нет или которая уже закрыта (бывает
  /// только после ручной правки данных). Правила считают такую кассу
  /// свободной: на неё можно открыть новую смену.
  bool get staleLock =>
      register?.openShiftId != null && shift?.id != register?.openShiftId;
}

/// Читает кассу и её открытую смену.
///
/// [fromServer] — минуя локальный кэш: там, где от ответа зависит РЕШЕНИЕ о
/// записи, которое нельзя исправить повтором (открытие и закрытие смены).
/// Для денежной записи достаточно обычного чтения: при отсутствии связи она
/// встанет в очередь, а правила проверят смену, когда запись дойдёт.
///
/// [known] — касса, которую ЭТА ЖЕ операция уже прочитала в транзакции или
/// записала сама (`ensureRegister`). Касса не удаляется (`allow delete: if
/// false`), поэтому ответ «кассы нет» после этого — не факт, а устаревший
/// вид: на web чтение «с сервера» при живой подписке на документ отдаёт вид
/// подписки, а транзакция его не обновляет (05.12.2026, «Ибн Сина»). Тогда
/// касса берётся из [known], а её смена читается по замку. Без [known]
/// «кассы нет» остаётся ответом, как и было.
Future<OpenCash> readOpenCash(
  FirebaseFirestore db, {
  required String clinicId,
  bool fromServer = false,
  String? todayIso,
  CashRegister? known,
}) async {
  final options = fromServer ? const GetOptions(source: Source.server) : null;
  final rid = cashRegisterId(clinicId);
  final regSnap = await db.collection('cash_registers').doc(rid).get(options);
  var fromCache = regSnap.metadata.isFromCache;
  final regData = regSnap.data();
  if (regSnap.exists && regData != null) {
    final reg = CashRegister.fromMap(<String, dynamic>{
      ...regData,
      'id': regSnap.id,
    });
    return openCashOf(db, reg, fromServer: fromServer, fromCache: fromCache);
  }
  if (known != null && known.id == rid) {
    return openCashOf(db, known, fromServer: fromServer, fromCache: fromCache);
  }
  // Кассы ещё нет: клиника выкатилась без миграции. Открытая смена старой
  // схемы за сегодня — кандидат на «усыновление» (правило кассы это
  // разрешает). Смены прошлых дней кассой не усыновляются: их сначала
  // закрывают, как и раньше.
  final snap = await db
      .collection('cash_shifts')
      .where('clinic_id', isEqualTo: clinicId)
      .where('day', isEqualTo: todayIso ?? localTodayIso())
      .get(options);
  fromCache = fromCache || snap.metadata.isFromCache;
  CashShift? open;
  for (final d in snap.docs) {
    final s = CashShift.fromMap(<String, dynamic>{...d.data(), 'id': d.id});
    if (!s.isOpen) continue;
    if (s.registerId != null && s.registerId != rid) continue;
    // Две открытые смены за день — наследие времени без замка. Берём ту,
    // что открыта позже: она и есть «текущая» для кассира; вторая видна как
    // незакрытая и закрывается отдельно.
    if (open == null ||
        (s.openedAt != null &&
            (open.openedAt == null || s.openedAt!.isAfter(open.openedAt!)))) {
      open = s;
    }
  }
  return OpenCash(registerId: rid, shift: open, fromCache: fromCache);
}

/// Касса [reg] — уже прочитанная или только что записанная — и её открытая
/// смена: смена читается по замку (`open_shift_id`); закрытая или
/// отсутствующая смена — «смены нет» (так считают и правила).
///
/// Сам документ кассы здесь НЕ перечитывается: после транзакции, которая
/// его завела, чтение «с сервера» при живой подписке вернуло бы «кассы нет»
/// (см. [readOpenCash], параметр `known`). [fromCache] — признак ответа,
/// которым [reg] получена.
Future<OpenCash> openCashOf(
  FirebaseFirestore db,
  CashRegister reg, {
  bool fromServer = false,
  bool fromCache = false,
}) async {
  final sid = reg.openShiftId;
  if (sid == null) {
    return OpenCash(registerId: reg.id, register: reg, fromCache: fromCache);
  }
  final options = fromServer ? const GetOptions(source: Source.server) : null;
  final s = await db.collection('cash_shifts').doc(sid).get(options);
  final data = s.data();
  final shift = data == null
      ? null
      : CashShift.fromMap(<String, dynamic>{...data, 'id': s.id});
  return OpenCash(
    registerId: reg.id,
    register: reg,
    shift: (shift != null && shift.isOpen) ? shift : null,
    fromCache: fromCache || s.metadata.isFromCache,
  );
}

/// Идентификатор ОТКРЫТОЙ смены кассы клиники (или `null`).
///
/// Устаревший вход: смену теперь определяет замок кассы, а не день. Новый
/// код — [readOpenCash]. Параметр [day] больше не используется: смена живёт,
/// пока её не закрыли, и после полуночи остаётся той же.
@Deprecated('Используйте readOpenCash: смену определяет замок кассы')
Future<String?> openShiftId(
  FirebaseFirestore db, {
  required String? clinicId,
  required String day,
  bool fromServer = false,
}) async {
  if (clinicId == null) return null;
  final cash = await readOpenCash(
    db,
    clinicId: clinicId,
    fromServer: fromServer,
  );
  return cash.registerExists ? cash.shiftId : null;
}
