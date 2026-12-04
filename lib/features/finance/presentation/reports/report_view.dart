import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../../core/auth/clinic_scope.dart';
import '../../../../core/charts/chart_palette.dart';
import '../../../../core/charts/chart_text.dart';
import '../../../../core/export/xlsx_export.dart';
import '../../../../core/pdf/pdf_brand.dart';
import '../../../../core/pdf/pdf_fonts.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../finance_colors.dart';
import '../../../../core/utils/error_messages.dart';
import '../../../../core/utils/error_reporter.dart';
import '../../../../core/utils/period_presets.dart' show periodLabel;
import '../../../audit/data/audit_repository.dart';
import '../../../auth/application/auth_controller.dart';
import '../../application/finance_providers.dart' show refreshFinance;
import '../../data/finance_load.dart' show FinanceUnavailable;
import '../../../referrals/data/referral_kinds_repository.dart'
    show allReferralKindsProvider;
import '../../../referrals/domain/referral_kind.dart'
    show ReferralKind, ReferralKindsLoad;
import '../../../reception/domain/reception_referrals.dart'
    show referralsUnverified;
import '../../data/service_kpi_load.dart';
import '../../domain/service_contribution.dart'
    show KpiSourceState, ServiceKpiSources;
import '../../domain/finance_ledger.dart'
    show FinanceLedger, LedgerCompleteness;
import '../../reports/report_context.dart';
import '../../reports/report_definitions.dart';
import '../../reports/report_engine.dart';
import '../../reports/report_export.dart';
import '../../reports/report_income_direction.dart';
import '../../reports/report_price_deviation.dart' show kReportPriceDeviation;
import '../../reports/report_service_kpi.dart' show kReportServiceKpi;
import '../../reports/report_visuals.dart';
import '../finance_states.dart';
import '../operations_sheet.dart';
import 'report_table.dart';
import 'report_visual_view.dart';

/// Контекст отчётов из данных вкладки: тот же расчёт, что у «Обзора».
///
/// Прошлый период ([ReportContext.previous]) — уже загруженный для
/// сравнения `previousLedgerProvider`: новых чтений Firestore нет. Его
/// читают графики «Доходов» и «Расходов» и колонки изменения отчёта 10.
///
/// [serviceKpi] — нормы, цены и ставки отчёта 15; они ТЕКУЩИЕ и одни для
/// обоих периодов, поэтому кладутся и в контекст прошлого периода (по нему
/// считается «Δ вклада»).
ReportContext reportContextOf(
  FinanceView v, {
  AuditPage? audit,
  ServiceKpiSources? serviceKpi,
  DirectionSources? directions,
}) {
  final load = v.load;
  final clinicLabel = load.isMultiClinic
      ? 'Все клиники (${load.clinics.length})'
      : load.clinics.first.clinicName;
  final p = v.previous;
  // Прошлый период — только если это ДЕЙСТВИТЕЛЬНО прошлый для выбранного,
  // как в «Обзоре» (overview_tab.dart). При смене периода провайдер
  // пересчитывается через ref.watch, и Riverpod отдаёт AsyncLoading, в
  // котором ещё лежит расчёт СТАРОГО прошлого. Раньше он брался как
  // готовый: после смены декабря на ноябрь «По услугам» показывало
  // изменение ноября к декабрю под подписью октября — в таблице, в порядке
  // «Падают сильнее всего», на графике, в карточках и в Excel/PDF, и ни
  // одного предупреждения. Теперь это «загружается» и «—».
  final raw = p.valueOrNull;
  final prev = raw != null && raw.range == v.period.previous.normalized()
      ? raw
      : null;
  final ReportPrevious previous;
  if (prev != null) {
    previous = ReportPrevious(
      state: ReportPreviousState.ready,
      label: v.period.previousLabel,
      ctx: ReportContext(
        ledger: prev,
        input: prev.input,
        periodLabel: periodLabel(prev.range, bare: true),
        today: load.today,
        clinicLabel: clinicLabel,
        multiClinic: load.isMultiClinic,
        cashOnHandApplies: false,
        kkm: v.kkm,
        serviceKpi: serviceKpi,
        directions: directions,
      ),
    );
  } else if (p.isLoading) {
    previous = ReportPrevious(
      state: ReportPreviousState.loading,
      label: v.period.previousLabel,
    );
  } else if (p.hasError) {
    previous = ReportPrevious(
      state: ReportPreviousState.failed,
      label: v.period.previousLabel,
    );
  } else if (raw != null) {
    // Расчёт другого периода без загрузки и без ошибки — новый ещё не
    // начат: тоже «загружается», а не «готов».
    previous = ReportPrevious(
      state: ReportPreviousState.loading,
      label: v.period.previousLabel,
    );
  } else {
    previous = ReportPrevious.off;
  }
  return ReportContext(
    ledger: v.current,
    input: load.input,
    periodLabel: periodLabel(v.current.range, bare: true),
    today: load.today,
    clinicLabel: clinicLabel,
    multiClinic: load.isMultiClinic,
    cashOnHandApplies: load.cashOnHandApplies,
    cashOnHandByClinic: load.cashOnHandByClinic,
    loadNotes: load.allNotes,
    audit: audit,
    kkm: v.kkm,
    previous: previous,
    serviceKpi: serviceKpi,
    directions: directions,
  );
}

/// Ключ ленивой загрузки отчёта 15 для вкладки [v]: клиника сессии и режим
/// «все клиники» (в нём нормы и ставки не читаются).
///
/// «Все клиники» — и тогда, когда клиника в расчёте одна, но НЕ клиника
/// сессии. Владелец платформы в «Все клиники» получает клиники из реестра,
/// а клиники без «Кассы» выпадают: при одной такой клинике X
/// `isMultiClinic` ложно, и раньше к чекам X прикладывались нормы, цены
/// склада, ставки и прайс клиники сессии (и её модули). Итог — «нет норм…
/// Нормы заводятся в «Направления и услуги»» и «нет профиля сотрудника» у
/// всех услуг и врачей X: «не найдено» там, где искали в другой клинике, а
/// при совпавших uid — чужая ставка.
ServiceKpiQuery serviceKpiQueryOf(FinanceView v) {
  final session = ClinicScope.current ?? '';
  final foreign = v.load.clinics.any((c) => c.clinicId != session);
  return ServiceKpiQuery(
    clinicId: session,
    allClinics: v.load.isMultiClinic || foreign,
  );
}

