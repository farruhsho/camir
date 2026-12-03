import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/charts/charts.dart';
import '../../../core/export/xlsx_export.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../finance/presentation/finance_colors.dart';
import '../../finance/presentation/finance_states.dart' show financeMoney;
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../audit/data/audit_repository.dart';
import '../../auth/application/auth_controller.dart';
import '../../finance/domain/finance_ledger.dart'
    show LedgerMetric, kUnallocatedRefundKey, kUnlinkedKey;
import '../../orders/domain/lab_order.dart';
import '../../visits/domain/visit.dart';
import '../data/reports_repository.dart';
import '../../service_costing/domain/service_material.dart';
import '../domain/period_report.dart';

/// Сумма для экрана — до тыйына ([financeMoney]). Раньше здесь стоял
/// `formatMoney(v.toString())`: формат печатает до трёх знаков после
/// запятой, и средний чек выходил «2 896,196 сом». Выгрузка в Excel берёт
/// значения расчёта как есть ([periodReportXlsxRows]).
String _som(num v) => financeMoney(v);

/// Сумма или прочерк: `null` — не посчитано, и это НЕ ноль.
String _somOr(num? v) => financeMoney(v);

/// Сумма строки-остатка под рейтингом («Без исполнителя», «Возвраты без
/// разбивки»): неизвестная — «—», а не «0 сом».
///
/// Раньше здесь стояло `_som(l.amount ?? 0)` и `(l.refunds ?? 0) > 0 ? … :
/// _som(0)`: раздел денег не загрузился — остаток рейтинга печатал «0 сом»
/// как факт, хотя строки над ним честно писали «—».
String reportResidualValueText(
  ReportLine l, {
  required bool money,
  bool refundsResidual = false,
  double? share,
}) {
  if (refundsResidual) {
    final r = l.refunds;
    if (r == null) return '—';
    return r > 0 ? '−${_som(r)}' : _som(0);
  }
  // Рейтинг-счётчик (приёмы, назначения): у строк денег нет вовсе — остаток
  // считается штуками, как полосы над ним.
  if (!money) return chartCount(l.count);
  final a = l.amount;
  if (a == null) return '—';
  return share != null && l.key == kUnlinkedKey
      ? '${_som(a)} · ${((1 - share) * 100).toStringAsFixed(0)} %'
      : _som(a);
}

