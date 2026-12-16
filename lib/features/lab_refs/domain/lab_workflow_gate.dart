/// Ворота модуля «Лабораторный процесс» (`lab_workflow`) в интерфейсе.
///
/// Граница — правила Firestore (`clinicHasModule(myClinic(), 'lab_workflow')`
/// внутри `allow` с `moduleOn('analyses')`). Здесь — единая проверка для
/// экранов и веток клиента, чтобы каждая не спрашивала модуль по-своему.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../clinics/domain/clinic.dart';

/// Включён ли «Лабораторный процесс» у клиники СЕССИИ.
///
/// ЗАКРЫТО ПРИ НЕИЗВЕСТНОСТИ — в отличие от `moduleOnProvider`, который,
/// пока документ клиники не загружен, отвечает «да», чтобы меню не мигало.
/// Пока документ не загружен или загружен документ ДРУГОЙ клиники (владелец
/// платформы только что переключился), модуль считается выключенным. Иначе у
/// «Цадмир (основная)» на мгновение загрузки появлялись бы экран утверждения
/// норм, черновой бланк вместо номерного и «нормы не утверждены» вместо
/// флага, — а её лаборатория в это время выдаёт настоящие результаты.
///
/// Без «Лаборатории» модуль тоже выключен: [Clinic.modules] — это уже
/// работающие модули (`effectiveModules` снимает `lab_workflow` без
/// `analyses`, см. `kClientOnlyRequires`).
///
/// [moduleOn] — необязательный ответ `moduleOnProvider(kModLabWorkflow)`
/// (так устроен образец — `labReceptionEnabled`): `false` закрывает ворота,
/// `true` ничего не открывает сверх документа клиники.
bool labWorkflowEnabled({
  required Clinic? clinic,
  required String? sessionClinicId,
  bool moduleOn = true,
}) =>
    moduleOn &&
    clinic != null &&
    sessionClinicId != null &&
    clinic.id == sessionClinicId &&
    clinic.has(kModLabWorkflow);

/// Состояние ворот «Лабораторного процесса» для ЗАПИСИ результата.
enum LabWorkflowState {
  /// Модуль включён у клиники сессии.
  on,

  /// Выключен — прежнее поведение (в том числе у клиники без документа в
  /// реестре: так её читают и меню, и модули).
  off,

  /// Ещё неизвестно: документ клиники грузится, не прочитался или пришёл
  /// документ ДРУГОЙ клиники (переключение у владельца платформы).
  unknown,
}

/// Три состояния вместо «да/нет» [labWorkflowEnabled].
///
/// ЗАЧЕМ. [labWorkflowEnabled] закрыт при неизвестности — для экранов это
/// верно, но запись результата в эти секунды шла прежним путём «Цадмир»:
/// нормы и флаги из ЧЕРНОВЫХ норм справочника, без ключа версии. В клинике-
/// лаборатории такая запись выглядела бы оценённой. Пока состояние
/// [LabWorkflowState.unknown], экран анализов результат не сохраняет и
/// говорит почему. `null` в документе клиники (документа нет) — это
/// [LabWorkflowState.off]: так «Цадмир» без документа в реестре работает как
/// раньше.
LabWorkflowState labWorkflowState({
  required AsyncValue<Clinic?> clinic,
  required String? sessionClinicId,
}) {
  if (sessionClinicId == null) return LabWorkflowState.unknown;
  // Сбой потока ПОСЛЕ загрузки — последнее известное значение, а не
  // «неизвестно»: прервавшаяся подписка на документ клиники сама не
  // возобновляется, и лаборатория «Цадмир» до перезагрузки страницы не могла
  // бы ни сохранить, ни напечатать результат — хотя модуль у неё выключен и
  // до фазы 2 экран анализов от документа клиники не зависел вовсе. Модули
  // меняет только владелец платформы, а не сбой связи; неизвестным остаётся
  // лишь то, что ещё ни разу не загрузилось.
  if (!clinic.hasValue) return LabWorkflowState.unknown;
  final c = clinic.valueOrNull;
  if (c == null) return LabWorkflowState.off;
  if (c.id != sessionClinicId) return LabWorkflowState.unknown;
  return c.has(kModLabWorkflow) ? LabWorkflowState.on : LabWorkflowState.off;
}

