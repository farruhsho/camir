import '../../../core/utils/date_range.dart';
import '../../audit/data/audit_repository.dart' show AuditPage;
import '../../payments/domain/payment.dart';
import '../data/finance_load.dart' show unnamedStaffLabel;
import '../domain/cash_adjustment.dart';
import '../domain/finance_ledger.dart';
import '../domain/service_contribution.dart' show ServiceKpiSources;
import '../domain/ledger_operation.dart';

/// Состояние прошлого периода для сравнения.
///
/// Жило в `report_visuals.dart` (оттуда же и реэкспортируется): прошлый
/// период был нужен только графикам. Теперь его читает и таблица отчёта 10
/// «По услугам» (колонки изменения к прошлому периоду), поэтому состояние —
/// часть [ReportContext].
enum ReportPreviousState {
  /// Сравнение выключено.
  off,

  /// Прошлый период ещё загружается.
  loading,

  /// Прошлый период не загрузился.
  failed,

  /// Прошлый период посчитан — [ReportPrevious.ctx] задан.
  ready,
}

/// Прошлый период отчёта: состояние загрузки и — когда посчитан — его
/// контекст (тот же расчёт, из которого «Доходы» рисуют линию сравнения).
///
/// ЗАЧЕМ В КОНТЕКСТЕ. Изменение к прошлому периоду по каждой услуге — это
/// колонки ТАБЛИЦЫ: они уходят в Excel и PDF, их сортируют («Растут
/// сильнее всего»). Раньше прошлый период видели только графики
/// (`ReportComparison`), и колонку изменения пришлось бы считать на экране
/// своей формулой — выгрузка унесла бы таблицу без неё. Новых чтений
/// Firestore нет: это уже загруженный `previousLedgerProvider`.
class ReportPrevious {
  const ReportPrevious({
    this.state = ReportPreviousState.off,
    this.ctx,
    this.label = '',
  }) : assert(ctx == null || state == ReportPreviousState.ready);

  /// Сравнение выключено.
  static const ReportPrevious off = ReportPrevious();

  final ReportPreviousState state;

  /// Контекст прошлого периода; `null`, пока он не посчитан.
  final ReportContext? ctx;

  /// «прошлый месяц (ноябрь 2026)» — `PeriodSelection.previousLabel`.
  final String label;

  bool get isOff => state == ReportPreviousState.off;
}

/// Всё, из чего строятся отчёты: единый расчёт периода, его вход и журнал.
///
/// Отчёты НЕ читают Firestore сами и не пересчитывают показатели своими
/// формулами: строки берутся из [FinanceLedger] (операции, разрезы,
/// смены) — того же расчёта, что у «Обзора» и кассы. Поэтому итог отчёта
/// «Доходы» и карточка «Поступило» не могут разойтись.
class ReportContext {
  ReportContext({
    required this.ledger,
    required this.input,
    required this.periodLabel,
    required this.today,
    this.clinicLabel = '',
    this.multiClinic = false,
    this.cashOnHandApplies = true,
    this.cashOnHandByClinic = const <String, num?>{},
    this.loadNotes = const <String>[],
    this.audit,
    this.kkm = true,
    this.previous = ReportPrevious.off,
    this.serviceKpi,
  });

  final FinanceLedger ledger;
  final LedgerInput input;

  /// «декабрь 2026», «01.12.2026 – 07.12.2026».
  final String periodLabel;

  /// «Сегодня» — для возраста долга и пометки «смена открыта дольше суток».
  final DateTime today;

  /// Название клиники (или «Все клиники (3)») — для шапки выгрузки.
  final String clinicLabel;
  final bool multiClinic;

  /// Период доходит до сегодня — остаток наличных имеет смысл.
  final bool cashOnHandApplies;

  /// Остаток наличных по клиникам (владелец, «все клиники»).
  final Map<String, num?> cashOnHandByClinic;

  /// Неполнота загрузчика словами (`FinanceLoad.allNotes`).
  final List<String> loadNotes;