/// Экран «Отчёты» — сводка за произвольный период.
///
/// До появления периодного слоя вся система жила одним днём: единственным
/// срезом был график выручки за 7 дней, и вопрос «сколько заработали за месяц»
/// был неотвечаем в принципе.
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  late DateRange _range = DateRange.month(DateTime.now());

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('reports.view') ?? false)) {
      return Scaffold(
        backgroundColor: context.fc.canvas,
        appBar: AppBar(title: const Text('Отчёты')),
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав для доступа к отчётам.',
              style: TextStyle(color: context.fc.sub),
            ),
          ),
        ),
      );
    }

    final report = ref.watch(periodReportProvider(_range));
    // Без «Кассы» денежных разделов в отчёте нет вовсе: репозиторий их не
    // запрашивает, и карточки «Приход: 0 сом» утверждали бы, что денег за
    // период не было, — а их просто не учитывают в этой системе.
    final paymentsOn = ref.watch(moduleOnProvider(kModPayments));

    return Scaffold(
      backgroundColor: context.fc.canvas,
      appBar: AppBar(
        title: const Text('Отчёты'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(periodReportProvider(_range)),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<PeriodReport>(
          value: report,
          onRetry: () => ref.invalidate(periodReportProvider(_range)),
          builder: (r) => ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 980),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _periodBar(r, paymentsOn: paymentsOn),
                      const SizedBox(height: 16),
                      // Полоса неполноты идёт ДО цифр: по этому отчёту
                      // сверяют выручку и считают процент врачам, и узнать о
                      // неполноте надо раньше, чем глаз зацепится за сумму.
                      _completenessNotice(r),
                      // Деньги — из единого расчёта (тот же, что «Финансы»
                      // и касса). Нет расчёта при включённой кассе — нет
                      // доступа или не загрузилось: говорим это словами
                      // вместо карточек с нулями.
                      if (paymentsOn && r.ledger == null) _moneyUnavailable(r),
                      if (r.ledger != null) ...[
                        _totals(r),
                        const SizedBox(height: 16),
                        _marginSection(r),
                      ],
                      _cogsNotice(r),
                      if (r.ledger != null) ...[
                        _table(
                          'Начислено по услугам',
                          r.byService,
                          money: true,
                          color: ChartPalette.of(context).accrued,
                          note:
                              'Начислено — до возвратов; возвраты по услуге — '
                              'там, где известно, за какую услугу вернули '
                              'деньги. Частичные возвраты — строкой «Возвраты '
                              'без разбивки».',
                          footer: _unlinkedText(r),
                          share: r.servicedShare,
                          partial: r.ledger!.isPartial(LedgerMetric.accrued),
                        ),
                        _table(
                          'Выработка специалистов (начислено)',
                          r.byPerformer,
                          money: true,
                          color: ChartPalette.of(context).accrued,
                          note:
                              'Это начисленное по строкам чеков. Сумма к '
                              'выплате процента — в разделе «Выработка»: там '
                              'частичные возвраты распределены по строкам.',
                          partial: r.ledger!.isPartial(LedgerMetric.accrued),
                        ),
                        _table(
                          'Расходы по статьям',
                          r.expensesByCategory,
                          money: true,
                          color: ChartPalette.of(context).expense,
                          partial: r.ledger!.isPartial(LedgerMetric.expenses),
                        ),
                      ],
                      _statuses(
                        'Приёмы по статусам',
                        r.visitsByStatus,
                        kVisitReportWorkflow,
                        visitReportStatusStyle,
                        what: 'приёмы',
                        failed: r.failed(ReportsRepository.sVisits),
                        truncated: r.truncated(ReportsRepository.sVisits),
                      ),
                      _statuses(
                        'Назначения по статусам',
                        r.ordersByStatus,
                        kOrderReportWorkflow,
                        orderReportStatusStyle,
                        what: 'назначения',
                        failed: r.failed(ReportsRepository.sOrders),
                        truncated: r.truncated(ReportsRepository.sOrders),
                      ),
                      _table(
                        'Приёмы врачей (подписанные)',
                        r.encountersByDoctor,
                        color: ChartPalette.of(context).accrued,
                        failed: r.failed(ReportsRepository.sEncounters),
                        partial: r.truncated(ReportsRepository.sEncounters),
                      ),
                      _emptyNotice(r, paymentsOn: paymentsOn),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Полоса «числам нельзя доверять как полным».
  ///
  /// Молчание здесь — это утверждение, что отчёт полный. Раньше упавший или
  /// запрещённый раздел деградировал в пустой список, и «Назначений: 0»
  /// читалось как «исследований не назначали». А потолок выборки показал бы
  /// часть года как год.
  Widget _completenessNotice(PeriodReport r) {
    final lines = periodReportIncompleteLines(r);
    final denied = periodReportDeniedLine(r);
    if (lines.isEmpty && denied == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (lines.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: context.fc.redBg,
                borderRadius: BorderRadius.circular(AppColors.rField),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final l in lines)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        l,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          fontVariations: AppTypography.weight(FontWeight.w600),
                          color: AppColors.red,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          // «Нет доступа» — не сбой: серым, отдельно от красного «не
          // загрузилось». Раньше это было одно сообщение, и бухгалтер
          // искал неполадку там, где её нет.
          if (denied != null) ...[
            if (lines.isNotEmpty) const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: context.fc.line2,
                borderRadius: BorderRadius.circular(AppColors.rField),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock_outline, size: 16, color: context.fc.sub),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      denied,
                      style: TextStyle(fontSize: 12.5, color: context.fc.sub),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Денег в отчёте нет при включённой кассе — причина словами.
  Widget _moneyUnavailable(PeriodReport r) {
    final denied = r.denied(ReportsRepository.sMoney);
    final text =
        r.moneyUnavailable ??
        'Денежные показатели не посчитаны — нажмите «Обновить».';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              denied ? Icons.lock_outline : Icons.cloud_off_outlined,
              size: 20,
              color: denied ? context.fc.sub : AppColors.red,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  color: denied ? context.fc.sub : AppColors.red,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Отчёт без «Кассы», в котором и остальные разделы пусты.
  ///
  /// Без этой строки экран под выбором периода оставался бы пустым, и не
  /// понять, загрузился отчёт или нет. Говорим ровно то, что проверено:
  /// записей нет в ПОДКЛЮЧЁННЫХ разделах, а если часть не загрузилась —
  /// что проверено не всё.
  Widget _emptyNotice(PeriodReport r, {required bool paymentsOn}) {
    final hasAny =
        paymentsOn ||
        r.visitsByStatus.isNotEmpty ||
        r.ordersByStatus.isNotEmpty ||
        r.encountersByDoctor.isNotEmpty ||
        r.costOfGoods > 0 ||
        r.uncostedWriteOffQty > 0;
    if (hasAny) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Text(
        r.isComplete
            ? 'За период записей нет в подключённых разделах.'
            : 'Среди загруженного записей нет — но загружено не всё '
                  '(см. выше).',
        textAlign: TextAlign.center,
        style: TextStyle(color: context.fc.sub),
      ),
    );
  }

  Widget _periodBar(PeriodReport r, {required bool paymentsOn}) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.insights_outlined, size: 20, color: context.fc.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Отчёт ${r.range.label}',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  fontVariations: AppTypography.weight(FontWeight.w700),
                  color: context.fc.ink,
                ),
              ),
            ),
            OutlinedButton.icon(
              onPressed: () => _export(r, paymentsOn: paymentsOn),
              icon: const Icon(Icons.download_outlined, size: 18),
              label: const Text('Excel'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _preset('Сегодня', DateRange.today()),
            _preset('7 дней', DateRange.lastDays(7)),
            _preset('30 дней', DateRange.lastDays(30)),
            _preset('Этот месяц', DateRange.month(DateTime.now())),
            _preset(
              'Прошлый месяц',
              DateRange.month(
                DateTime(DateTime.now().year, DateTime.now().month - 1, 1),
              ),
            ),
            ActionChip(
              avatar: const Icon(Icons.date_range, size: 16),
              label: const Text('Свой период'),
              onPressed: _pickRange,
            ),
          ],
        ),
      ],
    ),
  );

  Widget _preset(String label, DateRange range) => ChoiceChip(
    label: Text(label),
    selected: _range == range,
    onSelected: (_) => setState(() => _range = range),
  );

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _range.from, end: _range.to),
    );
    if (picked != null) {
      setState(() => _range = DateRange(picked.start, picked.end));
    }
  }

  /// Денежные итоги — показатели единого расчёта, те же, что в «Финансах».
  ///
  /// Главная цифра — «Результат (кассовый)», рядом — «мост» из четырёх шагов
  /// ровно по формуле: Поступило → −Возвраты → −Расходы → = Результат.
  /// Арифметика видна глазами, а не только сходится в уме. Начислено
  /// (выручка по оказанию), платежи, средний чек, оплата долгов и скидки —
  /// другие величины: плитками под мостом, не в нём. Начисление в долг денег
  /// не приносит, а оплата долга не начисляет услугу второй раз.
  ///
  /// Раньше здесь стояли четыре одинаковые плитки и «пилюли»: что результат
  /// получается из трёх соседних чисел, приходилось складывать в уме.
  Widget _totals(PeriodReport r) {
    final ledger = r.ledger!;
    final p = ChartPalette.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 760;
    // Показатель, чей раздел не загрузился, — «не посчитано» (не ноль);
    // посчитанный по неполным данным — с пометкой словами под мостом.
    num? v(num? x, LedgerMetric m) => ledger.isFailed(m) ? null : x;
    const names = <LedgerMetric, String>{
      LedgerMetric.received: 'Поступило',
      LedgerMetric.refunds: 'Возвраты',
      LedgerMetric.expenses: 'Расходы',
    };
    final partial = <String>[
      for (final e in names.entries)
        if (!ledger.isFailed(e.key) && ledger.isPartial(e.key)) e.value,
    ];
    final failed = <String>[
      for (final e in names.entries)
        if (ledger.isFailed(e.key)) e.value,
    ];
    final resultPartial =
        !ledger.isFailed(LedgerMetric.result) &&
        ledger.isPartial(LedgerMetric.result);
    final hero = HeroFigureTile(
      label: 'Результат (кассовый)',
      value: v(r.result, LedgerMetric.result),
      signed: true,
      compact: narrow,
      caption: resultPartial
          ? 'по неполным данным — может измениться'
          : 'поступило − возвраты − расходы',
    );
    final bridge = ChartCard(
      title: 'Как получился результат',
      subtitle: 'сом · каждый шаг — от предыдущего итога',
      compact: narrow,
      notes: <ChartNoteData>[
        if (partial.isNotEmpty)
          ChartNoteData('${partial.join(', ')} — не меньше: данные неполные.'),
        if (failed.isNotEmpty)
          ChartNoteData(
            'Не посчитано: ${failed.join(', ')} — раздел не загрузился. '
            'Шаги после него — «—», это НЕ ноль.',
            kind: ChartNoteKind.failed,
          ),
      ],
      child: WaterfallRows(
        labelWidth: narrow ? 88 : 110,
        steps: <WaterfallStep>[
          WaterfallStep(
            'Поступило',
            v(r.received, LedgerMetric.received),
            WaterfallKind.inflow,
            color: p.income,
          ),
          WaterfallStep(
            'Возвраты',
            v(r.refunds, LedgerMetric.refunds),
            WaterfallKind.outflow,
            color: p.refunds,
          ),
          WaterfallStep(
            'Расходы',
            v(r.expenses, LedgerMetric.expenses),
            WaterfallKind.outflow,
            color: p.expense,
          ),
          WaterfallStep(
            '= Результат',
            v(r.result, LedgerMetric.result),
            WaterfallKind.saldo,
            color: p.result,
          ),
        ],
      ),
    );
    final debts = r.debtCollected ?? 0;
    final accrued = v(r.accrued, LedgerMetric.accrued);
    final tiles = <Widget>[
      _InfoTile(
        label: 'Начислено (оказано)',
        value: accrued == null ? 'не посчитано' : _som(accrued),
        known: accrued != null,
        sub: ledger.isPartial(LedgerMetric.accrued) ? 'не меньше' : null,
      ),
      _InfoTile(
        label: 'Платежей',
        value: r.paymentsCount == null
            ? 'не посчитано'
            : formatInt(r.paymentsCount!),
        known: r.paymentsCount != null,
      ),
      _InfoTile(
        label: 'Средний чек',
        // Средний чек без продаж — не «0», а «продаж нет»: делить было не
        // на что.
        value: r.averageCheck == null
            ? (ledger.isFailed(LedgerMetric.averageCheck)
                  ? 'не посчитано'
                  : 'продаж нет')
            // Целым сомом: среднее точнее сома не читают.
            : financeMoney(r.averageCheck, whole: true),
        known: r.averageCheck != null,
      ),
      if (debts > 0)
        _InfoTile(
          label: 'Из поступившего — оплата долгов',
          value: _som(debts),
          known: true,
        ),
      if ((r.discounts ?? 0) > 0)
        _InfoTile(
          label: 'Скидки',
          value: _som(r.discounts!),
          known: true,
          sub:
              '${((r.discountShare ?? 0) * 100).toStringAsFixed(1)}% от '
              'прайса, чеков: ${r.discountedChecks ?? 0}',
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (narrow) ...[
          hero,
          const SizedBox(height: 12),
          bridge,
        ] else
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 2, child: hero),
                const SizedBox(width: 12),
                Expanded(flex: 3, child: bridge),
              ],
            ),
          ),
        const SizedBox(height: 12),
        // Общая сетка плиток: на телефоне — в две колонки, а не сжатые до
        // нечитаемых сумм в одну строку.
        KpiGrid(height: narrow ? 104 : 98, cards: tiles),
      ],
    );
  }

  /// Маржа по услугам — по НОРМАМ расхода.
  ///
  /// Себестоимость здесь нормативная, а не фактическая: списание со склада не
  /// знает, на какую услугу пошло, поэтому привязать конкретные израсходованные
  /// партии к услуге нечем. Это сказано в подписи прямо — «маржа» без оговорки
  /// читалась бы как прибыль, а в ней нет ни зарплат, ни аренды.
  ///
  /// Вид: полоса охвата нормами (какая часть выручки вообще посчитана) и
  /// расходящиеся полосы маржи по услугам — убыток влево от нуля.
  Widget _marginSection(PeriodReport r) {
    if (r.margins.isEmpty) return const SizedBox.shrink();
    final s = r.marginSummary;
    final withNorms = r.margins.where((m) => !m.cost.hasNoNorms).toList();
    if (withNorms.isEmpty) return const SizedBox.shrink();
    final narrow = MediaQuery.sizeOf(context).width < 760;

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: ChartCard(
        title: 'Маржа по услугам',
        subtitle:
            'по нормам расхода, сом · итого '
            '${chartMoney(s.margin, signed: true)}',
        compact: narrow,
        // Пока охват неполный, отчёт описывает лишь часть бизнеса, и
        // молчать об этом нельзя: директор иначе примет долю за целое.
        notes: <ChartNoteData>[
          if (s.servicesWithoutNorms > 0)
            ChartNoteData(
              'Нормы расхода заданы не для всех услуг: '
              '${s.servicesWithoutNorms} без норм на '
              '${_som(s.revenueWithoutNorms)} выручки. Расчёт охватывает '
              '${(s.coverage * 100).toStringAsFixed(0)}% выручки периода — '
              'остальное в маржу не попало вовсе, а не посчитано с нулевой '
              'себестоимостью.',
            ),
        ],
        footer:
            'Выручка ${_som(s.revenueCovered)} − расходники '
            '${_som(s.costCovered)}. Зарплаты, аренда и оборудование сюда '
            'НЕ входят: это маржа по расходным материалам, а не прибыль.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CoverageMeter(
              covered: s.revenueCovered,
              uncovered: s.revenueWithoutNorms,
            ),
            const SizedBox(height: 14),
            MarginBars(margins: withNorms),
          ],
        ),
      ),
    );
  }

  /// Себестоимость израсходованного — отдельным блоком, а не строкой в итоге.
  ///
  /// Складывать её с расходами нельзя: закупку обычно проводят и кассовым
  /// расходом тоже, и вычесть оба значило бы посчитать одни деньги дважды.
  Widget _cogsNotice(PeriodReport r) {
    if (r.costOfGoods <= 0 && r.uncostedWriteOffQty <= 0) {
      return const SizedBox.shrink();
    }
    final p = ChartPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: ChartCard(
        title: 'Себестоимость израсходованного',
        compact: MediaQuery.sizeOf(context).width < 760,
        footer:
            'В «Итог» не входит: закупку обычно проводят ещё и кассовым '
            'расходом, и вычесть оба значило бы посчитать одни деньги дважды.'
            '${r.cogsComplete ? '' : ' Для '
                      '${r.uncostedWriteOffQty} ед. цена неизвестна — эта часть '
                      'в сумму не попала.'}',
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Text(
                'Списано со склада по ценам партий',
                style: ChartText.body(13, color: p.sub),
              ),
            ),
            Text(
              '${r.cogsComplete ? '' : 'не менее '}${_som(r.costOfGoods)}',
              style: ChartText.number(20, color: p.ink),
            ),
          ],
        ),
      ),
    );
  }

  /// Какая часть начисленного не разложена по прайсу — словами под
  /// рейтингом услуг; `null` — всё разложено или не посчитано.
  ///
  /// Молча «дорисовывать» такие строки в разрез по услугам нельзя: отчёт
  /// выглядел бы полным, а сумма не сходилась бы с прайс-листом.
  String? _unlinkedText(PeriodReport r) {
    final unlinked = r.unlinkedAccrued;
    final share = r.servicedShare;
    if (unlinked == null || unlinked <= 0 || share == null) return null;
    return 'Не разложено по прайсу: ${_som(unlinked)} '
        '(${((1 - share) * 100).toStringAsFixed(0)}% начисленного). '
        'Это строки «своя услуга», платежи, созданные до появления ссылки '
        'на прайс-лист, и расхождение суммы чека с суммой его строк.';
  }

  /// Разрез рейтингом (`RankedBars`, как на «Обзоре»): первые 8 и «Прочие»,
  /// «Показать все». [money] — строки с суммой (и возвратами, если они
  /// отнесены к строке), иначе — счётчик. «Не разложено по прайсу», «Без
  /// исполнителя» и «Возвраты без разбивки» — строками ПОД рейтингом, а не
  /// местом в нём: это не услуга и не врач. [share] — доля разложенного
  /// по прайсу (для строки «Не разложено»).
  ///
  /// Сумма не посчитана (раздел не загрузился) — полос нет: строки списком
  /// «N шт · —» и «не посчитано», а не нулевые полосы.
  ///
  /// [partial] — раздел прочитан не весь (усечён потолком выборки или часть
  /// денег не загрузилась): говорим это на самой карточке. Раньше об этом
  /// знала только полоса над отчётом, а рейтинг под ней выглядел полным.
  /// [failed] — раздел-счётчик не загрузился вовсе: вместо пропавшей
  /// карточки — словами, что её не удалось прочитать.
  Widget _table(
    String title,
    List<ReportLine> lines, {
    bool money = false,
    required Color color,
    String? note,
    String? footer,
    double? share,
    bool partial = false,
    bool failed = false,
  }) {
    final narrow = MediaQuery.sizeOf(context).width < 760;
    if (failed && lines.isEmpty) {
      return _failedCard(title, narrow: narrow);
    }
    if (lines.isEmpty) return const SizedBox.shrink();
    final p = ChartPalette.of(context);
    final split = reportRankSplit(lines, money: money);
    final unknown = money && lines.any((l) => l.amount == null);
    Widget body;
    if (unknown) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      l.label,
                      style: ChartText.body(13, color: p.ink),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '${l.count} шт · ${_somOr(l.amount)}',
                        style: ChartText.body(
                          13,
                          color: p.ink,
                          weight: FontWeight.w600,
                          tabular: true,
                        ),
                      ),
                      // Сумма не посчитана (раздел не загрузился) — словами
                      // под прочерком, а не «0 сом».
                      if (l.amount == null)
                        Text(
                          'не посчитано',
                          style: ChartText.body(11.5, color: p.muted),
                        ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      );
    } else {
      String? noteOf(ReportLine l) {
        final parts = <String>[
          if (money) '${l.count} шт',
          if (money && (l.refunds ?? 0) > 0) 'возвраты −${_som(l.refunds!)}',
        ];
        return parts.isEmpty ? null : parts.join(' · ');
      }

      body = RankedBars(
        color: color,
        // На телефоне — первые 5, остальное — «Прочие» и «Показать все».
        topN: narrow ? 5 : 8,
        format: money ? (x) => _som(x) : chartCount,
        items: <RankedItem>[
          for (final l in split.ranked)
            RankedItem(
              label: l.label,
              value: money ? l.amount : l.count,
              note: noteOf(l),
            ),
        ],
        residual: <RankedResidual>[
          for (final l in split.residual)
            if (l.key == kUnallocatedRefundKey)
              RankedResidual(
                l.label,
                reportResidualValueText(l, money: money, refundsResidual: true),
              )
            else
              RankedResidual(
                l.label,
                reportResidualValueText(l, money: money, share: share),
                note: money ? '${l.count} шт' : null,
              ),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: ChartCard(
        title: title,
        subtitle: note,
        compact: narrow,
        notes: <ChartNoteData>[
          if (unknown)
            const ChartNoteData(
              'Суммы не посчитаны — раздел не загрузился. Полос нет: «—» — '
              'это НЕ ноль.',
              kind: ChartNoteKind.failed,
            )
          else if (partial)
            ChartNoteData(
              money
                  ? 'Данные неполные — суммы не меньше показанных, доли — '
                        'по прочитанному.'
                  : 'Загружены не все записи — числа не меньше показанных.',
            ),
        ],
        footer: footer,
        child: body,
      ),
    );
  }

  /// Раздел не загрузился — карточка с его названием и словами, а не пустое
  /// место: пропавшая карточка читалась бы как «таких записей не было».
  Widget _failedCard(String title, {required bool narrow}) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: ChartCard(
      title: title,
      compact: narrow,
      child: const ChartStateMessage(
        kind: ChartStateKind.failed,
        title: 'Раздел не загрузился',
        message:
            'Это НЕ значит, что записей не было — не прошёл запрос. '
            'Обновите отчёт.',
      ),
    ),
  );

  /// Разрез по статусам — высокой полосой в порядке работы (не по числу) и
  /// строками со значком: части складываются в целое, и видно, какая доля
  /// застряла на каком шаге.
  ///
  /// [truncated] — выборка упёрлась в потолок: число — «не менее», доли —
  /// по прочитанному, и это сказано на карточке. Раньше подзаголовок писал
  /// «всего N» и по усечённой выборке — правдоподобный итог, которого нет.
  /// [failed] — раздел не загрузился: карточка говорит это словами, а не
  /// пропадает.
  Widget _statuses(
    String title,
    List<ReportLine> lines,
    List<String> workflow,
    (Color, IconData) Function(String status) style, {
    required String what,
    bool failed = false,
    bool truncated = false,
  }) {
    final narrow = MediaQuery.sizeOf(context).width < 760;
    if (failed && lines.isEmpty) return _failedCard(title, narrow: narrow);
    if (lines.isEmpty) return const SizedBox.shrink();
    final p = ChartPalette.of(context);
    final ordered = orderByWorkflow(lines, workflow);
    final total = ordered.fold<int>(0, (s, l) => s + l.count);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: ChartCard(
        title: title,
        subtitle: truncated
            ? 'не менее ${formatInt(total)} · по ходу работы'
            : 'всего ${formatInt(total)} · по ходу работы',
        compact: narrow,
        notes: <ChartNoteData>[
          if (truncated)
            ChartNoteData(
              'Загружены не все $what: в периоде их больше потолка выборки. '
              'Итог — не менее, доли — по прочитанному. Сузьте период.',
            ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedBar(
              format: (v) => formatInt(v.round()),
              segments: <BarSegment>[
                for (final l in ordered)
                  BarSegment(
                    l.label,
                    l.count,
                    style(l.key).$1,
                    text: formatInt(l.count),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            for (final l in ordered)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Icon(style(l.key).$2, size: 16, color: style(l.key).$1),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l.label,
                        style: ChartText.body(13, color: p.ink),
                      ),
                    ),
                    if (total > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: Text(
                          chartPercent(l.count / total * 100),
                          style: ChartText.body(
                            12,
                            color: p.sub,
                            tabular: true,
                          ),
                        ),
                      ),
                    Text(
                      '${l.count}',
                      style: ChartText.number(13.5, color: p.ink),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _export(PeriodReport r, {required bool paymentsOn}) async {
    final rows = periodReportXlsxRows(r, paymentsOn: paymentsOn);
    try {
      await exportRowsToXlsx(
        fileName: 'Отчёт_${r.range.fromIso}_${r.range.toIso}',
        sheetName: 'Отчёт',
        title: r.isComplete
            ? 'Отчёт ${r.range.label}'
            : 'Отчёт ${r.range.label} — ДАННЫЕ НЕПОЛНЫЕ',
        headers: const <String>['Раздел', 'Показатель', 'Кол-во', 'Сумма, сом'],
        rows: rows,
      );
      // Кто и что выгрузил — в журнал, как выгрузки «Финансов»: файл с
      // деньгами уходит из системы, и вопрос «откуда у них эти цифры» без
      // следа не разобрать.
      unawaited(
        logAudit(
          module: 'reports',
          entity: 'report',
          entityId: 'period',
          action: 'export',
          summary:
              'Выгрузка «Отчёт ${r.range.label}» — Excel, строк: '
              '${rows.length}${r.isComplete ? '' : ' (данные неполные)'}',
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: AppColors.red,
          ),
        );
      }
    }
  }
}

/// Неполнота отчёта — фразами: усечение, сбои, предупреждения единого
/// расчёта денег (те же, что в «Финансах») и несчитанные суммы разрезов.
/// Эти же строки едут в Excel.
List<String> periodReportIncompleteLines(PeriodReport r) => <String>[
  if (r.truncatedSections.isNotEmpty)
    'Данных в периоде больше, чем удалось загрузить '
        '(${r.truncatedSections.join(', ')}). Суммы по этим разделам '
        'НЕПОЛНЫЕ — сузьте период.',
  if (r.failedSections.isNotEmpty)
    'Не загрузилось: ${r.failedSections.join(', ')}. Данных по этим '
        'разделам на экране нет, но это НЕ значит, что их не было — не '
        'прошёл запрос.',
  ...?r.ledger?.warnings,
  ...r.sliceGaps,
  ...r.moneyNotes,
];

/// Разделы без доступа — одной строкой; `null` — таких нет.
String? periodReportDeniedLine(PeriodReport r) => r.deniedSections.isEmpty
    ? null
    : 'Нет доступа: ${r.deniedSections.join(', ')}. Эти разделы в отчёт '
          'не вошли — их видят сотрудники с соответствующим правом.';

/// Строки выгрузки отчёта в Excel: «раздел · показатель · кол-во · сумма».
///
/// Один плоский лист: бухгалтеру нужна выгрузка, которую можно свести в
/// своей таблице, а не наша вёрстка. Деньги — те же показатели единого
/// расчёта, что на экране и в «Финансах». Без расчёта (касса не ведётся, нет
/// доступа, сбой) денежных строк в файле нет вовсе: строка «Поступило: 0»
/// уехала бы из системы и читалась бы как «денег не было». Не посчитанная
/// сумма — ПУСТАЯ ячейка (а не 0), и в конце файла — строка «ВНИМАНИЕ» с
/// причиной.
List<List<Object?>> periodReportXlsxRows(
  PeriodReport r, {
  required bool paymentsOn,
}) {
  final ledger = r.ledger;
  final debts = r.debtCollected ?? 0;
  Object money(num? v) => v ?? '';
  return <List<Object?>>[
    if (ledger != null) ...[
      <Object?>['Итоги', 'Поступило', r.paymentsCount ?? '', money(r.received)],
      if (debts > 0) <Object?>['Итоги', 'в т. ч. оплата долгов', '', debts],
      <Object?>['Итоги', 'Возвраты', '', money(r.refunds)],
      <Object?>['Итоги', 'Расходы', '', money(r.expenses)],
      <Object?>[
        'Итоги',
        'Результат (поступило − возвраты − расходы)',
        '',
        money(r.result),
      ],
      <Object?>['Итоги', 'Начислено (оказано)', '', money(r.accrued)],
      <Object?>['Итоги', 'Средний чек', '', money(r.averageCheck)],
      if ((r.discounts ?? 0) > 0) ...[
        <Object?>[
          'Итоги',
          'Начислено по прайсу (до скидок)',
          '',
          money(r.accruedBeforeDiscounts),
        ],
        <Object?>['Итоги', 'Скидки', r.discountedChecks ?? '', r.discounts],
      ],
      if ((r.unlinkedAccrued ?? 0) > 0)
        <Object?>['Итоги', 'Не разложено по прайсу', '', r.unlinkedAccrued],
    ],
    if (r.costOfGoods > 0)
      <Object?>[
        'Итоги',
        'Себестоимость израсходованного (не входит в результат)',
        '',
        r.costOfGoods,
      ],
    if (!r.cogsComplete)
      <Object?>[
        'Итоги',
        'Списано без известной цены, ед.',
        r.uncostedWriteOffQty,
        '',
      ],
    if (ledger != null) ...[
      for (final l in r.byService) ...[
        <Object?>['Начислено по услугам', l.label, l.count, money(l.amount)],
        if ((l.refunds ?? 0) > 0)
          <Object?>['Возвраты по услугам', l.label, '', l.refunds],
      ],
      for (final m in r.margins.where((x) => !x.cost.hasNoNorms))
        <Object?>[
          'Маржа по услугам',
          '${m.serviceName}${m.cost.complete ? '' : ' (с/с неполная)'}',
          m.count,
          m.margin ?? '',
        ],
      if (r.marginSummary.servicesWithoutNorms > 0)
        <Object?>[
          'Маржа по услугам',
          'Без норм расхода: ${r.marginSummary.servicesWithoutNorms} услуг',
          '',
          r.marginSummary.revenueWithoutNorms,
        ],
      for (final l in r.byPerformer)
        <Object?>['Специалисты (начислено)', l.label, l.count, money(l.amount)],
      for (final l in r.expensesByCategory)
        <Object?>['Расходы', l.label, l.count, money(l.amount)],
    ],
    for (final l in r.visitsByStatus) <Object?>['Приёмы', l.label, l.count, ''],
    for (final l in r.ordersByStatus)
      <Object?>['Назначения', l.label, l.count, ''],
    for (final l in r.encountersByDoctor)
      <Object?>['Приёмы врачей', l.label, l.count, ''],
    // Оговорки едут В ФАЙЛЕ. Выгрузку пересылают, печатают и сверяют по ней
    // деньги уже без экрана с полосой предупреждения; файл, где часть года
    // выглядит как год, опаснее отсутствия файла.
    if (paymentsOn && ledger == null)
      <Object?>[
        'ВНИМАНИЕ',
        r.moneyUnavailable ?? 'Денежные показатели не посчитаны.',
        '',
        '',
      ],
    for (final l in periodReportIncompleteLines(r))
      <Object?>['ВНИМАНИЕ', l, '', ''],
    if (periodReportDeniedLine(r) != null)
      <Object?>['ВНИМАНИЕ', periodReportDeniedLine(r), '', ''],
  ];
}

/// Строки разреза для рейтинга: обычные — по убыванию суммы (или числа), и
/// особые — «Не разложено по прайсу» / «Без исполнителя» (ключ `''`) и
/// «Возвраты без разбивки» — отдельно, под рейтингом.
///
/// Ничего не теряется: сумма рейтинга и особых строк равна сумме всех строк
/// разреза, то есть итогу расчёта (сверяет тест).
({List<ReportLine> ranked, List<ReportLine> residual}) reportRankSplit(
  List<ReportLine> lines, {
  required bool money,
}) {
  final ranked = <ReportLine>[];
  final residual = <ReportLine>[];
  for (final l in lines) {
    if (l.key == kUnallocatedRefundKey || (money && l.key == kUnlinkedKey)) {
      // «Возвраты без разбивки» без возвратов и «не разложено» на ноль —
      // строки ни о чём.
      if ((l.amount ?? 0) == 0 && (l.refunds ?? 0) == 0) continue;
      residual.add(l);
    } else {
      ranked.add(l);
    }
  }
  num v(ReportLine l) => money ? (l.amount ?? 0) : l.count;
  ranked.sort((a, b) {
    final c = v(b).compareTo(v(a));
    return c != 0 ? c : a.label.compareTo(b.label);
  });
  return (ranked: ranked, residual: residual);
}

/// Строки статусов в порядке работы ([workflow]); незнакомые статусы — в
/// конце, по убыванию числа.
List<ReportLine> orderByWorkflow(
  List<ReportLine> lines,
  List<String> workflow,
) {
  int rank(ReportLine l) {
    final i = workflow.indexOf(l.key);
    return i < 0 ? workflow.length : i;
  }

  return List<ReportLine>.of(lines)..sort((a, b) {
    final c = rank(a).compareTo(rank(b));
    return c != 0 ? c : b.count.compareTo(a.count);
  });
}

/// Порядок статусов приёма по ходу работы.
const List<String> kVisitReportWorkflow = <String>[
  kVisitAwaitingPayment,
  kVisitPaid,
  kVisitDone,
  kVisitCancelled,
  kVisitNoShow,
];

/// Порядок статусов назначения по ходу работы.
const List<String> kOrderReportWorkflow = <String>[
  kOrderOrdered,
  kOrderPaid,
  kOrderInProgress,
  kOrderResulted,
  kOrderCancelled,
];

/// Цвет и значок статуса приёма. Это состояния — цвета состояний, и всегда
/// со значком и словом.
(Color, IconData) visitReportStatusStyle(String status) => switch (status) {
  kVisitAwaitingPayment => (ChartHex.warn, Icons.hourglass_bottom),
  kVisitPaid => (ChartHex.accrued, Icons.payments_outlined),
  kVisitDone => (ChartHex.good, Icons.check_circle_outline),
  kVisitNoShow => (ChartHex.bad, Icons.person_off_outlined),
  _ => (ChartHex.other, Icons.block),
};

/// Цвет и значок статуса назначения.
(Color, IconData) orderReportStatusStyle(String status) => switch (status) {
  kOrderOrdered => (ChartHex.warn, Icons.assignment_outlined),
  kOrderPaid => (ChartHex.accrued, Icons.payments_outlined),
  kOrderInProgress => (const Color(0xFF2C9CC0), Icons.science_outlined),
  kOrderResulted => (ChartHex.good, Icons.task_alt),
  _ => (ChartHex.other, Icons.block),
};

/// Плитка-показатель отчёта: подпись, значение, пояснение. Значение — уже
/// словами («не посчитано», «продаж нет»), когда числа нет.
class _InfoTile extends StatelessWidget {
  const _InfoTile({
    required this.label,
    required this.value,
    required this.known,
    this.sub,
  });

  final String label;
  final String value;
  final bool known;
  final String? sub;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
      decoration: p.cardDecoration(radius: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ChartText.body(12, color: p.sub, weight: FontWeight.w600),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: known
                  ? ChartText.number(19, color: p.ink)
                  : ChartText.body(15, color: p.muted, weight: FontWeight.w700),
            ),
          ),
          if (sub != null)
            Text(
              sub!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ChartText.body(11.5, color: p.sub),
            ),
        ],
      ),
    );
  }
}

