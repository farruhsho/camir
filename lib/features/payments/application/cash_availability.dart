/// Состояние кассы для экранов — ОДНА точка ответа на вопрос «можно ли
/// сейчас принимать и выдавать деньги».
///
/// ЗАЧЕМ. Раньше каждый экран решал сам: касса смотрела «смену за сегодня»,
/// регистратура вовсе не знала о кассе, долги и выработка проводили деньги
/// без смены. Правила теперь пропускают деньги только в открытую смену кассы
/// или по исключению `cash.override` — и все экраны должны говорить об этом
/// одинаково, а «не знаю» (загрузка, нет связи) не путать с «закрыто».
library;

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../finance/domain/cash_register.dart';
import '../domain/cash_shift.dart';

/// Состояние кассы.
enum CashStatus {
  /// Касса открыта: есть смена, которую держит замок.
  open,

  /// Касса закрыта, исключений у сотрудника нет — денежные операции
  /// недоступны (медицина при этом работает).
  closed,

  /// Касса закрыта, но у сотрудника есть `cash.override`: операция возможна
  /// как исключение с причиной от 10 символов.
  closedWithOverride,

  /// Неизвестно (загрузка, нет связи, ошибка, нет права видеть кассу) — НЕ
  /// «закрыто»: экран говорит, почему не знает, а решение принимают правила.
  unknown,

  /// У клиники нет модуля «Касса»: смены не ведутся, платный приём
  /// записывается без кассы.
  notUsed,
}

/// Почему состояние кассы неизвестно.
enum CashUnknownReason { loading, offline, noAccess, error }

const Map<CashUnknownReason, String> kCashUnknownLabels =
    <CashUnknownReason, String>{
      CashUnknownReason.loading: 'Состояние кассы загружается…',
      CashUnknownReason.offline:
          'Нет связи с сервером — состояние кассы неизвестно.',
      CashUnknownReason.noAccess:
          'Состояние кассы видят сотрудники кассы. Платную запись проверит '
          'сервер: при закрытой кассе она не пройдёт.',
      CashUnknownReason.error: 'Не удалось прочитать состояние кассы.',
    };

/// Касса «закрыта», но это знание из памяти устройства: связи с сервером
/// нет.
///
/// ЗАЧЕМ. Подписка Firestore без связи не падает ошибкой — она отдаёт копию
/// из кэша. Ветка «нет связи — состояние неизвестно» поэтому почти не
/// срабатывает, а экран говорил «Касса закрыта · Откройте смену в кассе»
/// про смену, которую на другом компьютере уже открыли, — и регистратора
/// отправляли открывать её второй раз. Деньги в этом состоянии по-прежнему
/// не пускаем: слой данных читает замок из того же кэша и откажет так же,
/// только на шаг позже. Меняется лишь то, что экран говорит правду.
const String kCashClosedFromCache =
    'Нет связи с сервером — по данным этого устройства касса закрыта; если '
    'смену уже открыли, это станет видно, когда связь вернётся.';

/// Исключение «без смены» у сотрудника есть, но клиника его выключила
/// (`clinics/{id}.cash_override_allowed == false`).
///
/// Говорится словами там, где раньше была кнопка «без смены»: иначе
/// директор с правом `cash.override` видел бы просто «касса закрыта» и
/// искал бы исключение, которого здесь нет по решению владельца.
const String kCashOverrideOffByClinic =
    'Исключение «без смены» в этой клинике выключено владельцем платформы: '
    'деньги принимаются и выдаются только в открытую смену.';

/// Почему «смена открыта», а касса ещё не заведена (см.
/// [CashAvailability.registerMissing]).
const String kCashRegisterMissingExplanation =
    'Смена открыта по старой схеме, а касса в системе ещё не заведена '
    '(обновление прошло без миграции). Её заведёт первая операция в кассе — '
    'оплата, расход, изъятие — или запись платного приёма сотрудником кассы. '
    'До этого платную запись без права приёма оплаты сервер не примет.';

