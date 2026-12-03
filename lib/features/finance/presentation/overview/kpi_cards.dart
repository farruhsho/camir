import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/utils/date_range.dart';
import '../../../../core/utils/formatters.dart';
import '../../../payments/domain/payment.dart' show sameMoney;
import '../../domain/finance_ledger.dart';
import '../../domain/ledger_operation.dart';
import '../finance_states.dart';
import '../operations_sheet.dart';
import 'overview_data.dart';
import 'overview_palette.dart';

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
  return s.money ? financeMoney(v) : formatInt(v.round());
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
    s.money ? financeMoneySigned(v) : _signedInt(v);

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

/// Сетка карточек: на телефоне две колонки, шире — три и четыре. Карточки
/// одного ряда одной высоты, чтобы дельты стояли на одной линии.
class KpiGridView extends StatelessWidget {
  const KpiGridView({super.key, required this.cards});

  final List<Widget> cards;

  static const double gap = 12;

  /// Колонок при ширине [width].
  static int columnsFor(double width) {
    if (width >= 1100) return 4;
    if (width >= 760) return 3;
    if (width >= 330) return 2;
    return 1;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final cols = columnsFor(c.maxWidth);
      final rows = <Widget>[];
      for (var i = 0; i < cards.length; i += cols) {
        final slice = cards.sublist(
          i,
          i + cols > cards.length ? cards.length : i + cols,
        );
        if (rows.isNotEmpty) rows.add(const SizedBox(height: gap));
        rows.add(
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var j = 0; j < cols; j++) ...[
                  if (j > 0) const SizedBox(width: gap),
                  Expanded(
                    child: j < slice.length ? slice[j] : const SizedBox(),
                  ),
                ],
              ],
            ),
          ),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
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

/// Карточка показателя.
///
/// [note] — что сказать под числом (неполнота словами, дата задолженности);
/// [delta] — `null`, если сравнение выключено; [deltaState] — текст вместо
/// дельты, когда сравнить нельзя («загружается», «не загрузился»);
/// [onTap] — расшифровка; `null` — расшифровывать нечего (не посчитано).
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
  });

  final KpiSpec spec;
  final num? value;
  final KpiNote? note;
  final LedgerDelta? delta;
  final String? deltaState;
  final VoidCallback? onTap;

  /// К чему дельта: «к прошлому» или «к тем же дням прошлого месяца».
  final String deltaVersus;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final text = kpiValueText(spec, value);
    final n = note;
    final d = delta;
    Widget? deltaLine;
    if (d != null) {
      final a = d.absolute;
      final tone = a == null ? KpiTone.flat : kpiTone(spec.trend, a);
      final color = switch (tone) {
        KpiTone.good => p.good,
        KpiTone.bad => p.bad,
        KpiTone.flat => p.sub,
      };
      final icon = a == null || sameMoney(a, 0)
          ? Icons.remove
          : (a > 0 ? Icons.arrow_upward : Icons.arrow_downward);
      deltaLine = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 13, color: color),
          ),
          const SizedBox(width: 3),
          Expanded(
            child: Text(
              kpiDeltaText(spec, d, versus: deltaVersus),
              style: TextStyle(
                fontSize: 11.5,
                color: color,
                fontWeight: tone == KpiTone.flat
                    ? FontWeight.w500
                    : FontWeight.w700,
              ),
            ),
          ),
        ],
      );
    } else if (deltaState != null) {
      deltaLine = Text(
        deltaState!,
        style: TextStyle(fontSize: 11.5, color: p.sub),
      );
    }

    final body = Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: p.card(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  spec.label,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: p.sub,
                    fontWeight: FontWeight.w700,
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
                  child: Icon(Icons.info_outline, size: 16, color: p.muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              text,
              style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                color: value == null ? p.muted : p.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (n != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                n.text,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.25,
                  color: switch (n.severity) {
                    2 => p.bad,
                    1 => p.warn,
                    _ => p.sub,
                  },
                  fontWeight: n.severity > 0
                      ? FontWeight.w600
                      : FontWeight.w400,
                ),
              ),
            ),
          const Spacer(),
          if (deltaLine != null)
            Padding(padding: const EdgeInsets.only(top: 6), child: deltaLine),
          if (onTap != null)
            Align(
              alignment: Alignment.centerRight,
              child: Icon(Icons.chevron_right, size: 18, color: p.muted),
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
        borderRadius: BorderRadius.circular(AppColors.rCard),
        onTap: onTap,
        child: semantics,
      ),
    );
  }
}

/// Строит карточки по расчёту периода [current] и прошлого [previous].
///
/// [context] нужен для расшифровок. [periodLabel] — подзаголовок
/// расшифровок. Остальное — входы пометок.
List<Widget> buildKpiCards(
  BuildContext context, {
  required FinanceLedger current,
  required KpiInputs inputs,
  required FinanceLedger? previous,
  required String? deltaState,
  required String periodLabel,
  String deltaVersus = 'к прошлому',
}) {
  return <Widget>[
    for (final s in kOverviewKpis)
      KpiCard(
        key: ValueKey<String>('kpi-${s.metric.name}'),
        spec: s,
        value: kpiValue(s, current, inputs),
        note: kpiNote(s, current, inputs),
        delta: _deltaFor(s, current, previous),
        deltaState: _deltaStateFor(s, previous, deltaState),
        onTap: kpiTap(context, s, current, inputs, periodLabel),
        deltaVersus: deltaVersus,
      ),
  ];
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
      final amount = t.unpaidServicesAmount;
      return KpiNote(
        amount == null ? 'на $asOf' : 'на $asOf · ${financeMoney(amount)}',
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
      return () => ops(
        opDirectSale,
        subtitle:
            '$periodLabel · ${financeMoney(avg)} = '
            '${financeMoney(t.accruedDirect)} ÷ $n',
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
