import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/auth/application/auth_controller.dart';
import '../../features/clinic_settings/data/clinic_settings_repository.dart';
import '../../features/clinics/data/clinics_repository.dart';
import '../theme/app_colors.dart';
import 'clinic_scope.dart';
import 'clinic_types.dart';
import 'module_access.dart';
import 'session_clock.dart';

/// Медданные клиники владельцу платформы — только по разрешению её
/// супер-админа (фаза 5ж «Ибн Сина», PHASE5_TZ 3.4, 4.7, 5.11; решение
/// владельца 6).
///
/// КАК ЭТО УСТРОЕНО. Разрешение — поле `platform_medical_read_until`
/// документа `clinic_settings/{клиника}`: момент, до которого владелец
/// платформы читает медданные клиники. Ставит и снимает его только
/// супер-админ самой клиники, не дольше 31 дня, с записью журнала
/// (`ClinicSettingsRepository.setPlatformMedGrant`). Правила читают его на
/// каждом запросе владельца к медицинской коллекции ЧУЖОЙ клиники
/// (`platformMedRead`); сотрудники клиники отвечают `sameClinic()` раньше и
/// этой проверки не платят.
///
/// ЧЕСТНАЯ ГРАНИЦА (ТЗ 0, «Чего правила не могут»). Это мера с журналом, а
/// не стена: владелец — он же владелец проекта Firebase, и консоль Firebase
/// правила обходит; завести себе учётную запись в клинике или повысить там
/// сотрудника до супер-админа он тоже может — это всегда видно в журнале
/// клиники и полосой у её супер-админа (`platform_marks.dart`). Тексты
/// приложения этого не скрывают и не обещают большего.
///
/// Здесь — клиентская сторона: что считается «закрыто», провайдер
/// состояния для клиники сессии, экран «закрыто» вместо раздела и список
/// разделов, которые без разрешения не строятся вовсе (их запросы не
/// уходят на сервер).

/// Поле разрешения в `clinic_settings/{id}`.
const String kPlatformMedUntilKey = 'platform_medical_read_until';

/// Дольше этого разрешение не выдаётся (правило `medGrantOk`: не позже
/// «сейчас сервера» + 31 день).
const Duration kPlatformMedGrantMax = Duration(days: 31);

/// Кнопки «Открыть на …» в «Настройках клиники» (ТЗ 5.11).
const List<({String label, Duration duration})> kPlatformMedGrantPresets =
    <({String label, Duration duration})>[
      (label: 'Открыть на 24 часа', duration: Duration(hours: 24)),
      (label: 'На 7 дней', duration: Duration(days: 7)),
    ];

/// Модули журнала, которые владелец платформы читает у ЛЮБОЙ клиники и без
/// разрешения: записи о сотрудниках, ролях, клинике и её настройках — не
/// медданные (требование 11.6). Тот же список — в правиле чтения `audit`;
/// сторож — `test/p5zh_platform_med_test.dart`.
const List<String> kPlatformAuditAlwaysModules = <String>[
  'staff',
  'roles',
  'clinics',
  'clinic_settings',
];

/// Коллекции, которые правила отдают владельцу платформы в чужой клинике
/// только по разрешению (`platformMedRead`; ТЗ 4.7, вопрос 5 — приёмы и
/// счета закрыты вместе с медданными). `audit` — частично: записи модулей
/// [kPlatformAuditAlwaysModules] видны всегда. Платежи, возвраты и кассовые
/// документы — суммы — видны владельцу всегда и сюда не входят.
///
/// Сторож — `test/rules_modules_guard_test.dart` («медицинские коллекции»):
/// каждая из них читается владельцем только через `platformMedRead`.
const Set<String> kPlatformMedCollections = <String>{
  'patients',
  'visits',
  'encounters',
  'attachments',
  'orders',
  'analyses',
  'fibroscan',
  'emergency_notices',
  'treatment_courses',
  'invoices',
  'document_issues',
  'access_log',
  'audit',
};

