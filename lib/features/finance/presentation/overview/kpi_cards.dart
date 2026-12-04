import 'package:flutter/material.dart';

import '../../../../core/charts/charts.dart';
import '../../../../core/utils/date_range.dart';
import '../../../../core/utils/formatters.dart';
import '../../../payments/domain/payment.dart' show sameMoney;
import '../../domain/finance_ledger.dart';
import '../../domain/ledger_operation.dart';
import '../finance_states.dart';
import '../operations_sheet.dart';
import 'overview_data.dart';

/// Карточки показателей PLAN.md §3 с дельтой к прошлому периоду.
///
/// Каждая карточка — одно число из `FinanceLedger.totals` (своих формул здесь
/// нет), определение по нажатию на «i», дельта со смысловым цветом и
/// расшифровка по нажатию на саму карточку.

/// Что значит рост показателя.
enum KpiTrend {
  /// Рост — хорошо (поступления, результат).
  up,

  /// Рост — плохо (расходы, возвраты, долги).
  down,

  /// Рост ни хорош, ни плох (остаток наличных).
  neutral,
}

/// Тон дельты.
enum KpiTone { good, bad, flat }

/// Тон изменения [absolute] для показателя с трендом [trend]. Нулевое
/// изменение и нейтральные показатели — без оценки.
KpiTone kpiTone(KpiTrend trend, num absolute) {
  if (sameMoney(absolute, 0) || trend == KpiTrend.neutral) return KpiTone.flat;
  final up = absolute > 0;
  return (up == (trend == KpiTrend.up)) ? KpiTone.good : KpiTone.bad;
}

/// Описание карточки.
class KpiSpec {
  const KpiSpec(
    this.metric, {
    required this.trend,
    required this.definition,
    this.money = true,
  });

  final LedgerMetric metric;
  final KpiTrend trend;
  final bool money;

  /// Определение показателя — чтобы не путали выручку, результат, остаток и
  /// дебиторку: это четыре разных числа, и решения по ним разные.
  final String definition;

  String get label => kLedgerMetricLabels[metric]!;

  /// Деньги показателя — целым сомом, а не до тыйына.
  ///
  /// Средний чек — частное: 1 065 800 ÷ 368 печаталось «2 896,196 сом», а
  /// изменение — «+73,843 сом» (плитка «Обзора» и таблица «Этот период vs
  /// прошлый»). Среднее точнее сома не читают; само значение расчёта не
  /// округляется.
  bool get wholeMoney => metric == LedgerMetric.averageCheck;
}

/// Карточки «Обзора» в порядке показа.
const List<KpiSpec> kOverviewKpis = <KpiSpec>[
  KpiSpec(
    LedgerMetric.accrued,
    trend: KpiTrend.up,
    definition:
        'Стоимость оказанных за период услуг: прямые продажи (после скидок) '
        'и счета, выставленные в долг. Это не деньги в кассе: долг ещё не '
        'оплачен.',
  ),
  KpiSpec(
    LedgerMetric.received,
    trend: KpiTrend.up,
    definition:
        'Все деньги, принятые за период по дню платежа, — включая оплату '
        'старых долгов. Возвраты не вычтены.',
  ),
  KpiSpec(
    LedgerMetric.refunds,
    trend: KpiTrend.down,
    definition:
        'Деньги, возвращённые пациентам, — по дню возврата, а не по дню '
        'платежа.',
  ),
  KpiSpec(
    LedgerMetric.netReceipts,
    trend: KpiTrend.up,
    definition: 'Поступило минус возвраты.',
  ),
  KpiSpec(
    LedgerMetric.expenses,
    trend: KpiTrend.down,
    definition:
        'Расходы кассы за период по статьям. Погашенные (сторно) не входят.',
  ),
  KpiSpec(
    LedgerMetric.result,
    trend: KpiTrend.up,
    definition:
        'Чистые поступления минус расходы — кассовый результат периода. Это '
        'не остаток в кассе и не прибыль по бухгалтерскому учёту.',
  ),
  KpiSpec(
    LedgerMetric.receivables,
    trend: KpiTrend.down,
    definition:
        'Сколько должны пациенты на дату: остатки по открытым счетам и '
        'приёмы «ждёт оплаты». Это не выручка — денег ещё нет; оплата долга '
        'попадёт в «Поступило» в день оплаты.',
  ),
  KpiSpec(
    LedgerMetric.cashOnHand,
    trend: KpiTrend.neutral,
    definition:
        'Сколько наличных должно быть в ящике открытой смены кассы сейчас: '
        'остаток на начало + приход наличными − возвраты наличными − расходы '
        'наличными − изъятия ± внесения и корректировки. Когда смена закрыта — '
        'сумма, которую пересчитали при её закрытии (это пересчёт, а не '
        'расчёт). Безналичный остаток (карта, перевод) система не ведёт.',
  ),
  KpiSpec(
    LedgerMetric.averageCheck,
    trend: KpiTrend.up,
    definition:
        'Сумма прямых продаж, делённая на их число. Оплата старых долгов в '
        'средний чек не входит.',
  ),
  KpiSpec(
    LedgerMetric.patients,
    trend: KpiTrend.up,
    money: false,
    definition:
        'Уникальные пациенты в платежах и приёмах периода. Чеки без карты '
        'пациента сюда не входят: кто это, неизвестно.',
  ),
  KpiSpec(
    LedgerMetric.paidServices,
    trend: KpiTrend.up,
    money: false,
    definition:
        'Услуг в оплаченных чеках периода (количество). Полностью '
        'возвращённые чеки не считаются.',
  ),
  KpiSpec(
    LedgerMetric.unpaidServices,
    trend: KpiTrend.down,
    money: false,
    definition:
        'Услуги, за которые ещё не заплатили: строки открытых счетов и '
        'приёмы «ждёт оплаты» на дату.',
  ),
];

