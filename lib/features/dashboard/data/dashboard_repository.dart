import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/utils/error_reporter.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../clinics/domain/clinic.dart';
import '../../finance/data/finance_load.dart'
    show FinanceUnavailable, canReadStaffNames;
import '../../finance/data/finance_repository.dart';
import '../../inventory/data/warehouse_repository.dart';
import '../../visits/domain/visit.dart';
import '../domain/dashboard_money.dart';

export '../domain/dashboard_money.dart';

/// Директорский дашборд «Цадмир» — **только чтение**, свой тонкий репозиторий.
///
/// Собирает за сегодня приёмы, картотеку, лабораторию и склад в один
/// [DashboardData]. ДЕНЕГ этот репозиторий больше не считает: раньше он сам
/// читал платежи, возвраты, смену, изъятия и расходы и складывал их своей
/// формулой, которая дважды расходилась с кассой. Деньги дашборда —
/// [loadDashboardMoney]: тот же загрузчик и тот же расчёт, что «Финансы» и
/// касса ([DashboardMoney]).
///
/// Мульти-клиничность: КАЖДЫЙ запрос фильтруется по клинике сессии
/// (`clinic_id == ClinicScope.current`), поэтому дашборд видит только данные
/// своей клиники (изоляцию дублируют правила Firestore). Разбор каждого
/// документа обёрнут защитно: одна битая запись не роняет весь дашборд, а
/// сбой раздела попадает в [DashboardData.failedSections] и показывается
/// прочерком.
///
/// Модули клиники: раздел выключенного модуля (касса, регистратура,
/// лаборатория, фиброскан, склад) НЕ запрашивается вовсе — правила Firestore
/// такой запрос отклонят, и директор увидел бы «не загрузилось» по функции,
/// которую клиника просто не покупала. Такой раздел попадает в
/// [DashboardData.offModules], а не в сбои.
class DashboardRepository {
  DashboardRepository(this._db, this._warehouse);

  final FirebaseFirestore _db;
  final WarehouseRepository _warehouse;

  /// Сколько дней показывает график поступлений (включая сегодня).
  static const int kRevenueWindowDays = kDashboardWindowDays;

  /// Названия разделов дашборда — ключи для [DashboardData.failedSections].
  /// Денежные разделы сюда не входят: их полнота — в [DashboardMoney]
  /// (`LedgerCompleteness` единого расчёта).
  static const String sVisits = 'visits';
  static const String sInventory = 'inventory';
  static const String sCounts = 'counts';

  /// Модули, от которых зависят разделы дашборда (картотека — ядро, она
  /// включена всегда).
  static const List<String> kSourceModules = <String>[
    kModPayments,
    kModReception,
    kModAnalyses,
    kModFibroscan,
    kModInventory,
  ];