/// Текст на месте закрытого раздела (ТЗ 5.11) — не ошибка и не пустой
/// список.
const String kPlatformMedClosedText =
    'Медданные этой клиники закрыты для владельца платформы. Доступ '
    'открывает супер-админ клиники в «Настройках клиники».';

/// Пояснение под [kPlatformMedClosedText]: честная граница меры.
const String kPlatformMedClosedNote =
    'Разрешение выдаётся на срок (не дольше 31 дня) и записывается в журнал '
    'клиники. Записи журнала о сотрудниках, ролях и настройках клиники вам '
    'видны и без разрешения.';

/// Разрешение проверить не удалось (настройки клиники не прочитались).
const String kPlatformMedUncheckedText =
    'Не удалось проверить, открыла ли клиника доступ к медданным (нет связи '
    'или настройки клиники не прочитались), — пока медданные не '
    'запрашиваются. Обновите страницу, когда связь вернётся.';

/// Клиника приостановлена — медданные закрыты и при действующем
/// разрешении (правило `platformMedRead` смотрит `active`, ревью 5ж).
const String kPlatformMedSuspendedText =
    'Клиника приостановлена — её медданные закрыты для владельца платформы и '
    'при действующем разрешении: пока клиника приостановлена, её супер-админ '
    'не может ни открыть, ни закрыть доступ. Снимите приостановку в окне '
    '«Клиники».';

/// Пометка журнала у клиники без разрешения (ТЗ 5.10).
const String kPlatformMedAuditNote =
    'Нет разрешения клиники на медданные — показаны только записи о '
    'сотрудниках, ролях, клинике и настройках клиники. Доступ открывает '
    'супер-админ клиники в «Настройках клиники».';

/// Медданные клиники закрыты для владельца платформы — запрос не делался.
///
/// Бросают репозитории медицинских коллекций по [ClinicScope.medicalClosed]
/// (запрос на сервер не уходит); [friendlyError] отдаёт [message], а
/// `AsyncValueWidget` показывает вместо ошибки экран «закрыто».
class PlatformMedClosed implements Exception {
  const PlatformMedClosed([this.message = kPlatformMedClosedText]);

  final String message;

  @override
  String toString() => message;
}

/// Не запрашивать медицинскую коллекцию, если медданные клиники сессии
/// закрыты для вошедшего владельца платформы. Сотрудникам клиник и
/// владельцу в домашней клинике — ничего (см. [ClinicScope.medicalClosed]).
void ensurePlatformMedReadable() {
  if (ClinicScope.medicalClosed) throw const PlatformMedClosed();
}

/// [db] после проверки [ensurePlatformMedReadable] — для геттеров коллекций
/// медицинских репозиториев: `get _col => platformMedDb(_db).collection('…')`.
/// Сотрудникам клиник — тот же [db] без всяких условий.
FirebaseFirestore platformMedDb(FirebaseFirestore db) {
  ensurePlatformMedReadable();
  return db;
}

/// Состояние доступа к медданным клиники сессии.
enum PlatformMedState {
  /// Вошедший — не владелец платформы, или это его домашняя клиника:
  /// разрешение его не касается.
  notApplicable,

  /// Владелец платформы в чужой клинике с действующим разрешением.
  open,

  /// Разрешения нет, оно истекло или проверить его не удалось.
  closed,

  /// Настройки клиники ещё грузятся: медданные не запрашиваются, экран
  /// ждёт (не «закрыто» и не «открыто»).
  unknown,
}

/// Доступ владельца платформы к медданным клиники сессии.
@immutable
class PlatformMedAccess {
  const PlatformMedAccess(
    this.state, {
    this.until,
    this.checkFailed = false,
    this.suspended = false,
  });

  static const PlatformMedAccess notApplicable = PlatformMedAccess(
    PlatformMedState.notApplicable,
  );

  final PlatformMedState state;

  /// До какого момента открыто (только [PlatformMedState.open]).
  final DateTime? until;

  /// Закрыто потому, что настройки клиники не прочитались.
  final bool checkFailed;