/// Сумма, при неполных данных которой можно сказать «не меньше»: суммы и
/// счётчики. Средний чек и разности по неполным данным сдвигаются в любую
/// сторону.
const Set<LedgerMetric> kMonotonicMetrics = <LedgerMetric>{
  LedgerMetric.accrued,
  LedgerMetric.received,
  LedgerMetric.refunds,
  LedgerMetric.expenses,
  LedgerMetric.receivables,
  LedgerMetric.patients,
  LedgerMetric.paidServices,
  LedgerMetric.unpaidServices,
};

/// Значение показателя для экрана.
String kpiValueText(KpiSpec s, num? v) {
  if (v == null) return '—';
  return s.money ? financeMoney(v, whole: s.wholeMoney) : formatInt(v.round());
}

/// Дельта словами: «+1 200 сом (+12,5%) к прошлому», «без изменений»,
/// «было 0». [versus] — к чему сравнение: «к прошлому» или, если период ещё
/// идёт, «к тем же дням прошлого месяца» (D-4: сравниваются одинаковые
/// отрезки, и подпись обязана это сказать).
String kpiDeltaText(KpiSpec s, LedgerDelta d, {String versus = 'к прошлому'}) {
  final a = d.absolute;
  if (a == null) return 'нет данных для сравнения';
  if (sameMoney(a, 0)) return 'без изменений $versus';
  final abs = kpiSignedText(s, a);
  final pct = d.percent;
  if (pct == null) return '$abs $versus (было 0)';
  return '$abs (${pct >= 0 ? '+' : '−'}${percentText(pct)}%) $versus';
}

/// Изменение со знаком: «+1 200 сом», «−3».
String kpiSignedText(KpiSpec s, num v) =>
    s.money ? financeMoneySigned(v, whole: s.wholeMoney) : _signedInt(v);

String _signedInt(num v) {
  final n = v.round();
  if (n > 0) return '+${formatInt(n)}';
  if (n < 0) return '−${formatInt(-n)}';
  return '0';
}

/// Дата, на которую считается задолженность: конец периода, но не позже
/// сегодняшнего дня (дальше — будущее, и снимок «на сейчас»).
String receivablesAsOf(DateRange range, DateTime today) {
  final r = range.normalized();
  final t = DateTime(today.year, today.month, today.day);
  return DateRange.dmy(r.to.isAfter(t) ? t : r.to);
}

/// Сетка из [units] равных долей: элемент занимает свою долю (главная
/// цифра — две). Не помещается в ряд — переносится. Плитки ряда — одной
/// высоты: дельты и спарклайны стоят на одной линии.
///
/// [stretchLast] — неполный последний ряд растягивается на всю ширину:
/// одинокая плитка «Финансовый результат» рядом с пустым местом читалась
/// как недогруженный экран.
class KpiSpanGrid extends StatelessWidget {
  const KpiSpanGrid({
    super.key,
    required this.units,
    required this.items,
    this.stretchLast = false,
  });

  final int units;
  final List<(Widget, int)> items;
  final bool stretchLast;

