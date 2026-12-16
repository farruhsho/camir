import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/analyses/data/analyses_repository.dart';
import '../../features/cabinets/data/cabinets_repository.dart';
import '../../features/devices/data/devices_repository.dart';
import '../../features/followup/data/followup_repository.dart';
import '../../features/icd/data/icd_repository.dart';
import '../../features/notices/data/notices_repository.dart';
import '../../features/orders/data/orders_repository.dart';
import '../../features/orders/presentation/reception_lab_orders.dart';
import '../../features/payments/data/invoices_repository.dart';
import '../../features/service_costing/data/service_materials_repository.dart';
import '../../features/therapy/data/courses_repository.dart';
import '../../features/analysis_types/data/analysis_types_repository.dart';
import '../../features/audit/data/audit_repository.dart';
import '../../features/auth/data/auth_repository.dart';
import '../../features/clinic_settings/data/clinic_settings_repository.dart';
import '../../features/clinics/data/clinics_repository.dart';
import '../../features/dashboard/data/dashboard_repository.dart';
import '../../features/fibroscan/data/fibroscan_repository.dart';
import '../../features/fibroscan_refs/data/fibroscan_refs_repository.dart';
import '../../features/finance/application/finance_providers.dart';
import '../../features/inventory/data/categories_repository.dart';
import '../../features/inventory/data/suppliers_repository.dart';
import '../../features/inventory/data/warehouse_repository.dart';
import '../../features/lab_refs/data/analysis_type_versions_repository.dart';
import '../../features/lab_refs/domain/lab_workflow_gate.dart';
import '../../features/patients/application/search_index_healer.dart';
import '../../features/patients/presentation/patients_screen.dart';
import '../../features/payments/application/cash_providers.dart';
import '../../features/payments/data/awaiting_visits_repository.dart';
import '../../features/payments/data/cash_adjustments_repository.dart';
import '../../features/payments/data/cash_repository.dart';
import '../../features/payments/data/refunds_repository.dart';
import '../../features/payments/data/expenses_repository.dart';
import '../../features/payments/data/payments_repository.dart';
import '../../features/payments/data/services_repository.dart';
import '../../features/referrals/data/referral_kinds_repository.dart';
import '../../features/staff/data/clinic_roles_repository.dart';
import '../../features/staff/data/staff_repository.dart';
import '../../features/staff/presentation/clinic_roles_screen.dart'
    show pendingRolePropagationProvider;
import '../../features/visits/data/visit_repository.dart';
import '../navigation/patient_intents.dart';
import '../widgets/pay_method_selector.dart';
import 'clinic_scope.dart';
import 'module_access.dart';
import 'platform_med_access.dart';