/// Ключ ленивой загрузки прайса для разреза «Доходы → По направлениям»:
/// только прайс клиники сессии.
///
/// «Все клиники» — и при одной клинике, которая НЕ клиника сессии (как у
/// [serviceKpiQueryOf]): иначе к чекам клиники X приложились бы прайс и
/// направления клиники сессии, и выручка X разошлась бы по «Услуга не
/// найдена» и чужим направлениям.
ServiceKpiQuery directionCatalogQueryOf(FinanceView v) {
  final session = ClinicScope.current ?? '';
  final foreign = v.load.clinics.any((c) => c.clinicId != session);
  return ServiceKpiQuery(
    clinicId: session,
    allClinics: v.load.isMultiClinic || foreign,
    catalogOnly: true,
  );
}

/// Источники разреза «По направлениям» из состояний двух загрузок: прайса
/// ([serviceKpiSourcesProvider], только прайс) и справочника направлений
/// ([allReferralKindsProvider]). Пока любая грузится — «загружается», а не
/// «не загрузилось».
///
/// Стандартный список из пустого кэша без связи ([referralsUnverified]) —
/// не справочник клиники: его названия подписали бы переименованное
/// направление стандартным именем. Такой список считается незагруженным —
/// подписи берутся из снимков приёмов, и отчёт это говорит.
DirectionSources directionSourcesOf(
  AsyncValue<ServiceKpiSources> catalog,
  AsyncValue<ReferralKindsLoad> kinds,
) {
  final k = catalog.valueOrNull;
  final r = kinds.valueOrNull;
  final known = r != null && !referralsUnverified(r);
  return DirectionSources(
    loading: (k == null && !catalog.hasError) || (r == null && !kinds.hasError),
    catalog: k?.catalog ?? KpiSourceState.failed,
    serviceReferrals: k?.serviceReferrals ?? const <String, String?>{},
    kinds: known ? r.kinds : const <ReferralKind>[],
    kindsState: known ? KpiSourceState.loaded : KpiSourceState.failed,
  );
}

/// Ключ ленивой загрузки отчёта 16 «Отклонение цены от прайса»: только
/// прайс клиники сессии.
ServiceKpiQuery priceCatalogQueryOf(FinanceView v) => ServiceKpiQuery(
  clinicId: ClinicScope.current ?? '',
  allClinics: v.load.isMultiClinic,
  catalogOnly: true,
);

/// Формат выгрузки отчёта.
enum ReportExportKind { excel, pdf, print }

const Map<ReportExportKind, String> _kExportLabels = <ReportExportKind, String>{
  ReportExportKind.excel: 'Excel',
  ReportExportKind.pdf: 'PDF',
  ReportExportKind.print: 'Печать',
};

const Map<ReportExportKind, IconData> _kExportIcons =
    <ReportExportKind, IconData>{
      ReportExportKind.excel: Icons.grid_on_outlined,
      ReportExportKind.pdf: Icons.picture_as_pdf_outlined,
      ReportExportKind.print: Icons.print_outlined,
    };

/// Открытый отчёт: отбор, поиск, таблица (широкий экран) или карточки
/// (телефон), итоги, расшифровка строки и выгрузка.
class ReportView extends ConsumerStatefulWidget {
  const ReportView({
    super.key,
    required this.def,
    required this.view,
    required this.onBack,
    this.initialState,
    this.onStateChanged,
    this.initialVisualPrefs,
    this.onVisualPrefsChanged,
  });

  final ReportDefinition def;
  final FinanceView view;
  final VoidCallback onBack;

  /// Вид отчёта, с которого начать (отбор, поиск, сортировка, группировка):
  /// сохранённый вкладкой, чтобы смена периода и переход между вкладками
  /// его не сбрасывали.
  final ReportViewState? initialState;

  /// Вид отчёта изменился — сохранить его снаружи.
  final ValueChanged<ReportViewState>? onStateChanged;

  /// Выбор на графиках («График | Таблица», вариант) — тоже снаружи, по
  /// той же причине, что и [initialState].
  final ReportVisualPrefs? initialVisualPrefs;
  final ValueChanged<ReportVisualPrefs>? onVisualPrefsChanged;

  @override
  ConsumerState<ReportView> createState() => _ReportViewState();
}

class _ReportViewState extends ConsumerState<ReportView> {
  final TextEditingController _search = TextEditingController();
  ReportViewState _state = const ReportViewState();
  bool _busy = false;
  bool _showNotes = false;

  // Отчёт строится заново только при смене данных или отбора, а не на
  // каждый ввод символа в поиске: разрезы «по услугам» на месяце —
  // тысячи долей операций.
  Object? _memoLedger;
  Object? _memoAudit;
  String? _memoKey;
  ReportData? _memoData;
  // Прошлый период входит в отчёт 10 (колонки изменения): его загрузка —
  // тоже смена данных. Без этого колонки остались бы «—» («загружается»)
  // и после того, как прошлый период пришёл.
  Object? _memoPrevious;
  ReportPreviousState? _memoPreviousState;
  // Нормы, цены и ставки отчёта 15: пришли — отчёт строится заново.
  Object? _memoKpi;
  // Прайс и направления разреза «По направлениям» — то же.
  DirectionSources? _memoDirections;

  // Отчёт прошлого периода — тем же определением с теми же фильтрами; только
  // для отчётов, чей график сравнивает с прошлым.
  FinanceLedger? _memoPrevLedger;
  String? _memoPrevKey;
  DirectionSources? _memoPrevDirections;
  ReportComparison? _memoPrev;

  ReportVisualPrefs _visualPrefs = const ReportVisualPrefs();

