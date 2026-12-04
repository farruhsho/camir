/// «Выручка по направлениям» на дашборде: сколько за день (или за неделю
/// дашборда) принесли «Фиброскан», «Приём», «Анализы»…
///
/// ЗАЧЕМ. Владелец просил видеть это сразу на главном экране и выгружать в
/// Excel («фиброскан 1 200, приём 3 000 и т. д.»). Разрез уже есть —
/// «Доходы → По направлениям» в «Финансах»; здесь НЕТ своей группировки:
/// строки строит тот же отчёт ([kReportIncome] с разрезом
/// [kIncomeViewDirection]) над тем же расчётом [FinanceLedger], что у
/// плиток дашборда. Вторая группировка разошлась бы с отчётом при первом же
/// частичном возврате или снимке направления в приёме — как уже расходилась
/// своя формула денег дашборда с кассой (см. dashboard_money.dart).
///
/// Итог разреза — «Начислено» (строки чеков и счетов), а главная цифра
/// дашборда — «Поступило» (все платежи, включая оплату долгов). Это разные
/// величины, и карточка обязана объяснить разницу словами
/// ([DashboardDirections.reconciliation]), а не показать два несходящихся
/// числа рядом. Проверяет test/dashboard_directions_test.dart.
library;

import '../../../core/utils/period_presets.dart' show periodLabel;
import '../../finance/domain/finance_ledger.dart';
import '../../finance/reports/report_context.dart';
import '../../finance/reports/report_definitions.dart'
    show buildReport, kReportIncome;
import '../../finance/reports/report_engine.dart';
import '../../finance/reports/report_export.dart';
import '../../finance/reports/report_income_direction.dart';
import '../../payments/domain/payment.dart' show sameMoney;
import 'dashboard_money.dart';

/// Период карточки: дашборд загружает неделю ([dashboardWindow]), поэтому
/// «7 дней» не стоит ни одного нового чтения.
enum DashboardDirPeriod { today, week }

const Map<DashboardDirPeriod, String> kDashboardDirPeriodLabels =
    <DashboardDirPeriod, String>{
      DashboardDirPeriod.today: 'Сегодня',
      DashboardDirPeriod.week: '$kDashboardWindowDays дней',
    };

/// Заголовок карточки и выгрузки.
const String kDashboardDirTitle = 'Выручка по направлениям';

/// Цифра дашборда, с которой сверяется итог карточки: «Поступило сегодня»
/// (главная цифра) или «Поступления за 7 дней» (сумма столбцов графика).
String dashboardRevenueLabel(DashboardDirPeriod p) => switch (p) {
  DashboardDirPeriod.today => 'Поступило сегодня',
  DashboardDirPeriod.week => 'Поступило за $kDashboardWindowDays дней',
};

/// Разрез «По направлениям» за период карточки.
class DashboardDirections {
  DashboardDirections._({
    required this.period,
    required this.ctx,
    required this.data,
    required this.table,
    required this.unavailable,
  });

  final DashboardDirPeriod period;

  /// Контекст отчёта — тот же, из которого строится «Доходы».
  final ReportContext ctx;
  final ReportData data;

  /// Строки в порядке отчёта: направления по убыванию, затем «Без
  /// направления», «Своя услуга», «Услуга не найдена», «Не разложено»,
  /// «Возвраты без разбивки».
  final ReportTable table;

  /// Почему разбивки нет (прайс скрыт правами, не загрузился, грузится) —
  /// словами; `null` — разбивка есть.
  final String? unavailable;

  FinanceLedger get ledger => ctx.ledger;

  /// Даты периода: «04.12.2026» или «28.11.2026 – 04.12.2026».
  String get periodText => ctx.periodLabel;

  List<ReportRow> get rows => table.rows.toList();

  /// Итог «Начислено» по направлениям; `null` — не посчитан (это НЕ ноль).
  num? get accrued => table.totals['accrued'];

  /// Итог по части данных — «не менее».
  bool get accruedPartial => table.totals.isPartial('accrued');
  num? get refunds => table.totals['refunds'];
  bool get refundsPartial => table.totals.isPartial('refunds');

  /// Начислено за вычетом возвратов; `null` и при неполных данных (см.
  /// «Доходы»: разность по части операций не ограничена).
  num? get net =>
      (accrued == null || refunds == null || accruedPartial || refundsPartial)
      ? null
      : accrued! - refunds!;

  /// Не загрузились платежи, счета или возвраты — пустая таблица при этом
  /// не «начислений не было».
  bool get hasFailed => data.failedSections.isNotEmpty;

  /// Прочитано не всё — пустая таблица значит «среди прочитанных нет».
  bool get hasPartial =>
      ledger.isPartial(LedgerMetric.accrued) ||
      ledger.isPartial(LedgerMetric.refunds);

  /// Что сказать вместо строк: `null` — строки есть.
  ///
  /// «Нет» говорится только тогда, когда прочитано всё; иначе — что именно
  /// не прочитано. Иначе директор видел бы «сегодня пусто» по платежам,
  /// которые просто не загрузились.
  String? get emptyText {
    if (unavailable != null) return unavailable;
    if (!table.isEmpty) return null;
    if (hasFailed) {
      return 'Не загрузилось: ${data.failedSections.join(', ')} — разбивки '
          'нет. Это НЕ ноль: нажмите «Обновить».';
    }
    final when = period == DashboardDirPeriod.today
        ? 'Сегодня'
        : 'За $kDashboardWindowDays дней';
    if (hasPartial) {
      return '$when среди прочитанных платежей и счетов начислений нет — '
          'но прочитаны не все.';
    }
    return '$when начислений и возвратов нет.';
  }