/// Провайдеры, закешированные под конкретный `clinic_id`.
///
/// Это keep-alive (не autoDispose) провайдеры: они переживают уход с экрана и
/// держат данные ТОЙ клиники, под которую загрузились. Поэтому при любой смене
/// скоупа сессии — переключении клиники, ВЫХОДЕ и ВХОДЕ — их обязательно
/// сбрасывать, иначе следующий пользователь на этом же рабочем месте увидит
/// данные предыдущего. У Firestore включена офлайн-персистентность, так что
/// подписка отдаёт документы из локального кэша, не спрашивая сервер.
///
/// autoDispose-провайдеры сюда не входят: они перечитаются сами при заходе на
/// экран. Инвалидировать их всё равно безопасно (no-op, если не активны).
/// Исключение — ДНЕВНЫЕ autoDispose (запрос по «сегодня»): открытый экран
/// держит их через полночь, а сторож полуночи сбрасывает только этот
/// список (см. конец списка и test/clinic_scope_guard_test.dart).
final List<ProviderOrFamily> kClinicScopedProviders = <ProviderOrFamily>[
  todayVisitsProvider,
  todayPaymentsProvider,
  todayRefundsProvider,
  currentShiftProvider,
  todayWithdrawalsProvider,
  todayExpensesProvider,
  expenseCategoriesProvider,
  activeServicesProvider,
  allServicesProvider,
  // Справочник направлений клиники (Регистратура, карта, «Направления и
  // услуги»). Без сброса владелец платформы после переключения клиники
  // выбирал бы направления ПРЕЖНЕЙ клиники, и в приём легли бы её ключи.
  allReferralKindsProvider,
  activeReferralKindsProvider,
  analysesListProvider,
  fibroscanListProvider,
  warehouseStockProvider,
  warehouseMovementsProvider,
  productCategoriesProvider,
  suppliersProvider,
  analysisTypesProvider,
  activeAnalysisTypesProvider,
  fibroRefsProvider,
  staffListProvider,
  // Роли клиники (фаза 5д) — свои у каждой клиники; и незаконченный разнос
  // правки роли — он про носителей ЭТОЙ клиники.
  clinicRolesProvider,
  pendingRolePropagationProvider,
  auditLogProvider,
  dashboardProvider,
  patientsListProvider,
  // Дописано после проверки: тринадцать провайдеров с данными клиники жили
  // мимо этого списка и переживали ВЫХОД из системы. Firestore с включённой
  // офлайн-персистентностью отдаёт их из локального кэша, не спрашивая сервер,
  // поэтому правила безопасности здесь не спасали. Среди них — извещения ф.058
  // (ФИО плюс подтверждённый гепатит) и recall-лист.
  noticesProvider,
  debtsProvider,
  followUpTasksProvider,
  activeCoursesProvider,
  openOrdersProvider,
  cabinetsProvider,
  boardCallsProvider,
  devicesProvider,
  icdCodesProvider,
  activeIcdCodesProvider,
  serviceMaterialsProvider,
  unitCostsProvider,
  clinicsProvider,
  currentClinicProvider,
  // Настройки клиники (реквизиты, логотип) — по ним печатается каждый чек.
  // Без сброса владелец платформы, переключившись в другую клинику,
  // печатал бы её чек с логотипом и ИНН прежней.
  clinicSettingsProvider,
  // Доступ владельца платформы к медданным клиники сессии (фаза 5ж): он
  // читает статик ClinicScope.current, поэтому после переключения клиники
  // обязан пересчитаться — иначе разделы «Ибн Сина» открылись бы по
  // разрешению, узнанному для другой клиники (или наоборот закрылись бы).
  platformMedAccessProvider,
  // Модуль «ККМ» активной клиники. Производный от документа клиники и сам
  // пересчитался бы, но он решает, спрашивать ли номер чека после оплаты:
  // следующий вошедший из клиники без аппарата не должен получить его по
  // признаку прежней клиники ни на мгновение.
  kkmEnabledProvider,
  // «Оплата в Регистратуре» активной клиники — тот же довод, что у ККМ: он
  // решает, проводит ли регистрация платного приёма деньги сразу. Следующий
  // вошедший из клиники «через кассу» не должен получить приём денег при
  // регистрации по признаку прежней клиники ни на мгновение.
  payAtRegistrationProvider,
  // «Лабораторный процесс» активной клиники — тот же довод, что у ККМ: он
  // решает, откуда брать норму и флаг результата и как печатать бланк.
  // Следующий вошедший из клиники без модуля («Цадмир (основная)») не должен
  // получить флаги «по утверждённой версии» прежней клиники ни на мгновение.
  labWorkflowOnProvider,
  labWorkflowStateProvider,
  labBlankSimpleProvider,
  // Утверждённые версии норм (фаза 2): нормы и источники ЭТОЙ клиники,
  // keep-alive семейства — их читают и в пути записи результата.
  approvedVersionProvider,
  currentApprovedVersionProvider,
  // Список специалистов для выбора исполнителя при оплате. Поймано сторожем
  // (test/clinic_scope_guard_test.dart) в тот же день, когда провайдер
  // появился, — ровно для этого он и написан.
  specialistsProvider,
  // Незакрытые смены прошлых дней — данные клиники, живая подписка.
  staleOpenShiftsProvider,
  // Передача пациента между экранами. Непрочитанное намерение (нажали
  // «Записать на приём» и вышли) держит пациента с ФИО и телефоном — следующий
  // вошедший открыл бы Регистратуру с чужой картой.
  receptionPrefillProvider,
  analysesPrefillProvider,
  fibroscanPrefillProvider,
  // Оплата посещения из «Журнала посещений»: непрочитанное намерение держит
  // чужое посещение с ФИО и суммой — следующий вошедший открыл бы окно
  // оплаты прежней клиники.
  receptionPayVisitProvider,
  // Запомненный способ оплаты — привычка ЭТОГО кассира: следующий за общим
  // компьютером начинает с наличных, а не с чужой «Карты».
  lastPayMethodProvider,
  // Достройка поискового индекса — своя для каждой клиники: после смены
  // клиники или входа другого сотрудника проверка должна пройти заново.
  searchIndexHealerProvider,
  // «Финансы»: выбранный период, сравнение и «все клиники» владельца. Не
  // данные, а выбор — но выбор ЭТОГО сотрудника в ЭТОЙ клинике: следующий
  // вошедший начинает с «Этого месяца», а не с чужого периода и чужого
  // охвата клиник. Сброс в полночь заодно пересчитывает пресет от нового дня.
  financePeriodProvider,
  financeCompareProvider,
  financeAllClinicsProvider,
  // Касса по замку (docs/finance/PLAN.md §2.1): документ кассы, её состояние
  // для экранов, сводка текущей смены и сегодняшние возвраты, внесения и
  // счета. Все держат деньги ЭТОЙ клиники — следующий вошедший на общем
  // компьютере иначе увидел бы чужую смену и чужой остаток в ящике.
  cashRegisterProvider,
  cashAvailabilityProvider,
  currentCashSummaryProvider,
  shiftLinkedDocsProvider,
  todayRefundDocsProvider,
  todayAdjustmentsProvider,
  todayInvoicesProvider,
  // Дневные autoDispose-провайдеры открытого экрана (ревью фазы 4б).
  // Регистратура живёт, пока её не закроют, и её подписки — тоже: платежи
  // дня для плиток очереди и назначения дня на плитках строятся по
  // «сегодня» на момент подписки. Без сброса в полночь (DayRolloverGuard
  // пересоздаёт подписки только по этому списку) экран, оставленный на
  // ночь, весь день читал вчерашние платежи — и каждая оплаченная сегодня
  // плитка говорила «не проверено». Сторож — test/clinic_scope_guard_test.
  todayPaymentsLiveProvider,
  todayLabOrdersByVisitProvider,
  // Утверждение результатов назначений дня (этап «Результаты готовы» на
  // плитках): результаты ЭТОЙ клиники — семейство, сбрасываются все.
  todayLabResultFactsProvider,
  // «К оплате» (K4): период «Сегодня / 3 дня / …» считается от дня
  // подписки — вкладка, открытая на ночь, весь день показывала бы вчерашний
  // список и не видела сегодняшних записей. Семейство — сбрасываются все.
  awaitingVisitsProvider,
  // Подписка на СВОЙ профиль (ТЗ фазы 5, 5.2): uid берётся при подписке,
  // и после выхода и входа другого сотрудника на том же компьютере она
  // иначе продолжала бы слушать профиль прежнего. Пересоздание сразу
  // присылает снимок; одинаковый профиль состояние сессии не меняет, а
  // клинику сессии пересборка не трогает (владелец остаётся в выбранной).
  ownStaffProvider,
];