  static const double gap = 12;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final unitW = (c.maxWidth - gap * (units - 1)) / units;
      double width(int span) => unitW * span + gap * (span - 1);
      final rows = <List<(Widget, int)>>[];
      var row = <(Widget, int)>[];
      var used = 0;
      for (final (w, span0) in items) {
        final span = span0.clamp(1, units);
        if (used + span > units) {
          rows.add(row);
          row = <(Widget, int)>[];
          used = 0;
        }
        row.add((w, span));
        used += span;
      }
      if (row.isNotEmpty) rows.add(row);
      final out = <Widget>[];
      for (var k = 0; k < rows.length; k++) {
        final r = rows[k];
        final taken = r.fold<int>(0, (s, e) => s + e.$2);
        final stretch = stretchLast && k == rows.length - 1 && taken < units;
        if (out.isNotEmpty) out.add(const SizedBox(height: gap));
        out.add(
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var j = 0; j < r.length; j++) ...[
                  if (j > 0) const SizedBox(width: gap),
                  if (stretch)
                    Expanded(flex: r[j].$2, child: r[j].$1)
                  else
                    SizedBox(width: width(r[j].$2), child: r[j].$1),
                ],
              ],
            ),
          ),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: out,
      );
    },
  );
}

/// Пометка под значением и её серьёзность.
class KpiNote {
  const KpiNote(this.text, {this.severity = 0});

  final String text;

  /// 0 — пояснение, 1 — неполнота, 2 — не посчитано.
  final int severity;
}

/// Сумма с единицей — «1 073 500» и «сом» разным кеглем, но ОДНИМ текстом:
/// поиск и чтение с экрана видят «1 073 500 сом», как и раньше.
(String, String) _splitUnit(String text) {
  const unit = ' сом';
  if (text.endsWith(unit)) {
    return (text.substring(0, text.length - unit.length), unit);
  }
  return (text, '');
}

/// Спарклайн показателя по шагам разреза по времени того же расчёта
/// (шаг — как у графиков: по дням до месяца, по неделям до квартала…).
///
/// Своих сумм здесь нет: точка — значение строки `LedgerBucket`. Строка
/// без значения (раздел не загрузился) — `null`, и линия рвётся, а не падает
/// в ноль. Показатели «на сейчас» (остаток, задолженность) и производные
/// (средний чек, услуги) спарклайна не имеют: у них нет ряда по времени.
List<num?>? kpiSparkline(LedgerMetric m, FinanceLedger l) {
  num? Function(LedgerBucket b)? of = switch (m) {
    LedgerMetric.received => (b) => b.received,
    LedgerMetric.accrued => (b) => b.accrued,
    LedgerMetric.refunds => (b) => b.refunds,
    LedgerMetric.netReceipts => (b) => b.net,
    LedgerMetric.expenses => (b) => b.expenses,
    LedgerMetric.result => (b) => b.result,
    LedgerMetric.patients => (b) => b.patients,
    _ => null,
  };
  if (of == null) return null;
  final buckets = l.buckets(defaultTimeGroup(l.range));
  if (buckets.length < 2) return null;
  return <num?>[for (final b in buckets) of(b)];
}

/// Цвет спарклайна — цвет сущности, как на графиках.
Color _sparkColor(LedgerMetric m, ChartPalette p) => switch (m) {
  LedgerMetric.accrued => p.accrued,
  LedgerMetric.refunds => p.refunds,
  LedgerMetric.expenses => p.expense,
  LedgerMetric.result => p.result,
  LedgerMetric.patients => p.accrued,
  _ => p.income,
};

/// Строка дельты: стрелка и слова; цвет — смысловой (рост расходов —
/// плохо), но только вместе со стрелкой и текстом.
Widget? _deltaLine(
  KpiSpec spec,
  LedgerDelta? d,
  String? deltaState,
  String versus,
  ChartPalette p, {
  bool onDark = false,
}) {
  if (d != null) {
    final a = d.absolute;
    final tone = a == null ? KpiTone.flat : kpiTone(spec.trend, a);
    final color = switch (tone) {
      KpiTone.good => onDark ? ChartHex.heroAccent : p.goodText,
      KpiTone.bad => onDark ? const Color(0xFFF59E96) : p.badText,
      KpiTone.flat => onDark ? ChartHex.heroLabel : p.sub,
    };
    final icon = a == null || sameMoney(a, 0)
        ? Icons.remove
        : (a > 0 ? Icons.arrow_upward : Icons.arrow_downward);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 13, color: color),
        ),
        const SizedBox(width: 3),
        Flexible(
          child: Text(
            kpiDeltaText(spec, d, versus: versus),
            style: ChartText.body(
              12,
              color: color,
              weight: tone == KpiTone.flat ? FontWeight.w500 : FontWeight.w700,
              tabular: true,
            ),
          ),
        ),
      ],
    );
  }
  if (deltaState != null) {
    return Text(
      deltaState,
      style: ChartText.body(12, color: onDark ? ChartHex.heroLabel : p.sub),
    );
  }
  return null;
}