  @override
  void initState() {
    super.initState();
    final initial = widget.initialState;
    if (initial != null) {
      _state = initial;
      _search.text = initial.query;
    }
    _visualPrefs = widget.initialVisualPrefs ?? const ReportVisualPrefs();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  ReportData _dataOf(ReportContext ctx, Map<String, String?> values) {
    final key = values.entries.map((e) => '${e.key}=${e.value}').join('&');
    final cached = _memoData;
    final prevLedger = ctx.previous.ctx?.ledger;
    if (cached != null &&
        identical(_memoLedger, ctx.ledger) &&
        identical(_memoAudit, ctx.audit) &&
        identical(_memoPrevious, prevLedger) &&
        _memoPreviousState == ctx.previous.state &&
        identical(_memoKpi, ctx.serviceKpi) &&
        _memoDirections == ctx.directions &&
        _memoKey == key) {
      return cached;
    }
    final data = widget.def.build(ctx, values);
    _memoLedger = ctx.ledger;
    _memoAudit = ctx.audit;
    _memoPrevious = prevLedger;
    _memoPreviousState = ctx.previous.state;
    _memoKpi = ctx.serviceKpi;
    _memoDirections = ctx.directions;
    _memoKey = key;
    _memoData = data;
    return data;
  }

  void _set(ReportViewState s) {
    setState(() => _state = s);
    widget.onStateChanged?.call(s);
  }

  void _setVisual(ReportVisualPrefs p) {
    setState(() => _visualPrefs = p);
    widget.onVisualPrefsChanged?.call(p);
  }

  /// Тот же отчёт за прошлый период: то же определение, те же фильтры, без
  /// поиска. Из его таблицы — линия сравнения и изменения в плитках; своей
  /// формулы сравнения нет.
  ReportComparison? _comparison(
    ReportContext ctx,
    Map<String, String?> values,
  ) {
    final v = widget.view;
    // Контекст прошлого периода — тот же, что видит таблица
    // ([reportContextOf]): одна сборка, а не две.
    final pctx = ctx.previous.ctx;
    if (pctx == null) return null;
    final prev = pctx.ledger;
    final key = values.entries.map((e) => '${e.key}=${e.value}').join('&');
    // Прайс и направления входят в ключ: разрез «По направлениям» не ждёт
    // их (см. build), и сравнение, посчитанное на первом кадре без них,
    // осталось бы закэшированным — прошлый период с нулём «Начислено», и
    // изменение на главной цифре мерилось бы от нуля («↑ +2 500» вместо
    // «+1 500»).
    if (identical(_memoPrevLedger, prev) &&
        _memoPrevKey == key &&
        _memoPrevDirections == pctx.directions) {
      return _memoPrev;
    }
    final data = widget.def.build(pctx, values);
    final cmp = data.isUnavailable
        ? null
        : ReportComparison(
            data: data,
            table: buildReportTable(
              data,
              ReportViewState(filters: _state.filters),
            ),
            range: prev.range,
            completeness: prev.completeness,
            label: v.period.previousLabel,
            versus: v.period.versusLabel,
          );
    _memoPrevLedger = prev;
    _memoPrevKey = key;
    _memoPrevDirections = pctx.directions;
    _memoPrev = cmp;
    return cmp;
  }

  ReportRow? _rowById(ReportTable table, String id) {
    for (final r in table.rows) {
      if (r.id == id) return r;
    }
    return null;
  }

  void _reset() {
    _search.clear();
    _set(const ReportViewState());
  }

  @override
  Widget build(BuildContext context) {
    final def = widget.def;
    final v = widget.view;
    AsyncValue<AuditPage>? audit;
    if (def.id == kReportAudit.id) {
      // Журнал читается, только когда открыт этот отчёт: остальным он не
      // нужен, а чтение журнала — это до полутора тысяч документов.
      audit = ref.watch(auditForPeriodProvider(v.current.range));
    }
    AsyncValue<ServiceKpiSources>? kpi;
    if (def.id == kReportServiceKpi.id) {
      // Нормы, цены склада и ставки — только когда открыт отчёт 15 (как
      // журнал у «Аудита»): остальным отчётам они не нужны, а партии склада
      // и профили сотрудников — коллекции без даты.
      kpi = ref.watch(serviceKpiSourcesProvider(serviceKpiQueryOf(v)));
    }
    if (def.id == kReportPriceDeviation.id) {
      // Отчёт 16 сверяет строки с прайсом — прайс читается, только когда
      // он открыт, и только прайс.
      kpi = ref.watch(serviceKpiSourcesProvider(priceCatalogQueryOf(v)));
    }
    DirectionSources? directions;
    if (def.id == kReportIncome.id &&
        _state.filters['view'] == kIncomeViewDirection) {
      // Прайс и направления — только когда выбран этот разрез. Экран не
      // ждёт их отдельной заглушкой (как отчёты 15 и 16): отбор «Разрез»
      // должен оставаться под рукой, а пока они грузятся или если не
      // загрузились, разрез говорит это словами.
      directions = directionSourcesOf(
        ref.watch(serviceKpiSourcesProvider(directionCatalogQueryOf(v))),
        ref.watch(allReferralKindsProvider),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= kReportTableBreakpoint;
        if (kpi != null && kpi.valueOrNull == null) {
          final k = kpi;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              _Header(def: def, onBack: widget.onBack, actions: null),
              const SizedBox(height: 12),
              if (k.hasError && !k.isLoading)
                FinanceSectionError(
                  error: k.error!,
                  title: def.id == kReportPriceDeviation.id
                      ? 'Прайс'
                      : 'Нормы расхода, цены и ставки',
                  onRetry: () => ref.invalidate(
                    serviceKpiSourcesProvider(
                      def.id == kReportPriceDeviation.id
                          ? priceCatalogQueryOf(v)
                          : serviceKpiQueryOf(v),
                    ),
                  ),
                )
              else
                const FinanceSkeleton(tiles: 4, chart: false, rows: 6),
            ],
          );
        }
        if (audit != null && audit.valueOrNull == null) {
          final a = audit;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              _Header(def: def, onBack: widget.onBack, actions: null),
              const SizedBox(height: 12),
              if (a.hasError && !a.isLoading)
                FinanceSectionError(
                  error: a.error!,
                  title: 'Журнал изменений',
                  onRetry: () =>
                      ref.invalidate(auditForPeriodProvider(v.current.range)),
                )
              else
                const FinanceSkeleton(tiles: 0, chart: false, rows: 6),
            ],
          );
        }
        final ctx = reportContextOf(
          v,
          audit: audit?.valueOrNull,
          serviceKpi: kpi?.valueOrNull,
          directions: directions,
        );
        final filters = def.filtersOf(ctx);
        final values = effectiveFilterValues(filters, _state.filters);
        final data = _dataOf(ctx, values);
        if (data.isUnavailable) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              _Header(def: def, onBack: widget.onBack, actions: null),
              const SizedBox(height: 12),
              FinanceSectionError(
                // FinanceUnavailable — не сбой, а устройство: без «Повторить».
                error: FinanceUnavailable(data.unavailable!),
                title: 'Отчёт недоступен',
              ),
            ],
          );
        }
        final table = buildReportTable(data, _state);
        final entry = reportVisualFor(def.id);
        ReportVisual? visual;
        if (entry != null) {
          // Состояние прошлого периода — то же, что видит таблица
          // ([reportContextOf]): своя проверка здесь брала старый расчёт
          // прошлого как готовый и рисовала линию сравнения не к тому
          // периоду.
          final state = entry.usesPrevious
              ? ctx.previous.state
              : ReportPreviousState.off;
          visual = entry.build(
            ReportVisualInput(
              data: data,
              table: table,
              ctx: ctx,
              filters: values,
              previous: entry.usesPrevious ? _comparison(ctx, values) : null,
              previousState: state,
            ),
          );
          if (visual != null && visual.isEmpty) visual = null;
        }
        final compact = !wide;
        Widget? visualArea;
        if (visual != null) {
          final vis = visual;
          visualArea = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (vis.hero != null || vis.stats.isNotEmpty)
                ReportFiguresView(
                  visual: vis,
                  summary: data.summary,
                  compact: compact,
                ),
              if (vis.charts.isNotEmpty) ...[
                SizedBox(height: compact ? 12 : 18),
                // Два графика не по времени на широком экране — рядом.
                ReportChartsArea(
                  charts: vis.charts,
                  prefs: _visualPrefs,
                  onPrefs: _setVisual,
                  compact: compact,
                  onRetry: () => refreshFinance(
                    read: ref.read,
                    invalidate: ref.invalidate,
                  ),
                  onDrill: (id) {
                    final row = _rowById(table, id);
                    if (row != null) _openRow(row);
                  },
                ),
              ],
            ],
          );
        }
        final canExport =
            ref.watch(authControllerProvider).user?.can('finance.export') ??
            false;
        final actions = canExport
            ? _ExportActions(
                busy: _busy,
                compact: !wide,
                onExport: (k) => _export(k, ctx, filters, values, data, table),
              )
            : null;
        final top = _TopPanel(
          def: def,
          data: data,
          table: table,
          filters: filters,
          values: values,
          state: _state,
          search: _search,
          loadNotes: ctx.loadNotes,
          showNotes: _showNotes,
          onToggleNotes: () => setState(() => _showNotes = !_showNotes),
          onChange: _set,
          onReset: _reset,
          header: _Header(
            def: def,
            onBack: widget.onBack,
            actions: actions,
            compact: !wide,
          ),
          compact: !wide,
          visualArea: visualArea,
        );
        final empty = table.isEmpty
            ? _EmptyReport(
                def: def,
                data: data,
                table: table,
                filtersActive: _filtersActive(filters, values),
                completeness: ctx.completeness,
                onReset: _reset,
              )
            : null;

        if (wide && visualArea != null) {
          // С графиком страница прокручивается целиком (как в макете):
          // шапка, плитки, график, затем таблица. Таблица — своей высоты
          // (не выше экрана), с закреплёнными шапкой и итогом, как раньше.
          // Раньше всё над таблицей ужималось в 55 % высоты и прокручивалось
          // отдельно — плитки и график там не поместились бы.
          final est =
              52.0 +
              table.lines.length * 41.0 +
              (table.hasSummable ? 48.0 : 0.0) +
              4;
          final tableH = math.max(220.0, math.min(est, box.maxHeight - 24));
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1280),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    top,
                    const SizedBox(height: 10),
                    SizedBox(
                      height: empty != null ? 280 : tableH,
                      child: Container(
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: context.fc.surface,
                          borderRadius: BorderRadius.circular(AppColors.rCard),
                          border: Border.all(color: context.fc.line),
                        ),
                        child:
                            empty ??
                            ReportTableView(
                              table: table,
                              onSort: (c) => _set(_state.toggleSort(c)),
                              onRowTap: _openRow,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        if (wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * 0.55),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                  child: top,
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: context.fc.surface,
                      borderRadius: BorderRadius.circular(AppColors.rCard),
                      border: Border.all(color: context.fc.line),
                    ),
                    child:
                        empty ??
                        ReportTableView(
                          table: table,
                          onSort: (c) => _set(_state.toggleSort(c)),
                          onRowTap: _openRow,
                        ),
                  ),
                ),
              ),
            ],
          );
        }
        // Один и тот же список и при строках, и при пустом результате:
        // иначе поиск, не нашедший ничего, перестраивал бы дерево, и поле
        // поиска теряло бы фокус посреди набора.
        // Компактные карточки — у отчётов с наглядной частью: под графиком
        // прежние карточки со всеми колонками делали страницу лентой.
        final cardSummary = entry == null ? null : reportCardSummaryFor(def.id);
        return Column(
          children: [
            Expanded(
              child: ReportCardsView(
                table: table,
                onRowTap: _openRow,
                empty: empty,
                summary: cardSummary,
                // Карточка сегодняшнего дня — «· сегодня», как в макете.
                todayIso: ctx.todayIso,
                header: Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 10),
                  child: top,
                ),
              ),
            ),
            if (empty == null && table.hasSummable)
              _PinnedTotals(table: table, summary: cardSummary),
          ],
        );
      },
    );
  }

  bool _filtersActive(List<ReportFilter> filters, Map<String, String?> v) =>
      filters.any((f) => !f.isChoice && f.visible(v) && v[f.key] != null);

  void _openRow(ReportRow r) {
    final def = widget.def;
    final subtitle =
        '${def.title} · ${periodLabel(widget.view.current.range, bare: true)}';
    if (r.drill != null) {
      showOperations(context, r.drill!(), subtitle: subtitle);
      return;
    }
    final details = r.details;
    if (details == null) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(def.title),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (k, val) in details())
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 140,
                          child: Text(
                            k,
                            style: TextStyle(color: context.fc.sub),
                          ),
                        ),
                        Expanded(
                          child: SelectableText(
                            val,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontVariations: AppTypography.weight(
                                FontWeight.w600,
                              ),
                              color: context.fc.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  /// Отбор словами — едет в шапку и на лист «Параметры».
  List<(String, String)> _metaFilters(
    List<ReportFilter> filters,
    Map<String, String?> values,
    ReportTable table,
    ReportData data,
  ) {
    final out = <(String, String)>[
      for (final f in filters)
        if (f.visible(values) && (f.isChoice || values[f.key] != null))
          (f.label, f.labelOf(values[f.key])),
    ];
    final q = _state.query.trim();
    if (q.isNotEmpty) out.add(('Поиск', '«$q»'));
    final sort = table.columns.where((c) => c.key == _state.sortKey);
    if (sort.isNotEmpty) {
      // Названный порядок — его именем: в файле «Падают сильнее всего»
      // понятнее, чем «Изм. начисленного, сом — по возрастанию».
      final preset = data.sortPresetOf(_state);
      out.add((
        'Сортировка',
        '${preset == null ? '' : '«${preset.label}»: '}${sort.first.label} — '
            '${_state.ascending ? 'по возрастанию' : 'по убыванию'}',
      ));
    }
    if (table.groupColumn != null) {
      out.add(('Группировка', table.groupColumn!.label));
    }
    return out;
  }

  Future<void> _export(
    ReportExportKind kind,
    ReportContext ctx,
    List<ReportFilter> filters,
    Map<String, String?> values,
    ReportData data,
    ReportTable table,
  ) async {
    if (_busy) return;
    final def = widget.def;
    final user = ref.read(authControllerProvider).user;
    final who = (user?.fullName.trim().isNotEmpty ?? false)
        ? user!.fullName.trim()
        : (user?.email ?? 'Сотрудник');
    final meta = ReportExportMeta(
      title: def.fullTitle,
      clinic: ctx.clinicLabel,
      period: ctx.periodLabel,
      generatedAt: DateTime.now(),
      generatedBy: who,
      filters: _metaFilters(filters, values, table, data),
      warnings: <String>{...data.warnings, ...ctx.loadNotes}.toList(),
      notes: data.notes,
      summary: data.summary,
    );
    final fileName = reportFileName(
      def.fullTitle,
      ctx.range.fromIso,
      ctx.range.toIso,
    );
    final messenger = ScaffoldMessenger.of(context);
    final brand = ref.read(pdfBrandProvider);
    setState(() => _busy = true);
    try {
      switch (kind) {
        case ReportExportKind.excel:
          await saveXlsxBytes(
            fileName: fileName,
            bytes: encodeReportWorkbook(table, meta),
          );
        case ReportExportKind.pdf:
        case ReportExportKind.print:
          final bytes = await buildReportPdf(
            table: table,
            meta: meta,
            brand: brand,
            font: await loadPdfCyrillicFont(),
          );
          if (kind == ReportExportKind.pdf) {
            await savePdfBytes(fileName: fileName, bytes: bytes);
          } else {
            await Printing.layoutPdf(
              onLayout: (_) async => bytes,
              name: fileName,
            );
          }
      }
      // Кто и что выгрузил — в журнал: финансовая выгрузка уходит из
      // системы, и разбор «откуда у них эти цифры» без следа невозможен.
      unawaited(
        logAudit(
          module: 'finance',
          entity: 'report',
          entityId: def.id,
          action: 'export',
          summary:
              'Выгрузка «${def.fullTitle}» за ${ctx.periodLabel} — '
              '${_kExportLabels[kind]}, строк: ${table.rowCount}',
        ),
      );
      if (kind != ReportExportKind.print) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              meta.incomplete
                  ? 'Файл сформирован с пометкой «данные неполные».'
                  : 'Файл сформирован.',
            ),
          ),
        );
      }
    } catch (e, st) {
      unawaited(
        reportError(
          e,
          module: 'finance',
          operation: 'report_export',
          stack: st,
        ),
      );
      messenger.showSnackBar(
        SnackBar(content: Text('Выгрузка не удалась: ${friendlyError(e)}')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Шапка, отбор, итоги
// ─────────────────────────────────────────────────────────────────────────────

class _Header extends StatelessWidget {
  const _Header({
    required this.def,
    required this.onBack,
    this.actions,
    this.compact = false,
  });

  final ReportDefinition def;
  final VoidCallback onBack;
  final Widget? actions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            textStyle: ChartText.body(
              13,
              color: context.fc.accentFg,
              weight: FontWeight.w600,
            ),
          ),
          onPressed: onBack,
          icon: const Icon(Icons.arrow_back, size: 18),
          label: const Text('Все отчёты'),
        ),
        SizedBox(height: compact ? 4 : 8),
        // Как в макете: номер, крупное название Manrope, описание ниже;
        // выгрузка — пилюлями справа.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReportNumberBadge(number: def.number),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    def.title,
                    style: ChartText.title(
                      compact ? 20 : 26,
                      color: context.fc.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    def.description,
                    maxLines: compact ? 2 : null,
                    overflow: compact ? TextOverflow.ellipsis : null,
                    style: ChartText.body(
                      compact ? 12.5 : 14,
                      color: context.fc.sub,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            if (actions != null) ...[const SizedBox(width: 12), actions!],
          ],
        ),
      ],
    );
  }
}