class CashAvailability {
  const CashAvailability({
    required this.status,
    this.register,
    this.shift,
    this.unknownReason,
    this.fromCache = false,
    this.canOverride = false,
    this.registerMissing = false,
    this.overrideOffByClinic = false,
  });

  const CashAvailability.notUsed()
    : status = CashStatus.notUsed,
      register = null,
      shift = null,
      unknownReason = null,
      fromCache = false,
      canOverride = false,
      registerMissing = false,
      overrideOffByClinic = false;

  final CashStatus status;

  /// Документ кассы; `null` — кассы ещё нет или он не прочитан.
  final CashRegister? register;

  /// Открытая смена (только при [CashStatus.open]).
  final CashShift? shift;

  /// Причина «неизвестно» (только при [CashStatus.unknown]).
  final CashUnknownReason? unknownReason;

  /// Состояние известно по памяти устройства (связи нет) — может быть
  /// устаревшим; экран говорит это словами.
  final bool fromCache;

  /// Исключение «без смены» действует для этого сотрудника: право
  /// `cash.override` И клиника его не выключила
  /// ([overrideOffByClinic] == false).
  final bool canOverride;

  /// У сотрудника есть `cash.override`, но клиника выключила исключение
  /// (`cash_override_allowed == false`): кнопок «без смены» нет, и экраны
  /// говорят это словами ([kCashOverrideOffByClinic]). Правила откажут и
  /// без экрана (`overrideOk`).
  final bool overrideOffByClinic;

  /// Смена открыта по СТАРОЙ схеме, а кассы (документа с замком) ещё нет —
  /// выкатка прошла без миграции.
  ///
  /// Отдельное состояние, а не просто «открыта»: правила пропускают деньги и
  /// платную запись только через замок кассы. Денежные операции в кассе
  /// заводят её сами (`lockForMoney`), запись платного приёма — тоже, если у
  /// сотрудника есть `payments.create` (`VisitRepository.create`); всем
  /// остальным сервер платную запись до этого не примет — экран обязан это
  /// сказать, а не обещать «касса открыта». Статус при этом [CashStatus.open]:
  /// смена действительно открыта, кассир в ней работает, и экраны кассы
  /// (их переключатели по статусу) показывают её как есть.
  final bool registerMissing;

  bool get isOpen => status == CashStatus.open;
  bool get isKnown => status != CashStatus.unknown;

  /// Можно ли пытаться провести денежную операцию: открыта смена или есть
  /// исключение. При [CashStatus.unknown] — тоже да: пусть решают правила,
  /// а экран предупредит, что состояние неизвестно.
  bool get canTakeMoney =>
      status == CashStatus.open ||
      status == CashStatus.closedWithOverride ||
      status == CashStatus.unknown;

  /// Операция пойдёт как исключение «без смены»: экран обязан спросить
  /// причину (от 10 символов) и передать её в репозиторий.
  bool get requiresOverrideReason => status == CashStatus.closedWithOverride;

  /// Касса закрыта без права исключения: кнопки денежных операций прячут
  /// или выключают с этим объяснением.
  bool get blocksMoney => status == CashStatus.closed;

  String? get shiftId => shift?.id;

  /// Смена открыта больше суток (`null` — момент открытия неизвестен).
  bool? longOpen(DateTime now) => shift?.isLongOpen(now);

  /// Короткая подпись для плашки.
  String get label => switch (status) {
    CashStatus.open =>
      registerMissing ? 'Смена открыта · касса не заведена' : 'Касса открыта',
    CashStatus.closed => 'Касса закрыта',
    CashStatus.closedWithOverride => 'Касса закрыта · доступно исключение',
    CashStatus.unknown => 'Состояние кассы неизвестно',
    CashStatus.notUsed => 'Касса не ведётся',
  };