/// Пометка под числом: значок по серьёзности и слова. Текст — чернилами, а
/// не янтарём: янтарь на белом не читается, цвет несёт значок.
Widget _noteLine(KpiNote n, ChartPalette p, {bool onDark = false}) {
  final textColor = onDark
      ? ChartHex.heroLabel
      : (n.severity > 0 ? p.ink : p.sub);
  final text = Text(
    n.text,
    style: ChartText.body(
      12,
      height: 1.3,
      color: textColor,
      weight: n.severity > 0 ? FontWeight.w600 : FontWeight.w400,
    ),
  );
  if (n.severity == 0) return text;
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 1, right: 4),
        child: Icon(
          n.severity >= 2 ? Icons.report_outlined : Icons.error_outline,
          size: 14,
          color: n.severity >= 2 ? ChartHex.bad : p.warn,
        ),
      ),
      Expanded(child: text),
    ],
  );
}

/// Карточка показателя.
///
/// [note] — что сказать под числом (неполнота словами, дата задолженности);
/// [delta] — `null`, если сравнение выключено; [deltaState] — текст вместо
/// дельты, когда сравнить нельзя («загружается», «не загрузился»);
/// [onTap] — расшифровка; `null` — расшифровывать нечего (не посчитано);
/// [sparkline] — ряд по времени того же показателя (`null` — нет ряда).
class KpiCard extends StatelessWidget {
  const KpiCard({
    super.key,
    required this.spec,
    required this.value,
    this.note,
    this.delta,
    this.deltaState,
    this.onTap,
    this.deltaVersus = 'к прошлому',
    this.sparkline,
    this.compact = false,
  });

  final KpiSpec spec;
  final num? value;
  final KpiNote? note;
  final LedgerDelta? delta;
  final String? deltaState;
  final VoidCallback? onTap;

  /// К чему дельта: «к прошлому» или «к тем же дням прошлого месяца».
  final String deltaVersus;
  final List<num?>? sparkline;

  /// Плитка «на сейчас» второй группы — число чуть меньше.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final text = kpiValueText(spec, value);
    final (number, unit) = _splitUnit(text);
    final n = note;
    final deltaLine = _deltaLine(spec, delta, deltaState, deltaVersus, p);
    final spark = sparkline;
    final body = Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 12),
      decoration: p.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  spec.label,
                  style: ChartText.body(
                    12.5,
                    color: p.sub,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Tooltip(
                message: spec.definition,
                triggerMode: TooltipTriggerMode.tap,
                showDuration: const Duration(seconds: 8),
                preferBelow: true,
                child: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Icon(Icons.info_outline, size: 15, color: p.muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: number,
                    style: ChartText.number(
                      compact ? 21 : 23,
                      color: value == null ? p.muted : p.ink,
                    ),
                  ),
                  if (unit.isNotEmpty)
                    TextSpan(
                      text: unit,
                      style: ChartText.number(
                        13,
                        color: p.sub,
                        weight: FontWeight.w700,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
            ),
          ),
          if (n != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: _noteLine(n, p),
            ),
          const Spacer(),
          if (spark != null && spark.whereType<num>().length >= 2)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Sparkline(
                values: spark,
                color: _sparkColor(spec.metric, p),
                height: 26,
              ),
            ),
          if (deltaLine != null || onTap != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(child: deltaLine ?? const SizedBox()),
                  if (onTap != null)
                    Icon(Icons.chevron_right, size: 18, color: p.muted),
                ],
              ),
            ),
        ],
      ),
    );
    final semantics = Semantics(
      button: onTap != null,
      label: '${spec.label}: $text',
      child: body,
    );
    if (onTap == null) return semantics;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: semantics,
      ),
    );
  }
}

/// Главная цифра «Обзора» — одна на экран: тёмная плитка, крупное число
/// пропорциональными цифрами, изменение пилюлей, спарклайн.
///
/// ЗАЧЕМ. Двенадцать одинаковых плиток не говорили, на что смотреть первым:
/// «Чистые поступления» терялись между «Возвратами» и «Расходами». Теперь
/// она — первая и крупная; остальные плитки — вторым планом. Число то же
/// (`FinanceLedger.totals`), нажатие — та же расшифровка, пометки неполноты
/// — словами под числом.
class KpiHeroCard extends StatelessWidget {
  const KpiHeroCard({
    super.key,
    required this.spec,
    required this.value,
    this.note,
    this.delta,
    this.deltaState,
    this.onTap,
    this.deltaVersus = 'к прошлому',
    this.sparkline,
    this.caption,
  });

  final KpiSpec spec;
  final num? value;
  final KpiNote? note;
  final LedgerDelta? delta;
  final String? deltaState;
  final VoidCallback? onTap;
  final String deltaVersus;
  final List<num?>? sparkline;