/// [labWorkflowState] клиники сессии. Keep-alive и в
/// `kClinicScopedProviders` — тот же довод, что у [labWorkflowOnProvider].
final labWorkflowStateProvider = Provider<LabWorkflowState>((ref) {
  return labWorkflowState(
    clinic: ref.watch(currentClinicProvider),
    sessionClinicId: ClinicScope.current,
  );
});

/// Текст отказа сохранить результат, пока ворота неизвестны.
const String kLabWorkflowUnknownSaveText =
    'Настройки клиники ещё не загрузились — неизвестно, по каким нормам '
    'оценивать результат. Результат не сохранён: подождите несколько секунд '
    'или обновите страницу.';

/// Слова ВМЕСТО бланка ввода (и вместо запасного списка видов), пока ворота
/// неизвестны.
///
/// Раньше экран в эти секунды (и навсегда, если поток документа клиники
/// упал) показывал прежний бланк «Цадмир»: у лаборатории — нормы ЧЕРНОВИКА
/// справочника («норма 3.3–17») и живые «выше нормы» по ним, а при пустом
/// справочнике — гепатологический список видов. Сохранить такое было
/// нельзя, но норма и флаг на экране лаборатории — только из утверждённой
/// версии, а не «пока не нажали Сохранить».
const String kLabWorkflowLoadingText =
    'Настройки клиники загружаются — бланк результата появится, как только '
    'станет известно, по каким нормам его оценивать. Если это затянулось, '
    'обновите страницу.';

/// Слова, когда документ клиники НЕ ЗАГРУЗИЛСЯ (а не грузится): рядом —
/// «Повторить», которая заново подписывается на документ.
const String kLabWorkflowFailedText =
    'Настройки клиники не загрузились — неизвестно, по каким нормам '
    'оценивать результат. Нажмите «Повторить» или обновите страницу.';

/// Текст отказа напечатать бланк или выгрузить журнал, пока ворота
/// неизвестны (см. [labWorkflowForRecords]).
const String kLabWorkflowUnknownPrintText =
    'Настройки клиники ещё не загрузились — неизвестно, по каким нормам '
    'печатать: бланком с номером или черновиком. Ничего не напечатано и не '
    'выгружено: подождите несколько секунд или обновите страницу.';

/// Значение `labWorkflow` для печати и выгрузки ЗАПИСЕЙ [records] при
/// состоянии ворот [state]; `null` — исход зависит от того, что ещё
/// неизвестно, и печатать нельзя.
///
/// Запись с ключом версии норм (`template_version`, есть даже со значением
/// null) решает сама: `analysisNormsUnapproved` и `singleResultView` для неё
/// на ворота не смотрят, и печать одинакова при любом ответе. Запись БЕЗ
/// ключа при неизвестных воротах — нет: у лаборатории она печатается
/// черновиком без номера, у «Цадмир» — бланком с номером и нормами
/// справочника. Раньше печать брала закрытый при неизвестности
/// [labWorkflowOnProvider] (то есть «Цадмир») и выдала бы лаборатории
/// номерной бланк с флагами по черновым нормам.
bool? labWorkflowForRecords(
  Iterable<AnalysisRecord> records,
  LabWorkflowState state,
) => switch (state) {
  LabWorkflowState.on => true,
  LabWorkflowState.off => false,
  LabWorkflowState.unknown =>
    records.every((r) => r.templateTracked) ? true : null,
};

/// Каким путём печатается бланк записи анализа.
enum AnalysisPrintRoute {
  /// Прежний путь «Цадмир»: `issueDocumentNumber` и бланк `analysis_pdf`
  /// (номер, QR и подпись того, кто печатает).
  legacy,