  /// [modules] — работающие модули клиники; `null` — документ клиники не
  /// прочитан, и тогда спрашиваем всё, как до появления модулей: включённый
  /// модуль, который не загрузился, обязан показаться сбоем, а не исчезнуть.
  ///
  /// [money] — денежная часть (см. [loadDashboardMoney]), уже запущенная:
  /// она грузится ОДНОВРЕМЕННО со счётчиками, а репозиторий лишь дожидается
  /// её и передаёт в [DashboardData]. `null` — денег нет (касса не ведётся).
  Future<DashboardData> load({
    Set<String>? modules,
    Future<DashboardMoneyResult>? money,
  }) async {
    bool on(String m) => modules == null || modules.contains(m);
    final receptionOn = on(kModReception);
    final analysesOn = on(kModAnalyses);
    final fibroscanOn = on(kModFibroscan);
    final inventoryOn = on(kModInventory);

    // Сюда падают разделы, которые не прочитались. Ноль вместо неизвестности
    // — это цифра, по которой директор делает вывод «день пустой».
    final failed = <String>{};
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    // День ПРИЁМА — бишкекский: им регистратура датирует приём и строит
    // свой список «Сегодня» (VisitRepository.todayIso). Раньше дашборд брал
    // день по поясу СВОЕГО устройства, и у директора с другим поясом около
    // полуночи по Бишкеку «приёмы за сегодня» считались по соседнему дню —
    // не по тем, что видит регистратура.
    final visitsDay = clinicTodayIso();
    final startTs = Timestamp.fromDate(todayStart);

    // ── Приёмы за сегодня, по статусам ────────────────────────────────────────
    final visitsByStatus = <String, int>{};
    var visitsCount = 0;
    // Приёмы — модуль «Регистратура».
    if (receptionOn) {
      try {
        final vSnap = await _db
            .collection('visits')
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('day', isEqualTo: visitsDay)
            .get();
        for (final d in vSnap.docs) {
          final st = d.data()['status']?.toString() ?? kVisitAwaitingPayment;
          visitsByStatus[st] = (visitsByStatus[st] ?? 0) + 1;
          visitsCount++;
        }
      } catch (e) {
        failed.add(sVisits);
        await reportError(e, module: 'dashboard', operation: 'visits');
      }
    }

    // ── Счётчики и склад: ОДНОВРЕМЕННО ───────────────────────────────────────
    //
    // Независимые запросы шли друг за другом, и дашборд ждал сумму их
    // задержек. Теперь ждём самый медленный, а не все по очереди: это главный
    // экран директора, он открывается десятки раз в день.
    //
    // `Future.wait` без `eagerError` — чтобы падение одного запроса не
    // отменяло остальные: каждый уже защищён своим try/catch внутри.
    //
    // Выключенный модуль даёт `null` без запроса; ниже он НЕ считается сбоем.
    final counts = await Future.wait<Object?>(<Future<Object?>>[
      _safeCount(
        _db
            .collection('patients')
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('created_at', isGreaterThanOrEqualTo: startTs),
      ),
      _safeCount(
        _db
            .collection('patients')
            .where('clinic_id', isEqualTo: ClinicScope.current),
      ),
      if (analysesOn)
        _safeCount(
          _db
              .collection('analyses')
              .where('clinic_id', isEqualTo: ClinicScope.current)
              .where('created_at', isGreaterThanOrEqualTo: startTs),
        )
      else
        Future<Object?>.value(),
      if (fibroscanOn)
        _safeCount(
          _db
              .collection('fibroscan')
              .where('clinic_id', isEqualTo: ClinicScope.current)
              .where('created_at', isGreaterThanOrEqualTo: startTs),
        )
      else
        Future<Object?>.value(),
      if (inventoryOn) _inventoryFlags() else Future<Object?>.value(),
    ]);

    final newPatientsToday = counts[0] as int?;
    final totalPatients = counts[1] as int?;
    final analysesToday = counts[2] as int?;
    final fibroscanToday = counts[3] as int?;
    final inv = counts[4] as ({int low, int expiry})?;
    final inventoryLow = inv?.low ?? 0;
    final inventoryExpiry = inv?.expiry ?? 0;
    if (inventoryOn && inv == null) failed.add(sInventory);

    if (newPatientsToday == null ||
        totalPatients == null ||
        (analysesOn && analysesToday == null) ||
        (fibroscanOn && fibroscanToday == null)) {
      failed.add(sCounts);
    }

    return DashboardData(
      money: money == null ? const DashboardMoneyResult.none() : await money,
      newPatientsToday: newPatientsToday,
      totalPatients: totalPatients,
      analysesToday: analysesToday,
      fibroscanToday: fibroscanToday,
      visitsCountToday: visitsCount,
      visitsByStatus: visitsByStatus,
      inventoryLowCount: inventoryLow,
      inventoryExpiryCount: inventoryExpiry,
      failedSections: failed,
      offModules: <String>{
        for (final m in kSourceModules)
          if (!on(m)) m,
      },
    );
  }

  /// Склад одним запросом: сколько позиций «мало» и сколько истекает.
  ///
  /// Возвращает `null` при сбое — вызывающий отметит раздел непрочитанным, а
  /// не покажет ноль. Ноль здесь означал бы «на складе всё в порядке».
  Future<({int low, int expiry})?> _inventoryFlags() async {
    try {
      final stock = await _warehouse.listWithStock();
      var low = 0;
      var expiry = 0;
      for (final s in stock) {
        if (s.low) low++;
        if (s.product.expired || s.product.expiringSoon) expiry++;
      }
      return (low: low, expiry: expiry);
    } catch (e) {
      await reportError(e, module: 'dashboard', operation: 'inventory');
      return null;
    }
  }