/// Номер отчёта по PLAN.md §5 — кружком.
class ReportNumberBadge extends StatelessWidget {
  const ReportNumberBadge({super.key, required this.number});

  final int number;

  @override
  Widget build(BuildContext context) => Container(
    width: 34,
    height: 34,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: context.fc.accentBg,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      '$number',
      style: ChartText.number(15, color: context.fc.accentFg),
    ),
  );
}

class _ExportActions extends StatelessWidget {
  const _ExportActions({
    required this.busy,
    required this.compact,
    required this.onExport,
  });

  final bool busy;
  final bool compact;
  final void Function(ReportExportKind) onExport;

  @override
  Widget build(BuildContext context) {
    if (busy) {
      return const Padding(
        padding: EdgeInsets.all(8),
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }
    if (compact) {
      return PopupMenuButton<ReportExportKind>(
        tooltip: 'Выгрузить отчёт',
        icon: const Icon(Icons.ios_share),
        onSelected: onExport,
        itemBuilder: (_) => <PopupMenuEntry<ReportExportKind>>[
          for (final k in ReportExportKind.values)
            PopupMenuItem<ReportExportKind>(
              value: k,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(_kExportIcons[k]),
                title: Text(
                  k == ReportExportKind.print
                      ? 'Печать'
                      : 'Скачать ${_kExportLabels[k]}',
                ),
              ),
            ),
        ],
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final k in ReportExportKind.values)
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: const StadiumBorder(),
              side: BorderSide(color: context.fc.line),
              backgroundColor: context.fc.surface,
              foregroundColor: context.fc.ink,
              textStyle: ChartText.body(
                13,
                color: context.fc.ink,
                weight: FontWeight.w600,
              ),
            ),
            onPressed: () => onExport(k),
            icon: Icon(_kExportIcons[k], size: 17, color: context.fc.accentFg),
            label: Text(_kExportLabels[k]!),
          ),
      ],
    );
  }
}