  /// Бланк лаборатории (`labBlankPrinter`): номер — только утверждённому,
  /// подписанты — из записи.
  lab,

  /// Ворота неизвестны, и запись сама не решает — не печатать, сказать
  /// почему ([kLabWorkflowUnknownPrintText]).
  unknown,

  /// Запись процесса исследования (со статусом), а модуль у клиники сейчас
  /// выключен — не печатать ([kLabResultModuleOffPrintText]).
  labModuleOff,
}

/// Отказ печатать запись процесса исследования, когда «Лабораторный
/// процесс» у клиники выключен.
const String kLabResultModuleOffPrintText =
    'Результат внесён в «Лабораторном процессе», а модуль у клиники сейчас '
    'выключен — бланк не напечатан: номер, исполнителя и утвердившего по '
    'такому результату ставит только бланк лаборатории. Обратитесь к '
    'администратору платформы.';

/// Путь печати записи [r] при состоянии ворот [state].
///
/// Запись со СТАТУСОМ (внесена в «Лабораторном процессе») прежним путём не
/// печатается НИКОГДА (ревью фазы 3). Раньше путь решали одни ворота:
/// владелец выключил клинике модуль (пауза, откат) — и «Готово — ждёт
/// проверки» уходил прежним путём бланком С НОМЕРОМ и QR, подписанным тем,
/// кто нажал «Печать», без пометки «не утверждён»; правила прежний номер
/// у клиники без модуля пропускают. Теперь такая запись идёт только в бланк
/// лаборатории (он сам решает: номерной или предварительный), а при
/// выключенном модуле — отказ словами. Запись без статуса — как раньше
/// ([labWorkflowForRecords]).
AnalysisPrintRoute analysisPrintRoute(
  AnalysisRecord r,
  LabWorkflowState state,
) {
  if (r.statusTracked) {
    return switch (state) {
      LabWorkflowState.off => AnalysisPrintRoute.labModuleOff,
      // Пока ворота неизвестны, запись процесса — всё равно лаборатория:
      // бланк лаборатории сам откажет словами до любой записи.
      _ => AnalysisPrintRoute.lab,
    };
  }
  return switch (labWorkflowForRecords([r], state)) {
    true => AnalysisPrintRoute.lab,
    false => AnalysisPrintRoute.legacy,
    null => AnalysisPrintRoute.unknown,
  };
}

/// [labWorkflowEnabled] для клиники текущей сессии — для экранов.
///
/// Производный от документа клиники и пересчитывается сам, но стоит в
/// `kClinicScopedProviders` (как `kkmEnabledProvider`): он решает, откуда
/// брать норму и флаг и как печатать бланк, и следующий вошедший из другой
/// клиники не должен получить ответ прежней ни на мгновение.
final labWorkflowOnProvider = Provider<bool>((ref) {
  final clinic = ref.watch(currentClinicProvider).valueOrNull;
  return labWorkflowEnabled(
    clinic: clinic,
    sessionClinicId: ClinicScope.current,
  );
});

/// Простой режим бланка ([kModLabBlank]) у клиники сессии: модуль включён,
/// «Лабораторного процесса» нет. ЗАКРЫТО ПРИ НЕИЗВЕСТНОСТИ, как
/// [labWorkflowEnabled]: пока документ клиники не загружен (или он другой
/// клиники), запись печатается прежним бланком, а не бланком чужой клиники.
bool labBlankSimpleEnabled({
  required Clinic? clinic,
  required String? sessionClinicId,
}) =>
    clinic != null &&
    sessionClinicId != null &&
    clinic.id == sessionClinicId &&
    labBlankSimpleOn(clinic.modules);

/// [labBlankSimpleEnabled] для клиники текущей сессии.
final labBlankSimpleProvider = Provider<bool>((ref) {
  final clinic = ref.watch(currentClinicProvider).valueOrNull;
  return labBlankSimpleEnabled(
    clinic: clinic,
    sessionClinicId: ClinicScope.current,
  );
});