  /// Пояснение под числом: «за 30 дней: 04.11.2026 – 03.12.2026».
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final text = kpiValueText(spec, value);
    final (number, unit) = _splitUnit(text);
    final narrow = MediaQuery.sizeOf(context).width < 760;
    final d = delta;
    Widget? pill;
    if (d != null) {
      final a = d.absolute;
      final tone = a == null ? KpiTone.flat : kpiTone(spec.trend, a);
      final (fg, bg) = switch (tone) {
        KpiTone.good => (ChartHex.heroAccent, const Color(0x2934D3BE)),
        KpiTone.bad => (const Color(0xFFF59E96), const Color(0x2EE0564F)),
        KpiTone.flat => (ChartHex.heroLabel, const Color(0x249FC4BC)),
      };
      final arrow = a == null || sameMoney(a, 0) ? '→' : (a > 0 ? '↑' : '↓');
      pill = Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          '$arrow ${kpiDeltaText(spec, d, versus: deltaVersus)}',
          style: ChartText.body(12.5, color: fg, weight: FontWeight.w700),
        ),
      );
    }
    final spark = sparkline;
    final body = Ink(
      padding: narrow
          ? const EdgeInsets.fromLTRB(18, 16, 14, 16)
          : const EdgeInsets.fromLTRB(22, 20, 16, 18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[ChartHex.heroTop, ChartHex.heroBottom],
        ),
        borderRadius: BorderRadius.circular(18),
        border: p.dark ? Border.all(color: p.border) : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  spec.label,
                  style: ChartText.body(
                    13,
                    color: ChartHex.heroLabel,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Tooltip(
                message: spec.definition,
                triggerMode: TooltipTriggerMode.tap,
                showDuration: const Duration(seconds: 8),
                child: const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: Icon(
                    Icons.info_outline,
                    size: 16,
                    color: ChartHex.heroLabel,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: number,
                    style: value == null
                        ? ChartText.body(
                            narrow ? 30 : 36,
                            color: ChartHex.heroLabel,
                            weight: FontWeight.w700,
                          )
                        : ChartText.number(
                            narrow ? 36 : 44,
                            color: Colors.white,
                            tabular: false,
                            height: 1.05,
                          ),
                  ),
                  if (unit.isNotEmpty)
                    TextSpan(
                      text: unit,
                      style: ChartText.number(
                        narrow ? 18 : 22,
                        color: ChartHex.heroLabel,
                        tabular: false,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
            ),
          ),
          if (pill != null || deltaState != null || caption != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ?pill,
                if (pill == null && deltaState != null)
                  Text(
                    deltaState!,
                    style: ChartText.body(12.5, color: ChartHex.heroLabel),
                  ),
                if (caption != null)
                  Text(
                    caption!,
                    style: ChartText.body(12.5, color: ChartHex.heroLabel),
                  ),
              ],
            ),
          ],
          if (note != null) ...[
            const SizedBox(height: 6),
            _noteLine(note!, p, onDark: true),
          ],
          const Spacer(),
          if (spark != null && spark.whereType<num>().length >= 2) ...[
            const SizedBox(height: 10),
            Sparkline(
              values: spark,
              color: ChartHex.heroAccent,
              height: narrow ? 30 : 40,
            ),
          ],
        ],
      ),
    );
    final semantics = Semantics(
      button: onTap != null,
      label: '${spec.label}: $text',
      child: body,
    );
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: semantics,
      ),
    );
  }
}

/// Главная цифра «Обзора».
const LedgerMetric kOverviewHero = LedgerMetric.netReceipts;

/// Плитки группы «Деньги» — рядом с главной цифрой.
const List<LedgerMetric> kOverviewMoneyTiles = <LedgerMetric>[
  LedgerMetric.received,
  LedgerMetric.accrued,
  LedgerMetric.refunds,
  LedgerMetric.expenses,
  LedgerMetric.result,
];

/// Плитки группы «Долги, касса и пациенты» — величины «на сейчас» и
/// счётчики: у них нет общей оси с деньгами периода.
const List<LedgerMetric> kOverviewOtherTiles = <LedgerMetric>[
  LedgerMetric.cashOnHand,
  LedgerMetric.receivables,
  LedgerMetric.unpaidServices,
  LedgerMetric.patients,
  LedgerMetric.averageCheck,
  LedgerMetric.paidServices,
];

KpiSpec _spec(LedgerMetric m) => kOverviewKpis.firstWhere((s) => s.metric == m);