  /// Дешёвый `count()`; при недоступности агрегации — ограниченное чтение
  /// (потолок 1000). [q] — коллекция или запрос.
  ///
  /// Возвращает `null`, когда честного числа НЕТ: агрегация недоступна и
  /// чтение тоже, либо чтение упёрлось в потолок и «1000» на деле означает
  /// «тысяча и сколько-то ещё». Раньше в обоих случаях возвращался 0 и
  /// 1000 соответственно, и карточка «Всего пациентов» показывала цифру,
  /// на которую ссылались в разговоре с минздравом.
  Future<int?> _safeCount(Query<Map<String, dynamic>> q) async {
    try {
      final agg = await q.count().get();
      return agg.count ?? 0;
    } catch (e) {
      debugPrint('dashboard: count() фолбэк на чтение: $e');
      try {
        final snap = await q.limit(kCountFallbackCeiling).get();
        if (snap.docs.length >= kCountFallbackCeiling) {
          await reportError(
            e,
            module: 'dashboard',
            operation: 'count_fallback_ceiling',
          );
          return null;
        }
        return snap.docs.length;
      } catch (e2) {
        await reportError(e2, module: 'dashboard', operation: 'count_fallback');
        return null;
      }
    }
  }

  /// Потолок запасного подсчёта чтением.
  static const int kCountFallbackCeiling = 1000;
}

/// Денежная часть дашборда: посчитанные деньги ЛИБО причина, почему их нет.
///
/// Три разных «нет денег» — три разных слова на экране. «Нет доступа» —
/// это не сбой (повтор не поможет), «касса не ведётся» — не ноль, а сбой
/// загрузки — повод нажать «Обновить».
class DashboardMoneyResult {
  const DashboardMoneyResult({this.money, this.denied, this.problem});

  /// Модуль «Касса» выключен — денежных карточек нет вовсе.
  const DashboardMoneyResult.none()
    : money = null,
      denied = null,
      problem = null;

  /// Посчитанные деньги.
  final DashboardMoney? money;

  /// Нет права видеть деньги — текст для экрана.
  final String? denied;

  /// Деньги показать нельзя (устройство данных или сбой) — текст для экрана.
  final String? problem;
}

/// Текст карточки «нет права видеть кассу».
const String kDashboardMoneyDenied =
    'Денежные показатели видят сотрудники с доступом к кассе — у вас этого '
    'права нет.';

/// Текст карточки «денежные показатели не загрузились».
const String kDashboardMoneyFailed =
    'Денежные показатели не загрузились — нажмите «Обновить». Это НЕ ноль.';

/// Загружает деньги дашборда тем же загрузчиком, что «Финансы».
///
/// Окно — [dashboardWindow] (неделя до сегодня): график по дням и
/// «сегодня» считаются по одной выборке. Права и модули — как у
/// «Финансов»: без `payments.read` ничего не запрашивается (правила всё
/// равно отказали бы), без «Долгов» не читаются счета, без «Регистратуры»
/// или права на приёмы — приёмы.
///
/// Не бросает: любой исход — [DashboardMoneyResult]. Сбой отдельного
/// раздела — не сбой целиком: он внутри расчёта (`completeness`) и
/// показывается прочерком у зависящих от него карточек.
Future<DashboardMoneyResult> loadDashboardMoney({
  required FinanceRepository finance,
  required AuthUser? user,
  required String? clinicId,
  Clinic? clinic,
  Set<String>? modules,
  DateTime? now,
}) async {
  bool on(String m) => modules == null || modules.contains(m);
  if (!on(kModPayments)) return const DashboardMoneyResult.none();
  if (user == null || !user.can('payments.read')) {
    return const DashboardMoneyResult(denied: kDashboardMoneyDenied);
  }
  if (clinicId == null || clinicId.isEmpty) {
    return const DashboardMoneyResult(
      problem: 'Клиника сессии не определена — войдите заново.',
    );
  }
  final at = now ?? DateTime.now();
  final query = FinanceQuery(dashboardWindow(at), <FinanceSources>[
    FinanceSources(
      clinicId: clinicId,
      clinicName: clinic?.name,
      debts: on(kModDebts),
      reception: on(kModReception),
      visitsRead: user.can('visits.read'),
      staffNames: canReadStaffNames(user.can),
    ),
  ]);
  try {
    final load = await finance.load(query, now: at);
    return DashboardMoneyResult(
      money: dashboardMoneyOf(load.input, now: at, notes: load.allNotes),
    );
  } on FinanceUnavailable catch (e) {
    return DashboardMoneyResult(problem: e.message);
  } catch (e, st) {
    unawaited(
      reportError(e, module: 'dashboard', operation: 'money', stack: st),
    );
    return const DashboardMoneyResult(problem: kDashboardMoneyFailed);
  }
}