  /// Объяснение для кассира, регистратора и руководителя.
  String get explanation => switch (status) {
    CashStatus.open =>
      registerMissing
          ? kCashRegisterMissingExplanation
          : fromCache
          ? 'Смена открыта (по данным устройства — связи с сервером нет).'
          : 'Смена открыта — можно принимать и выдавать деньги.',
    CashStatus.closed =>
      '${fromCache ? '$kCashClosedFromCache ' : ''}'
          'Смена не открыта: оплата, возвраты, расходы и платная запись '
          'недоступны. Медицинская работа — приёмы, анализы, карты — идёт как '
          'обычно. Откройте смену в кассе.'
          '${overrideOffByClinic ? ' $kCashOverrideOffByClinic' : ''}',
    CashStatus.closedWithOverride =>
      '${fromCache ? '$kCashClosedFromCache ' : ''}'
          'Смена не открыта. Провести операцию можно только как исключение — с '
          'причиной не короче 10 символов; она попадёт в отчёты и журнал.',
    CashStatus.unknown =>
      kCashUnknownLabels[unknownReason ?? CashUnknownReason.error]!,
    CashStatus.notUsed => 'У клиники нет модуля «Касса» — смены не ведутся.',
  };
}

/// Чистое правило состояния кассы — по входам провайдеров (проверяется
/// тестом без Firestore).
///
/// [registerError]/[shiftError] — ошибки чтения: нет связи → «неизвестно,
/// нет связи», нет права → «неизвестно, нет доступа», прочее → «ошибка».
/// Ни одна ошибка не превращается в «закрыто»: закрытая касса — это факт, а
/// не догадка.
///
/// [registerFromCache]/[shiftFromCache] — ответ из памяти устройства (связи
/// нет): подписка в этом случае не падает, а отдаёт кэш. Состояние остаётся
/// тем, что в кэше, но [CashAvailability.fromCache] говорит экрану, что оно
/// может быть устаревшим (см. [kCashClosedFromCache]).
///
/// [clinicAllowsOverride] — `Clinic.cashOverrideAllowed` клиники сессии
/// (нет поля или документ ещё не загружен — `true`, как было). `false`
/// снимает исключение даже у держателя `cash.override`: правила откажут
/// (`overrideOk`), и экран не должен предлагать кнопку, которая упадёт.
CashAvailability resolveCashAvailability({
  required bool moduleOn,
  required bool signedIn,
  required bool canRead,
  required bool canOverride,
  bool clinicAllowsOverride = true,
  required bool registerLoaded,
  CashRegister? register,
  bool registerFromCache = false,
  Object? registerError,
  required bool shiftLoaded,
  CashShift? shift,
  bool shiftFromCache = false,
  Object? shiftError,
}) {
  final fromCache = registerFromCache || shiftFromCache;
  if (!moduleOn) return const CashAvailability.notUsed();
  final offByClinic = canOverride && !clinicAllowsOverride;
  // Дальше «может ли исключение» — только с разрешения клиники.
  canOverride = canOverride && clinicAllowsOverride;
  CashAvailability unknown(CashUnknownReason r) => CashAvailability(
    status: CashStatus.unknown,
    unknownReason: r,
    register: register,
    canOverride: canOverride,
  );
  if (!signedIn) return unknown(CashUnknownReason.loading);
  if (!canRead) return unknown(CashUnknownReason.noAccess);
  final error = registerError ?? shiftError;
  if (error != null) return unknown(_reasonOf(error));
  if (!registerLoaded || !shiftLoaded) {
    return unknown(CashUnknownReason.loading);
  }
  if (shift != null && shift.isOpen) {
    return CashAvailability(
      status: CashStatus.open,
      register: register,
      shift: shift,
      fromCache: fromCache,
      canOverride: canOverride,
      // Документ кассы прочитан, и его нет: смена — старой схемы.
      registerMissing: register == null,
    );
  }
  return CashAvailability(
    status: canOverride ? CashStatus.closedWithOverride : CashStatus.closed,
    register: register,
    fromCache: fromCache,
    canOverride: canOverride,
    overrideOffByClinic: offByClinic,
  );
}

CashUnknownReason _reasonOf(Object error) {
  if (error is FirebaseException) {
    return switch (error.code) {
      'unavailable' => CashUnknownReason.offline,
      'permission-denied' => CashUnknownReason.noAccess,
      _ => CashUnknownReason.error,
    };
  }
  return CashUnknownReason.error;
}