/// Карточки показателей «Обзора» двумя группами: «Деньги» (главная цифра и
/// пять денежных плиток со спарклайнами) и «Долги, касса и пациенты».
///
/// Все двенадцать показателей на месте — с теми же ключами `kpi-<metric>`,
/// пометками, дельтами и расшифровками; поменялись только порядок и вес.
Widget buildKpiView(
  BuildContext context, {
  required FinanceLedger current,
  required KpiInputs inputs,
  required FinanceLedger? previous,
  required String? deltaState,
  required String periodLabel,
  String deltaVersus = 'к прошлому',
}) {
  Widget tile(LedgerMetric m, {bool hero = false, bool compact = false}) {
    final s = _spec(m);
    final key = ValueKey<String>('kpi-${m.name}');
    final value = kpiValue(s, current, inputs);
    final note = kpiNote(s, current, inputs);
    final delta = _deltaFor(s, current, previous);
    final state = _deltaStateFor(s, previous, deltaState);
    final tap = kpiTap(context, s, current, inputs, periodLabel);
    final spark = kpiSparkline(m, current);
    if (hero) {
      return KpiHeroCard(
        key: key,
        spec: s,
        value: value,
        note: note,
        delta: delta,
        deltaState: state,
        onTap: tap,
        deltaVersus: deltaVersus,
        sparkline: spark,
        caption: s.definition,
      );
    }
    return KpiCard(
      key: key,
      spec: s,
      value: value,
      note: note,
      delta: delta,
      deltaState: state,
      onTap: tap,
      deltaVersus: deltaVersus,
      sparkline: spark,
      compact: compact,
    );
  }

  final p = ChartPalette.of(context);
  Widget caption(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8, left: 2),
    child: Text(
      text,
      style: ChartText.body(12, color: p.sub, weight: FontWeight.w800),
    ),
  );

  return LayoutBuilder(
    builder: (context, c) {
      final w = c.maxWidth;
      // «Деньги»: главная цифра на две доли и две плитки в первом ряду, три
      // плитки — во втором. Семь долей в один ряд пробовали: плитки по
      // 190 px, и дельта «+110 200 сом (+11,3%) к прошлому» ломалась в три
      // строки.
      final moneyUnits = w >= 760 ? 4 : (w >= 330 ? 2 : 1);
      final otherUnits = w >= 1100 ? 6 : (w >= 760 ? 3 : (w >= 330 ? 2 : 1));
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          caption('Деньги'),
          KpiSpanGrid(
            units: moneyUnits,
            stretchLast: true,
            items: <(Widget, int)>[
              (tile(kOverviewHero, hero: true), 2),
              for (final m in kOverviewMoneyTiles) (tile(m), 1),
            ],
          ),
          const SizedBox(height: 18),
          caption('Долги, касса и пациенты'),
          KpiSpanGrid(
            units: otherUnits,
            stretchLast: true,
            items: <(Widget, int)>[
              for (final m in kOverviewOtherTiles) (tile(m, compact: true), 1),
            ],
          ),
        ],
      );
    },
  );
}

/// Число на карточке: показатель расчёта, а у «Остатка наличных» при
/// ИЗВЕСТНО закрытой кассе — пересчёт при закрытии последней смены (C7).
/// Раньше вечером и в выходной карточка показывала «—», хотя в ящике лежала
/// пересчитанная сумма. Это пересчёт, а не расчёт, — подпись под числом
/// ([kpiNote]) говорит это словами.
num? kpiValue(KpiSpec s, FinanceLedger l, KpiInputs inputs) {
  final v = l.totals.valueOf(s.metric);
  if (s.metric != LedgerMetric.cashOnHand || v != null) return v;
  if (!inputs.cashOnHandApplies || inputs.multiClinic) return null;
  if (inputs.state != CashState.closed) return null;
  return inputs.closedCash?.lastCounted;
}

LedgerDelta? _deltaFor(
  KpiSpec s,
  FinanceLedger current,
  FinanceLedger? previous,
) {
  // Остаток наличных — величина «на сейчас»: у прошлого периода её нет по
  // устройству, и «нет данных для сравнения» на ней было бы вечным шумом.
  if (previous == null || s.metric == LedgerMetric.cashOnHand) return null;
  return current.delta(s.metric, previous);
}

String? _deltaStateFor(KpiSpec s, FinanceLedger? previous, String? state) {
  if (s.metric == LedgerMetric.cashOnHand) {
    return state == null && previous == null ? null : 'величина «на сейчас»';
  }
  return previous == null ? state : null;
}

/// Всё, что нужно пометкам и расшифровкам кроме самого расчёта.
class KpiInputs {
  const KpiInputs({
    required this.range,
    required this.today,
    required this.cashOnHandApplies,
    required this.multiClinic,
    required this.hasOpenShift,
    required this.fullyRefundedPaymentIds,
    required this.openSheetCash,
    required this.openSheetReceivables,
    this.cashState,
    this.closedCash,
  });