  /// Закрыто потому, что клиника приостановлена (разрешение при этом может
  /// действовать — правила его не применяют, пока клиника приостановлена).
  final bool suspended;

  /// Медданные можно запрашивать.
  bool get readable =>
      state == PlatformMedState.notApplicable || state == PlatformMedState.open;

  @override
  bool operator ==(Object other) =>
      other is PlatformMedAccess &&
      other.state == state &&
      other.until == until &&
      other.checkFailed == checkFailed &&
      other.suspended == suspended;

  @override
  int get hashCode => Object.hash(state, until, checkFailed, suspended);

  @override
  String toString() => 'PlatformMedAccess($state, $until)';
}

/// Чистая функция: доступ владельца платформы к медданным клиники.
///
/// * [isPlatformAdmin] ложно или клиника — домашняя ([homeClinic]):
///   [PlatformMedState.notApplicable]. Владелец без домашней клиники
///   (`homeClinic == null`) чужой в любой клинике — как в правилах.
/// * [settingsLoaded] ложно — [PlatformMedState.unknown].
/// * [settingsFailed] — закрыто с пометкой «проверить не удалось».
/// * Клиника приостановлена ([clinicSuspended]) — закрыто с пометкой
///   `suspended`, и при действующем сроке: правило `platformMedRead`
///   смотрит `active` клиники (ревью 5ж).
/// * Срок [until] позже [now] — открыто; иначе (нет срока, `null`, прошёл,
///   документа настроек нет) — закрыто, как и решают правила.
PlatformMedAccess platformMedAccessOf({
  required bool isPlatformAdmin,
  required String? clinicId,
  required String? homeClinic,
  required bool settingsLoaded,
  bool settingsFailed = false,
  DateTime? until,
  required DateTime now,
  bool clinicSuspended = false,
}) {
  if (!isPlatformAdmin || clinicId == null || clinicId.isEmpty) {
    return PlatformMedAccess.notApplicable;
  }
  if (clinicId == homeClinic) return PlatformMedAccess.notApplicable;
  if (settingsFailed) {
    return const PlatformMedAccess(PlatformMedState.closed, checkFailed: true);
  }
  if (!settingsLoaded) return const PlatformMedAccess(PlatformMedState.unknown);
  if (clinicSuspended) {
    return const PlatformMedAccess(PlatformMedState.closed, suspended: true);
  }
  if (until != null && now.isBefore(until)) {
    return PlatformMedAccess(PlatformMedState.open, until: until);
  }
  return const PlatformMedAccess(PlatformMedState.closed);
}

/// «Сейчас» для сроков разрешения: с серверной поправкой, если она есть.
DateTime platformMedNow() => SessionClock.serverNow() ?? DateTime.now();