  /// Сверка итога с цифрой дашборда [dashboardRevenueLabel] словами.
  ///
  /// «Поступило» = начислено прямыми продажами + оплата долгов;
  /// «Начислено» = прямые продажи + счета в долг. Отсюда
  /// поступило = начислено − счета в долг + оплата долгов: счёт начислен,
  /// но денег ещё нет, а оплата долга — деньги без начисления (его начислил
  /// счёт раньше) и к строкам прайса не привязана. [som] — формат суммы.
  String reconciliation(String Function(num v) som) {
    final label = dashboardRevenueLabel(period);
    final t = ledger.totals;
    final a = t.accrued;
    final r = t.receivedTotal;
    final inv = t.accruedInvoices;
    final debt = t.debtCollected;
    if (a == null || r == null || inv == null || debt == null) {
      return 'Сверить с «$label» нельзя: платежи или счета не загрузились.';
    }
    final partial =
        ledger.isPartial(LedgerMetric.accrued) ||
        ledger.isPartial(LedgerMetric.received);
    final tail = partial ? ' (по прочитанным данным — прочитаны не все)' : '';
    if (sameMoney(a, r)) {
      return 'Итог по направлениям равен «$label» — ${som(r)}$tail.';
    }
    final parts = <String>[
      '«$label» ${som(r)} = итог по направлениям ${som(a)}',
      if (!sameMoney(inv, 0))
        ' − счета в долг ${som(inv)} (начислены, денег ещё нет)',
      if (!sameMoney(debt, 0))
        ' + оплата прежних долгов ${som(debt)} (к направлениям не '
            'относится: оплата долга не привязана к строкам прайса)',
    ];
    // По устройству расчёта остатка не бывает; если он всё же есть, это
    // сказано, а не спрятано в «примерно сходится».
    final rest = r - (a - inv + debt);
    final unexplained = sameMoney(rest, 0)
        ? ''
        : '. Разница ${som(rest.abs())} этим не объясняется — сверьте в '
              '«Доходах»';
    return '${parts.join()}$unexplained$tail.';
  }

  /// Шапка выгрузки: период, отбор, неполнота и пояснения — с файлом
  /// уходит всё, что делает цифру на экране честной.
  ReportExportMeta exportMeta({
    required DateTime generatedAt,
    required String generatedBy,
    required String Function(num v) som,
  }) => ReportExportMeta(
    title: kDashboardDirTitle,
    clinic: ctx.clinicLabel,
    period: periodText,
    generatedAt: generatedAt,
    generatedBy: generatedBy,
    filters: <(String, String)>[
      ('Источник', 'Дашборд'),
      ('Период', kDashboardDirPeriodLabels[period]!),
      ('Разрез', 'По направлениям (как «Доходы → По направлениям»)'),
    ],
    warnings: <String>{...data.warnings, ...ctx.loadNotes}.toList(),
    notes: <String>[reconciliation(som), ...data.notes],
    summary: <ReportFigure>[
      ReportFigure(
        dashboardRevenueLabel(period),
        ledger.totals.receivedTotal,
        partial: ledger.isPartial(LedgerMetric.received),
      ),
    ],
  );

  /// Книга Excel: те же строки, что на карточке (направление, количество,
  /// начислено, доля, возвраты, за вычетом возвратов), лист «Параметры».
  List<int> workbook({
    required DateTime generatedAt,
    required String generatedBy,
    required String Function(num v) som,
  }) => encodeReportWorkbook(
    table,
    exportMeta(generatedAt: generatedAt, generatedBy: generatedBy, som: som),
  );

  /// Имя файла без расширения: «Выручка_по_направлениям_2026-12-04» или
  /// «…_2026-11-28_2026-12-04».
  String get fileName {
    final r = ledger.range;
    return r.fromIso == r.toIso
        ? 'Выручка_по_направлениям_${r.fromIso}'
        : 'Выручка_по_направлениям_${r.fromIso}_${r.toIso}';
  }
}

/// Строит разрез за период [period] из денег дашборда [money] и источников
/// направлений [sources] (прайс и справочник; `null` — не загружали).
///
/// Ни одного чтения: расчёт — уже загруженный [DashboardMoney] (дневной или
/// недельный [FinanceLedger]), прайс — из [sources].
DashboardDirections dashboardDirectionsOf(
  DashboardMoney money,
  DirectionSources? sources, {
  DashboardDirPeriod period = DashboardDirPeriod.today,
  String clinicLabel = '',
}) {
  final ledger = period == DashboardDirPeriod.today ? money.today : money.week;
  final input = ledger.input;
  final names = input.clinicNames.values.where((n) => n.trim().isNotEmpty);
  final ctx = ReportContext(
    ledger: ledger,
    input: input,
    periodLabel: periodLabel(ledger.range, bare: true),
    today: input.today ?? DateTime.now(),
    clinicLabel: clinicLabel.isNotEmpty
        ? clinicLabel
        : (names.isEmpty ? '' : names.first),
    loadNotes: money.notes,
    directions: sources,
  );
  final data = buildReport(kReportIncome, ctx, const <String, String?>{
    'view': kIncomeViewDirection,
  });
  return DashboardDirections._(
    period: period,
    ctx: ctx,
    data: data,
    // Порядок строк — отчёта (по убыванию, остатки ниже): своя сортировка
    // карточки разошлась бы с «Доходами».
    table: buildReportTable(data, const ReportViewState()),
    unavailable: directionsUnavailableReason(sources),
  );
}