  final DateRange range;
  final DateTime today;
  final bool cashOnHandApplies;
  final bool multiClinic;

  /// Открытая смена кассы известна (одна клиника, период до сегодня).
  final bool hasOpenShift;

  /// Что известно о кассе: открыта, закрыта или НЕИЗВЕСТНО (касса не
  /// прочиталась). `null` — по [hasOpenShift] (открыта / закрыта).
  final CashState? cashState;

  /// Касса закрыта: пересчёт при закрытии последней смены.
  final ClosedCash? closedCash;

  CashState get state =>
      cashState ?? (hasOpenShift ? CashState.open : CashState.closed);

  /// Платежи, возвращённые целиком, — «оплачено услуг» их не считает, и
  /// расшифровка не должна их показывать.
  final Set<String> fullyRefundedPaymentIds;

  /// Открыть расшифровку остатка наличных.
  final VoidCallback openSheetCash;

  /// Открыть расшифровку задолженности.
  final VoidCallback openSheetReceivables;
}

/// Пометка под числом — неполнота и пояснения словами.
/// Подпись карточки «Не оплачено услуг».
///
/// Остаток за частично оплаченную услугу (K2, «Ибн Сина») — долг, но не
/// неоплаченная услуга: её целиком сосчитало «Оплачено услуг». Без слов
/// карточка показала бы «0» рядом с суммой долга, и было бы непонятно,
/// откуда долг. У «Цадмир» частей нет — подпись прежняя.
String unpaidServicesNoteText({
  required String asOf,
  required num? amount,
  required int partLines,
}) {
  final base = amount == null
      ? 'на $asOf'
      : 'на $asOf · ${financeMoney(amount)}';
  if (partLines <= 0) return base;
  return '$base · в т. ч. остаток за частично оплаченные услуги '
      '($partLines) — сами услуги в «Оплачено услуг»';
}

KpiNote? kpiNote(KpiSpec s, FinanceLedger l, KpiInputs inputs) {
  final m = s.metric;
  final t = l.totals;
  final v = t.valueOf(m);
  if (l.isFailed(m)) {
    return const KpiNote('не посчитано — данные не загрузились', severity: 2);
  }
  if (m == LedgerMetric.cashOnHand) {
    if (!inputs.cashOnHandApplies) {
      return const KpiNote('считается только для периода, включающего сегодня');
    }
    if (inputs.multiClinic) {
      return const KpiNote('по каждой клинике отдельно — нажмите');
    }
    if (v == null) {
      switch (inputs.state) {
        case CashState.open:
          return const KpiNote(
            'не посчитан — см. пометки над карточками',
            severity: 1,
          );
        case CashState.unknown:
          // Касса не прочиталась: открыта ли смена — неизвестно. «Смена не
          // открыта» здесь было бы незнанием, выданным за факт.
          return const KpiNote(
            'состояние кассы неизвестно — см. пометки над карточками',
            severity: 2,
          );
        case CashState.closed:
          final cc = inputs.closedCash;
          if (cc != null && cc.lastCounted != null) {
            return KpiNote(closedCashNote(cc));
          }
          return KpiNote(
            cc == null
                ? 'смена кассы не открыта'
                : 'смена кассы не открыта · пересчёт при закрытии неизвестен',
          );
      }
    }
    return KpiNote(
      l.isPartial(m)
          ? 'наличные открытой смены, по неполным данным'
          : 'наличные открытой смены · безнал не ведётся',
      severity: l.isPartial(m) ? 1 : 0,
    );
  }
  if (v == null) {
    return switch (m) {
      LedgerMetric.averageCheck => const KpiNote('прямых продаж нет'),
      LedgerMetric.receivables || LedgerMetric.unpaidServices => const KpiNote(
        'задолженность не загружалась',
      ),
      _ => const KpiNote('нет данных для расчёта'),
    };
  }
  if (l.isPartial(m)) {
    return KpiNote(
      kMonotonicMetrics.contains(m)
          ? 'не меньше — данные неполные'
          : 'по неполным данным — может измениться',
      severity: 1,
    );
  }
  final asOf = receivablesAsOf(inputs.range, inputs.today);
  switch (m) {
    case LedgerMetric.receivables:
      final r = t.receivables;
      if (r != null && r.visitsUnchecked) {
        // Не проверено, оплачены ли приёмы «ждёт оплаты»: среди них могут
        // быть уже оплаченные — ошибка в сторону БОЛЬШЕГО долга, и «не
        // меньше» здесь было бы неправдой.
        return KpiNote(
          'на $asOf · может быть меньше: оплата приёмов не проверена',
          severity: 1,
        );
      }
      if (r != null && !r.isExact) {
        return KpiNote(
          'на $asOf · не меньше: приёмов без цены ${r.unpricedVisits}',
          severity: 1,
        );
      }
      return KpiNote('на $asOf');
    case LedgerMetric.unpaidServices:
      return KpiNote(
        unpaidServicesNoteText(
          asOf: asOf,
          amount: t.unpaidServicesAmount,
          partLines: t.receivables?.partLines ?? 0,
        ),
      );
    case LedgerMetric.paidServices:
      final amount = t.paidServicesAmount;
      return amount == null
          ? null
          : KpiNote('по строкам чеков: ${financeMoney(amount)}');
    case LedgerMetric.patients:
      final anon = t.anonymousChecks ?? 0;
      return anon > 0 ? KpiNote('и чеков без карты: $anon') : null;
    case LedgerMetric.averageCheck:
      final n = t.directSalesCount;
      return n == null ? null : KpiNote('по $n ${_checksWord(n)}');
    case LedgerMetric.received:
      final debt = t.debtCollected ?? 0;
      return debt > 0
          ? KpiNote('в т. ч. оплата долгов ${financeMoney(debt)}')
          : null;
    default:
      return null;
  }
}