/// Сбрасывает все привязанные к клинике провайдеры.
///
/// Принимает саму функцию инвалидции, а не `ref`: вызывать нужно и из виджета
/// (`WidgetRef`), и из контроллера (`Ref`), а общего супертипа у них нет.
void invalidateClinicScoped(void Function(ProviderOrFamily) invalidate) {
  for (final p in kClinicScopedProviders) {
    invalidate(p);
  }
}

/// Смена активной клиники платформенного владельца — ЕДИНАЯ точка ре-скоупа
/// сессии на другую клинику.
///
/// Владелец платформы (`isPlatformAdmin`) работает «изнутри» выбранной клиники:
/// её `clinic_id` — это [ClinicScope.current], по которому ВСЕ репозитории
/// фильтруют чтение и штампуют запись. Чтобы переключить клинику «на лету» (без
/// повторного входа), мы:
///   1. переставляем [ClinicScope.current] на новый `clinicId`;
///   2. инвалидируем документ активной клиники ([currentClinicProvider]) — чтобы
///      сайдбар/навигация/модульный гард пересчитались под новую клинику;
///   3. инвалидируем ВСЕ keep-alive списочные провайдеры (top-level, не
///      autoDispose) — они закешированы под старый `clinic_id`, поэтому без явной
///      инвалидции экраны показывали бы данные прежней клиники. autoDispose-
///      провайдеры (напр. [patientsListProvider]) перечитаются сами при заходе
///      на экран, но инвалидция их тоже безопасна (no-op, если не активны).
///
/// После инвалидции дожидаемся перезагрузки документа новой клиники, чтобы
/// вызывающий код навигировал уже по её модулям (домашний экран/гард).
///
/// [ClinicScope.isPlatformAdmin] НЕ трогаем — смена рабочей клиники не меняет
/// того, что пользователь остаётся владельцем платформы.
Future<void> switchActiveClinic(WidgetRef ref, String clinicId) async {
  if (clinicId.isEmpty || ClinicScope.current == clinicId) return;

  // (1) Ре-скоуп сессии на новую клинику.
  ClinicScope.current = clinicId;

  // (2) Идентичность/навигация активной клиники.
  ref.invalidate(currentClinicProvider);

  // (3) Все keep-alive списочные провайдеры — данные перезагрузятся под новый
  // clinic_id (порядок не важен, инвалидция ленивая).
  invalidateClinicScoped(ref.invalidate);

  // Дожидаемся документа новой клиники, чтобы навигация после переключения шла
  // уже по её модулям. Ошибку глушим — навигация всё равно продолжится, а
  // модульный гард применится, как только документ подтянется.
  try {
    await ref.read(currentClinicProvider.future);
  } catch (_) {
    // Клиника не загрузилась — не блокируем переключение/навигацию.
  }
}
