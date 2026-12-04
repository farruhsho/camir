/// «Оплата без подтверждений» в Регистратуре — настройка владельца
/// платформы (`clinics/{id}.reception_auto_pay`, `Clinic.receptionAutoPay`).
///
/// ЗАЧЕМ. «Цадмир (основная)» принимает оплату при регистрации одним
/// нажатием, но после него каждый раз вставало окно «Чек» (Enter или
/// «Готово» на каждого пациента у живой очереди), а утром — окно открытия
/// смены, куда регистратор вписывал ту же сумму, что вчера пересчитал
/// кассир. Владелец платформы попросил убрать оба подтверждения — ТОЛЬКО у
/// этой клиники и переключателем, который ведёт он сам.
///
/// Чего настройка НЕ делает и почему:
///  * не придумывает остаток на начало смены. Смена открывается сама только
///    с `last_counted` кассы — ровно тем числом, с которым правило открытия
///    смены сверяет остаток (`shiftTakesLock`: равно — причина не нужна).
///    Неизвестен пересчёт — смена не открывается, и экран говорит почему:
///    «0 сом на начало» по догадке спрятал бы недостачу;
///  * не открывает смену поверх незакрытой смены прошлого дня: её деньги не
///    пересчитаны, и сверка обеих развалилась бы (так же отказывает
///    `CashRegisterRepository.openShift`);
///  * не проводит деньги исключением «без смены» — ни при каком состоянии
///    кассы: исключение с причиной — решение человека, а не настройки;
///  * не меняет правила: деньги и смена проходят через те же проверки
///    `firestore.rules`, что и вручную.
///
/// Решения — чистыми функциями: их проверяет тест без Firestore, а экран
/// только показывает.
library;

import '../../../core/utils/formatters.dart';
import '../../clinics/domain/clinic.dart';
import '../../payments/application/cash_availability.dart';
import '../../payments/domain/cash_shift.dart';

/// Действует ли «Оплата без подтверждений» у клиники СЕССИИ.
///
/// Закрыто при неизвестности, как и оплата при регистрации: пока документ
/// клиники сессии не загружен или загружен документ ДРУГОЙ клиники
/// (владелец платформы только что переключился) — `false`, то есть окно
/// «Чек» и ручное открытие смены, как было. Обратная ошибка дороже:
/// Регистратура «Ибн Сина» открыла бы смену кассы сама по флагу «Цадмир».
/// Без «Оплаты в Регистратуре: при регистрации» настройка не действует —
/// подтверждать нечего, оплату проводит касса.
bool receptionAutoPayFor({
  required Clinic? clinic,
  required String? sessionClinicId,
}) =>
    clinic != null &&
    sessionClinicId != null &&
    clinic.id == sessionClinicId &&
    clinic.payAtRegistration &&
    clinic.receptionAutoPay;

/// Что будет со сменой кассы при «Зарегистрировать и оплатить».
enum AutoShiftKind {
  /// Открывать нечего: смена открыта, касса не ведётся или её состояние
  /// неизвестно (решают правила, как сейчас).
  notNeeded,

  /// Смена закрыта и откроется сама с [ReceptionAutoShift.opening].
  willOpen,

  /// Смена закрыта, а остаток последнего пересчёта неизвестен (смен с
  /// пересчётом ещё не закрывали или кассы ещё нет).
  lastCountedUnknown,

  /// Смена закрыта, а смена прошлого дня не закрыта.
  olderShiftOpen,

  /// Смена закрыта, а прочитать незакрытые смены прошлых дней не удалось
  /// (ошибка): «их нет» не утверждаем.
  olderShiftsUnknown,

  /// Смена закрыта, незакрытые смены прошлых дней ещё читаются. Это не
  /// сбой: прежде на эти доли секунды форма показывала янтарное «не удалось
  /// проверить…», хотя проверка просто шла.
  olderShiftsLoading,

  /// Смена закрыта по данным этого устройства — связи с сервером нет, а
  /// открытие смены требует сервера.
  offline,

  /// У сотрудника нет права открывать смену (`payments.create`).
  noRight,
}

/// Решение об автоматическом открытии смены — и слова о нём.
class ReceptionAutoShift {
  const ReceptionAutoShift._(this.kind, {this.opening, this.olderDays});

  static const ReceptionAutoShift notNeeded = ReceptionAutoShift._(
    AutoShiftKind.notNeeded,
  );

  final AutoShiftKind kind;

  /// Остаток на начало — `last_counted` кассы (только при
  /// [AutoShiftKind.willOpen]).
  final num? opening;

  /// Дни незакрытых смен прошлых дней, `ГГГГ-ММ-ДД` (только при
  /// [AutoShiftKind.olderShiftOpen]).
  final List<String>? olderDays;

  bool get willOpen => kind == AutoShiftKind.willOpen;

  /// Смена закрыта, но сама не откроется — Регистратура обязана сказать
  /// почему.
  bool get blocked =>
      kind != AutoShiftKind.notNeeded && kind != AutoShiftKind.willOpen;