/// Подпись под пересчётом закрытой кассы: что это пересчёт, когда он
/// сделан и были ли поправки той смены после закрытия (в пересчёт они не
/// входят — см. [ClosedCash]).
String closedCashNote(ClosedCash cc) {
  final parts = <String>['смена не открыта', cc.caption];
  final post = cc.postCloseNet;
  if (cc.shiftId != null) {
    if (post == null) {
      parts.add('поправки после закрытия не проверены');
    } else if (!sameMoney(post, 0)) {
      parts.add(
        'после закрытия поправки наличными ${financeMoneySigned(post)} (в '
        'пересчёт не входят)',
      );
    }
  }
  return parts.join(' · ');
}

String _checksWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return 'чеку';
  return 'чекам';
}

/// Что открыть по нажатию на карточку; `null` — нечего (не посчитано).
VoidCallback? kpiTap(
  BuildContext context,
  KpiSpec s,
  FinanceLedger l,
  KpiInputs inputs,
  String periodLabel,
) {
  final m = s.metric;
  if (l.isFailed(m)) return null;
  void ops(bool Function(LedgerOperation o) keep, {String? subtitle}) =>
      showOperations(
        context,
        Drilldown(
          title: s.label,
          operations: <LedgerOperation>[
            for (final o in l.operations)
              if (keep(o)) o,
          ],
        ),
        subtitle: subtitle ?? periodLabel,
      );
  final t = l.totals;
  switch (m) {
    case LedgerMetric.accrued:
      return () => ops(opAccrual);
    case LedgerMetric.received:
      return () => ops(opIncome);
    case LedgerMetric.refunds:
      return () => ops(opRefund);
    case LedgerMetric.netReceipts:
      return () => ops(opNet);
    case LedgerMetric.expenses:
      return () => ops(opExpense);
    case LedgerMetric.result:
      final r = t.result;
      return () => ops(
        opResult,
        subtitle: r == null
            ? periodLabel
            : '$periodLabel · результат ${financeMoneySigned(r)}',
      );
    case LedgerMetric.averageCheck:
      final avg = t.averageCheck;
      final n = t.directSalesCount;
      if (avg == null || n == null) return null;
      // Средний чек — целым сомом, как на плитке; деление чаще всего не
      // целое, и тогда «≈», а не «=»: равенство с округлённым числом было
      // бы неправдой.
      final exact = sameMoney(avg, avg.round());
      return () => ops(
        opDirectSale,
        subtitle:
            '$periodLabel · ${financeMoney(t.accruedDirect)} ÷ $n '
            '${exact ? '=' : '≈'} ${financeMoney(avg, whole: true)}',
      );
    case LedgerMetric.patients:
      return () => ops(
        opIncome,
        subtitle:
            '$periodLabel · платежи пациентов; приёмы без оплаты здесь не '
            'показаны',
      );
    case LedgerMetric.paidServices:
      final skip = inputs.fullyRefundedPaymentIds;
      return () => ops(
        (o) => opDirectSale(o) && !skip.contains(o.docId),
        subtitle:
            '$periodLabel · чеки с оплаченными услугами (без полностью '
            'возвращённых)',
      );
    case LedgerMetric.receivables:
    case LedgerMetric.unpaidServices:
      if (t.receivables == null) return null;
      return inputs.openSheetReceivables;
    case LedgerMetric.cashOnHand:
      if (!inputs.cashOnHandApplies) return null;
      if (!inputs.multiClinic && t.cashOnHand == null) return null;
      return inputs.openSheetCash;
    default:
      return null;
  }
}