class _TopPanel extends StatelessWidget {
  const _TopPanel({
    required this.def,
    required this.data,
    required this.table,
    required this.filters,
    required this.values,
    required this.state,
    required this.search,
    required this.loadNotes,
    required this.showNotes,
    required this.onToggleNotes,
    required this.onChange,
    required this.onReset,
    required this.header,
    this.compact = false,
    this.visualArea,
  });

  final ReportDefinition def;
  final ReportData data;
  final ReportTable table;
  final List<ReportFilter> filters;

  /// Плитки и графики отчёта ([ReportVisual]); `null` — у отчёта их нет,
  /// вид прежний (цифры чипами над отбором).
  final Widget? visualArea;

  /// Телефон: отбор — одной прокручиваемой строкой, а не столбиком чипов.
  final bool compact;
  final Map<String, String?> values;
  final ReportViewState state;
  final TextEditingController search;
  final List<String> loadNotes;
  final bool showNotes;
  final VoidCallback onToggleNotes;
  final void Function(ReportViewState) onChange;
  final VoidCallback onReset;
  final Widget header;

  @override
  Widget build(BuildContext context) {
    final cols = table.columns;
    // Группировать можно и по колонкам «только для группировки» (неделя,
    // месяц, день недели): в таблице их нет, поэтому список — из данных.
    final groupable = data.columns.where((c) => c.groupable).toList();
    final sortable = cols.where((c) => c.sortable).toList();
    final warnings = <String>{...data.warnings, ...loadNotes}.toList();
    final dirty =
        state.query.isNotEmpty ||
        state.sortKey != null ||
        state.groupKey != null ||
        filters.any((f) => !f.isChoice && values[f.key] != null) ||
        filters.any((f) => f.isChoice && values[f.key] != f.defaultValue);
    final sortCol = cols.where((c) => c.key == state.sortKey).firstOrNull;
    // Названные порядки («Растут сильнее всего») — первыми; их пары
    // «колонка ↑/↓» в меню не повторяются.
    String sortValue(String key, bool asc) => '$key|${asc ? 'asc' : 'desc'}';
    final presets = <ReportSortPreset>[
      for (final p in data.sortPresets)
        if (sortable.any((c) => c.key == p.key)) p,
    ];
    final presetValues = <String>{
      for (final p in presets) sortValue(p.key, p.ascending),
    };
    final preset = sortCol == null ? null : data.sortPresetOf(state);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        if (warnings.isNotEmpty) ...[
          const SizedBox(height: 10),
          ReportWarnings(
            warnings: warnings,
            severe: data.failedSections.isNotEmpty,
          ),
        ],
        if (visualArea == null && data.summary.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final f in data.summary) _FigureChip(figure: f)],
          ),
        ],
        const SizedBox(height: 12),
        _ChipsRow(
          compact: compact,
          children: [
            for (final f in filters)
              if (f.visible(values) && (f.isChoice || f.options.isNotEmpty))
                _MenuChip(
                  label: '${f.label}: ${f.labelOf(values[f.key])}',
                  active: !f.isChoice && values[f.key] != null,
                  options: <(String?, String)>[
                    if (!f.isChoice) (null, f.allLabel),
                    for (final o in f.options) (o.value, o.label),
                  ],
                  selected: values[f.key],
                  onSelected: (val) => onChange(
                    state.copyWith(
                      filters: <String, String?>{...state.filters, f.key: val},
                    ),
                  ),
                ),
            if (groupable.isNotEmpty)
              _MenuChip(
                label: 'Группировка: ${table.groupColumn?.label ?? 'нет'}',
                icon: Icons.account_tree_outlined,
                active: table.groupColumn != null,
                options: <(String?, String)>[
                  (null, 'Без группировки'),
                  for (final c in groupable) (c.key, c.label),
                ],
                selected: table.groupColumn?.key,
                onSelected: (val) =>
                    onChange(state.copyWith(groupKey: () => val)),
              ),
            if (sortable.isNotEmpty)
              _MenuChip(
                label: sortCol == null
                    ? 'Порядок: как в отчёте'
                    : (preset != null
                          ? 'Порядок: ${preset.label}'
                          : 'Порядок: ${sortCol.label} '
                                '${state.ascending ? '↑' : '↓'}'),
                icon: Icons.sort,
                active: sortCol != null,
                options: <(String?, String)>[
                  (null, 'Как в отчёте'),
                  for (final p in presets)
                    (sortValue(p.key, p.ascending), p.label),
                  for (final c in sortable) ...<(String?, String)>[
                    if (!presetValues.contains(sortValue(c.key, true)))
                      (sortValue(c.key, true), '${c.label} ↑'),
                    if (!presetValues.contains(sortValue(c.key, false)))
                      (sortValue(c.key, false), '${c.label} ↓'),
                  ],
                ],
                selected: sortCol == null
                    ? null
                    : sortValue(sortCol.key, state.ascending),
                onSelected: (val) {
                  if (val == null) {
                    onChange(state.copyWith(sortKey: () => null));
                    return;
                  }
                  final parts = val.split('|');
                  onChange(
                    state.copyWith(
                      sortKey: () => parts.first,
                      ascending: parts.last == 'asc',
                    ),
                  );
                },
              ),
            if (dirty)
              TextButton.icon(
                onPressed: onReset,
                icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                label: const Text('Сбросить'),
              ),
          ],
        ),
        // Отбор — над плитками и графиком: он задаёт и их, а не только
        // таблицу. Поиск — у таблицы: он ищет её строки.
        if (visualArea != null) ...[
          SizedBox(height: compact ? 12 : 16),
          visualArea!,
          SizedBox(height: compact ? 14 : 18),
        ] else
          const SizedBox(height: 10),
        TextField(
          controller: search,
          onChanged: (q) => onChange(state.copyWith(query: q)),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search, size: 20),
            hintText: 'Поиск по строкам: пациент, статья, сотрудник, сумма',
            suffixIcon: state.query.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Очистить поиск',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () {
                      search.clear();
                      onChange(state.copyWith(query: ''));
                    },
                  ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              table.isFiltered
                  ? 'Найдено строк: ${table.rowCount} из ${table.sourceCount}. '
                        'Итог — по найденным.'
                  : 'Строк: ${table.rowCount}',
              style: TextStyle(fontSize: 12.5, color: context.fc.sub),
            ),
            if (table.totals.voidedCount > 0)
              Text(
                'Погашенных: ${table.totals.voidedCount} — видны '
                'перечёркнутыми, в итоги не входят',
                style: const TextStyle(fontSize: 12.5, color: AppColors.red),
              ),
            if (data.notes.isNotEmpty)
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                onPressed: onToggleNotes,
                icon: Icon(
                  showNotes ? Icons.expand_less : Icons.help_outline,
                  size: 17,
                ),
                label: Text(showNotes ? 'Скрыть пояснения' : 'Как считается'),
              ),
          ],
        ),
        if (showNotes && data.notes.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            decoration: BoxDecoration(
              color: context.fc.blueBg,
              borderRadius: BorderRadius.circular(AppColors.rField),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final n in data.notes)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      '• $n',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.3,
                        color: context.fc.ink,
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Чипы отбора: на широком экране — переносом, на телефоне — одной
/// строкой с прокруткой вбок (пять чипов столбиком съели бы пол-экрана).
class _ChipsRow extends StatelessWidget {
  const _ChipsRow({required this.compact, required this.children});

  final bool compact;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (!compact) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: children,
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// Неполнота отчёта словами — до цифр. Больше трёх — сворачивается.
class ReportWarnings extends StatefulWidget {
  const ReportWarnings({
    super.key,
    required this.warnings,
    this.severe = false,
  });

  final List<String> warnings;

  /// Раздел отчёта не загрузился (а не «загружен не весь»).
  final bool severe;

  @override
  State<ReportWarnings> createState() => _ReportWarningsState();
}

class _ReportWarningsState extends State<ReportWarnings> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final w = widget.warnings;
    final shown = _expanded || w.length <= 3 ? w : w.take(3).toList();
    final color = widget.severe ? AppColors.red : AppColors.amber;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: widget.severe ? context.fc.redBg : context.fc.amberBg,
          borderRadius: BorderRadius.circular(AppColors.rField),
          border: Border(left: BorderSide(color: color, width: 4)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.report_outlined, size: 18, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.severe
                        ? 'Часть данных отчёта не загрузилась — суммы не '
                              'окончательные'
                        : 'Данные отчёта неполные — проверьте пометки',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontVariations: AppTypography.weight(FontWeight.w800),
                      color: context.fc.ink,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (final s in shown)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '• $s',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.3,
                    color: context.fc.ink,
                  ),
                ),
              ),
            if (w.length > 3)
              TextButton(
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded ? 'Свернуть' : 'Ещё ${w.length - 3}'),
              ),
          ],
        ),
      ),
    );
  }
}