/// Доступ к медданным клиники СЕССИИ для вошедшего.
///
/// Живой: по подписке на настройки клиники (`clinicSettingsProvider`) — супер
/// клиники открыл доступ, и разделы открываются без перезагрузки; срок
/// прошёл — закрываются сами (таймер).
///
/// Заодно выставляет [ClinicScope.medGrantClinic]/[ClinicScope.medGrantUntil]
/// — по ним репозитории без `ref` не делают запросов, которые правила
/// отклонят. keep-alive и в `kClinicScopedProviders`: клиника сессии — не
/// реактивный статик, и после переключения клиники владельцем провайдер
/// пересчитывается сбросом.
final platformMedAccessProvider = Provider<PlatformMedAccess>((ref) {
  final user = ref.watch(authControllerProvider.select((s) => s.user));
  final clinicId = ClinicScope.current;
  final isPlatform = user?.isPlatformAdmin ?? false;
  if (!isPlatform ||
      clinicId == null ||
      clinicId.isEmpty ||
      clinicId == ClinicScope.homeClinic) {
    return PlatformMedAccess.notApplicable;
  }
  final settings = ref.watch(clinicSettingsProvider);
  final saved = settings.valueOrNull;
  // Значение прежней клиники (после переключения подписка ещё не пришла) —
  // «ещё не знаем», а не её разрешение.
  final loaded =
      settings.hasValue &&
      !settings.isLoading &&
      (saved == null || saved.clinicId == clinicId);
  final access = platformMedAccessOf(
    isPlatformAdmin: true,
    clinicId: clinicId,
    homeClinic: ClinicScope.homeClinic,
    settingsLoaded: loaded,
    settingsFailed: settings.hasError && !settings.isLoading,
    until: saved?.clinicId == clinicId ? saved?.platformMedicalReadUntil : null,
    now: platformMedNow(),
    // Документ клиники не загружен — не приостановлена (как правила при
    // отсутствии документа); загрузится — пересчёт сам.
    clinicSuspended:
        ref.watch(clinicAccessProvider)?.level == ClinicAccessLevel.suspended,
  );
  ClinicScope.medGrantClinic = clinicId;
  ClinicScope.medGrantUntil = access.state == PlatformMedState.open
      ? access.until
      : null;
  final until = access.until;
  if (access.state == PlatformMedState.open && until != null) {
    // Срок прошёл — пересчёт сам. Не дольше суток за раз: на web таймер
    // длиннее ~24,8 суток переполняется и срабатывает сразу.
    var wait = until.difference(platformMedNow()) + const Duration(seconds: 1);
    if (wait > const Duration(days: 1)) wait = const Duration(days: 1);
    if (wait.isNegative) wait = Duration.zero;
    final timer = Timer(wait, ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }
  return access;
});

/// Можно ли вошедшему читать медданные клиники [clinicId] (фаза 5ж) — для
/// мест, где владелец платформы смотрит НЕ только клинику сессии: «Все
/// клиники» в «Финансах» и в журнале.
///
/// Не владелец платформы и домашняя клиника — `true` без чтения. Клиника
/// сессии — по живому [platformMedAccessProvider]. Остальные — разовым
/// чтением `clinic_settings/{id}`; не прочиталось — `false` (не спрашивать
/// сервер о том, что он, скорее всего, не отдаст; экран говорит почему).
/// Приостановленная клиника (реестр клиник, `active == false`) — `false`
/// и при действующем сроке: правило `platformMedRead` смотрит `active`.
final platformMedReadableProvider = FutureProvider.autoDispose
    .family<bool, String>((ref, clinicId) async {
      final user = ref.watch(authControllerProvider.select((s) => s.user));
      if (!(user?.isPlatformAdmin ?? false)) return true;
      if (clinicId == ClinicScope.homeClinic) return true;
      if (clinicId == ClinicScope.current) {
        final a = ref.watch(platformMedAccessProvider);
        if (a.state != PlatformMedState.unknown) return a.readable;
      }
      try {
        final until = await ref
            .watch(clinicSettingsRepositoryProvider)
            .readPlatformMedUntil(clinicId);
        if (until == null || !platformMedNow().isBefore(until)) return false;
        final clinics = await ref.watch(clinicsProvider.future);
        for (final c in clinics) {
          if (c.id == clinicId) return c.active;
        }
        // В реестре нет (наследие без документа клиники) — как правила.
        return true;
      } catch (_) {
        return false;
      }
    });

/// Разделы, которые у владельца платформы без разрешения клиники НЕ
/// СТРОЯТСЯ: вместо них — [PlatformMedClosedView], запросы раздела на сервер
/// не уходят. Значение — пояснение к разделу (пусто — общее).
///
/// Здесь разделы, чьё содержимое — карты, приёмы, анализы, исследования,
/// счета пациентов. Не здесь: «Журнал изменений» (записи о сотрудниках,
/// ролях и настройках видны всегда — запрос с фильтром модуля), «Финансы»
/// (суммы платежей, возвратов и смен видны всегда; приёмы и счета там не
/// запрашиваются — `FinanceSources.medClosed`), «Сотрудники», «Настройки
/// клиники», «Клиники», справочники.
const Map<String, String> kPlatformMedClosedRoutes = <String, String>{
  '/dashboard':
      'Сводка показывает приёмы, пациентов и исследования клиники — они '
      'закрыты вместе с медданными.',
  '/reception': '',
  '/patients': '',
  '/visit-journal': '',
  '/cabinets': 'Очередь кабинетов — это приёмы пациентов.',
  '/board': 'Табло показывает вызовы пациентов.',
  '/payments':
      'Касса показывает приёмы и счета пациентов — они закрыты вместе с '
      'медданными. Суммы платежей, возвратов и смен видны в «Финансах».',
  '/cash-history':
      'История кассы показывает приёмы и счета пациентов. Суммы платежей, '
      'возвратов и смен видны в «Финансах».',
  '/debts': 'Долги — это счета пациентов.',
  '/reports':
      'Отчёты строятся по приёмам, назначениям и исследованиям. Суммы '
      'платежей, возвратов и смен видны в «Финансах».',
  '/notices': '',
  '/followup': '',
  '/orders': '',
  '/lab': '',
  '/analyses': '',
  '/fibroscan': '',
  '/access-log': '',
};

/// Пояснение раздела [loc], если он закрывается без разрешения; `null` —
/// раздел открыт всегда.
String? platformMedClosedRouteNote(String loc) {
  for (final e in kPlatformMedClosedRoutes.entries) {
    if (loc == e.key || loc.startsWith('${e.key}/')) return e.value;
  }
  return null;
}

/// Что показать на месте раздела [loc] при доступе [access]: `null` —
/// раздел как есть; иначе — заглушка (ожидание или «закрыто»).
Widget? platformMedGateFor(String loc, PlatformMedAccess access) {
  if (access.readable) return null;
  final note = platformMedClosedRouteNote(loc);
  if (note == null) return null;
  if (access.state == PlatformMedState.unknown) {
    return const Scaffold(
      backgroundColor: AppColors.bg,
      body: Center(child: CircularProgressIndicator()),
    );
  }
  return PlatformMedClosedView(
    note: note,
    checkFailed: access.checkFailed,
    suspended: access.suspended,
  );
}

/// Экран «медданные закрыты» — вместо раздела, не ошибка.
class PlatformMedClosedView extends StatelessWidget {
  const PlatformMedClosedView({
    super.key,
    this.note = '',
    this.checkFailed = false,
    this.suspended = false,
    this.scaffold = true,
  });

  /// Пояснение к разделу.
  final String note;

  /// Разрешение проверить не удалось.
  final bool checkFailed;

  /// Клиника приостановлена.
  final bool suspended;

  /// Своя страница (раздел оболочки) или вставка в чужой экран.
  final bool scaffold;

  @override
  Widget build(BuildContext context) {
    final body = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_outline, size: 40, color: AppColors.sub),
              const SizedBox(height: 12),
              Text(
                checkFailed
                    ? kPlatformMedUncheckedText
                    : suspended
                    ? kPlatformMedSuspendedText
                    : kPlatformMedClosedText,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
              if (note.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  note,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.sub),
                ),
              ],
              const SizedBox(height: 8),
              const Text(
                kPlatformMedClosedNote,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppColors.muted),
              ),
            ],
          ),
        ),
      ),
    );
    if (!scaffold) return body;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(child: body),
    );
  }
}

String _two(int v) => v.toString().padLeft(2, '0');

/// «ДД.ММ.ГГГГ ЧЧ:ММ» по местному времени.
String platformMedFmt(DateTime d) {
  final l = d.toLocal();
  return '${_two(l.day)}.${_two(l.month)}.${l.year} '
      '${_two(l.hour)}:${_two(l.minute)}';
}

/// Строка состояния для «Настроек клиники» (ТЗ 5.11): «закрыт» или
/// «открыт до ДД.ММ ЧЧ:ММ». [until] — сохранённый срок, [now] — сейчас.
String platformMedStatusText(DateTime? until, DateTime now) {
  if (until != null && now.isBefore(until)) {
    final l = until.toLocal();
    return 'Доступ владельца платформы к медданным: открыт до '
        '${_two(l.day)}.${_two(l.month)} ${_two(l.hour)}:${_two(l.minute)}';
  }
  return 'Доступ владельца платформы к медданным: закрыт';
}