  /// Что сказать регистратору до нажатия; `null` — говорить нечего.
  String? get text => switch (kind) {
    AutoShiftKind.notNeeded => null,
    AutoShiftKind.willOpen => autoShiftWillOpenText(opening!),
    AutoShiftKind.lastCountedUnknown =>
      '$kAutoShiftNotOpening неизвестен остаток последнего пересчёта (смену '
          'с пересчётом ещё не закрывали). Откройте смену в Кассе и введите '
          'сумму в ящике — придумывать её программа не будет.',
    AutoShiftKind.olderShiftOpen =>
      '$kAutoShiftNotOpening не закрыта смена за '
          '${olderDays!.map(_dmy).join(', ')}. Сначала закройте её в Кассе — '
          'пересчитайте деньги в ящике.',
    AutoShiftKind.olderShiftsUnknown =>
      '$kAutoShiftNotOpening не удалось проверить, закрыты ли смены прошлых '
          'дней. Откройте смену в Кассе.',
    AutoShiftKind.olderShiftsLoading =>
      'Оплата без подтверждений: проверяю, закрыты ли смены прошлых дней…',
    AutoShiftKind.offline =>
      '$kAutoShiftNotOpening нет связи с сервером, а открыть смену можно '
          'только с ним.',
    AutoShiftKind.noRight =>
      '$kAutoShiftNotOpening у вас нет права принимать оплату и открывать '
          'смену кассы — это делает кассир.',
  };
}

/// Начало слов «смена сама не откроется».
const String kAutoShiftNotOpening =
    'Оплата без подтверждений: смена кассы закрыта и сама не откроется —';

/// «Смена кассы закрыта — откроется автоматически с остатком 12 000 сом
/// (последний пересчёт)».
String autoShiftWillOpenText(num opening) =>
    'Смена кассы закрыта — откроется автоматически с остатком '
    '${formatMoney(opening.toString())} (последний пересчёт)';

/// Решение об открытии смены для «Зарегистрировать и оплатить» при
/// включённой «Оплате без подтверждений».
///
/// [cash] — состояние кассы сотрудника; [olderShifts] — незакрытые смены вне
/// замка кассы (`staleOpenShiftsProvider`), `null` — не прочитаны;
/// [canOpenShift] — сотрудник сам проводит оплату при регистрации
/// (`payments.create` — оно же открывает смену в правилах — и
/// `visits.update`): смена открывается сама только ради этой оплаты.
///
/// Касса закрыта и с исключением у сотрудника (`closedWithOverride`) — тоже
/// «закрыта»: открыть настоящую смену лучше, чем проводить деньги
/// исключением, а исключение настройка не создаёт никогда.
ReceptionAutoShift receptionAutoShift({
  required CashAvailability cash,
  required List<CashShift>? olderShifts,
  required bool canOpenShift,
  bool olderShiftsLoading = false,
}) {
  final closed =
      cash.status == CashStatus.closed ||
      cash.status == CashStatus.closedWithOverride;
  if (!closed) return ReceptionAutoShift.notNeeded;
  if (!canOpenShift) return const ReceptionAutoShift._(AutoShiftKind.noRight);
  // «Закрыта» из памяти устройства: смену могли уже открыть на другом
  // месте, а открытие смены без сервера не пройдёт (оно читает кассу с
  // сервера, чтобы не открыть вторую).
  if (cash.fromCache) return const ReceptionAutoShift._(AutoShiftKind.offline);
  final last = cash.register?.lastCounted;
  if (last == null || last < 0) {
    return const ReceptionAutoShift._(AutoShiftKind.lastCountedUnknown);
  }
  if (olderShifts == null) {
    return ReceptionAutoShift._(
      olderShiftsLoading
          ? AutoShiftKind.olderShiftsLoading
          : AutoShiftKind.olderShiftsUnknown,
    );
  }
  if (olderShifts.isNotEmpty) {
    final days = <String>{for (final s in olderShifts) s.day}.toList()..sort();
    return ReceptionAutoShift._(AutoShiftKind.olderShiftOpen, olderDays: days);
  }
  return ReceptionAutoShift._(AutoShiftKind.willOpen, opening: last);
}

/// Строка блока «Оплата при регистрации»: чего не будет после нажатия.
const String kAutoPayReceiptNote =
    'Окно «Чек» не откроется: после оплаты внизу экрана появится «Оплачено: '
    '… · талон № …» с кнопкой «Чек». Чек можно напечатать и позже — «Печать '
    'чека» у приёма в очереди.';

/// Снэк после оплаты без подтверждений: «Оплачено: 800 сом · талон № 7».
///
/// Талон — только настоящий (больше нуля): у приёма без номера «талон № 0»
/// читался бы как ошибка программы.
String autoPaidText({required num amount, required int? queueNumber}) {
  final q = queueNumber ?? 0;
  final money = formatMoney(amount.toString());
  return q > 0 ? 'Оплачено: $money · талон № $q' : 'Оплачено: $money';
}

/// Смену не удалось открыть автоматически — приём НЕ записан (смену
/// открывают до записи: платная запись при закрытой кассе отклоняется
/// правилами).
String autoShiftFailedText(String reason) =>
    'Смена кассы не открылась автоматически: $reason Приём не записан, '
    'деньги не приняты — откройте смену в Кассе или повторите.';

String _dmy(String iso) {
  final p = iso.split('-');
  return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : iso;
}