class _FigureChip extends StatelessWidget {
  const _FigureChip({required this.figure});

  final ReportFigure figure;

  @override
  Widget build(BuildContext context) {
    // Счёт по неполным данным — «не менее», верхняя граница — «не более»
    // у самого числа, а не только в подсказке.
    final text = reportFigureText(figure);
    return Tooltip(
      message: figure.hint ?? '',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: context.fc.surface,
          borderRadius: BorderRadius.circular(AppColors.rField),
          border: Border.all(color: context.fc.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              figure.label,
              style: TextStyle(fontSize: 11.5, color: context.fc.sub),
            ),
            // «не посчитано» и пояснение — цветом sub, как у чипа и плитки
            // набора: бледный muted (#8C9C97, 2,9:1 на белом) читался с
            // трудом, а это и есть слова о том, что цифры нет. Вес — и
            // осью wght: без неё переменный шрифт рисовал 400 с
            // дорисованной жирностью.
            Text(
              text,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w800,
                fontVariations: AppTypography.weight(FontWeight.w800),
                color: figure.value == null ? context.fc.sub : context.fc.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (figure.hint != null)
              Text(
                figure.hint!,
                style: TextStyle(fontSize: 11, color: context.fc.sub),
              ),
          ],
        ),
      ),
    );
  }
}