/// Охват нормами: какая часть выручки вообще вошла в маржу. Закрашено —
/// выручка услуг с нормами; штриховка — без норм: «не посчитано», а не
/// «маржа ноль».
class CoverageMeter extends StatelessWidget {
  const CoverageMeter({
    super.key,
    required this.covered,
    required this.uncovered,
  });

  final num covered;
  final num uncovered;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final total = covered + uncovered;
    final frac = total <= 0 ? 1.0 : (covered / total).clamp(0.0, 1.0);
    return Semantics(
      container: true,
      label:
          'Охват нормами: ${chartPercent(frac * 100)} выручки; без норм — '
          '${_som(uncovered)}, не посчитано',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: 'Охват нормами: ',
                    style: ChartText.body(12.5, color: p.sub),
                  ),
                  TextSpan(
                    text: '${chartPercent(frac * 100)} выручки',
                    style: ChartText.body(
                      12.5,
                      color: p.ink,
                      weight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 12,
              child: CustomPaint(
                painter: _CoveragePainter(frac: frac.toDouble(), palette: p),
              ),
            ),
            const SizedBox(height: 6),
            ChartLegend(
              compact: true,
              items: <ChartLegendItem>[
                ChartLegendItem(
                  'с нормами ${_som(covered)}',
                  p.income,
                  kind: uncovered > 0
                      ? ChartLegendKind.swatch
                      : ChartLegendKind.line,
                ),
                if (uncovered > 0)
                  ChartLegendItem(
                    'без норм — не посчитано: '
                    '${_som(uncovered)}',
                    p.unknownStripe,
                    kind: ChartLegendKind.unknown,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CoveragePainter extends CustomPainter {
  _CoveragePainter({required this.frac, required this.palette});

  final double frac;
  final ChartPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    final w = size.width * frac;
    if (w > 0) {
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(0, 0, w, size.height),
          topLeft: const Radius.circular(4),
          bottomLeft: const Radius.circular(4),
          topRight: Radius.circular(frac >= 1 ? 4 : 0),
          bottomRight: Radius.circular(frac >= 1 ? 4 : 0),
        ),
        Paint()..color = p.income,
      );
    }
    if (frac < 1) {
      final left = w + (w > 0 ? 2 : 0);
      paintHatch(
        canvas,
        RRect.fromRectAndCorners(
          Rect.fromLTWH(left, 0, size.width - left, size.height),
          topRight: const Radius.circular(4),
          bottomRight: const Radius.circular(4),
          topLeft: Radius.circular(w > 0 ? 0 : 4),
          bottomLeft: Radius.circular(w > 0 ? 0 : 4),
        ),
        background: p.unknownBg,
        stripe: p.unknownStripe,
        stripeWidth: 1.5,
        border: p.unknownStripe,
      );
    }
  }

  @override
  bool shouldRepaint(_CoveragePainter old) =>
      old.frac != frac || old.palette != palette;
}

/// Маржа по услугам — расходящимися полосами от общего нуля: прибыльные
/// вправо, убыточные влево (со значком и словом «убыток»), по убыванию.
/// Маржа не посчитана — штриховка «—», а не нулевая полоса; неполная
/// себестоимость — пометкой в строке: иначе заниженная себестоимость
/// выглядела бы высокой маржой.
class MarginBars extends StatelessWidget {
  const MarginBars({super.key, required this.margins});

  final List<ServiceMargin> margins;

  /// Порядок: по убыванию маржи, не посчитанные — в конце.
  static List<ServiceMargin> ordered(List<ServiceMargin> margins) =>
      List<ServiceMargin>.of(margins)..sort((a, b) {
        final x = a.margin, y = b.margin;
        if (x == null && y == null) {
          return a.serviceName.compareTo(b.serviceName);
        }
        if (x == null) return 1;
        if (y == null) return -1;
        return y.compareTo(x);
      });

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final rows = ordered(margins);
    num lo = 0, hi = 0;
    for (final m in rows) {
      final v = m.margin;
      if (v == null) continue;
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    if (hi - lo <= 0) hi = lo + 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final m in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (m.isLoss) ...[
                      const Icon(
                        Icons.trending_down,
                        size: 16,
                        color: ChartHex.bad,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        '${m.serviceName}  ×${m.count}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ChartText.body(
                          13.5,
                          color: p.ink,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (!m.cost.complete)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Text(
                          'с/с неполная',
                          style: ChartText.body(
                            11.5,
                            color: p.sub,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    Text(
                      m.margin == null
                          ? '—'
                          : '${m.isLoss ? 'убыток ' : ''}'
                                '${chartMoney(m.margin!, signed: true)}'
                                '${m.marginPercent == null ? '' : ' · ${m.marginPercent!.toStringAsFixed(0)} %'}',
                      style: ChartText.number(
                        13.5,
                        color: m.margin == null ? p.muted : p.ink,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                SizedBox(
                  height: 10,
                  child: CustomPaint(
                    painter: _MarginPainter(
                      value: m.margin,
                      lo: lo,
                      hi: hi,
                      palette: p,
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

class _MarginPainter extends CustomPainter {
  _MarginPainter({
    required this.value,
    required this.lo,
    required this.hi,
    required this.palette,
  });

  final num? value;
  final num lo;
  final num hi;
  final ChartPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    double x(num v) => size.width * (v - lo) / (hi - lo);
    final zero = x(0);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(4)),
      Paint()..color = p.track,
    );
    final v = value;
    if (v == null) {
      paintHatch(
        canvas,
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            zero,
            0,
            math.max(2.0, math.min(28.0, size.width - zero)),
            size.height,
          ),
          const Radius.circular(3),
        ),
        background: p.unknownBg,
        stripe: p.unknownStripe,
        stripeWidth: 1.5,
        border: p.unknownStripe,
      );
    } else if (v != 0) {
      final end = x(v);
      final a = math.min(zero, end), b = math.max(zero, end);
      final rect = Rect.fromLTRB(a, 0, math.max(b, a + 2), size.height);
      canvas.drawRRect(
        v > 0
            ? RRect.fromRectAndCorners(
                rect,
                topRight: const Radius.circular(4),
                bottomRight: const Radius.circular(4),
              )
            : RRect.fromRectAndCorners(
                rect,
                topLeft: const Radius.circular(4),
                bottomLeft: const Radius.circular(4),
              ),
        Paint()..color = v > 0 ? p.income : ChartHex.bad,
      );
    }
    if (lo < 0) {
      canvas.drawLine(
        Offset(zero, -2),
        Offset(zero, size.height + 2),
        Paint()
          ..color = p.zero
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(_MarginPainter old) =>
      old.value != value ||
      old.lo != lo ||
      old.hi != hi ||
      old.palette != palette;
}