/// Провайдер тонкого дашборд-репозитория. Переиспользует складской репозиторий
/// (только чтение) для алертов, свою БД — для остальных агрегатов.
final dashboardRepositoryProvider = Provider<DashboardRepository>(
  (ref) => DashboardRepository(
    FirebaseFirestore.instance,
    ref.watch(warehouseRepositoryProvider),
  ),
);

/// Агрегаты дашборда (keep-alive: считаются один раз и переиспользуются между
/// заходами на экран; обновляются через `ref.invalidate(dashboardProvider)`).
///
/// Сначала ЖДЁМ документ клиники, потом спрашиваем данные. Если начать
/// раньше (как `moduleOnProvider`, который до загрузки считает всё
/// включённым), запросы выключенных модулей ушли бы к правилам, получили
/// отказ и легли в журнал ошибок. Смена модулей у клиники (перечитанный
/// `currentClinicProvider`) пересобирает дашборд сама.
final dashboardProvider = FutureProvider<DashboardData>((ref) async {
  final repo = ref.watch(dashboardRepositoryProvider);
  final finance = ref.watch(financeRepositoryProvider);
  final user = ref.watch(authControllerProvider.select((s) => s.user));
  final clinicF = ref.watch(currentClinicProvider.future);
  Clinic? clinic;
  Set<String>? modules;
  try {
    clinic = await clinicF;
    modules = clinic?.modules;
  } catch (_) {
    // Документ клиники не прочитался — спрашиваем всё. Выключенный модуль
    // тогда честно покажется «не загрузилось», а не исчезнет молча. Сам
    // сбой чтения клиники сообщает оболочка приложения.
    modules = null;
  }
  // Деньги и остальное — одновременно: друг от друга они не зависят, и
  // главный экран директора не должен ждать сумму их задержек.
  final money = loadDashboardMoney(
    finance: finance,
    user: user,
    clinicId: ClinicScope.current,
    clinic: clinic,
    modules: modules,
  );
  return repo.load(modules: modules, money: money);
});

/// Снимок клиники за сегодня для директорского дашборда. Деньги — в
/// [money] (единый расчёт), остальное — счётчики и склад.
class DashboardData {
  const DashboardData({
    this.money = const DashboardMoneyResult.none(),
    required this.newPatientsToday,
    required this.totalPatients,
    required this.analysesToday,
    required this.fibroscanToday,
    required this.visitsCountToday,
    required this.visitsByStatus,
    required this.inventoryLowCount,
    required this.inventoryExpiryCount,
    this.failedSections = const <String>{},
    this.offModules = const <String>{},
  });

  /// Денежная часть: [DashboardMoney] из единого расчёта или причина, почему
  /// её нет.
  final DashboardMoneyResult money;

  /// Модули клиники (ключи `kMod*`), разделы которых дашборд НЕ запрашивал:
  /// функция не подключена. Экран их не показывает вовсе — ни нулём (его
  /// прочли бы как «сегодня пусто»), ни «не загрузилось» (это не сбой).
  final Set<String> offModules;

  bool off(String module) => offModules.contains(module);

  /// Разделы (кроме денег), которые загрузить НЕ УДАЛОСЬ.
  ///
  /// Раньше сбой запроса деградировал в нули, и директор видел «0» там, где
  /// на самом деле было «неизвестно». Экран обязан показать по этим
  /// разделам «нет данных», а не число.
  final Set<String> failedSections;

  bool failed(String section) => failedSections.contains(section);

  final int? newPatientsToday;
  final int? totalPatients;
  final int? analysesToday;
  final int? fibroscanToday;

  /// Всего приёмов сегодня.
  final int visitsCountToday;

  /// Приёмы сегодня по статусам (`awaiting_payment`/`paid`/`done`).
  final Map<String, int> visitsByStatus;

  /// Товаров «мало на складе» (остаток ≤ минимума).
  final int inventoryLowCount;

  /// Товаров с истекающим/истёкшим сроком годности.
  final int inventoryExpiryCount;

  /// Есть ли складские алерты (для карточки «Склад»).
  bool get hasInventoryAlerts =>
      inventoryLowCount > 0 || inventoryExpiryCount > 0;
}