/// Чип с выпадающим выбором. Значение `null` — «все» / «нет».
class _MenuChip extends StatelessWidget {
  const _MenuChip({
    required this.label,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.active = false,
    this.icon,
  });

  final String label;
  final List<(String?, String)> options;
  final String? selected;
  final void Function(String?) onSelected;
  final bool active;
  final IconData? icon;

  static const String _all = '\u0000';

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: label,
      initialValue: selected ?? _all,
      onSelected: (v) => onSelected(v == _all ? null : v),
      itemBuilder: (_) => <PopupMenuEntry<String>>[
        for (final (value, text) in options)
          CheckedPopupMenuItem<String>(
            value: value ?? _all,
            checked: value == selected,
            child: Text(text),
          ),
      ],
      // Пилюля 36 px, как чипы макета: выбранное — бирюзовая рамка на
      // светлой бирюзе.
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: active ? context.fc.accentBg : context.fc.surface,
          borderRadius: BorderRadius.circular(AppColors.rPill),
          border: Border.all(
            color: active ? context.fc.accent : context.fc.line,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 16, color: context.fc.sub),
              const SizedBox(width: 6),
            ],
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: ChartText.body(
                  13,
                  weight: FontWeight.w600,
                  color: active ? context.fc.accentFg : context.fc.ink,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down, size: 18, color: context.fc.sub),
          ],
        ),
      ),
    );
  }
}

/// Пустой отчёт — с честной причиной: не загрузилось, отсечено отбором или
/// действительно пусто.
class _EmptyReport extends StatelessWidget {
  const _EmptyReport({
    required this.def,
    required this.data,
    required this.table,
    required this.filtersActive,
    required this.completeness,
    required this.onReset,
  });