  /// Журнал изменений за период — только для отчёта «Аудит действий»;
  /// `null` — не загружали.
  final AuditPage? audit;

  /// У клиники есть модуль «ККМ» (`kkmEnabledProvider`). Без него отчёты
  /// не несут ничего о чеках ККМ: колонки «Без чека ККМ» в отчёте «По каждой
  /// смене» нет вовсе — ни на экране, ни в Excel и PDF. Колонка из
  /// прочерков у клиники без кассового аппарата читалась бы как «данных не
  /// хватило», а из нулей — как «все чеки пробиты».
  final bool kkm;

  /// Прошлый период — для колонок изменения в таблице ([ReportPrevious]).
  /// По умолчанию сравнение выключено: отчёты, которым оно не нужно, его
  /// не видят.
  final ReportPrevious previous;

  /// Нормы расхода, цены склада, ставки и прайс — только для отчёта 15
  /// «Прибыльность услуг», читаются лениво, когда он открыт
  /// (`serviceKpiSourcesProvider`). `null` — не загружали: отчёт говорит
  /// «не загружались», а не показывает ноль. Остальные отчёты поле не
  /// читают.
  final ServiceKpiSources? serviceKpi;

  DateRange get range => ledger.range;
  LedgerCompleteness get completeness => ledger.completeness;
  LedgerTotals get totals => ledger.totals;

  /// «Сегодня» ISO.
  String get todayIso => DateRange.iso(today);

  /// Дата, на которую считается долг: конец периода, но не позже сегодня.
  String get asOfIso =>
      range.toIso.compareTo(todayIso) > 0 ? todayIso : range.toIso;

  ReportContext withAudit(AuditPage? page) => ReportContext(
    ledger: ledger,
    input: input,
    periodLabel: periodLabel,
    today: today,
    clinicLabel: clinicLabel,
    multiClinic: multiClinic,
    cashOnHandApplies: cashOnHandApplies,
    cashOnHandByClinic: cashOnHandByClinic,
    loadNotes: loadNotes,
    audit: page,
    kkm: kkm,
    previous: previous,
    serviceKpi: serviceKpi,
  );

  /// Тот же контекст с источниками вклада [sources] (отчёт 15).
  ReportContext withServiceKpi(ServiceKpiSources? sources) => ReportContext(
    ledger: ledger,
    input: input,
    periodLabel: periodLabel,
    today: today,
    clinicLabel: clinicLabel,
    multiClinic: multiClinic,
    cashOnHandApplies: cashOnHandApplies,
    cashOnHandByClinic: cashOnHandByClinic,
    loadNotes: loadNotes,
    audit: audit,
    kkm: kkm,
    previous: previous,
    serviceKpi: sources,
  );

  /// Сотрудник по uid — по имени; без имени — «Сотрудник без имени · хвост»,
  /// но никогда не сырой uid: бухгалтеру он ничего не говорит.
  String staffName(String? uid) {
    if (uid == null || uid.isEmpty) return 'Автор не указан';
    return input.staffNames[uid] ?? unnamedStaffLabel(uid);
  }

  String clinicName(String? id) {
    if (id == null || id.isEmpty) return 'Клиника не указана';
    return input.clinicNames[id] ?? 'Клиника без названия';
  }

  /// Все известные платежи периода и дочитанные для возвратов — по id.
  late final Map<String, Payment> paymentsById = <String, Payment>{
    ...input.paymentLookup,
    for (final p in input.payments) p.id: p,
    for (final p in input.refundedPayments) p.id: p,
  };

  /// Корректировки по id — чтобы отличить поправку закрытой смены
  /// ([CashAdjustment.isPostClose]): у операции такого признака нет.
  late final Map<String, CashAdjustment> adjustmentsById =
      <String, CashAdjustment>{for (final a in input.adjustments) a.id: a};

  /// Поправка закрытой смены: не двигает деньги периода, а объясняет
  /// расхождение уже закрытой смены.
  bool isPostClose(LedgerOperation op) =>
      op.collection == 'cash_adjustments' &&
      (adjustmentsById[op.docId]?.isPostClose ?? false);
}