  final ReportDefinition def;
  final ReportData data;
  final ReportTable table;
  final bool filtersActive;
  final LedgerCompleteness completeness;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    Widget msg(String text, {bool reset = false}) => Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.search_off, size: 36, color: context.fc.muted),
          const SizedBox(height: 10),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.fc.sub),
          ),
          if (reset) ...[
            const SizedBox(height: 10),
            OutlinedButton(onPressed: onReset, child: const Text('Сбросить')),
          ],
        ],
      ),
    );
    if (data.rows.isNotEmpty) {
      return Center(
        child: msg(
          'По запросу «${table.view.query.trim()}» ничего не найдено среди '
          '${table.sourceCount} строк отчёта.',
          reset: true,
        ),
      );
    }
    if (data.failedSections.isEmpty && filtersActive) {
      return Center(
        child: msg(
          'С выбранным отбором строк нет. Снимите фильтр, чтобы увидеть все.',
          reset: true,
        ),
      );
    }
    if (def.sections.isEmpty) {
      return Center(child: msg(data.emptyText));
    }
    return Center(
      child: FinanceEmpty(
        completeness: completeness,
        sections: def.sections,
        text: data.emptyText,
      ),
    );
  }
}

/// Телефон: итог отчёта закреплён внизу — прокрутка длинного списка его не
/// прячет. Нажатие — все итоги листом.
///
/// Со сводкой карточек ([summary]) — как в макете: слева «Итого (N)», справа
/// крупно главная сумма отчёта (та же, что справа в карточках), ниже во
/// всю ширину — цифры сводки ([reportCardTotalFigureTexts]). Раньше здесь
/// подряд шли первые три суммируемые колонки — у «Доходов» это
/// «Начислено» и «из них счетами в долг», а чистых
/// поступлений, ради которых отчёт открывают, в полосе не было вовсе.
class _PinnedTotals extends StatelessWidget {
  const _PinnedTotals({required this.table, this.summary});

  final ReportTable table;
  final ReportCardSummary? summary;

  void _sheet(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: ReportTotalsCard(
          label: 'Итого (строк: ${table.totals.count})',
          totals: table.totals,
          columns: table.columns,
          grand: true,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = summary;
    final main = s == null
        ? null
        : reportCardTotalColumn(table.columns, s, totals: table.totals);
    return Material(
      key: const ValueKey<String>('report-pinned-totals'),
      elevation: 6,
      color: context.fc.accentBg,
      child: SafeArea(
        top: false,
        child: InkWell(
          onTap: () => _sheet(context),
          child: s != null && main != null
              ? _summary(context, s, main)
              : _columns(context),
        ),
      ),
    );
  }

  Widget _summary(
    BuildContext context,
    ReportCardSummary s,
    ReportColumn main,
  ) {
    final t = table.totals;
    final figures = reportCardTotalFigureTexts(t, table.columns, s);
    final partial = t.isPartial(main.key);
    // Верхняя граница («не более 890 184 сом») — тем же цветом и размером,
    // что «не менее»: уверенный крупный бирюзовый у неё читался как точный
    // итог.
    final bounded = partial || t.isUpper(main.key);
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.fc.accentFg, width: 1.5)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _summaryHead(context, t, main, bounded),
          // Цифры — своей строкой во всю ширину и без многоточия. Раньше
          // они жались в левую колонку (~135 px на 360) в две строки с
          // многоточием: «расходники не мене…», а на 390 — «не менее 1…»,
          // обрезанное число читалось как «не менее 1». Разряды числа
          // разделены неразрывным пробелом — перенос его не режет.
          if (figures.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 28),
              child: Text(
                figures.join(' · '),
                style: ChartText.body(
                  11.5,
                  color: context.fc.sub,
                  tabular: true,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _summaryHead(
    BuildContext context,
    ReportTotals t,
    ReportColumn main,
    bool bounded,
  ) {
    return Row(
      children: [
        Expanded(
          flex: 5,
          child: Text(
            'Итого (${t.count})',
            style: ChartText.body(
              12.5,
              color: context.fc.accentFg,
              weight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 10),
        // Правая часть — не шире своей доли: длинная подпись («начислено
        // за вычетом возвратов») иначе выдавливала полосу за край экрана.
        Flexible(
          flex: 6,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              // «не менее» — вместе с цифрой: частичный итог без оговорки
              // читался бы как полный.
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(
                  formatReportTotal(t, main, currency: true),
                  maxLines: 1,
                  softWrap: false,
                  style: ChartText.number(
                    bounded ? 16 : 20,
                    // Граница — тёмным янтарём палитры (warnText), как в
                    // таблице и листе «Итого»: значковый #E0962A давал
                    // 2,2:1 на бирюзовом фоне полосы.
                    color: bounded
                        ? ChartPalette.of(context).warnText
                        : context.fc.accentFg,
                    tabular: false,
                  ),
                ),
              ),
              Text(
                reportCardMainLabel(main),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: ChartText.body(10.5, color: context.fc.sub),
              ),
            ],
          ),
        ),
        const SizedBox(width: 4),
        Icon(Icons.expand_less, color: context.fc.sub),
      ],
    );
  }

  /// Прежняя полоса: первые три суммируемые колонки подряд.
  Widget _columns(BuildContext context) {
    // Графа, не применимая ни к одной строке, — не «0» и не пустая подпись
    // ([ReportColumn.blankTotalIfNoneApply]).
    final sums = table.columns
        .where((c) => c.summable && !table.totals.isInapplicable(c.key))
        .toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Text(
                    'Итого (${table.totals.count})',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontVariations: AppTypography.weight(FontWeight.w800),
                      color: context.fc.accentFg,
                    ),
                  ),
                  for (final c in sums.take(3)) ...[
                    const SizedBox(width: 14),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.label,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: context.fc.sub,
                          ),
                        ),
                        Text(
                          formatReportTotal(table.totals, c),
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontVariations: AppTypography.weight(
                              FontWeight.w800,
                            ),
                            fontSize: 13,
                            color: table.totals.isPartial(c.key)
                                ? ChartPalette.of(context).warnText
                                : context.fc.ink,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          Icon(Icons.expand_less, color: context.fc.sub),
        ],
      ),
    );
  }
}
