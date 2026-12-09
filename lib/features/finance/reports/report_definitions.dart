import '../../../core/auth/clinic_types.dart' show kModAudit;
import '../../../core/utils/date_range.dart';
import '../../../core/utils/period_presets.dart' show kRuMonths, weekStart;
import '../../audit/domain/audit_entry.dart';
import '../../payments/domain/cash_summary.dart'
    show expenseCategoryKey, kNoCategoryKey, kNoCategoryLabel;
import '../../payments/domain/invoice.dart';
import '../../payments/domain/payment.dart';
import '../../visits/domain/visit.dart';
import '../domain/finance_ledger.dart';
import '../domain/ledger_operation.dart';
import 'report_context.dart';
import 'report_engine.dart';
import 'report_income_direction.dart';
import 'report_price_deviation.dart';
import 'report_service_change.dart';
import 'report_service_kpi.dart';

/// Пятнадцать бухгалтерских отчётов (PLAN.md §5; 15-й — «Прибыльность
/// услуг», ТЗ «KPI по услугам»).
///
/// Каждый отчёт — функция над [ReportContext]: строки берутся из операций и
/// разрезов [FinanceLedger], а не из своих формул. Расшифровка строки —
/// это ровно те операции, из которых строка сложена, поэтому сумма
/// расшифровки равна строке, а сумма строк — итогу отчёта и показателю
/// «Обзора» (проверяет test/finance_consistency_test.dart).
///
/// Отсутствие данных — не ноль: если раздел не загрузился, его колонки —
/// `null` («—»), а в предупреждениях сказано, что именно не посчитано.

/// Определение отчёта.
class ReportDefinition {
  const ReportDefinition({
    required this.id,
    required this.number,
    required this.title,
    required this.description,
    required this.group,
    required this.sections,
    required this.filtersOf,
    required this.build,
    this.permission,
    this.module,
    this.deniedReason,
    this.moduleOffReason,
  });

  /// Устойчивый код: 'income', 'cashbook', 'audit'.
  final String id;

  /// Номер по PLAN.md §5.
  final int number;
  final String title;

  /// Что в отчёте — одной-двумя фразами для карточки.
  final String description;

  /// Раздел списка отчётов: «Деньги», «Касса», «Разрезы», «Журналы».
  final String group;

  /// Разделы расчёта, от которых зависит отчёт (`kSec…`).
  final Set<String> sections;

  /// Фильтры с вариантами для текущих данных.
  final List<ReportFilter> Function(ReportContext ctx) filtersOf;

  /// Строит отчёт по действующим значениям фильтров.
  final ReportData Function(ReportContext ctx, Map<String, String?> filters)
  build;

  /// Право, без которого отчёт не показывается (сверх `finance.view`).
  final String? permission;

  /// Модуль клиники, без которого отчёт не показывается и не запрашивается.
  final String? module;

  /// Почему отчёт скрыт без [permission] — словами для списка отчётов
  /// («нет права на журнал изменений»). `null` — общая фраза с кодом права.
  ///
  /// ЗАЧЕМ ПОЛЕ. Причина была зашита в списке одна на всех: «нет права на
  /// журнал изменений» и «выключен модуль журнала» — для ЛЮБОГО скрытого
  /// отчёта. Пока скрываться мог только «Аудит действий», это было правдой;
  /// любой следующий отчёт с правом или модулем получил бы чужую причину.
  final String? deniedReason;

  /// Почему отчёт скрыт без [module]; `null` — общая фраза.
  final String? moduleOffReason;

  String get fullTitle => '$number. $title';
}

const String kReportGroupMoney = 'Деньги';
const String kReportGroupCash = 'Касса';
const String kReportGroupDebts = 'Расчёты с пациентами';
const String kReportGroupSlices = 'Разрезы';
const String kReportGroupJournals = 'Журналы';

const List<String> kReportGroups = <String>[
  kReportGroupMoney,
  kReportGroupCash,
  kReportGroupDebts,
  kReportGroupSlices,
  kReportGroupJournals,
];

// ─────────────────────────────────────────────────────────────────────────────
// Общие части
// ─────────────────────────────────────────────────────────────────────────────

/// Суммы операций — те же правила отнесения, что у разрезов ledger
/// (`FinanceLedger.buckets`): погашенное не входит, оплата долга — деньги,
/// а не начисление, счёт — начисление, а не деньги.
class OpSums {
  num accrued = 0;
  num invoiced = 0;
  num received = 0;
  num debtCollected = 0;
  num refunds = 0;
  num expenses = 0;
  num withdrawals = 0;
  num deposits = 0;
  num correctionsIn = 0;
  num correctionsOut = 0;
  num voidedAmount = 0;
  int checks = 0;
  int qty = 0;
  int ops = 0;
  int voided = 0;

  /// Сколько НЕпогашенных операций каждого вида нашлось: начислений
  /// (продажи и счета), счетов, возвратов, расходов, изъятий, внесений.
  /// Поступлений — [checks]. Нужны правилу неполных данных ([_foundOr]):
  /// раньше их не было, и при усечённом разделе строка, где не нашлось ни
  /// одной операции вида, показывала 0 — «не было», хотя её операции могли
  /// просто не попасть в выборку.
  int accrualOps = 0;
  int invoiceOps = 0;
  int refundOps = 0;
  int expenseOps = 0;
  int withdrawalOps = 0;
  int depositOps = 0;
  MethodAmounts receivedBy = MethodAmounts.zero;
  MethodAmounts expensesBy = MethodAmounts.zero;

  static OpSums of(Iterable<LedgerOperation> ops) {
    final s = OpSums();
    for (final o in ops) {
      s.add(o);
    }
    return s;
  }

  void add(LedgerOperation o) {
    ops++;
    final a = o.effectiveAmount;
    if (!o.counts) {
      voided++;
      voidedAmount += a;
      return;
    }
    switch (o.type) {
      case LedgerOpType.sale:
        accrued += a;
        received += a;
        receivedBy = receivedBy + o.effectiveAmounts;
        checks++;
        accrualOps++;
        qty += o.sliceQty ?? 0;
      case LedgerOpType.debtPayment:
        received += a;
        debtCollected += a;
        receivedBy = receivedBy + o.effectiveAmounts;
        checks++;
      case LedgerOpType.invoice:
        accrued += a;
        invoiced += a;
        accrualOps++;
        invoiceOps++;
        qty += o.sliceQty ?? 0;
      case LedgerOpType.refund:
        refunds += a;
        refundOps++;
      case LedgerOpType.expense:
        expenses += a;
        expensesBy = expensesBy + o.effectiveAmounts;
        expenseOps++;
      case LedgerOpType.withdrawal:
        withdrawals += a;
        withdrawalOps++;
      case LedgerOpType.deposit:
        deposits += a;
        depositOps++;
      case LedgerOpType.correctionIn:
        correctionsIn += a;
      case LedgerOpType.correctionOut:
        correctionsOut += a;
    }
  }

  num get net => received - refunds;
}

/// Сумма (или счёт) одного вида операций в строке — правилом отчётов 3–5
/// (`_Flow.values`, «Поступило» отчёта 5). Заменила прежнюю `_ok(failed,
/// v)`, которая знала только СБОЙ раздела:
///  * раздел вида не загрузился ([failed]) — `null`;
///  * раздел прочитан не весь ([partial]) и в строке не нашлось ни одной
///    операции вида ([found] = 0) — `null`: её операции могли не попасть в
///    выборку, и 0 читался бы как «не было»;
///  * иначе найденное — «не меньше», о чём говорит предупреждение отчёта.
///
/// Раньше отчёты 1, 2, 6, 9–12 обнуляли только при СБОЕ раздела: у способа
/// или дня, где при усечённых платежах нашёлся один возврат, отчёт 6 писал
/// «Поступило 0», а отчёт 3 о том же дне — «—».
///
/// Части найденного («из них оплата долгов», «наличными», «Платежей»,
/// «Количество») идут ЗА своей суммой, а не своим правилом: сумма известна
/// — известна и её разбивка по найденным операциям. Иначе часть стала бы
/// «—» при известной сумме, и стопка графика разошлась бы с «Итого».
num? _foundOr(bool failed, bool partial, num v, int found) =>
    failed || (partial && found == 0) ? null : v;

/// Прочитан ли не весь хотя бы один из разделов [sections] (упавший — не
/// «неполный»: его значения уже `null`).
bool _anyPartial(LedgerCompleteness c, Iterable<String> sections) =>
    sections.any((s) => !c.isFailed(s) && c.isPartial(s));

/// Колонки неполного раздела для [ReportData.partialColumns]: колонка →
/// разделы, из которых она складывается. Упавший раздел сюда не входит —
/// его значения уже «—» (а не «не менее»).
///
/// Раньше «Итого» помечалось «не менее» только по «—» в строках: при
/// усечённых платежах итог «Поступило» выходил точным, если каждый день
/// случайно содержал платёж, и неполным, если один день был из одного
/// возврата, — а плитка над таблицей всегда говорила «не менее».
Set<String> _partialCols(
  LedgerCompleteness c,
  Map<String, Iterable<String>> bySections,
) => <String>{
  for (final e in bySections.entries)
    if (_anyPartial(c, e.value)) e.key,
};

/// Предупреждение о величинах, которые по части операций не посчитать:
/// разности, доли, средние, группы ABC. «Не менее» у них было бы неправдой
/// — по прочитанной части они могли бы оказаться и больше, и меньше (то же
/// правило, что у сальдо отчётов 3–4).
String _derivedPartialWarning(String what) =>
    'Данные прочитаны не все: $what — «—», а не число. По части операций '
    'они могли бы оказаться и больше, и меньше, поэтому «не менее» здесь '
    'было бы неправдой.';

/// Предупреждения о неполноте разделов [sections] — словами, как их
/// пишет расчёт.
List<String> sectionWarnings(LedgerCompleteness c, Set<String> sections) {
  final out = <String>[];
  for (final s in kLedgerSectionLabels.keys) {
    if (!sections.contains(s)) continue;
    final name = kLedgerSectionLabels[s]!;
    if (c.isFailed(s)) {
      out.add(
        '«$name» не загрузились — суммы, которые от них зависят, не '
        'посчитаны. Это НЕ ноль.',
      );
      continue;
    }
    if (c.isTruncated(s)) {
      out.add(
        '«$name»: прочитаны не все документы периода (потолок выборки) — '
        'суммы не меньше показанных. Сузьте период.',
      );
    }
    final bad = c.unreadableIn(s);
    if (bad > 0) {
      out.add(
        '«$name»: не удалось прочитать документов: $bad — они не вошли в '
        'суммы.',
      );
    }
  }
  return out;
}

/// Предупреждения расчёта, не привязанные к разделу (возвраты без даты,
/// нераспознанный способ, приёмы без цены). Предупреждения о разделах
/// расчёт начинает с «…» — их отчёт пишет сам, только по СВОИМ разделам
/// ([sectionWarnings]), чтобы отчёт о расходах не пугал сбоем приёмов.
List<String> ledgerNotes(FinanceLedger l) => <String>[
  for (final w in l.warnings)
    if (!w.startsWith('«')) w,
];

List<String> _failedLabels(LedgerCompleteness c, Set<String> sections) =>
    <String>[
      for (final s in kLedgerSectionLabels.keys)
        if (sections.contains(s) && c.isFailed(s)) kLedgerSectionLabels[s]!,
    ];

List<String> _warningsFor(ReportContext ctx, Set<String> sections) => <String>[
  ...sectionWarnings(ctx.completeness, sections),
  ...ledgerNotes(ctx.ledger),
];

/// Порядок способов: как в кассе (наличные, карта, перевод), нераспознанный
/// — последним.
int _methodOrder(String key) {
  final i = kPayMethods.indexOf(key);
  return i < 0 ? kPayMethods.length : i;
}

String _methodLabel(String key) => key == kPayUnknownMethod
    ? kPayUnknownLabel
    : (kPayMethodLabels[key] ?? key);

/// Варианты фильтра «Сотрудник» — авторы операций периода (кто провёл).
List<ReportFilterOption> _staffOptions(
  ReportContext ctx,
  Iterable<LedgerOperation> ops,
) {
  final ids = <String>{for (final o in ops) o.by ?? ''};
  final out = <ReportFilterOption>[
    for (final id in ids) ReportFilterOption(id, ctx.staffName(id)),
  ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
  return out;
}

List<ReportFilterOption> _methodOptions(Iterable<LedgerOperation> ops) {
  final present = <String>{
    for (final o in ops) ...o.amounts.toBreakdown().keys,
  };
  return <ReportFilterOption>[
    for (final m in <String>[...kPayMethods, kPayUnknownMethod])
      if (present.contains(m)) ReportFilterOption(m, _methodLabel(m)),
  ];
}

ReportFilter _staffFilter(
  ReportContext ctx,
  Iterable<LedgerOperation> ops, {
  String label = 'Сотрудник',
  bool Function(Map<String, String?>)? visibleWhen,
}) => ReportFilter(
  key: 'staff',
  label: label,
  options: _staffOptions(ctx, ops),
  visibleWhen: visibleWhen,
);

bool _byStaff(LedgerOperation o, String? staff) =>
    staff == null || (o.by ?? '') == staff;

const Set<LedgerOpType> _incomeTypes = <LedgerOpType>{
  LedgerOpType.sale,
  LedgerOpType.debtPayment,
  LedgerOpType.invoice,
  LedgerOpType.refund,
};

Drilldown Function() _drillOf(String title, List<LedgerOperation> ops) =>
    () => Drilldown(title: title, operations: ops);

/// Пометки операции словами — едут в выгрузку вместе с суммой.
List<String> opMarks(LedgerOperation o, ReportContext ctx) => <String>[
  if (o.voided)
    (o.voidReason == null || o.voidReason!.isEmpty)
        ? 'погашено'
        : 'погашено: ${o.voidReason}',
  if (o.isOverride) 'без смены (исключение)',
  if (o.legacy) 'старая схема',
  if (o.shiftInferred) 'смена — по времени',
  if (ctx.isPostClose(o)) 'поправка закрытой смены',
];

/// Поправки после закрытия строки смены: итог со знаком или `null` —
/// известны не все (дочитка поправок, внесённых после конца периода, не
/// загрузилась или не выполнялась; корректировки периода не загрузились или
/// прочитаны не все). «—», а не 0: ноль утверждал бы, что недостачу смены
/// никто не исправлял.
///
/// [cashOnly] — только наличные поправки: для кассового отчёта «только
/// наличные». Отчёт 5 и карточка смены показывают все способы.
num? shiftPostCloseOf(
  ShiftLine line,
  LedgerCompleteness c, {
  bool cashOnly = false,
}) {
  if (line.shift == null) return null;
  if (c.isFailed(kSecAdjustments) ||
      c.isPartial(kSecAdjustments) ||
      !line.postCloseKnown) {
    return null;
  }
  return cashOnly ? line.postCloseCashNet : line.postCloseNet;
}

/// Пометка строки смены с непроверенными поправками после закрытия.
String? shiftPostCloseMark(
  ShiftLine line,
  LedgerCompleteness c, {
  bool cashOnly = false,
}) {
  final s = line.shift;
  if (s == null || !s.isClosed) return null;
  if (shiftPostCloseOf(line, c, cashOnly: cashOnly) != null) return null;
  final count = cashOnly ? line.postCloseCashCount : line.postCloseCount;
  final net = cashOnly ? line.postCloseCashNet : line.postCloseNet;
  final found = count > 0
      ? ' (найдено: ${reportMoney(net, signed: true)} сом)'
      : '';
  return 'поправки после закрытия не проверены$found';
}

/// Пометка строки смены, у которой пересчёт не строился: данные периода
/// неполны ([ShiftLine.recomputeKnown]).
const String kShiftRecomputeUnknownMark =
    'пересчёт не посчитан: данные неполные';

String _shiftName(ReportContext ctx, String? id) {
  if (id == null || id.isEmpty) return 'Вне смены';
  for (final l in ctx.ledger.shiftLines) {
    if (l.key == id) return l.label;
  }
  return 'Смена (не загружена)';
}

// ── Группировка ──────────────────────────────────────────────────────────
//
// ЗАЧЕМ. У половины отчётов не было группировки вовсе: строки «по дням»
// нельзя было свести по неделям, «по способам» — разделить на наличные и
// безналичные, «по врачам» — разложить по услугам. Бухгалтер выгружал
// Excel и складывал руками — то есть сводил цифры уже вне системы, без
// пометок о неполноте. Колонки ниже дают каждой строке признак группы;
// подытоги считает движок по тем же строкам, поэтому сумма групп равна
// итогу.

const List<String> _kWeekdays = <String>[
  'понедельник',
  'вторник',
  'среда',
  'четверг',
  'пятница',
  'суббота',
  'воскресенье',
];

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

String _dm(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}';

/// Неделя (пн–вс) дня [dayIso] — подписью В ГРАНИЦАХ периода: неделя
/// 30.11–06.12 в отчёте за декабрь подписана «01.12 – 06.12», чтобы подпись
/// группы не обещала дней, которых в отчёте нет. Ключ сортировки —
/// понедельник.
ReportText? reportWeekOf(String dayIso, DateRange range) {
  final d = DateTime.tryParse(dayIso);
  if (d == null) return null;
  final r = range.normalized();
  final mon = weekStart(d);
  final sun = DateTime(mon.year, mon.month, mon.day + 6);
  final from = _dateOnly(r.from);
  final to = _dateOnly(r.to);
  final a = mon.isBefore(from) ? from : mon;
  final b = sun.isAfter(to) ? to : sun;
  return ReportText('${_dm(a)} – ${_dm(b)}', sortKey: DateRange.iso(mon));
}

/// Месяц дня или ключа `YYYY-MM`: «декабрь 2026».
ReportText? reportMonthOf(String isoOrMonth) {
  if (isoOrMonth.length < 7) return null;
  final m = int.tryParse(isoOrMonth.substring(5, 7));
  if (m == null || m < 1 || m > 12) return null;
  final key = isoOrMonth.substring(0, 7);
  return ReportText('${kRuMonths[m - 1]} ${key.substring(0, 4)}', sortKey: key);
}

/// Квартал дня или ключа `YYYY-MM`: «IV квартал 2026».
ReportText? reportQuarterOf(String isoOrMonth) {
  if (isoOrMonth.length < 7) return null;
  final m = int.tryParse(isoOrMonth.substring(5, 7));
  if (m == null || m < 1 || m > 12) return null;
  final q = (m - 1) ~/ 3;
  final y = isoOrMonth.substring(0, 4);
  return ReportText(
    '${const <String>['I', 'II', 'III', 'IV'][q]} квартал $y',
    sortKey: '$y-$q',
  );
}

/// День недели: «понедельник» (сортировка — с понедельника).
ReportText? reportWeekdayOf(String dayIso) {
  final d = DateTime.tryParse(dayIso);
  if (d == null) return null;
  return ReportText(_kWeekdays[d.weekday - 1], sortKey: '${d.weekday}');
}

bool _spansMonths(DateRange r) {
  final n = r.normalized();
  return n.fromIso.substring(0, 7) != n.toIso.substring(0, 7);
}

bool _spansWeeks(DateRange r) {
  final n = r.normalized();
  return weekStart(n.from) != weekStart(n.to);
}

const ReportColumn _weekCol = ReportColumn(
  'week',
  'Неделя',
  groupable: true,
  groupOnly: true,
);
const ReportColumn _monthCol = ReportColumn(
  'month',
  'Месяц',
  groupable: true,
  groupOnly: true,
);
const ReportColumn _quarterCol = ReportColumn(
  'quarter',
  'Квартал',
  groupable: true,
  groupOnly: true,
);
const ReportColumn _yearCol = ReportColumn(
  'year',
  'Год',
  groupable: true,
  groupOnly: true,
);

ReportText? _yearOf(String iso) => iso.length < 4
    ? null
    : ReportText('${iso.substring(0, 4)} год', sortKey: iso.substring(0, 4));

bool _spansQuarters(DateRange r) {
  final a = reportQuarterOf(r.normalized().fromIso)?.key;
  final b = reportQuarterOf(r.normalized().toIso)?.key;
  return a != b;
}

bool _spansYears(DateRange r) {
  final n = r.normalized();
  return n.fromIso.substring(0, 4) != n.toIso.substring(0, 4);
}

/// Получает ли строка разреза класс ABC: остатки («не разложено по прайсу»,
/// «возвраты без разбивки») — не услуга и не врач.
bool _abcEligible(String key) =>
    key != kUnlinkedKey && key != kUnallocatedRefundKey;

const ReportColumn _weekdayCol = ReportColumn(
  'weekday',
  'День недели',
  groupable: true,
  groupOnly: true,
);

/// Колонки группировки строк «по дням»: неделя (если период шире недели),
/// месяц (если шире месяца), день недели (если дней больше семи — иначе
/// каждая группа из одной строки).
List<ReportColumn> dayGroupColumns(DateRange r) => <ReportColumn>[
  if (_spansWeeks(r)) _weekCol,
  if (_spansMonths(r)) _monthCol,
  if (r.normalized().days > 7) _weekdayCol,
];

/// Значения колонок [dayGroupColumns] для дня [dayIso].
Map<String, Object?> dayGroupValues(String dayIso, DateRange r) =>
    <String, Object?>{
      if (_spansWeeks(r)) 'week': reportWeekOf(dayIso, r),
      if (_spansMonths(r)) 'month': reportMonthOf(dayIso),
      if (r.normalized().days > 7) 'weekday': reportWeekdayOf(dayIso),
    };

/// Первый день недели [mondayIso], попадающий в период: неделя, начавшаяся
/// в прошлом месяце, относится к месяцу своего первого дня в отчёте.
String _clampIso(String iso, DateRange r) {
  final n = r.normalized();
  return iso.compareTo(n.fromIso) < 0 ? n.fromIso : iso;
}

/// Наличные или безналичные — группа способа оплаты.
ReportText channelOf(String method) => method == kPayCash
    ? const ReportText('Наличные', sortKey: '0')
    : (method == kPayUnknownMethod
          ? const ReportText('Способ не распознан', sortKey: '2')
          : const ReportText('Безналичные', sortKey: '1'));

const ReportColumn _channelCol = ReportColumn(
  'channel',
  'Наличные / безналичные',
  groupable: true,
  groupOnly: true,
);

/// ABC-анализ: строки по убыванию [values], нарастающим итогом — A (первые
/// 80 % суммы), B (следующие 15 %), C (остальное). Класс строки — по сумме
/// ДО неё, поэтому самая крупная строка всегда в A.
///
/// Ключи, которых нет в [values] (сумма не посчитана, строка-остаток вроде
/// «не разложено по прайсу»), класса не получают: «—», а не «C» — класс
/// по неизвестной сумме был бы выдумкой.
Map<String, ReportText> abcClasses(Map<String, num> values) {
  final positive = values.entries.where((e) => e.value > 0).toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final total = positive.fold<num>(0, (s, e) => s + e.value);
  final out = <String, ReportText>{};
  if (total <= 0) {
    for (final k in values.keys) {
      out[k] = _abcC;
    }
    return out;
  }
  num before = 0;
  for (final e in positive) {
    final share = before / total;
    out[e.key] = share < 0.8 ? _abcA : (share < 0.95 ? _abcB : _abcC);
    before += e.value;
  }
  for (final k in values.keys) {
    out.putIfAbsent(k, () => _abcC);
  }
  return out;
}

const ReportText _abcA = ReportText('A — основные 80 %', sortKey: 'A');
const ReportText _abcB = ReportText('B — следующие 15 %', sortKey: 'B');
const ReportText _abcC = ReportText('C — остальные 5 %', sortKey: 'C');

const ReportColumn _abcCol = ReportColumn(
  'abc',
  'Группа ABC',
  groupable: true,
  width: 17,
);

const String _abcNote =
    'Группа ABC — вклад строки в начисленное нарастающим итогом от крупных к '
    'мелким: A — дают первые 80 %, B — следующие 15 %, C — остальное. '
    'Строки-остатки («не разложено», «без разбивки») класса не получают.';

// ─────────────────────────────────────────────────────────────────────────────
// 1. Доходы
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _incomeSections = <String>{
  kSecPayments,
  kSecInvoices,
  kSecRefunds,
};

final ReportDefinition kReportIncome = ReportDefinition(
  id: 'income',
  number: 1,
  title: 'Доходы',
  description:
      'Начислено и поступило по дням, неделям, месяцам, услугам или '
      'направлениям; возвраты и чистые поступления.',
  group: kReportGroupMoney,
  sections: _incomeSections,
  filtersOf: (ctx) => <ReportFilter>[
    const ReportFilter(
      key: 'view',
      label: 'Разрез',
      defaultValue: 'day',
      options: <ReportFilterOption>[
        ReportFilterOption('day', 'По дням'),
        ReportFilterOption('week', 'По неделям'),
        ReportFilterOption('month', 'По месяцам'),
        ReportFilterOption('service', 'По услугам'),
        ReportFilterOption(kIncomeViewDirection, 'По направлениям'),
      ],
    ),
    _staffFilter(
      ctx,
      ctx.ledger.operations.where((o) => _incomeTypes.contains(o.type)),
      label: 'Кассир',
    ),
  ],
  build: _buildIncome,
);

ReportData _buildIncome(ReportContext ctx, Map<String, String?> f) {
  final l = ctx.ledger;
  final c = ctx.completeness;
  final view = f['view'] ?? 'day';
  final staff = f['staff'];
  final payF = c.isFailed(kSecPayments);
  final invF = c.isFailed(kSecInvoices);
  final refF = c.isFailed(kSecRefunds);
  final accF = payF || invF;
  final payP = _anyPartial(c, const <String>[kSecPayments]);
  final invP = _anyPartial(c, const <String>[kSecInvoices]);
  final refP = _anyPartial(c, const <String>[kSecRefunds]);
  final accP = payP || invP;
  final derived = <String>[];
  final rows = <ReportRow>[];
  late final List<ReportColumn> cols;
  final notes = <String>[
    'Начислено — прямые продажи по дню оплаты и счета в долг по дню '
        'счёта. Оплата долга — это поступление денег, а не второе '
        'начисление.',
    'Возвраты — по дню возврата, а не по дню платежа.',
  ];
  // Разрез «По направлениям» говорит своими словами, почему он пуст
  // (направления не загрузились — это не «за период ничего не было»).
  var emptyText = 'За период начислений, поступлений и возвратов нет';
  final viewWarnings = <String>[];

  if (view == kIncomeViewDirection) {
    final r = _buildIncomeByDirection(
      ctx,
      staff: staff,
      rows: rows,
      notes: notes,
      warnings: viewWarnings,
      derived: derived,
    );
    cols = r.columns;
    emptyText = r.emptyText;
  } else if (view == 'service') {
    cols = const <ReportColumn>[
      ReportColumn('name', 'Услуга', primary: true),
      ReportColumn(
        'qty',
        'Количество',
        type: ReportValueType.number,
        summable: true,
      ),
      ReportColumn(
        'accrued',
        'Начислено, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      ReportColumn('avg', 'Средняя цена, сом', type: ReportValueType.money),
      ReportColumn(
        'refunds',
        'Возвраты, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      ReportColumn(
        'net',
        'Начислено за вычетом возвратов, сом',
        type: ReportValueType.money,
        summable: true,
        width: 18,
      ),
      _abcCol,
    ];
    final built = <(LedgerBucket, List<LedgerOperation>, OpSums)>[];
    for (final b in l.buckets(LedgerGroup.service)) {
      final ops = <LedgerOperation>[
        for (final o in l.drill(LedgerGroup.service, b.key).operations)
          if (_byStaff(o, staff)) o,
      ];
      if (ops.isEmpty) continue;
      built.add((b, ops, OpSums.of(ops)));
    }
    // Группа ABC — доля строки в начисленном; по части операций доли не
    // ограничены ни в какую сторону, и класс по ним был бы выдумкой.
    final abc = (accF || accP)
        ? const <String, ReportText>{}
        : abcClasses(<String, num>{
            for (final (b, _, s) in built)
              if (_abcEligible(b.key)) b.key: s.accrued,
          });
    for (final (b, ops, s) in built) {
      // «Возвраты без разбивки» — остаток возвратов: начислений в нём не
      // бывает по устройству разреза, и его 0 — «не бывает», а не «не
      // нашлось».
      final rest = b.key == kUnallocatedRefundKey;
      final accrued = _foundOr(accF, accP && !rest, s.accrued, s.accrualOps);
      final refunds = _foundOr(refF, refP, s.refunds, s.refundOps);
      rows.add(
        ReportRow(
          id: b.key,
          values: <String, Object?>{
            'name': b.label,
            // Количество — из тех же продаж и счетов, что «Начислено», и
            // неизвестно вместе с ним. Раньше здесь стояло s.qty без
            // проверки: при упавших «Платежах» «Итого» показывало
            // количество одних счетов как полное, а плитка «Услуг оказано»
            // рядом говорила «не посчитано».
            'qty': accrued == null ? null : s.qty,
            'accrued': accrued,
            // Средняя цена по части операций не ограничена — «—».
            'avg': (accrued == null || accP || s.qty == 0)
                ? null
                : accrued / s.qty,
            'refunds': refunds,
            // Разность по неполным данным не ограничена снизу (возвраты
            // «не меньше» — значит разность «не больше»), а «Итого» со
            // «—» в части строк сказало бы «не менее» — неправду. Поэтому
            // при любом неполном разделе «—» во всех строках.
            'net': (accrued == null || refunds == null || accP || refP)
                ? null
                : accrued - refunds,
            'abc': abc[b.key],
          },
          drill: _drillOf(b.label, ops),
        ),
      );
    }
    if (accP) derived.addAll(const <String>['средние цены', 'группы ABC']);
    if (accP || refP) derived.add('«за вычетом возвратов»');
    notes.add(_abcNote);
    notes.add(
      'Поступления по услугам не раскладываются: оплата долга не привязана '
      'к строкам прайса. Возвраты, которые нельзя точно отнести к услуге '
      '(частичные, по оплате долга), — строкой «Возвраты без разбивки».',
    );
  } else {
    final group = switch (view) {
      'week' => LedgerGroup.week,
      'month' => LedgerGroup.month,
      _ => LedgerGroup.day,
    };
    cols = <ReportColumn>[
      ReportColumn(
        'period',
        switch (view) {
          'week' => 'Неделя',
          'month' => 'Месяц',
          _ => 'День',
        },
        type: view == 'day' ? ReportValueType.date : ReportValueType.text,
        primary: true,
        width: 14,
      ),
      const ReportColumn(
        'accrued',
        'Начислено, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      const ReportColumn(
        'invoiced',
        'из них счетами в долг, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      const ReportColumn(
        'received',
        'Поступило, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      const ReportColumn(
        'debt',
        'из них оплата долгов, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      const ReportColumn(
        'refunds',
        'Возвраты, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      const ReportColumn(
        'net',
        'Чистые поступления, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      const ReportColumn(
        'checks',
        'Платежей',
        type: ReportValueType.number,
        summable: true,
      ),
      ...switch (view) {
        'week' => <ReportColumn>[if (_spansMonths(l.range)) _monthCol],
        'month' => <ReportColumn>[
          if (_spansQuarters(l.range)) _quarterCol,
          if (_spansYears(l.range)) _yearCol,
        ],
        _ => dayGroupColumns(l.range),
      },
    ];
    for (final b in l.buckets(group)) {
      final ops = <LedgerOperation>[
        for (final o in l.drill(group, b.key).operations)
          if (_incomeTypes.contains(o.type) && _byStaff(o, staff)) o,
      ];
      if (ops.isEmpty) continue;
      final s = OpSums.of(ops);
      // Неполный раздел и ни одной операции вида в строке — «—», а не 0
      // (см. _foundOr): день из одного возврата при усечённых платежах
      // раньше показывал «Поступило 0», а отчёт 3 о том же дне — «—».
      final accrued = _foundOr(accF, accP, s.accrued, s.accrualOps);
      final received = _foundOr(payF, payP, s.received, s.checks);
      final refunds = _foundOr(refF, refP, s.refunds, s.refundOps);
      rows.add(
        ReportRow(
          id: b.key,
          values: <String, Object?>{
            'period': view == 'day'
                ? b.key
                : ReportText(b.label, sortKey: b.key),
            'accrued': accrued,
            // Часть начисленного: при известном начисленном — разбивка
            // найденного. При упавших платежах начисленное «—», а счета
            // свои и известны (так было и раньше); «—» — когда счета не
            // загрузились или прочитаны не все и в строке их не нашлось.
            'invoiced': (invF || (accrued == null && invP && s.invoiceOps == 0))
                ? null
                : s.invoiced,
            'received': received,
            'debt': received == null ? null : s.debtCollected,
            'refunds': refunds,
            // Разность по неполным данным — «—» во всех строках (см.
            // «По услугам»).
            'net': (received == null || refunds == null || payP || refP)
                ? null
                : received - refunds,
            'checks': received == null ? null : s.checks,
            ...switch (view) {
              'week' => <String, Object?>{
                if (_spansMonths(l.range))
                  'month': reportMonthOf(_clampIso(b.key, l.range)),
              },
              'month' => <String, Object?>{
                if (_spansQuarters(l.range)) 'quarter': reportQuarterOf(b.key),
                if (_spansYears(l.range)) 'year': _yearOf(b.key),
              },
              _ => dayGroupValues(b.key, l.range),
            },
          },
          drill: _drillOf(b.label, ops),
        ),
      );
    }
    if (payP || refP) derived.add('«чистые поступления»');
    notes.add('Дни без начислений, поступлений и возвратов не показаны.');
  }

  final t = ctx.totals;
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: <String>[
      ..._warningsFor(ctx, _incomeSections),
      ...viewWarnings,
      if (derived.isNotEmpty) _derivedPartialWarning(derived.join(', ')),
    ],
    failedSections: _failedLabels(c, _incomeSections),
    notes: notes,
    // Цифры сводки — показатели ledger (их же показывает «Обзор»); по
    // неполным данным раньше они стояли как точные. Счёт по части — «не
    // менее», средний чек — может сдвинуться в любую сторону.
    summary: <ReportFigure>[
      ReportFigure(
        'Уникальных пациентов',
        t.patients,
        type: ReportValueType.number,
        hint: _joinHints(<String>[
          'по платежам и приёмам периода, без фильтров',
          ?_lowerBoundHint(ctx, LedgerMetric.patients),
        ]),
        partial: l.isPartial(LedgerMetric.patients),
      ),
      ReportFigure(
        'Средний чек',
        t.averageCheck,
        hint: _joinHints(<String>[
          'прямые продажи без оплат долга',
          if (l.isPartial(LedgerMetric.averageCheck)) _kPartialRatioHint,
        ]),
      ),
      if (t.anonymousChecks != null && t.anonymousChecks! > 0)
        ReportFigure(
          'Чеков без карты пациента',
          t.anonymousChecks,
          type: ReportValueType.number,
          hint: _lowerBoundHint(ctx, LedgerMetric.received),
          partial: l.isPartial(LedgerMetric.received),
        ),
    ],
    emptyText: emptyText,
    partialColumns: _partialCols(c, const <String, List<String>>{
      'received': <String>[kSecPayments],
      'debt': <String>[kSecPayments],
      'checks': <String>[kSecPayments],
      'accrued': <String>[kSecPayments, kSecInvoices],
      'qty': <String>[kSecPayments, kSecInvoices],
      'invoiced': <String>[kSecInvoices],
      'refunds': <String>[kSecRefunds],
    }),
  );
}

/// Разрез «Доходы → По направлениям»: те же продажи, счета и возвраты, что
/// у «По услугам», сложенные по направлению услуги ([DirectionResolver]).
/// Заполняет [rows], [notes], [warnings] и [derived]; возвращает колонки
/// и текст пустого отчёта.
///
/// Правила неполных данных — те же, что у «По услугам» (`_foundOr`, «—» у
/// долей, разности и групп ABC по части операций): строки разреза — те же
/// деньги, только сгруппированные иначе.
({List<ReportColumn> columns, String emptyText}) _buildIncomeByDirection(
  ReportContext ctx, {
  required String? staff,
  required List<ReportRow> rows,
  required List<String> notes,
  required List<String> warnings,
  required List<String> derived,
}) {
  final l = ctx.ledger;
  final c = ctx.completeness;
  final accF = c.isFailed(kSecPayments) || c.isFailed(kSecInvoices);
  final refF = c.isFailed(kSecRefunds);
  final accP = _anyPartial(c, const <String>[kSecPayments, kSecInvoices]);
  final refP = _anyPartial(c, const <String>[kSecRefunds]);
  final why = directionsUnavailableReason(ctx.directions);
  final columns = <ReportColumn>[
    const ReportColumn('name', 'Направление', primary: true),
    const ReportColumn(
      'qty',
      'Количество услуг',
      type: ReportValueType.number,
      summable: true,
    ),
    const ReportColumn(
      'accrued',
      'Начислено, сом',
      type: ReportValueType.money,
      summable: true,
    ),
    const ReportColumn(
      'share',
      'Доля начисленного',
      type: ReportValueType.percent,
    ),
    const ReportColumn(
      'refunds',
      'Возвраты, сом',
      type: ReportValueType.money,
      summable: true,
    ),
    const ReportColumn(
      'net',
      'Начислено за вычетом возвратов, сом',
      type: ReportValueType.money,
      summable: true,
      width: 18,
    ),
    // Без разбивки строк нет — и группировать нечего: колонка группы над
    // пустой таблицей обещала бы группы, которых нет.
    if (why == null) _abcCol,
  ];
  if (why != null) {
    warnings.add(why);
    return (columns: columns, emptyText: why);
  }

  final dir = DirectionResolver.of(ctx);
  warnings.addAll(directionSourceWarnings(dir.sources));
  if (c.isFailed(kSecVisits)) {
    warnings.add(
      'Приёмы периода не загрузились: направление строк взято по текущему '
      'прайсу, а не по снимку приёма — услуга, которую перенесли в другое '
      'направление, посчитана в новом.',
    );
  } else if (c.isPartial(kSecVisits)) {
    warnings.add(
      'Приёмы периода прочитаны не все: у части строк направление взято по '
      'текущему прайсу, а не по снимку приёма.',
    );
  }

  // Доли операций — от новых к старым, как в расшифровке остальных
  // разрезов; строка разреза — в порядке первого появления.
  final groups = <String, List<LedgerOperation>>{};
  for (final o in l.operations) {
    if (!_incomeTypes.contains(o.type) || !_byStaff(o, staff)) continue;
    for (final p in dir.portions(o)) {
      (groups[p.key] ??= <LedgerOperation>[]).add(p.op);
    }
  }
  final sums = <String, OpSums>{
    for (final e in groups.entries) e.key: OpSums.of(e.value),
  };
  // База долей — всё начисленное разреза, вместе с остатками («Без
  // направления», «Не разложено»): та же база, что у «Итого» и у полос
  // графика.
  final totalAccrued = sums.values.fold<num>(0, (s, x) => s + x.accrued);
  final abc = (accF || accP)
      ? const <String, ReportText>{}
      : abcClasses(<String, num>{
          for (final e in sums.entries)
            if (isDirectionKey(e.key)) e.key: e.value.accrued,
        });
  final order = orderDirectionKeys(
    groups.keys,
    accrued: (k) => sums[k]!.accrued,
    label: dir.labelOf,
  );
  for (final key in order) {
    final s = sums[key]!;
    // «Возвраты без разбивки» — остаток возвратов: начислений в нём не
    // бывает по устройству разреза (см. «По услугам»).
    final rest = key == kDirRefundsKey;
    final accrued = _foundOr(accF, accP && !rest, s.accrued, s.accrualOps);
    final refunds = _foundOr(refF, refP, s.refunds, s.refundOps);
    final label = dir.labelOf(key);
    rows.add(
      ReportRow(
        id: key,
        values: <String, Object?>{
          'name': label,
          'qty': accrued == null ? null : s.qty,
          'accrued': accrued,
          // Доля по части операций не ограничена ни в какую сторону.
          'share': (accrued == null || accP || totalAccrued == 0)
              ? null
              : accrued / totalAccrued * 100,
          'refunds': refunds,
          'net': (accrued == null || refunds == null || accP || refP)
              ? null
              : accrued - refunds,
          'abc': abc[key],
        },
        drill: _drillOf(label, groups[key]!),
      ),
    );
  }
  if (accP) derived.addAll(const <String>['доли начисленного', 'группы ABC']);
  if (accP || refP) derived.add('«за вычетом возвратов»');
  notes.addAll(<String>[
    'Направление строки — снимок, записанный в приёме при регистрации (у '
        'посещения из нескольких услуг — у каждой услуги свой); где снимка '
        'нет (оплата в кассе без приёма, приём за другой период), — '
        'направление услуги в текущем прайсе «Направления и услуги».',
    'Строки, которые не направление, не прячутся: «$kDirNoneLabel» — '
        'услуги прайса, которым направление не назначено (назначьте его в '
        '«Направления и услуги»); «$kDirCustomLabel» — строки со своей '
        'ценой, не из прайса; «$kDirMissingLabel» — ссылка на услугу, '
        'которой нет в прайсе клиники; «Не разложено» — сумма чека не '
        'равна сумме его строк.',
    'Поступления по направлениям не раскладываются: оплата долга не '
        'привязана к строкам прайса. Возврат части чека, все строки '
        'которого из одного направления, отнесён к нему; остальные '
        'частичные возвраты и возвраты оплат долга — строкой '
        '«$kDirRefundsLabel».',
    'Итоги «Начислено» и «Возвраты» равны итогам разреза «По дням»: каждая '
        'строка чека — ровно в одной строке разреза.',
    'Группа ABC — вклад направления в начисленное нарастающим итогом от '
        'крупных к мелким: A — первые 80 %, B — следующие 15 %, C — '
        'остальное. Строки, которые не направление, класса не получают.',
  ]);
  return (columns: columns, emptyText: 'За период начислений и возвратов нет');
}

// ─────────────────────────────────────────────────────────────────────────────
// 2. Расходы
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _expenseSections = <String>{kSecExpenses};

Iterable<LedgerOperation> _expenseOps(ReportContext ctx) =>
    ctx.ledger.operations.where((o) => o.type == LedgerOpType.expense);

final ReportDefinition kReportExpenses = ReportDefinition(
  id: 'expenses',
  number: 2,
  title: 'Расходы',
  description:
      'Расходы кассы по статьям, по дням или списком. Сторнированные видны '
      'отдельно и в итоги не входят.',
  group: kReportGroupMoney,
  sections: _expenseSections,
  filtersOf: (ctx) => <ReportFilter>[
    const ReportFilter(
      key: 'view',
      label: 'Разрез',
      defaultValue: 'category',
      options: <ReportFilterOption>[
        ReportFilterOption('category', 'По статьям'),
        ReportFilterOption('day', 'По дням'),
        ReportFilterOption('list', 'Списком'),
      ],
    ),
    ReportFilter(
      key: 'method',
      label: 'Способ',
      options: _methodOptions(_expenseOps(ctx)),
    ),
    _staffFilter(ctx, _expenseOps(ctx)),
  ],
  build: _buildExpenses,
);

ReportData _buildExpenses(ReportContext ctx, Map<String, String?> f) {
  final c = ctx.completeness;
  final view = f['view'] ?? 'category';
  final method = f['method'];
  final staff = f['staff'];
  final failed = c.isFailed(kSecExpenses);
  final partial = _anyPartial(c, _expenseSections);
  final ops = <LedgerOperation>[
    for (final o in _expenseOps(ctx))
      if (_byStaff(o, staff) && (method == null || o.amounts.of(method) != 0))
        o,
  ];
  // Подпись статьи — как её написали впервые («Хозтовары»), той же
  // логикой, что у разреза ledger и у кассы.
  final catLabels = <String, String>{
    for (final b in ctx.ledger.buckets(LedgerGroup.expenseCategory))
      b.key: b.label,
  };
  String catKey(LedgerOperation o) => expenseCategoryKey(o.category ?? '');
  String catLabel(LedgerOperation o) {
    final k = catKey(o);
    if (k == kNoCategoryKey) return kNoCategoryLabel;
    return catLabels[k] ?? o.category!.trim();
  }

  final rows = <ReportRow>[];
  late final List<ReportColumn> cols;
  if (view == 'list') {
    cols = const <ReportColumn>[
      ReportColumn('day', 'День', type: ReportValueType.date),
      ReportColumn('category', 'Статья', groupable: true, primary: true),
      ReportColumn('note', 'Описание', width: 24),
      ReportColumn('method', 'Способ', groupable: true),
      ReportColumn(
        'amount',
        'Сумма, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      ReportColumn('staff', 'Провёл', groupable: true),
      ReportColumn('shift', 'Смена', groupable: true, width: 22),
    ];
    for (final o in ops) {
      rows.add(
        ReportRow(
          id: o.docId,
          values: <String, Object?>{
            'day': o.day,
            'category': catLabel(o),
            'note': o.note,
            'method': o.methodLabel,
            'amount': o.amount,
            'staff': ctx.staffName(o.by),
            'shift': _shiftName(ctx, o.shiftId),
          },
          voided: o.voided,
          voidReason: o.voidReason,
          marks: opMarks(o, ctx),
          search: o.voidReason ?? '',
          drill: _drillOf(catLabel(o), <LedgerOperation>[o]),
        ),
      );
    }
  } else {
    final byCategory = view == 'category';
    cols = <ReportColumn>[
      byCategory
          ? const ReportColumn('name', 'Статья', primary: true)
          : const ReportColumn(
              'name',
              'День',
              type: ReportValueType.date,
              primary: true,
            ),
      const ReportColumn(
        'amount',
        'Расходы, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      const ReportColumn(
        'cash',
        'наличными, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      const ReportColumn(
        'noncash',
        'безналичными, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      const ReportColumn(
        'count',
        'Операций',
        type: ReportValueType.number,
        summable: true,
      ),
      const ReportColumn(
        'voided',
        'Сторнировано (не в итогах), сом',
        type: ReportValueType.money,
        summable: true,
        width: 18,
      ),
      if (!byCategory) ...dayGroupColumns(ctx.range),
    ];
    final groups = <String, List<LedgerOperation>>{};
    final labels = <String, String>{};
    // От старых к новым — подпись группы как её написали впервые.
    for (final o in ops.reversed) {
      final k = byCategory ? catKey(o) : o.day;
      (groups[k] ??= <LedgerOperation>[]).add(o);
      labels.putIfAbsent(k, () => byCategory ? catLabel(o) : o.day);
    }
    // Статьи — крупные сверху; дни — по порядку календаря.
    final entries = groups.entries.toList();
    if (byCategory) {
      num spent(List<LedgerOperation> ops) => ops
          .where((o) => o.counts)
          .fold<num>(0, (s, o) => s + o.effectiveAmount);
      entries.sort((a, b) => spent(b.value).compareTo(spent(a.value)));
    } else {
      entries.sort((a, b) => a.key.compareTo(b.key));
    }
    for (final e in entries) {
      final s = OpSums.of(e.value);
      final cash = s.expensesBy.cash;
      // Раздел прочитан не весь: у статьи (дня), где не нашлось ни одного
      // действующего расхода, сумма и счёт — «—», а не 0 (см. _foundOr);
      // «наличными», «безналичными» и «Операций» — разбивка найденного и
      // идут за суммой. «Сторнировано» — свой вид: не нашлось погашенных —
      // «—». Раньше при неполном разделе статья из одного погашенного
      // расхода показывала «Расходы 0, операций 0».
      final amount = _foundOr(failed, partial, s.expenses, s.expenseOps);
      rows.add(
        ReportRow(
          id: e.key,
          values: <String, Object?>{
            'name': labels[e.key],
            'amount': amount,
            'cash': amount == null ? null : cash,
            'noncash': amount == null ? null : s.expenses - cash,
            'count': amount == null ? null : s.ops - s.voided,
            'voided': _foundOr(failed, partial, s.voidedAmount, s.voided),
            if (!byCategory) ...dayGroupValues(e.key, ctx.range),
          },
          drill: _drillOf(
            byCategory ? labels[e.key]! : reportDate(e.key),
            e.value.reversed.toList(),
          ),
        ),
      );
    }
  }
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: _warningsFor(ctx, _expenseSections),
    failedSections: _failedLabels(c, _expenseSections),
    notes: const <String>[
      'Сторнированный (погашенный) расход остаётся в отчёте, но в итоги не '
          'входит: деньги по нему не тратились.',
      'Выплаты процента врачам проводятся расходом кассы и входят сюда.',
    ],
    emptyText: 'За период расходов нет',
    partialColumns: _partialCols(c, const <String, List<String>>{
      'amount': <String>[kSecExpenses],
      'cash': <String>[kSecExpenses],
      'noncash': <String>[kSecExpenses],
      'count': <String>[kSecExpenses],
      'voided': <String>[kSecExpenses],
    }),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 3. Движение денежных средств
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _cashflowSections = <String>{
  kSecPayments,
  kSecRefunds,
  kSecExpenses,
  kSecWithdrawals,
  kSecAdjustments,
};

/// Пометка строки отчётов 3 и 4, где часть сумм — «—» из-за неполных данных
/// (потолок выборки, нечитаемые документы), а не из-за сбоя раздела.
const String kFlowPartialMark = 'данные неполные: «—» — не посчитано, не 0';

/// Колонки движения денег — общие для отчётов 3 и 4.
///
/// НЕПОЛНЫЕ ДАННЫЕ. Раньше суммы строки обнулялись только при СБОЕ раздела.
/// При усечённом разделе (прочитана часть документов периода) у смены, чьи
/// платежи не попали в выборку, кассовый отчёт писал «Поступило 0» и
/// «Движение 0», а отчёт 5 для той же смены — «—»: два отчёта о разном.
/// Теперь при неполном разделе:
///  * сумма одного вида (поступило, возвраты, расходы, изъятия, внесения) —
///    найденное («не меньше», предупреждение отчёта), если в строке нашлась
///    хоть одна операция этого вида, и «—», если не нашлось ни одной: её
///    операции могли не попасть в выборку;
///  * величины со знаком (корректировки, поправки закрытых смен, сальдо /
///    движение) — «—» всегда: по части операций они не ограничены ни снизу,
///    ни сверху, и «не меньше» было бы неправдой.
/// Итог колонки — по известным строкам, с «не менее», если в колонке есть
/// «—»; сальдо со «—» во всех строках — «—» и в итоге.
class _Flow {
  num received = 0;
  num refunds = 0;
  num expenses = 0;
  num withdrawals = 0;
  num deposits = 0;
  num corrections = 0;
  num postClose = 0;
  bool any = false;

  /// Сколько операций каждого вида нашлось в строке (без погашенных).
  int _receivedOps = 0;
  int _refundOps = 0;
  int _expenseOps = 0;
  int _withdrawalOps = 0;
  int _depositOps = 0;

  /// Добавляет [amount] операции [o] (уже доля одного способа или целиком).
  void add(LedgerOperation o, num amount, ReportContext ctx) {
    if (!o.counts) return;
    switch (o.type) {
      case LedgerOpType.sale:
      case LedgerOpType.debtPayment:
        received += amount;
        _receivedOps++;
      case LedgerOpType.refund:
        refunds += amount;
        _refundOps++;
      case LedgerOpType.expense:
        expenses += amount;
        _expenseOps++;
      case LedgerOpType.withdrawal:
        withdrawals += amount;
        _withdrawalOps++;
      case LedgerOpType.deposit:
        deposits += amount;
        _depositOps++;
      case LedgerOpType.correctionIn:
      case LedgerOpType.correctionOut:
        final signed = o.type == LedgerOpType.correctionIn ? amount : -amount;
        if (ctx.isPostClose(o)) {
          postClose += signed;
        } else {
          corrections += signed;
        }
      case LedgerOpType.invoice:
        return;
    }
    any = true;
  }

  /// Сальдо — та же арифметика, что ожидаемый остаток смены
  /// (`expectedCashOf`) без остатка на начало. Поправки закрытых смен в
  /// сальдо НЕ входят: они не двигают деньги периода, а объясняют
  /// расхождение уже закрытой смены (так же их не берёт и касса).
  num get saldo =>
      received - refunds - expenses - withdrawals + deposits + corrections;

  Map<String, Object?> values(LedgerCompleteness c) {
    // Сумма одного вида: сбой — «—»; неполный раздел и ни одной найденной
    // операции — «—»; иначе найденное.
    num? sum(String section, num v, int found) =>
        c.isFailed(section) || (c.isPartial(section) && found == 0) ? null : v;
    // Величина со знаком: любой неполный или упавший раздел — «—».
    bool unknown(String section) => c.isFailed(section) || c.isPartial(section);
    final adjU = unknown(kSecAdjustments);
    return <String, Object?>{
      'received': sum(kSecPayments, received, _receivedOps),
      'refunds': sum(kSecRefunds, refunds, _refundOps),
      'expenses': sum(kSecExpenses, expenses, _expenseOps),
      'withdrawals': sum(kSecWithdrawals, withdrawals, _withdrawalOps),
      'deposits': sum(kSecAdjustments, deposits, _depositOps),
      'corrections': adjU ? null : corrections,
      'saldo': _cashflowSections.any(unknown) ? null : saldo,
      'postClose': adjU ? null : postClose,
    };
  }

  /// Есть ли в [values] «—» из-за НЕПОЛНОТЫ (не сбоя) раздела — повод для
  /// [kFlowPartialMark]. При сбое раздела отчёт уже говорит «не
  /// загрузились», и пометка на каждой строке была бы повтором.
  static bool partialUnknown(LedgerCompleteness c) =>
      _cashflowSections.any((s) => !c.isFailed(s) && c.isPartial(s));
}

/// Колонки отчётов 3 и 4 — по разделам, для [ReportData.partialColumns].
const Map<String, List<String>> _flowColumnSections = <String, List<String>>{
  'received': <String>[kSecPayments],
  'refunds': <String>[kSecRefunds],
  'expenses': <String>[kSecExpenses],
  'withdrawals': <String>[kSecWithdrawals],
  'deposits': <String>[kSecAdjustments],
};

/// Предупреждение отчётов 3 и 4 о сальдо по неполным данным — словами, чего
/// нет и почему это не ноль.
List<String> _flowPartialWarnings(LedgerCompleteness c) => <String>[
  if (_Flow.partialUnknown(c))
    'Платежи, возвраты, расходы, изъятия или внесения прочитаны не все. '
        'Сальдо (движение) по строкам не посчитано: по части операций оно '
        'могло бы оказаться и больше, и меньше — поэтому «—», а не число. '
        'Поступления, возвраты, расходы, изъятия и внесения строки и их '
        'итоги — не меньше показанных; «—» у них — в строке не нашлось ни '
        'одной такой операции, хотя они могли быть.',
  if (!c.isFailed(kSecAdjustments) && c.isPartial(kSecAdjustments))
    'Корректировки и поправки закрытых смен прочитаны не все — поэтому «—», '
        'а не число.',
];

/// Подсказка к итогу «Движение наличных за период» по неполным данным —
/// так же, как карточка «Финансов»: число по прочитанной части, может
/// измениться в любую сторону.
String? _cashMovementHint(ReportContext ctx) =>
    ctx.ledger.isPartial(LedgerMetric.cashMovement)
    ? 'по неполным данным — может измениться'
    : null;

String? _joinHints(List<String> parts) =>
    parts.isEmpty ? null : parts.join(' · ');

/// Подсказка к счётчику сводки, посчитанному по неполным данным: найденное
/// — «не менее». Едет в выгрузку и подсказку; на экране то же говорит
/// [ReportFigure.partial] у самого числа.
const String kLowerBoundHint = 'не менее: данные прочитаны не все';

String? _lowerBoundHint(ReportContext ctx, LedgerMetric m) =>
    ctx.ledger.isPartial(m) ? kLowerBoundHint : null;

/// Подсказка к средней или доле сводки, посчитанной по неполным данным: по
/// части операций она может сдвинуться в любую сторону — «не менее» было
/// бы неправдой.
const String _kPartialRatioHint =
    'по неполным данным — может измениться в любую сторону';

const List<ReportColumn> _flowColumns = <ReportColumn>[
  ReportColumn(
    'received',
    'Поступило, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'refunds',
    'Возвраты, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'expenses',
    'Расходы, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'withdrawals',
    'Изъятия, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'deposits',
    'Внесения, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'corrections',
    'Корректировки, сом',
    type: ReportValueType.money,
    summable: true,
    signed: true,
  ),
];

const ReportColumn _postCloseColumn = ReportColumn(
  'postClose',
  'Поправки закрытых смен (справочно), сом',
  type: ReportValueType.money,
  summable: true,
  signed: true,
  width: 18,
);

final ReportDefinition kReportCashflow = ReportDefinition(
  id: 'cashflow',
  number: 3,
  title: 'Движение денежных средств',
  description:
      'По способам оплаты или по дням: поступления, возвраты, расходы, '
      'изъятия, внесения, корректировки и сальдо.',
  group: kReportGroupMoney,
  sections: _cashflowSections,
  filtersOf: (ctx) => <ReportFilter>[
    const ReportFilter(
      key: 'view',
      label: 'Разрез',
      defaultValue: 'method',
      options: <ReportFilterOption>[
        ReportFilterOption('method', 'По способам'),
        ReportFilterOption('day', 'По дням'),
        ReportFilterOption('methodDay', 'Способ × день'),
      ],
    ),
    ReportFilter(
      key: 'method',
      label: 'Способ',
      options: _methodOptions(ctx.ledger.operations),
      visibleWhen: (v) => v['view'] == 'day',
    ),
    _staffFilter(ctx, ctx.ledger.operations, label: 'Провёл'),
  ],
  build: _buildCashflow,
);

ReportData _buildCashflow(ReportContext ctx, Map<String, String?> f) {
  final l = ctx.ledger;
  final c = ctx.completeness;
  final view = f['view'] ?? 'method';
  final staff = f['staff'];
  final rows = <ReportRow>[];
  final partialMarks = <String>[if (_Flow.partialUnknown(c)) kFlowPartialMark];
  late final List<ReportColumn> cols;
  if (view == 'methodDay') {
    // Способ × день: доля каждой операции в каждом способе за её день —
    // смешанная оплата делится по способам, а не входит в обе строки
    // целиком, поэтому подытог по дню равен строке отчёта «по дням».
    final cells = <String, List<LedgerOperation>>{};
    final keys = <String, (String, String)>{};
    for (final m in <String>[...kPayMethods, kPayUnknownMethod]) {
      for (final o in l.drill(LedgerGroup.method, m).operations) {
        if (o.type == LedgerOpType.invoice || !_byStaff(o, staff)) continue;
        final k = '$m|${o.day}';
        (cells[k] ??= <LedgerOperation>[]).add(o);
        keys[k] = (m, o.day);
      }
    }
    cols = <ReportColumn>[
      const ReportColumn('name', 'Способ', primary: true, groupable: true),
      const ReportColumn(
        'day',
        'День',
        type: ReportValueType.date,
        groupable: true,
      ),
      ..._flowColumns,
      const ReportColumn(
        'saldo',
        'Сальдо, сом',
        type: ReportValueType.money,
        summable: true,
        signed: true,
      ),
      _postCloseColumn,
      _channelCol,
      ...dayGroupColumns(l.range),
    ];
    final order = cells.keys.toList()
      ..sort((a, b) {
        final x = keys[a]!, y = keys[b]!;
        final d = x.$2.compareTo(y.$2);
        if (d != 0) return d;
        return _methodOrder(x.$1).compareTo(_methodOrder(y.$1));
      });
    for (final k in order) {
      final (m, day) = keys[k]!;
      final flow = _Flow();
      for (final o in cells[k]!) {
        flow.add(o, o.effectiveAmount, ctx);
      }
      rows.add(
        ReportRow(
          id: k,
          values: <String, Object?>{
            'name': ReportText(_methodLabel(m), sortKey: '${_methodOrder(m)}'),
            'day': day,
            ...flow.values(c),
            'channel': channelOf(m),
            ...dayGroupValues(day, l.range),
          },
          marks: partialMarks,
          drill: _drillOf('${_methodLabel(m)} · ${reportDate(day)}', cells[k]!),
        ),
      );
    }
  } else if (view == 'day') {
    final method = f['method'];
    // Фильтр способа берёт только долю операции в этом способе: у смешанной
    // оплаты — её наличную часть, а не весь чек.
    final source = method == null
        ? l.operations
        : l.drill(LedgerGroup.method, method).operations;
    final byDay = <String, List<LedgerOperation>>{};
    for (final o in source) {
      if (o.type == LedgerOpType.invoice || !_byStaff(o, staff)) continue;
      (byDay[o.day] ??= <LedgerOperation>[]).add(o);
    }
    cols = <ReportColumn>[
      const ReportColumn(
        'name',
        'День',
        type: ReportValueType.date,
        primary: true,
      ),
      ..._flowColumns,
      const ReportColumn(
        'saldo',
        'Сальдо, сом',
        type: ReportValueType.money,
        summable: true,
        signed: true,
      ),
      if (method == null)
        const ReportColumn(
          'saldoCash',
          'из него наличными, сом',
          type: ReportValueType.money,
          summable: true,
          signed: true,
        ),
      _postCloseColumn,
      ...dayGroupColumns(l.range),
    ];
    for (final e
        in byDay.entries.toList()..sort((a, b) => a.key.compareTo(b.key))) {
      final all = _Flow();
      final cash = _Flow();
      for (final o in e.value) {
        all.add(o, o.effectiveAmount, ctx);
        cash.add(o, o.effectiveAmounts.cash, ctx);
      }
      final v = all.values(c);
      rows.add(
        ReportRow(
          id: e.key,
          values: <String, Object?>{
            'name': e.key,
            ...v,
            if (method == null)
              'saldoCash': v['saldo'] == null ? null : cash.saldo,
            ...dayGroupValues(e.key, l.range),
          },
          marks: partialMarks,
          drill: _drillOf(reportDate(e.key), e.value),
        ),
      );
    }
  } else {
    final flows = <String, _Flow>{for (final m in kPayMethods) m: _Flow()};
    for (final o in l.operations) {
      if (!_byStaff(o, staff)) continue;
      for (final e in o.effectiveAmounts.toBreakdown().entries) {
        (flows[e.key] ??= _Flow()).add(o, e.value, ctx);
      }
    }
    cols = <ReportColumn>[
      const ReportColumn('name', 'Способ', primary: true),
      ..._flowColumns,
      const ReportColumn(
        'saldo',
        'Сальдо, сом',
        type: ReportValueType.money,
        summable: true,
        signed: true,
      ),
      _postCloseColumn,
      _channelCol,
    ];
    for (final e in flows.entries) {
      // Нераспознанный способ — строкой, только если он был: ноль по нему
      // ничего не говорит.
      if (e.key == kPayUnknownMethod && !e.value.any) continue;
      rows.add(
        ReportRow(
          id: e.key,
          values: <String, Object?>{
            'name': _methodLabel(e.key),
            ...e.value.values(c),
            'channel': channelOf(e.key),
          },
          marks: partialMarks,
          drill: staff == null
              ? () => l.drill(LedgerGroup.method, e.key)
              : _drillOf(_methodLabel(e.key), <LedgerOperation>[
                  for (final o in l.drill(LedgerGroup.method, e.key).operations)
                    if (_byStaff(o, staff)) o,
                ]),
        ),
      );
    }
  }
  final t = ctx.totals;
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: <String>[
      ..._warningsFor(ctx, _cashflowSections),
      ..._flowPartialWarnings(c),
    ],
    failedSections: _failedLabels(c, _cashflowSections),
    partialColumns: _partialCols(c, _flowColumnSections),
    notes: const <String>[
      'Сальдо = поступило − возвраты − расходы − изъятия + внесения ± '
          'корректировки. У наличных это движение денег в ящиках кассы за '
          'период.',
      'Внесения и изъятия — перемещение наличных между ящиком и сейфом или '
          'банком, а не доход и не расход.',
      'Поправки закрытых смен показаны справочно и в сальдо не входят: они '
          'объясняют расхождение уже закрытой смены.',
      'Безналичный остаток (на счёте в банке) системой не ведётся.',
    ],
    summary: <ReportFigure>[
      ReportFigure(
        'Движение наличных за период',
        t.cashMovement,
        signed: true,
        hint: _joinHints(<String>[
          ?_cashMovementHint(ctx),
          if (staff != null) 'по всей клинике, без отбора сотрудника',
        ]),
      ),
      if (ctx.cashOnHandApplies && !ctx.multiClinic)
        ReportFigure(
          'Остаток наличных сейчас',
          t.cashOnHand,
          hint: t.cashOnHand == null
              ? 'не посчитан — открытой смены нет или её данные неполны'
              : ctx.ledger.isPartial(LedgerMetric.cashOnHand)
              ? 'ожидаемый остаток открытой смены — по неполным данным, '
                    'может измениться'
              : 'ожидаемый остаток открытой смены',
        ),
    ],
    emptyText: 'За период движения денег нет',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 4. Кассовый отчёт
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _cashbookSections = <String>{
  kSecPayments,
  kSecRefunds,
  kSecExpenses,
  kSecWithdrawals,
  kSecAdjustments,
  kSecShifts,
  kSecPostClose,
};

const List<ReportColumn> _cashFlowColumns = <ReportColumn>[
  ReportColumn(
    'received',
    'Приход, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'refunds',
    'Возвраты, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'expenses',
    'Расходы, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'withdrawals',
    'Изъятия, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'deposits',
    'Внесения, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'corrections',
    'Корректировки, сом',
    type: ReportValueType.money,
    summable: true,
    signed: true,
  ),
  ReportColumn(
    'saldo',
    'Движение, сом',
    type: ReportValueType.money,
    summable: true,
    signed: true,
  ),
];

final ReportDefinition kReportCashbook = ReportDefinition(
  id: 'cashbook',
  number: 4,
  title: 'Кассовый отчёт',
  description:
      'Наличные по сменам или по дням: остаток на начало, приход, расход, '
      'остаток на конец, пересчёт и расхождение.',
  group: kReportGroupCash,
  sections: _cashbookSections,
  filtersOf: (ctx) => const <ReportFilter>[
    ReportFilter(
      key: 'view',
      label: 'Разрез',
      defaultValue: 'shift',
      options: <ReportFilterOption>[
        ReportFilterOption('shift', 'По сменам'),
        ReportFilterOption('day', 'По дням'),
      ],
    ),
  ],
  build: _buildCashbook,
);

ReportData _buildCashbook(ReportContext ctx, Map<String, String?> f) {
  final l = ctx.ledger;
  final c = ctx.completeness;
  final view = f['view'] ?? 'shift';
  // Наличная часть каждой операции — тем же разрезом, что «по способам»:
  // у смешанной оплаты в кассовый отчёт идёт только её наличная доля.
  final cashOps = l.drill(LedgerGroup.method, kPayCash).operations;
  final rows = <ReportRow>[];
  final partialMarks = <String>[if (_Flow.partialUnknown(c)) kFlowPartialMark];
  final notes = <String>[
    'Только наличные: карта и перевод через ящик кассы не проходят.',
    'Поправки закрытых смен в движение не входят — они показаны справочно, '
        'тоже только наличные. Поправки картой и переводом — в отчёте 5 '
        '«По каждой смене».',
  ];
  late final List<ReportColumn> cols;

  if (view == 'day') {
    cols = <ReportColumn>[
      const ReportColumn(
        'name',
        'День',
        type: ReportValueType.date,
        primary: true,
      ),
      ..._cashFlowColumns,
      _postCloseColumn,
      ...dayGroupColumns(l.range),
    ];
    final byDay = <String, List<LedgerOperation>>{};
    for (final o in cashOps) {
      (byDay[o.day] ??= <LedgerOperation>[]).add(o);
    }
    for (final e
        in byDay.entries.toList()..sort((a, b) => a.key.compareTo(b.key))) {
      final flow = _Flow();
      for (final o in e.value) {
        flow.add(o, o.effectiveAmount, ctx);
      }
      rows.add(
        ReportRow(
          id: e.key,
          values: <String, Object?>{
            'name': e.key,
            ...flow.values(c),
            ...dayGroupValues(e.key, l.range),
          },
          marks: partialMarks,
          drill: _drillOf('Наличные · ${reportDate(e.key)}', e.value),
        ),
      );
    }
    notes.add(
      'Остаток на начало и конец дня системой не хранится: он есть у смен — '
      'выберите разрез «По сменам».',
    );
  } else {
    cols = const <ReportColumn>[
      ReportColumn('name', 'Смена', primary: true, width: 26),
      ReportColumn('status', 'Статус', groupable: true, width: 11),
      ReportColumn('opening', 'На начало, сом', type: ReportValueType.money),
      ..._cashFlowColumns,
      ReportColumn(
        'closing',
        'На конец (расчёт), сом',
        type: ReportValueType.money,
      ),
      ReportColumn('counted', 'Пересчитано, сом', type: ReportValueType.money),
      ReportColumn(
        'difference',
        'Расхождение, сом',
        type: ReportValueType.money,
        signed: true,
      ),
      _postCloseColumn,
      ReportColumn('openedBy', 'Открыл', groupable: true, groupOnly: true),
      ReportColumn(
        'shiftDay',
        'День открытия',
        type: ReportValueType.date,
        groupable: true,
        groupOnly: true,
      ),
    ];
    final byShift = <String, List<LedgerOperation>>{};
    for (final o in cashOps) {
      (byShift[o.shiftId ?? ''] ??= <LedgerOperation>[]).add(o);
    }
    final lines = <String, ShiftLine>{
      for (final line in l.shiftLines) line.key: line,
    };
    final keys = <String>[
      ...lines.keys,
      for (final k in byShift.keys)
        if (!lines.containsKey(k)) k,
    ];
    final shiftsFailed = c.isFailed(kSecShifts);
    for (final key in keys) {
      final line = lines[key];
      final shift = line?.shift;
      final ops = byShift[key] ?? const <LedgerOperation>[];
      if (shift == null && ops.isEmpty) continue;
      final flow = _Flow();
      for (final o in ops) {
        flow.add(o, o.effectiveAmount, ctx);
      }
      final v = flow.values(c);
      final saldo = v['saldo'] as num?;
      final partial = line?.partial ?? false;
      // Остаток на конец — по ПОЛНЫМ данным денежного потока: при усечённом
      // разделе сальдо — по части операций, и «На конец» = 500 рядом с
      // «Пересчитано 1500» читалось как недостача 1000, которой нет.
      final flowKnown = line?.recomputeKnown ?? false;
      final counted = shift?.countedAmount;
      final stored = line?.storedExpected;
      final label = line?.label ?? _shiftName(ctx, key);
      rows.add(
        ReportRow(
          id: key.isEmpty ? '~none' : key,
          values: <String, Object?>{
            'name': ReportText(
              label,
              sortKey: shift == null
                  ? (key.isEmpty ? '0' : '1$key')
                  : '2${shift.openedAt?.toIso8601String() ?? shift.day}',
            ),
            'status':
                shift?.statusLabel ??
                (key.isEmpty ? 'вне смены' : 'не загружена'),
            'opening': shift?.openingAmount,
            ...v,
            // Остаток на конец — только если вся смена внутри периода и
            // данные полные: иначе часть её операций не загружена, и число
            // было бы правдоподобным и неверным.
            'closing': (shift == null || partial || !flowKnown || saldo == null)
                ? null
                : shift.openingAmount + saldo,
            'counted': counted,
            'difference':
                shift?.difference ??
                ((counted != null && stored != null) ? counted - stored : null),
            // Поправки закрытой смены — все известные (и внесённые уже после
            // конца периода), а не только попавшие в выборку периода по
            // дню внесения: иначе у ноябрьской смены декабрьская поправка
            // не видна вовсе. Не проверены — «—». Только НАЛИЧНЫЕ, как и
            // разрез «По дням»: отчёт — о ящике кассы.
            if (shift != null)
              'postClose': shiftPostCloseOf(line!, c, cashOnly: true),
            'openedBy': shift == null ? null : ctx.staffName(shift.openedBy),
            'shiftDay': shift?.day,
          },
          marks: <String>[
            if (partial) 'смена выходит за период — показаны операции периода',
            if (shift != null && !partial && !flowKnown)
              'остаток на конец не посчитан: данные неполные',
            ...partialMarks,
            ?(line == null
                ? null
                : shiftPostCloseMark(line, c, cashOnly: true)),
            if (shift != null && (shift.isLongOpen(ctx.today) ?? false))
              'открыта дольше суток',
            if (shift == null && key.isNotEmpty)
              'смена не загружена — остатки неизвестны',
          ],
          search: <String?>[
            shift?.differenceReason,
            shift?.openingReason,
          ].whereType<String>().join(' '),
          drill: _drillOf('Наличные · $label', ops),
        ),
      );
    }
    if (shiftsFailed) {
      notes.add(
        'Смены не загрузились: остатки на начало и конец не показаны, '
        'операции сгруппированы по ссылке на смену.',
      );
    }
  }

  final t = ctx.totals;
  final diffsUnknown =
      c.isFailed(kSecShifts) || _anyPartial(c, const <String>[kSecShifts]);
  final closedDiffs = <num>[
    for (final line in l.shiftLines)
      if (line.shift != null &&
          line.shift!.isClosed &&
          line.shift!.difference != null)
        line.shift!.difference!,
  ];
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: <String>[
      ..._warningsFor(ctx, _cashbookSections),
      ..._flowPartialWarnings(c),
    ],
    failedSections: _failedLabels(c, _cashbookSections),
    partialColumns: _partialCols(c, _flowColumnSections),
    notes: notes,
    summary: <ReportFigure>[
      ReportFigure(
        'Движение наличных за период',
        t.cashMovement,
        signed: true,
        hint: _cashMovementHint(ctx),
      ),
      if (ctx.cashOnHandApplies && !ctx.multiClinic)
        ReportFigure(
          'Остаток наличных сейчас',
          t.cashOnHand,
          hint: t.cashOnHand == null
              ? 'не посчитан — открытой смены нет или её данные неполны'
              : ctx.ledger.isPartial(LedgerMetric.cashOnHand)
              ? 'ожидаемый остаток открытой смены — по неполным данным, '
                    'может измениться'
              : 'ожидаемый остаток открытой смены',
        ),
      // Сумма расхождений — со знаком: по части смен она не ограничена ни
      // снизу, ни сверху. Раньше при усечённых сменах здесь стояла сумма
      // прочитанных как точная, а при упавших цифра пропадала молча.
      if (diffsUnknown)
        ReportFigure(
          'Расхождения закрытых смен',
          null,
          signed: true,
          hint: c.isFailed(kSecShifts)
              ? 'не посчитано: смены не загрузились — это НЕ ноль'
              : 'не посчитано: смены прочитаны не все — по части смен сумма '
                    'могла бы быть и больше, и меньше',
        )
      else if (closedDiffs.isNotEmpty)
        ReportFigure(
          'Расхождения закрытых смен',
          closedDiffs.fold<num>(0, (s, d) => s + d),
          signed: true,
          hint: 'недостача — минус, излишек — плюс',
        ),
    ],
    emptyText: 'За период движения наличных нет',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 5. По каждой смене
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _shiftSections = <String>{
  kSecShifts,
  kSecPayments,
  kSecRefunds,
  kSecExpenses,
  kSecWithdrawals,
  kSecAdjustments,
  kSecPostClose,
};

final ReportDefinition kReportShifts = ReportDefinition(
  id: 'shifts',
  number: 5,
  title: 'По каждой смене',
  description:
      'Снимок при закрытии против пересчёта системы, пересчитано кассиром, '
      'недостача или излишек, поправки после закрытия.',
  group: kReportGroupCash,
  sections: _shiftSections,
  filtersOf: (ctx) {
    final openers = <String>{
      for (final l in ctx.ledger.shiftLines)
        if (l.shift?.openedBy != null) l.shift!.openedBy!,
    };
    return <ReportFilter>[
      const ReportFilter(
        key: 'status',
        label: 'Статус',
        options: <ReportFilterOption>[
          ReportFilterOption('open', 'Открытые'),
          ReportFilterOption('closed', 'Закрытые'),
          ReportFilterOption('none', 'Вне смены'),
        ],
      ),
      ReportFilter(
        key: 'staff',
        label: 'Открыл',
        options: <ReportFilterOption>[
          for (final id in openers) ReportFilterOption(id, ctx.staffName(id)),
        ]..sort((a, b) => a.label.compareTo(b.label)),
      ),
    ];
  },
  build: _buildShifts,
);

ReportData _buildShifts(ReportContext ctx, Map<String, String?> f) {
  final l = ctx.ledger;
  final c = ctx.completeness;
  final status = f['status'];
  final staff = f['staff'];
  final payF = c.isFailed(kSecPayments);
  final payPartial = c.isPartial(kSecPayments);
  final cols = <ReportColumn>[
    const ReportColumn('name', 'Смена', primary: true, width: 26),
    const ReportColumn('status', 'Статус', groupable: true, width: 11),
    const ReportColumn('openedBy', 'Открыл', groupable: true),
    ReportColumn('closedBy', 'Закрыл', groupable: true),
    ReportColumn('opening', 'На начало, сом', type: ReportValueType.money),
    ReportColumn(
      'received',
      'Поступило (все способы), сом',
      type: ReportValueType.money,
      summable: true,
      width: 16,
    ),
    ReportColumn(
      'stored',
      'Ожидалось по снимку, сом',
      type: ReportValueType.money,
      width: 16,
    ),
    ReportColumn(
      'recomputed',
      'Пересчёт системы, сом',
      type: ReportValueType.money,
      width: 16,
    ),
    ReportColumn(
      'drift',
      'Пересчёт − снимок, сом',
      type: ReportValueType.money,
      signed: true,
      width: 16,
    ),
    ReportColumn('counted', 'Пересчитано, сом', type: ReportValueType.money),
    ReportColumn(
      'difference',
      'Недостача (−) / излишек (+), сом',
      type: ReportValueType.money,
      signed: true,
      width: 18,
    ),
    ReportColumn(
      'postClose',
      'Поправки после закрытия, сом',
      type: ReportValueType.money,
      signed: true,
      summable: true,
      width: 16,
    ),
    // Только с модулем «ККМ» (см. ReportContext.kkm).
    if (ctx.kkm)
      ReportColumn(
        'fiscalGaps',
        'Без чека ККМ',
        type: ReportValueType.number,
        summable: true,
      ),
    ReportColumn(
      'day',
      'День открытия',
      type: ReportValueType.date,
      groupable: true,
      groupOnly: true,
    ),
    if (_spansWeeks(l.range)) _weekCol,
  ];
  final rows = <ReportRow>[];
  var recomputeUnknown = false;
  for (final line in l.shiftLines) {
    final s = line.shift;
    final kind = s == null ? 'none' : (s.isOpen ? 'open' : 'closed');
    if (status != null && status != kind) continue;
    if (staff != null && s?.openedBy != staff) continue;
    // Платежи прочитаны не все: у смены, по которой не нашлось ни одного
    // платежа, поступления неизвестны («—»), а не 0 — её платежи могли не
    // попасть в выборку. Найденное — «не меньше» (предупреждение отчёта).
    final found = line.bucket?.payments ?? 0;
    final received = (payF || (payPartial && found == 0))
        ? null
        : (line.bucket?.received ?? 0);
    final snapshot = line.snapshot;
    final full = line.fullRecomputed;
    final unknown = s != null && !line.recomputeKnown;
    if (unknown) recomputeUnknown = true;
    // Закрытая смена — по снимку; снимок без ключа fiscal (закрыта без
    // модуля «ККМ») — «—», а не 0 и не старое поле смены: чеков тогда не
    // считали. Смена без снимка — по прежнему полю fiscal_gap_count.
    final fiscal = (s == null || !ctx.kkm)
        ? null
        : (s.isClosed
              ? (snapshot != null ? snapshot.fiscalGapCount : s.fiscalGapCount)
              : full?.fiscalGapCount);
    rows.add(
      ReportRow(
        id: line.key.isEmpty ? '~none' : line.key,
        values: <String, Object?>{
          'name': ReportText(
            line.label,
            sortKey: s == null
                ? (line.key.isEmpty ? '0' : '1${line.key}')
                : '2${s.openedAt?.toIso8601String() ?? s.day}',
          ),
          'status':
              s?.statusLabel ??
              (line.key.isEmpty ? 'вне смены' : 'не загружена'),
          'openedBy': s == null ? null : ctx.staffName(s.openedBy),
          'closedBy': (s == null || s.closedBy == null)
              ? null
              : ctx.staffName(s.closedBy),
          'opening': s?.openingAmount,
          'received': received,
          'stored': line.storedExpected,
          'recomputed': full?.expectedCash,
          'drift': line.drift,
          'counted': s?.countedAmount,
          'difference': s?.difference,
          'postClose': shiftPostCloseOf(line, c),
          if (ctx.kkm) 'fiscalGaps': fiscal,
          'day': s?.day,
          if (_spansWeeks(l.range))
            'week': s == null ? null : reportWeekOf(s.day, l.range),
        },
        marks: <String>[
          if (line.partial) 'выходит за период — пересчёт неполон',
          if (unknown) kShiftRecomputeUnknownMark,
          if (line.hasDrift) 'пересчёт не сходится со снимком',
          if (s != null && (s.isLongOpen(ctx.today) ?? false))
            'открыта дольше суток',
          if (s != null && s.isClosed && line.snapshot == null)
            'закрыта до появления снимка',
          if (s?.differenceReason != null)
            'причина расхождения: ${s!.differenceReason}',
          ?shiftPostCloseMark(line, c),
        ],
        search: s?.openingReason ?? '',
        drill: () => l.drill(LedgerGroup.shift, line.key),
      ),
    );
  }
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: <String>[
      ..._warningsFor(ctx, _shiftSections),
      if (recomputeUnknown)
        'Пересчёт системы не посчитан: платежи, возвраты, расходы, изъятия, '
            'корректировки или смены загружены не полностью. Сверка со '
            'снимком не проверена — это не значит, что расхождений нет.',
    ],
    failedSections: _failedLabels(c, _shiftSections),
    // Платежи прочитаны не все — «Итого» «Поступило» «не менее», даже если у
    // каждой смены нашёлся платёж. Раньше отчёт 5 этот столбец не помечал и
    // печатал «2 700» точным, а отчёт 4 по тем же данным — «не менее 2 700».
    // Усечённые смены отдельно не нужны: платежи недочитанной смены уходят в
    // строку «не загружена», где «Поступило» и так «не менее» или «—».
    partialColumns: _partialCols(c, const <String, List<String>>{
      'received': <String>[kSecPayments],
    }),
    notes: const <String>[
      '«Ожидалось по снимку» — что касса записала при закрытии; «Пересчёт '
          'системы» — то же по сегодняшним документам. Разница — повод '
          'разобраться: поздняя правка или сторно после закрытия.',
      'Поправки после закрытия смену не меняют: закрытая смена неизменна, '
          'исправление видно отдельной операцией. Здесь — все способы '
          '(наличные, карта, перевод).',
    ],
    emptyText: 'За период смен нет',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 6. По способам оплаты
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _methodSections = <String>{kSecPayments, kSecRefunds};

final ReportDefinition kReportMethods = ReportDefinition(
  id: 'methods',
  number: 6,
  title: 'По способам оплаты',
  description:
      'Наличные, карта, перевод: поступления, возвраты, чистыми и доля '
      'каждого способа — итогом, по видам операций или по дням.',
  group: kReportGroupMoney,
  sections: _methodSections,
  filtersOf: (ctx) => <ReportFilter>[
    const ReportFilter(
      key: 'view',
      label: 'Разрез',
      defaultValue: 'method',
      options: <ReportFilterOption>[
        ReportFilterOption('method', 'По способам'),
        ReportFilterOption('type', 'Способ × вид операции'),
        ReportFilterOption('day', 'Способ × день'),
      ],
    ),
    const ReportFilter(
      key: 'type',
      label: 'Вид операции',
      options: _moneyTypeOptions,
    ),
    _staffFilter(
      ctx,
      ctx.ledger.operations.where(
        (o) => o.isIncome || o.type == LedgerOpType.refund,
      ),
      label: 'Кассир',
    ),
  ],
  build: _buildMethods,
);

/// Виды денежных операций для отбора «Вид операции» в разрезах по
/// способам: деньги пришли (оплата, оплата долга) или ушли (возврат).
const List<ReportFilterOption> _moneyTypeOptions = <ReportFilterOption>[
  ReportFilterOption('sale', 'Оплаты'),
  ReportFilterOption('debt', 'Оплаты долгов'),
  ReportFilterOption('refund', 'Возвраты'),
];

/// Подходит ли операция под отбор «Вид операции» [type] (`null` — любые
/// поступления и возвраты).
bool _moneyTypeOk(LedgerOperation o, String? type) => switch (type) {
  'sale' => o.type == LedgerOpType.sale,
  'debt' => o.type == LedgerOpType.debtPayment,
  'refund' => o.type == LedgerOpType.refund,
  _ => o.isIncome || o.type == LedgerOpType.refund,
};

ReportData _buildMethods(ReportContext ctx, Map<String, String?> f) {
  final l = ctx.ledger;
  final c = ctx.completeness;
  final view = f['view'] ?? 'method';
  final type = f['type'];
  final staff = f['staff'];
  final payF = c.isFailed(kSecPayments);
  final refF = c.isFailed(kSecRefunds);
  final payP = _anyPartial(c, const <String>[kSecPayments]);
  final refP = _anyPartial(c, const <String>[kSecRefunds]);
  // Отбор «Вид операции»: колонки другого вида НЕ ПРИМЕНИМЫ (пустая
  // ячейка), а не нулевые — «Возвраты: 0» при отборе «Оплаты» читалось бы
  // как «возвратов не было».
  final showIn = type != 'refund';
  final showOut = type == null || type == 'refund';
  final pair = view != 'method';
  final cols = <ReportColumn>[
    ReportColumn('name', 'Способ', primary: true, groupable: pair),
    if (view == 'type')
      const ReportColumn('kind', 'Вид операции', groupable: true, width: 14),
    if (view == 'day')
      const ReportColumn(
        'day',
        'День',
        type: ReportValueType.date,
        groupable: true,
      ),
    if (showIn) ...const <ReportColumn>[
      ReportColumn(
        'received',
        'Поступило, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      ReportColumn('checks', 'Платежей', type: ReportValueType.number),
    ],
    if (showOut)
      const ReportColumn(
        'refunds',
        'Возвраты, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    ReportColumn(
      'net',
      'Чистыми, сом',
      type: ReportValueType.money,
      summable: true,
      signed: view == 'type' || type == 'refund',
    ),
    if (showIn)
      const ReportColumn(
        'share',
        'Доля поступлений',
        type: ReportValueType.percent,
      ),
    _channelCol,
    if (view == 'day') ...dayGroupColumns(l.range),
  ];
  final keys = <String>[
    ...kPayMethods,
    for (final b in l.buckets(LedgerGroup.method))
      if (!kPayMethods.contains(b.key)) b.key,
  ];
  // Доли операций по способам — тем же разрезом ledger: смешанная оплата
  // делится по способам, и строка «Наличные» берёт только её наличную часть.
  final opsBy = <String, List<LedgerOperation>>{
    for (final k in keys)
      k: <LedgerOperation>[
        for (final o in l.drill(LedgerGroup.method, k).operations)
          if (_moneyTypeOk(o, type) && _byStaff(o, staff)) o,
      ],
  };
  final totalReceived = opsBy.values.fold<num>(
    0,
    (s, ops) => s + OpSums.of(ops).received,
  );

  Map<String, Object?> moneyValues(OpSums s) {
    // «Поступило» — тем же правилом, что отчёт 3 (_Flow.values) и отчёт 5:
    // платежи прочитаны не все и у способа (дня) не нашлось ни одного
    // платежа — «—», а не 0. Раньше здесь «—» было только при СБОЕ
    // раздела, и способ × день из одного возврата при усечённых платежах
    // показывал «Поступило 0», а отчёт 3 о том же дне — «—».
    final received = _foundOr(payF, payP, s.received, s.checks);
    final refunds = _foundOr(refF, refP, s.refunds, s.refundOps);
    return <String, Object?>{
      if (showIn) 'received': received,
      // «Платежей» — счёт найденных платежей, идёт за «Поступило».
      if (showIn) 'checks': received == null ? null : s.checks,
      if (showOut) 'refunds': refunds,
      // «Чистыми» — разность (или −возвраты): по неполным данным она не
      // ограничена снизу, а «Итого» со «—» в части строк сказало бы «не
      // менее» — неправду. Поэтому при неполном вычитаемом или
      // уменьшаемом разделе — «—» во всех строках, как сальдо отчёта 3.
      'net': switch ((showIn, showOut)) {
        (true, true) =>
          (received == null || refunds == null || payP || refP)
              ? null
              : received - refunds,
        (true, false) => received,
        _ => (refunds == null || refP) ? null : -refunds,
      },
      // Доля по части платежей не ограничена ни в какую сторону.
      if (showIn)
        'share': (received == null || payP || totalReceived == 0)
            ? null
            : received / totalReceived * 100,
    };
  }

  final rows = <ReportRow>[];
  for (final k in keys) {
    final ops = opsBy[k]!;
    final label = _methodLabel(k);
    if (view == 'method') {
      final s = OpSums.of(ops);
      if (!kPayMethods.contains(k) && s.ops == 0) continue;
      rows.add(
        ReportRow(
          id: k,
          values: <String, Object?>{
            'name': label,
            ...moneyValues(s),
            'channel': channelOf(k),
          },
          drill: _drillOf(label, ops),
        ),
      );
      continue;
    }
    // Пары «способ × вид» и «способ × день»: каждая доля операции — ровно в
    // одной паре, поэтому подытоги по способу и по виду (дню) складываются
    // без двойного счёта.
    final cells = <String, List<LedgerOperation>>{};
    for (final o in ops) {
      final cell = view == 'type' ? o.type.name : o.day;
      (cells[cell] ??= <LedgerOperation>[]).add(o);
    }
    // «По видам»: пара способа и вида, чей раздел не загрузился (или
    // прочитан не весь, а операций вида у способа не нашлось), — строкой с
    // «—», а не отсутствием строки. Раньше строк у таких пар не было, графа
    // не применялась ни к одной строке, и «Итого», выгрузка и закреплённый
    // итог телефона печатали «Возвраты 0» при упавших возвратах («Поступило
    // 0» — при упавших платежах), а расходящиеся полосы рядом — «—».
    // Разрез «По способам» так уже делал (_foundOr).
    final missing = <String>{};
    if (view == 'type' && kPayMethods.contains(k)) {
      for (final t in <LedgerOpType>[
        if (type == null || type == 'sale') LedgerOpType.sale,
        if (type == null || type == 'debt') LedgerOpType.debtPayment,
        if (showOut) LedgerOpType.refund,
      ]) {
        if (cells.containsKey(t.name)) continue;
        final refund = t == LedgerOpType.refund;
        final failed = refund ? refF : payF;
        final partial = refund ? refP : payP;
        if (!failed && !partial) continue;
        missing.add(t.name);
        cells[t.name] = <LedgerOperation>[];
      }
    }
    // Виды — в порядке перечисления (оплата, оплата долга, возврат), дни —
    // по календарю.
    int typeIndex(String name) =>
        LedgerOpType.values.firstWhere((t) => t.name == name).index;
    final order = cells.keys.toList()
      ..sort(
        (a, b) => view == 'type'
            ? typeIndex(a).compareTo(typeIndex(b))
            : a.compareTo(b),
      );
    for (final cell in order) {
      final cellOps = cells[cell]!;
      final s = OpSums.of(cellOps);
      final opType = view == 'type'
          ? LedgerOpType.values.firstWhere((t) => t.name == cell)
          : null;
      final cellLabel = opType == null
          ? reportDate(cell)
          : kLedgerOpTypeLabels[opType]!;
      if (missing.contains(cell)) {
        final refund = opType == LedgerOpType.refund;
        final failed = refund ? refF : payF;
        rows.add(
          ReportRow(
            id: '$k|$cell',
            values: <String, Object?>{
              'name': ReportText(label, sortKey: '${_methodOrder(k)}'),
              'kind': ReportText(cellLabel, sortKey: '${opType!.index}'),
              if (refund)
                'refunds': null
              else ...<String, Object?>{
                'received': null,
                'checks': null,
                'share': null,
              },
              'net': null,
              'channel': channelOf(k),
            },
            marks: <String>[
              failed
                  ? 'раздел не загрузился — сумма неизвестна, это не ноль'
                  : 'прочитано не всё — операции этого вида могли не попасть '
                        'в выборку',
            ],
          ),
        );
        continue;
      }
      // У пары «Наличные × Возврат» нет графы «Поступило»: неприменимо, а не 0.
      final v = moneyValues(s);
      if (opType == LedgerOpType.refund) {
        v
          ..remove('received')
          ..remove('checks')
          ..remove('share');
      } else if (opType != null) {
        v.remove('refunds');
      }
      rows.add(
        ReportRow(
          id: '$k|$cell',
          values: <String, Object?>{
            'name': ReportText(label, sortKey: '${_methodOrder(k)}'),
            if (opType != null)
              'kind': ReportText(cellLabel, sortKey: '${opType.index}'),
            if (opType == null) 'day': cell,
            ...v,
            'channel': channelOf(k),
            if (opType == null) ...dayGroupValues(cell, l.range),
          },
          drill: _drillOf('$label · $cellLabel', cellOps),
        ),
      );
    }
  }
  final t = ctx.totals;
  final derived = <String>[
    if (showIn && payP) 'доли поступлений',
    if ((showOut && refP) || (showIn && showOut && payP)) '«чистыми»',
  ];
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: <String>[
      ..._warningsFor(ctx, _methodSections),
      if (derived.isNotEmpty) _derivedPartialWarning(derived.join(' и ')),
    ],
    failedSections: _failedLabels(c, _methodSections),
    partialColumns: _partialCols(c, <String, List<String>>{
      'received': <String>[kSecPayments],
      'refunds': <String>[kSecRefunds],
      // При отборе «Оплаты» и «Оплаты долгов» «Чистыми» — это «Поступило»
      // (возвратов в отборе нет): раньше одна и та же сумма в соседних
      // графах читалась «не менее 14 000» и точным «14 000». При обоих видах
      // и при отборе «Возвраты» «Чистыми» по неполным данным уже «—».
      if (showIn && !showOut) 'net': <String>[kSecPayments],
    }),
    notes: <String>[
      'Смешанная оплата разложена по способам: один чек попадает в две '
          'строки, поэтому «Платежей» по строкам не складывается.',
      if (type != null)
        'Отбор «Вид операции»: графы другого вида пустые — они к отбору не '
            'относятся.',
      if (pair)
        'Каждая доля операции — ровно в одной строке: подытоги групп '
            'складываются без двойного счёта.',
    ],
    summary: <ReportFigure>[
      if (staff == null && type == null)
        ReportFigure(
          'Платежей за период',
          t.paymentsCount,
          type: ReportValueType.number,
          // Счёт по части платежей — «не менее»; раньше стоял как точный.
          hint: _lowerBoundHint(ctx, LedgerMetric.received),
          partial: l.isPartial(LedgerMetric.received),
        ),
    ],
    emptyText: 'За период поступлений и возвратов нет',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 7. Возвраты
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _refundSections = <String>{kSecRefunds};

const String _kindFull = 'full';
const String _kindPartial = 'partial';
const String _kindLegacy = 'legacy';
const String _kindUnknown = 'unknown';

const Map<String, String> _refundKindLabels = <String, String>{
  _kindFull: 'Полный',
  _kindPartial: 'Частичный',
  _kindLegacy: 'Полный (старая схема)',
  _kindUnknown: 'Не определён: платёж не загружен',
};

/// Вид возврата: старая схема (статус платежа без документа возврата) —
/// всегда полный; документ возврата — полный, если вернули всю сумму
/// платежа, иначе частичный.
String refundKind(LedgerOperation op, Payment? p) {
  if (op.legacy) return _kindLegacy;
  if (p == null) return _kindUnknown;
  return sameMoney(op.amount, p.total) ? _kindFull : _kindPartial;
}

Iterable<LedgerOperation> _refundOps(ReportContext ctx) =>
    ctx.ledger.operations.where((o) => o.type == LedgerOpType.refund);

final ReportDefinition kReportRefunds = ReportDefinition(
  id: 'refunds',
  number: 7,
  title: 'Возвраты',
  description:
      'Каждый возврат с причиной: полные, частичные и старой схемы, по '
      'способам и сотрудникам.',
  group: kReportGroupMoney,
  sections: _refundSections,
  filtersOf: (ctx) => <ReportFilter>[
    ReportFilter(
      key: 'kind',
      label: 'Вид',
      options: <ReportFilterOption>[
        for (final e in _refundKindLabels.entries)
          ReportFilterOption(e.key, e.value),
      ],
    ),
    ReportFilter(
      key: 'method',
      label: 'Способ',
      options: _methodOptions(_refundOps(ctx)),
    ),
    _staffFilter(ctx, _refundOps(ctx), label: 'Оформил'),
  ],
  build: _buildRefunds,
);

ReportData _buildRefunds(ReportContext ctx, Map<String, String?> f) {
  final c = ctx.completeness;
  final method = f['method'];
  final kind = f['kind'];
  final staff = f['staff'];
  final source = method == null
      ? _refundOps(ctx)
      : ctx.ledger
            .drill(LedgerGroup.method, method)
            .operations
            .where((o) => o.type == LedgerOpType.refund);
  const cols = <ReportColumn>[
    ReportColumn('day', 'День возврата', type: ReportValueType.date),
    ReportColumn('patient', 'Пациент', primary: true),
    ReportColumn(
      'amount',
      'Сумма возврата, сом',
      type: ReportValueType.money,
      summable: true,
    ),
    ReportColumn('method', 'Способ', groupable: true),
    ReportColumn('kind', 'Вид', groupable: true, width: 18),
    ReportColumn('reason', 'Причина', width: 24),
    ReportColumn('staff', 'Оформил', groupable: true),
    ReportColumn('paymentDay', 'Платёж от', type: ReportValueType.date),
    ReportColumn(
      'paymentTotal',
      'Сумма платежа, сом',
      type: ReportValueType.money,
    ),
    ReportColumn(
      'refundedTotal',
      'Возвращено по платежу всего, сом',
      type: ReportValueType.money,
      width: 16,
    ),
  ];
  final rows = <ReportRow>[];
  var unknown = 0;
  for (final o in source) {
    if (!_byStaff(o, staff)) continue;
    final p = o.paymentId == null ? null : ctx.paymentsById[o.paymentId];
    final k = refundKind(o, p);
    if (kind != null && k != kind) continue;
    if (k == _kindUnknown) unknown++;
    final patient = (o.patientName ?? '').trim();
    rows.add(
      ReportRow(
        id: '${o.collection}/${o.docId}',
        values: <String, Object?>{
          'day': o.day,
          'patient': patient.isEmpty ? 'Без карты' : patient,
          'amount': o.effectiveAmount,
          'method': o.methodLabel,
          'kind': _refundKindLabels[k],
          'reason': o.note,
          'staff': ctx.staffName(o.by),
          'paymentDay': p?.day,
          'paymentTotal': p?.total,
          'refundedTotal': p?.refundedTotal,
        },
        marks: opMarks(o, ctx),
        drill: _drillOf(
          'Возврат · ${patient.isEmpty ? 'без карты' : patient}',
          <LedgerOperation>[o],
        ),
      ),
    );
  }
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: <String>[
      ..._warningsFor(ctx, _refundSections),
      if (unknown > 0)
        'Возвратов, чей платёж не загрузился: $unknown — их вид (полный или '
            'частичный) не определён. Суммы возвратов верны.',
    ],
    failedSections: _failedLabels(c, _refundSections),
    partialColumns: _partialCols(c, const <String, List<String>>{
      'amount': <String>[kSecRefunds],
    }),
    notes: const <String>[
      'Возврат относится к дню возврата, а не к дню платежа.',
      'Старая схема — платёж, переведённый в статус «возвращён» до появления '
          'документов возврата: это всегда полный возврат.',
    ],
    emptyText: 'За период возвратов нет',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 8. Дебиторская задолженность
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _receivableSections = <String>{kSecReceivables};

/// Ключ пациента строки долга — значение строки ВНЕ колонок (в таблицу и
/// выгрузку не идёт): по нему график и плитка считают пациентов.
///
/// Раньше считали различные ИМЕНА: каждый счёт без карты — «Без карты»,
/// каждый безымянный приём — «Без имени», и три долга трёх разных людей
/// читались «1 пациент»; однофамильцы сливались.
const String kReceivablePatientKey = 'patientKey';

/// Карта пациента, иначе № карты, иначе сам документ (аноним — отдельный
/// человек: свести два анонимных долга в одного было бы догадкой).
String receivablePatientKey(String? patientId, String? mrn, String doc) {
  if (patientId != null && patientId.isNotEmpty) return patientId;
  final m = mrn?.trim() ?? '';
  if (m.isNotEmpty) return 'mrn:$m';
  return doc;
}

const List<ReportFilterOption> _ageOptions = <ReportFilterOption>[
  ReportFilterOption('a30', '0–30 дней'),
  ReportFilterOption('a60', '31–60 дней'),
  ReportFilterOption('a90', '61–90 дней'),
  ReportFilterOption('a90+', 'больше 90 дней'),
];

String ageBucket(int days) => days <= 30
    ? 'a30'
    : days <= 60
    ? 'a60'
    : days <= 90
    ? 'a90'
    : 'a90+';

int? _ageDays(String day, String asOf) {
  final from = DateTime.tryParse(day);
  final to = DateTime.tryParse(asOf);
  if (from == null || to == null) return null;
  final d = DateTime(
    to.year,
    to.month,
    to.day,
  ).difference(DateTime(from.year, from.month, from.day)).inDays;
  return d < 0 ? 0 : d;
}

/// Приёмы «ждёт оплаты», вошедшие в задолженность на [asOfIso] — ТЕМ ЖЕ
/// правилом, что `receivablesOf`: статус «ждёт оплаты», день не позже даты.
List<Visit> awaitingVisitsAsOf(ReceivablesSnapshot s, String asOfIso) {
  final seen = <String>{};
  return <Visit>[
    for (final v in s.awaitingVisits)
      if (v.isAwaitingPayment &&
          v.day.compareTo(asOfIso) <= 0 &&
          (v.id.isEmpty || seen.add(v.id)))
        v,
  ];
}

/// Приёмы «ждёт оплаты», по которым УЖЕ есть проведённый платёж (наследие
/// старой схемы: платёж и отметка приёма были двумя записями) — на дату
/// [asOfIso], тем же правилом, что `receivablesOf`. Это не долг.
List<Visit> paidAwaitingVisitsAsOf(
  ReceivablesSnapshot s,
  String asOfIso, {
  bool paymentsModuleOn = true,
}) {
  if (!paymentsModuleOn) return const <Visit>[];
  final seen = <String>{};
  return <Visit>[
    for (final v in s.paidAwaitingVisits)
      if (v.day.compareTo(asOfIso) <= 0 && (v.id.isEmpty || seen.add(v.id))) v,
  ];
}

final ReportDefinition kReportReceivables = ReportDefinition(
  id: 'receivables',
  number: 8,
  title: 'Дебиторская задолженность',
  description:
      'Неоплаченные счета и приёмы «ждёт оплаты» на конец периода: сколько '
      'начислено, оплачено, остаток и возраст долга.',
  group: kReportGroupDebts,
  sections: _receivableSections,
  filtersOf: (ctx) => const <ReportFilter>[
    ReportFilter(
      key: 'kind',
      label: 'Вид',
      options: <ReportFilterOption>[
        ReportFilterOption('invoice', 'Счета'),
        ReportFilterOption('visit', 'Приёмы «ждёт оплаты»'),
        ReportFilterOption('paidUnmarked', 'Оплачено, приём не отмечен'),
      ],
    ),
    ReportFilter(key: 'age', label: 'Возраст долга', options: _ageOptions),
  ],
  build: _buildReceivables,
);

ReportData _buildReceivables(ReportContext ctx, Map<String, String?> f) {
  final c = ctx.completeness;
  final snap = ctx.input.receivables;
  if (snap == null) {
    return const ReportData.unavailable(
      'Дебиторская задолженность не ведётся: у клиники выключены «Долги» и '
      '«Регистратура».',
    );
  }
  final kind = f['kind'];
  final age = f['age'];
  // Отбор — на конец периода, тем же правилом, что ledger (`receivablesOf`
  // с asOfIso = конец периода), иначе итог разошёлся бы с «Обзором»;
  // возраст долга — на сегодня, если период ещё идёт.
  final asOf = ctx.range.toIso;
  final ageAsOf = ctx.asOfIso;
  final summary = ctx.totals.receivables;
  final failed = c.isFailed(kSecReceivables);
  final paidUnmarked = failed
      ? const <Visit>[]
      : paidAwaitingVisitsAsOf(
          snap,
          asOf,
          paymentsModuleOn: ctx.input.paymentsModuleOn,
        );
  const cols = <ReportColumn>[
    ReportColumn('kind', 'Вид', groupable: true, width: 12),
    ReportColumn('day', 'Дата', type: ReportValueType.date),
    ReportColumn('patient', 'Пациент', primary: true, groupable: true),
    ReportColumn('services', 'Услуги', width: 24),
    ReportColumn(
      'accrued',
      'Начислено, сом',
      type: ReportValueType.money,
      summable: true,
    ),
    ReportColumn(
      'paid',
      'Оплачено, сом',
      type: ReportValueType.money,
      summable: true,
    ),
    ReportColumn(
      'due',
      'Остаток долга, сом',
      type: ReportValueType.money,
      summable: true,
    ),
    ReportColumn('ageDays', 'Дней долгу', type: ReportValueType.number),
    ReportColumn('age', 'Возраст', groupable: true, width: 13),
  ];
  String ageLabel(String key) =>
      _ageOptions.firstWhere((o) => o.value == key).label;
  final rows = <ReportRow>[];
  if (!failed && summary != null) {
    if (kind == null || kind == 'invoice') {
      for (final b in summary.debts) {
        final inv = b.invoice;
        final days = _ageDays(inv.day, ageAsOf);
        final bucket = days == null ? null : ageBucket(days);
        if (age != null && bucket != age) continue;
        final patient = inv.patientName.trim();
        rows.add(
          ReportRow(
            id: 'invoices/${inv.id}',
            values: <String, Object?>{
              'kind': 'Счёт',
              'day': inv.day,
              'patient': patient.isEmpty ? 'Без карты' : patient,
              kReceivablePatientKey: receivablePatientKey(
                inv.patientId,
                inv.mrn,
                'invoices/${inv.id}',
              ),
              'services': inv.itemsSummary,
              'accrued': inv.total,
              'paid': b.paid,
              'due': b.due,
              'ageDays': days,
              'age': bucket == null
                  ? null
                  : ReportText(ageLabel(bucket), sortKey: bucket),
            },
            marks: <String>[
              if (b.reopenedByRefund) 'долг вернулся после возврата платежа',
            ],
            drill: () => Drilldown(
              title: 'Счёт · ${patient.isEmpty ? 'без карты' : patient}',
              operations: <LedgerOperation>[
                for (final p in snap.payments)
                  if (p.invoiceId == inv.id && p.day.compareTo(asOf) <= 0)
                    paymentOperation(p),
                invoiceOperation(inv),
              ],
            ),
          ),
        );
      }
    }
    if (kind == null || kind == 'visit') {
      for (final v in awaitingVisitsAsOf(snap, asOf)) {
        final days = _ageDays(v.day, ageAsOf);
        final bucket = days == null ? null : ageBucket(days);
        if (age != null && bucket != age) continue;
        final price = v.servicePrice;
        rows.add(
          ReportRow(
            id: 'visits/${v.id}',
            values: <String, Object?>{
              'kind': 'Приём',
              'day': v.day,
              'patient': v.patientName.trim().isEmpty
                  ? 'Без имени'
                  : v.patientName.trim(),
              kReceivablePatientKey: receivablePatientKey(
                v.patientId,
                v.mrn,
                'visits/${v.id}',
              ),
              // У посещения из нескольких услуг — сводка строк.
              'services': v.hasItems ? v.serviceLabel : v.serviceName,
              // Цена не указана — начислено и долг НЕИЗВЕСТНЫ (null), а не
              // ноль; оплачено же точно ничего: приём ждёт оплаты.
              'accrued': price,
              'paid': 0,
              'due': price,
              'ageDays': days,
              'age': bucket == null
                  ? null
                  : ReportText(ageLabel(bucket), sortKey: bucket),
            },
            marks: <String>[
              if (price == null) 'цена не указана — сумма неизвестна',
            ],
            details: () => <(String, String)>[
              ('Пациент', v.patientName),
              ('№ карты', v.mrn),
              // Посещение из нескольких услуг — каждая строкой, как в чеке.
              if (v.hasItems)
                (
                  'Услуги',
                  v.serviceLines.isEmpty ? '—' : v.serviceLines.join('\n'),
                )
              else
                ('Услуга', v.serviceName ?? '—'),
              (
                'Цена',
                price == null
                    ? 'не указана'
                    : reportMoney(price, currency: true),
              ),
              ('День приёма', reportDate(v.day)),
              ('Статус', v.statusLabel),
              if (v.doctorName != null) ('Врач', v.doctorName!),
            ],
          ),
        );
      }
    }
    // Оплачено, но приём не отмечен: строкой со словами, БЕЗ сумм — в долг
    // и в итоги не входит. Раньше такой приём числился долгом, хотя деньги
    // лежали в кассе, и бухгалтер требовал оплату второй раз.
    if ((kind == null || kind == 'paidUnmarked') && age == null) {
      for (final v in paidUnmarked) {
        rows.add(
          ReportRow(
            id: 'paid_visits/${v.id}',
            values: <String, Object?>{
              'kind': 'Оплачен, не отмечен',
              'day': v.day,
              'patient': v.patientName.trim().isEmpty
                  ? 'Без имени'
                  : v.patientName.trim(),
              // У посещения из нескольких услуг — сводка строк.
              'services': v.hasItems ? v.serviceLabel : v.serviceName,
            },
            marks: const <String>[
              'оплата проведена, но приём не отмечен оплаченным — это не '
                  'долг; отметьте приём в Регистратуре',
            ],
            details: () => <(String, String)>[
              ('Пациент', v.patientName),
              ('№ карты', v.mrn),
              // Посещение из нескольких услуг — каждая строкой, как в чеке.
              if (v.hasItems)
                (
                  'Услуги',
                  v.serviceLines.isEmpty ? '—' : v.serviceLines.join('\n'),
                )
              else
                ('Услуга', v.serviceName ?? '—'),
              ('День приёма', reportDate(v.day)),
              ('Статус', v.statusLabel),
              (
                'Почему не долг',
                'По приёму есть проведённый платёж: деньги в кассе, не '
                    'отмечен только сам приём.',
              ),
              if (v.doctorName != null) ('Врач', v.doctorName!),
            ],
          ),
        );
      }
    }
  }
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: <String>[
      ..._warningsFor(ctx, _receivableSections),
      if (summary != null && !summary.isExact)
        'Приёмов «ждёт оплаты» без цены: ${summary.unpricedVisits} — их сумма '
            'неизвестна, итог долга не меньше показанного.',
      if (paidUnmarked.isNotEmpty)
        'Оплачено, но приём не отмечен: ${paidUnmarked.length} — по этим '
            'приёмам платёж уже проведён, в долг они не входят. Отметьте '
            'приёмы оплаченными в Регистратуре.',
    ],
    failedSections: _failedLabels(c, _receivableSections),
    partialColumns: _partialCols(ctx.completeness, const <String, List<String>>{
      'accrued': <String>[kSecReceivables],
      'paid': <String>[kSecReceivables],
      'due': <String>[kSecReceivables],
    }),
    notes: <String>[
      'Задолженность — на ${reportDate(ageAsOf)}. Долг по счёту — арифметика '
          '(сумма счёта минус оставшиеся у клиники оплаты), а не статус счёта.',
      if (ctx.range.toIso.compareTo(ctx.todayIso) < 0)
        'По приёмам «ждёт оплаты» — их состояние сейчас: дату оплаты приёма '
            'система не хранит отдельно.',
    ],
    summary: <ReportFigure>[
      if (summary != null) ...<ReportFigure>[
        ReportFigure(
          'По счетам',
          summary.invoicesDue,
          hint: 'счетов: ${summary.invoicesCount}',
        ),
        ReportFigure(
          'По приёмам «ждёт оплаты»',
          summary.visitsDue,
          hint: 'приёмов: ${summary.visitsCount}',
        ),
      ],
      if (paidUnmarked.isNotEmpty)
        ReportFigure(
          'Оплачено, приём не отмечен',
          paidUnmarked.length,
          type: ReportValueType.number,
          hint: 'не долг — в сумму не входит',
        ),
    ],
    emptyText: 'Задолженности на ${reportDate(ageAsOf)} нет',
  );
}

/// Операция-платёж для расшифровки — так же, как её строит ledger.
LedgerOperation paymentOperation(Payment p) => LedgerOperation(
  type: p.isDebtPayment ? LedgerOpType.debtPayment : LedgerOpType.sale,
  day: p.day,
  at: p.createdAt,
  amount: p.total,
  amounts: p.amounts,
  collection: 'payments',
  docId: p.id,
  patientId: p.patientId,
  patientName: p.patientName,
  by: p.createdBy,
  shiftId: p.shiftId,
  clinicId: p.clinicId,
  note: p.itemsSummary,
  isOverride: p.isOverride,
  items: p.items,
);

/// Операция-счёт для расшифровки.
LedgerOperation invoiceOperation(Invoice i) => LedgerOperation(
  type: LedgerOpType.invoice,
  day: i.day,
  at: i.createdAt,
  amount: i.total,
  collection: 'invoices',
  docId: i.id,
  patientId: i.patientId,
  patientName: i.patientName,
  by: i.createdBy,
  shiftId: i.shiftId,
  clinicId: i.clinicId,
  note: i.itemsSummary,
  voided: i.isCancelled,
  voidReason: i.cancelReason,
  items: i.items,
);

// ─────────────────────────────────────────────────────────────────────────────
// 9–10. По врачам и по услугам
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _sliceSections = <String>{
  kSecPayments,
  kSecInvoices,
  kSecRefunds,
};

/// Варианты перекрёстного отбора: услуги (для отчёта по врачам) или
/// исполнители (для отчёта по услугам) — только привязанные к прайсу.
List<ReportFilterOption> _crossOptions(ReportContext ctx, LedgerGroup group) =>
    <ReportFilterOption>[
      for (final b in ctx.ledger.buckets(group))
        if (b.key != kUnlinkedKey && b.key != kUnallocatedRefundKey)
          ReportFilterOption(b.key, b.label),
    ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));

List<ReportFilter> _sliceFilters(ReportContext ctx, LedgerGroup group) =>
    <ReportFilter>[
      ReportFilter(
        key: 'view',
        label: 'Разрез',
        defaultValue: 'total',
        options: group == LedgerGroup.performer
            ? const <ReportFilterOption>[
                ReportFilterOption('total', 'Итого по врачу'),
                ReportFilterOption('cross', 'Врач × услуга'),
              ]
            : const <ReportFilterOption>[
                ReportFilterOption('total', 'Итого по услуге'),
                ReportFilterOption('cross', 'Услуга × врач'),
              ],
      ),
      if (group == LedgerGroup.performer)
        ReportFilter(
          key: 'cross',
          label: 'Услуга',
          options: _crossOptions(ctx, LedgerGroup.service),
        )
      else
        ReportFilter(
          key: 'cross',
          label: 'Врач',
          options: _crossOptions(ctx, LedgerGroup.performer),
        ),
      const ReportFilter(
        key: 'accrual',
        label: 'Начисление',
        options: <ReportFilterOption>[
          ReportFilterOption('sale', 'Прямые продажи'),
          ReportFilterOption('invoice', 'Счета в долг'),
        ],
      ),
      _staffFilter(
        ctx,
        ctx.ledger.operations.where(
          (o) =>
              o.type == LedgerOpType.sale ||
              o.type == LedgerOpType.invoice ||
              o.type == LedgerOpType.refund,
        ),
        label: 'Кассир',
      ),
    ];

/// Доля операции в паре «исполнитель × услуга».
///
/// То же отнесение, что у разрезов ledger по услугам и по исполнителям
/// (`_itemPortions`): строка чека — в пару своих врача и услуги; остаток
/// «сумма чека ≠ сумма строк» — в пару «без исполнителя × не разложено»;
/// возврат без строк — в «возвраты без разбивки». Поэтому сумма пар врача
/// равна его строке в отчёте «По врачам», а сумма пар услуги — строке в
/// «По услугам».
class _PairPortion {
  _PairPortion(this.performer, this.service);

  final String performer;
  final String service;
  num amount = 0;
  int qty = 0;
}

List<_PairPortion> _pairPortions(LedgerOperation op) {
  if (op.type == LedgerOpType.refund && op.items.isEmpty) {
    return <_PairPortion>[
      _PairPortion(kUnallocatedRefundKey, kUnallocatedRefundKey)
        ..amount = op.amount,
    ];
  }
  final out = <String, _PairPortion>{};
  num allocated = 0;
  for (final it in op.items) {
    final p = (it.performerId == null || it.performerId!.isEmpty)
        ? kUnlinkedKey
        : it.performerId!;
    final sv = (it.serviceId == null || it.serviceId!.isEmpty)
        ? kUnlinkedKey
        : it.serviceId!;
    final cell = out.putIfAbsent('$p|$sv', () => _PairPortion(p, sv));
    cell.amount += it.subtotal;
    cell.qty += it.units; // часть строки K2 — не вторая услуга
    allocated += it.subtotal;
  }
  final rest = op.amount - allocated;
  if (!sameMoney(rest, 0)) {
    final cell = out.putIfAbsent(
      '$kUnlinkedKey|$kUnlinkedKey',
      () => _PairPortion(kUnlinkedKey, kUnlinkedKey),
    );
    cell.amount += rest;
  }
  return out.values.toList();
}

ReportData _buildSlice(
  ReportContext ctx,
  Map<String, String?> f, {
  required LedgerGroup group,
}) {
  final l = ctx.ledger;
  final c = ctx.completeness;
  final accrual = f['accrual'];
  final staff = f['staff'];
  final cross = f['cross'];
  final pairs = f['view'] == 'cross';
  final byService = group == LedgerGroup.service;
  final accF = c.isFailed(kSecPayments) || c.isFailed(kSecInvoices);
  final refF = c.isFailed(kSecRefunds);
  // Неполнота — только тех разделов, чьи операции в строках: при отборе
  // «Счета в долг» нет ни продаж, ни возвратов, при «Прямых продажах» —
  // счетов.
  final accP = _anyPartial(c, switch (accrual) {
    'sale' => const <String>[kSecPayments],
    'invoice' => const <String>[kSecInvoices],
    _ => const <String>[kSecPayments, kSecInvoices],
  });
  final refInRows = accrual != 'invoice';
  final refP = refInRows && _anyPartial(c, const <String>[kSecRefunds]);

  /// Значения строки (пары) по суммам [s]; [rest] — остаток «Возвраты без
  /// разбивки»: начислений в нём не бывает по устройству разреза, его 0 —
  /// «не бывает», а не «не нашлось».
  ///
  /// Раньше «Услуг» стояло s.qty без проверки: при упавших «Платежах»
  /// «Итого» показывало количество одних счетов как полное, а плитка
  /// «Услуг оказано» рядом говорила «не посчитано», и график «По
  /// количеству» рисовал столбцы. Теперь количество — из тех же продаж и
  /// счетов, что «Начислено», и неизвестно вместе с ним; при неполном
  /// разделе строка без найденных начислений — «—» (см. _foundOr), доли,
  /// средние и разность по части операций — «—» (не ограничены).
  Map<String, Object?> sliceValues(
    OpSums s,
    num totalAccrued, {
    required bool rest,
    required bool withAvg,
  }) {
    final accrued = _foundOr(accF, accP && !rest, s.accrued, s.accrualOps);
    final refunds = _foundOr(refF, refP, s.refunds, s.refundOps);
    return <String, Object?>{
      'qty': accrued == null ? null : s.qty,
      'accrued': accrued,
      if (withAvg)
        'avg': (accrued == null || accP || s.qty == 0) ? null : accrued / s.qty,
      'refunds': refunds,
      'net': (accrued == null || refunds == null || accP || refP)
          ? null
          : accrued - refunds,
      'share': (accrued == null || accP || totalAccrued == 0)
          ? null
          : accrued / totalAccrued * 100,
    };
  }

  bool keep(LedgerOperation o) {
    if (!_byStaff(o, staff)) return false;
    return switch (accrual) {
      'sale' => o.type == LedgerOpType.sale || o.type == LedgerOpType.refund,
      // Возвраты относятся к платежам, а не к счетам: при отборе «только
      // счета» их в строках нет.
      'invoice' => o.type == LedgerOpType.invoice,
      _ => true,
    };
  }

  final mainLabel = byService ? 'Услуга' : 'Исполнитель';
  final crossLabel = byService ? 'Врач' : 'Услуга';
  final cols = <ReportColumn>[
    ReportColumn('name', mainLabel, primary: true, groupable: pairs),
    if (pairs) ReportColumn('cross', crossLabel, groupable: true),
    const ReportColumn(
      'qty',
      'Услуг',
      type: ReportValueType.number,
      summable: true,
    ),
    const ReportColumn(
      'accrued',
      'Начислено, сом',
      type: ReportValueType.money,
      summable: true,
    ),
    if (byService || pairs)
      const ReportColumn(
        'avg',
        'Средняя цена, сом',
        type: ReportValueType.money,
      ),
    const ReportColumn(
      'refunds',
      'Возвраты, сом',
      type: ReportValueType.money,
      summable: true,
    ),
    const ReportColumn(
      'net',
      'За вычетом возвратов, сом',
      type: ReportValueType.money,
      summable: true,
    ),
    const ReportColumn(
      'share',
      'Доля начисленного',
      type: ReportValueType.percent,
    ),
    if (!pairs) _abcCol,
  ];
  // Перекрёстный отбор (врач в отчёте по услугам, услуга — по врачам):
  // доля операции — строки чека, где совпадают ОБА признака. Возвраты без
  // разбивки и расхождение «сумма чека ≠ сумма строк» к строке прайса не
  // отнести — при таком отборе они не показываются, и это сказано в
  // пояснении.
  bool mine(PaymentItem it, String key) {
    final id = byService ? it.serviceId : it.performerId;
    return key == kUnlinkedKey ? (id == null || id.isEmpty) : id == key;
  }

  bool crossOk(PaymentItem it) =>
      (byService ? it.performerId : it.serviceId) == cross;
  List<LedgerOperation> crossSlices(String key, List<LedgerOperation> ops) {
    if (cross == null) return ops;
    final out = <LedgerOperation>[];
    for (final o in ops) {
      num amount = 0;
      var qty = 0;
      var any = false;
      for (final it in o.items) {
        if (!mine(it, key) || !crossOk(it)) continue;
        amount += it.subtotal;
        qty += it.units; // часть строки K2 — не вторая услуга
        any = true;
      }
      if (any) out.add(o.slice(amount: amount, qty: qty));
    }
    return out;
  }

  // Подписи — те же, что у строк разрезов ledger («как написали впервые»).
  final serviceLabels = <String, String>{
    for (final b in l.buckets(LedgerGroup.service)) b.key: b.label,
  };
  final performerLabels = <String, String>{
    for (final b in l.buckets(LedgerGroup.performer)) b.key: b.label,
  };
  String serviceLabel(String k) => k == kUnallocatedRefundKey
      ? 'Возвраты без разбивки'
      : (serviceLabels[k] ??
            (k == kUnlinkedKey ? 'Не разложено по прайсу' : k));
  String performerLabel(String k) => k == kUnallocatedRefundKey
      ? 'Возвраты без разбивки'
      : (performerLabels[k] ?? (k == kUnlinkedKey ? 'Без исполнителя' : k));

  final rows = <ReportRow>[];
  num totalAccrued = 0;
  if (!pairs) {
    final built = <(LedgerBucket, List<LedgerOperation>, OpSums)>[];
    for (final b in l.buckets(group)) {
      final ops = crossSlices(b.key, <LedgerOperation>[
        for (final o in l.drill(group, b.key).operations)
          if (keep(o)) o,
      ]);
      if (ops.isEmpty) continue;
      built.add((b, ops, OpSums.of(ops)));
    }
    totalAccrued = built.fold<num>(0, (s, x) => s + x.$3.accrued);
    // Класс ABC — по долям; по части операций они не ограничены.
    final abc = (accF || accP)
        ? const <String, ReportText>{}
        : abcClasses(<String, num>{
            for (final (b, _, s) in built)
              if (_abcEligible(b.key)) b.key: s.accrued,
          });
    for (final (b, ops, s) in built) {
      rows.add(
        ReportRow(
          id: b.key.isEmpty ? '~unlinked' : b.key,
          values: <String, Object?>{
            'name': b.label,
            ...sliceValues(
              s,
              totalAccrued,
              rest: b.key == kUnallocatedRefundKey,
              withAvg: byService,
            ),
            'abc': abc[b.key],
          },
          drill: _drillOf(b.label, ops),
        ),
      );
    }
  } else {
    // Пары «врач × услуга»: доли операций по строкам чеков.
    final cells = <String, List<LedgerOperation>>{};
    final cellKeys = <String, (String, String)>{};
    for (final o in l.operations) {
      final accrues =
          o.type == LedgerOpType.sale || o.type == LedgerOpType.invoice;
      if (!accrues && o.type != LedgerOpType.refund) continue;
      if (!keep(o)) continue;
      for (final p in _pairPortions(o)) {
        final main = byService ? p.service : p.performer;
        final other = byService ? p.performer : p.service;
        // Перекрёстный отбор оставляет только пары с выбранным признаком.
        if (cross != null && other != cross) continue;
        final k = '$main|$other';
        cellKeys[k] = (main, other);
        (cells[k] ??= <LedgerOperation>[]).add(
          o.slice(amount: p.amount, qty: p.qty),
        );
      }
    }
    final sums = <String, OpSums>{
      for (final e in cells.entries) e.key: OpSums.of(e.value),
    };
    totalAccrued = sums.values.fold<num>(0, (s, x) => s + x.accrued);
    final order = cells.keys.toList()
      ..sort((a, b) {
        final x = cellKeys[a]!, y = cellKeys[b]!;
        String mainOf((String, String) k) =>
            (byService ? serviceLabel(k.$1) : performerLabel(k.$1))
                .toLowerCase();
        String otherOf((String, String) k) =>
            (byService ? performerLabel(k.$2) : serviceLabel(k.$2))
                .toLowerCase();
        final m = mainOf(x).compareTo(mainOf(y));
        return m != 0 ? m : otherOf(x).compareTo(otherOf(y));
      });
    for (final k in order) {
      final (main, other) = cellKeys[k]!;
      final s = sums[k]!;
      final mainText = byService ? serviceLabel(main) : performerLabel(main);
      final otherText = byService ? performerLabel(other) : serviceLabel(other);
      rows.add(
        ReportRow(
          id: k,
          values: <String, Object?>{
            'name': mainText,
            'cross': otherText,
            ...sliceValues(
              s,
              totalAccrued,
              rest: main == kUnallocatedRefundKey,
              withAvg: true,
            ),
          },
          drill: _drillOf('$mainText · $otherText', cells[k]!),
        ),
      );
    }
  }
  final derived = <String>[
    if (accP) ...<String>[
      'доли начисленного',
      if (byService || pairs) 'средние цены',
      if (!pairs) 'группы ABC',
    ],
    if (accP || refP) '«за вычетом возвратов»',
  ];
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: <String>[
      ..._warningsFor(ctx, _sliceSections),
      if (derived.isNotEmpty) _derivedPartialWarning(derived.join(', ')),
    ],
    failedSections: _failedLabels(c, _sliceSections),
    // Флаги — те же, что у строк: неполнота только разделов, чьи операции
    // в строках (отбор «Счета в долг» — без платежей и возвратов).
    partialColumns: <String>{
      if (accP) ...const <String>['accrued', 'qty'],
      if (refP) 'refunds',
    },
    notes: <String>[
      'Начислено — по строкам чеков и счетов после скидок. Если сумма чека '
          'не совпадает с суммой строк, разница — строкой '
          '«${byService ? 'Не разложено по прайсу' : 'Без исполнителя'}».',
      'Возвраты относятся к услуге, только когда это известно точно (возврат '
          'всего чека); частичные — строкой «Возвраты без разбивки».',
      if (cross != null)
        'Отбор «${byService ? 'Врач' : 'Услуга'}» считает только строки чеков '
            'и счетов с этим ${byService ? 'врачом' : 'видом услуги'}: '
            'возвраты без разбивки и нераспределённые остатки в него не '
            'входят.',
      if (pairs)
        'Разрез «${byService ? 'Услуга × врач' : 'Врач × услуга'}»: каждая '
            'строка чека — ровно в одной паре, поэтому подытог по '
            '${byService ? 'услуге' : 'врачу'} равен его строке в разрезе '
            '«Итого», а подытог по ${byService ? 'врачу' : 'услуге'} — '
            'строке в отчёте «${byService ? 'По врачам' : 'По услугам'}».'
      else
        _abcNote,
    ],
    emptyText: 'За период начислений нет',
  );
}

final ReportDefinition kReportPerformers = ReportDefinition(
  id: 'performers',
  number: 9,
  title: 'По врачам (исполнителям)',
  description:
      'Сколько услуг оказал каждый исполнитель, начислено, возвраты и доля '
      'в начисленном — итогом или в разрезе «врач × услуга».',
  group: kReportGroupSlices,
  sections: _sliceSections,
  filtersOf: (ctx) => _sliceFilters(ctx, LedgerGroup.performer),
  build: (ctx, f) => _buildSlice(ctx, f, group: LedgerGroup.performer),
);

final ReportDefinition kReportServices = ReportDefinition(
  id: 'services',
  number: 10,
  title: 'По услугам',
  description:
      'Количество, начислено, средняя цена, возвраты и изменение к '
      'прошлому периоду по каждой услуге прайса — итогом или в разрезе '
      '«услуга × врач».',
  group: kReportGroupSlices,
  sections: _sliceSections,
  filtersOf: (ctx) => _sliceFilters(ctx, LedgerGroup.service),
  build: _buildServices,
);

/// Разрез «по услугам» отчёта 10 БЕЗ колонок изменения — основа отчёта 15
/// «Прибыльность услуг»: та же чистая выручка, то же количество, те же
/// строки-остатки и те же правила неполных данных. Своей формулы выручки у
/// отчёта 15 нет — поэтому его «Чистая выручка» не может разойтись с «За
/// вычетом возвратов» отчёта 10.
ReportData buildServicesSlice(ReportContext ctx, Map<String, String?> f) =>
    _buildSlice(ctx, f, group: LedgerGroup.service);

/// Отчёт 10: разрез по услугам и — в разрезе «Итого по услуге» при
/// включённом сравнении — изменение каждой услуги к прошлому периоду
/// ([withServiceChange]).
///
/// Прошлый период строится ЭТИМ ЖЕ разрезом с теми же отборами: своей
/// формулы «что было раньше» нет, и строки сравниваются по id услуги
/// прайса. Строится, только когда изменение можно посчитать: при неполных
/// данных любой стороны оно «—», и прошлый отчёт был бы лишней работой.
ReportData _buildServices(ReportContext ctx, Map<String, String?> f) {
  final data = buildServicesSlice(ctx, f);
  final prev = ctx.previous.ctx;
  final ready =
      f['view'] != 'cross' &&
      serviceChangeStatus(ctx, f['accrual']) == ServiceChangeStatus.ready;
  return withServiceChange(
    data,
    ctx: ctx,
    filters: f,
    previous: ready && prev != null ? buildServicesSlice(prev, f) : null,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 11. По клиникам (филиалам)
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _clinicSections = <String>{
  kSecPayments,
  kSecInvoices,
  kSecRefunds,
  kSecExpenses,
};

final ReportDefinition kReportClinics = ReportDefinition(
  id: 'clinics',
  number: 11,
  title: 'По клиникам (филиалам)',
  description:
      'Начислено, поступило, возвраты, расходы, результат и остаток '
      'наличных по каждой клинике — итогом, по способам оплаты или по дням.',
  group: kReportGroupSlices,
  sections: _clinicSections,
  filtersOf: (ctx) => <ReportFilter>[
    const ReportFilter(
      key: 'view',
      label: 'Разрез',
      defaultValue: 'clinic',
      options: <ReportFilterOption>[
        ReportFilterOption('clinic', 'По клиникам'),
        ReportFilterOption('method', 'Клиника × способ'),
        ReportFilterOption('day', 'Клиника × день'),
      ],
    ),
    ReportFilter(
      key: 'method',
      label: 'Способ оплаты',
      options: _methodOptions(ctx.ledger.operations),
      visibleWhen: (v) => v['view'] != 'method',
    ),
    const ReportFilter(
      key: 'type',
      label: 'Вид операции',
      options: _clinicTypeOptions,
    ),
    _staffFilter(ctx, ctx.ledger.operations, label: 'Кассир'),
  ],
  build: _buildClinics,
);

/// Виды операций для отбора в отчётах «По клиникам» и «По кассирам».
const List<ReportFilterOption> _clinicTypeOptions = <ReportFilterOption>[
  ReportFilterOption('sale', 'Оплаты'),
  ReportFilterOption('debt', 'Оплаты долгов'),
  ReportFilterOption('invoice', 'Счета в долг'),
  ReportFilterOption('refund', 'Возвраты'),
  ReportFilterOption('expense', 'Расходы'),
];

/// Виды операций, к которым относится денежная графа отчётов 11 и 12.
/// Графа, к виду отбора не относящаяся, — пустая (не применимо), а не 0.
const Map<String, Set<LedgerOpType>> _columnTypes = <String, Set<LedgerOpType>>{
  'accrued': <LedgerOpType>{LedgerOpType.sale, LedgerOpType.invoice},
  'received': <LedgerOpType>{LedgerOpType.sale, LedgerOpType.debtPayment},
  'checks': <LedgerOpType>{LedgerOpType.sale, LedgerOpType.debtPayment},
  'cash': <LedgerOpType>{LedgerOpType.sale, LedgerOpType.debtPayment},
  'noncash': <LedgerOpType>{LedgerOpType.sale, LedgerOpType.debtPayment},
  'refunds': <LedgerOpType>{LedgerOpType.refund},
  'expenses': <LedgerOpType>{LedgerOpType.expense},
  'withdrawals': <LedgerOpType>{LedgerOpType.withdrawal},
  'deposits': <LedgerOpType>{LedgerOpType.deposit},
};

Set<LedgerOpType>? _typesOf(String? type) => switch (type) {
  'sale' => <LedgerOpType>{LedgerOpType.sale},
  'debt' => <LedgerOpType>{LedgerOpType.debtPayment},
  'invoice' => <LedgerOpType>{LedgerOpType.invoice},
  'refund' => <LedgerOpType>{LedgerOpType.refund},
  'expense' => <LedgerOpType>{LedgerOpType.expense},
  'withdrawal' => <LedgerOpType>{LedgerOpType.withdrawal},
  'deposit' => <LedgerOpType>{LedgerOpType.deposit},
  _ => null,
};

/// Применима ли графа [col] при отборе видов [types] (`null` — без отбора).
bool _colApplies(String col, Set<LedgerOpType>? types) {
  if (types == null) return true;
  final of = _columnTypes[col];
  return of == null || of.any(types.contains);
}

ReportData _buildClinics(ReportContext ctx, Map<String, String?> f) {
  final l = ctx.ledger;
  final c = ctx.completeness;
  final view = f['view'] ?? 'clinic';
  final method = view == 'method' ? null : f['method'];
  final types = _typesOf(f['type']);
  final staff = f['staff'];
  final payF = c.isFailed(kSecPayments);
  final accF = payF || c.isFailed(kSecInvoices);
  final refF = c.isFailed(kSecRefunds);
  final expF = c.isFailed(kSecExpenses);
  final payP = _anyPartial(c, const <String>[kSecPayments]);
  final accP = _anyPartial(c, const <String>[kSecPayments, kSecInvoices]);
  final refP = _anyPartial(c, const <String>[kSecRefunds]);
  final expP = _anyPartial(c, const <String>[kSecExpenses]);
  // По способу (отбором или разрезом) начисление не делится: счёт в долг
  // способа не имеет, а продажа — это и начисление, и деньги одновременно.
  // Графа «Начислено» в таком виде не применима.
  final byMethod = view == 'method' || method != null;
  bool has(String col) =>
      _colApplies(col, types) && !(byMethod && col == 'accrued');
  // Остаток наличных — величина «на сейчас» по ящику кассы: в разрезах и с
  // отбором (кроме «Наличные») он к строке не относится.
  final showCash =
      view == 'clinic' &&
      (method == null || method == kPayCash) &&
      types == null &&
      staff == null;
  final cols = <ReportColumn>[
    ReportColumn('name', 'Клиника', primary: true, groupable: view != 'clinic'),
    if (view == 'method')
      const ReportColumn('method', 'Способ', groupable: true),
    if (view == 'day')
      const ReportColumn(
        'day',
        'День',
        type: ReportValueType.date,
        groupable: true,
      ),
    if (has('accrued'))
      const ReportColumn(
        'accrued',
        'Начислено, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    if (has('received'))
      const ReportColumn(
        'received',
        'Поступило, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    if (has('refunds'))
      const ReportColumn(
        'refunds',
        'Возвраты, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    if (has('expenses'))
      const ReportColumn(
        'expenses',
        'Расходы, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    if (types == null)
      const ReportColumn(
        'result',
        'Результат, сом',
        type: ReportValueType.money,
        summable: true,
        signed: true,
      ),
    if (has('checks'))
      // «Платежей» в разрезе по способам не складываются: смешанная оплата
      // — один чек в двух строках.
      ReportColumn(
        'checks',
        'Платежей',
        type: ReportValueType.number,
        summable: view != 'method',
      ),
    if (showCash)
      const ReportColumn(
        'cash',
        'Остаток наличных, сом',
        type: ReportValueType.money,
      ),
    if (view == 'method') _channelCol,
    if (view == 'day') ...dayGroupColumns(l.range),
  ];

  bool keep(LedgerOperation o) =>
      _byStaff(o, staff) && (types == null || types.contains(o.type));
  // Источник: операции целиком или их доля в одном способе.
  final source = method == null
      ? l.operations
      : l.drill(LedgerGroup.method, method).operations;

  Map<String, Object?> values(OpSums s) {
    // Неполный раздел и ни одной операции вида в строке — «—», а не 0 (см.
    // _foundOr). Раньше «—» было только при сбое: клиника × день из одних
    // расходов при усечённых платежах показывала «Поступило 0».
    final received = _foundOr(payF, payP, s.received, s.checks);
    final refunds = _foundOr(refF, refP, s.refunds, s.refundOps);
    final expenses = _foundOr(expF, expP, s.expenses, s.expenseOps);
    return <String, Object?>{
      if (has('accrued'))
        'accrued': _foundOr(accF, accP, s.accrued, s.accrualOps),
      if (has('received')) 'received': received,
      if (has('refunds')) 'refunds': refunds,
      if (has('expenses')) 'expenses': expenses,
      // Результат — величина со знаком: по неполным данным не ограничен ни
      // снизу, ни сверху, как сальдо отчёта 3, — «—» во всех строках.
      if (types == null)
        'result':
            (received == null ||
                refunds == null ||
                expenses == null ||
                payP ||
                refP ||
                expP)
            ? null
            : received - refunds - expenses,
      // «Платежей» — счёт найденных платежей, идёт за «Поступило».
      if (has('checks')) 'checks': received == null ? null : s.checks,
    };
  }

  String clinicLabel(String id, String fallback) =>
      ctx.multiClinic ? fallback : ctx.clinicName(id);

  final rows = <ReportRow>[];
  final clinicBuckets = l.buckets(LedgerGroup.clinic);
  for (final b in clinicBuckets) {
    final ops = <LedgerOperation>[
      for (final o in source)
        if ((o.clinicId ?? '') == b.key && keep(o)) o,
    ];
    final name = clinicLabel(b.key, b.label);
    final rowKey = b.key.isEmpty ? '~none' : b.key;
    if (view == 'clinic') {
      rows.add(
        ReportRow(
          id: rowKey,
          values: <String, Object?>{
            'name': name,
            ...values(OpSums.of(ops)),
            if (showCash)
              'cash': !ctx.cashOnHandApplies
                  ? null
                  : (ctx.multiClinic
                        ? ctx.cashOnHandByClinic[b.key]
                        : ctx.totals.cashOnHand),
          },
          drill: _drillOf(name, ops),
        ),
      );
      continue;
    }
    // Клиника × способ / день: каждая доля операции — в одной паре.
    final cells = <String, List<LedgerOperation>>{};
    if (view == 'method') {
      for (final m in <String>[...kPayMethods, kPayUnknownMethod]) {
        for (final o in l.drill(LedgerGroup.method, m).operations) {
          if ((o.clinicId ?? '') != b.key || !keep(o)) continue;
          (cells[m] ??= <LedgerOperation>[]).add(o);
        }
      }
    } else {
      for (final o in ops) {
        (cells[o.day] ??= <LedgerOperation>[]).add(o);
      }
    }
    final order = cells.keys.toList()
      ..sort(
        (x, y) => view == 'method'
            ? _methodOrder(x).compareTo(_methodOrder(y))
            : x.compareTo(y),
      );
    for (final k in order) {
      final cellLabel = view == 'method' ? _methodLabel(k) : reportDate(k);
      rows.add(
        ReportRow(
          id: '$rowKey|$k',
          values: <String, Object?>{
            'name': name,
            if (view == 'method')
              'method': ReportText(cellLabel, sortKey: '${_methodOrder(k)}'),
            if (view == 'day') 'day': k,
            ...values(OpSums.of(cells[k]!)),
            if (view == 'method') 'channel': channelOf(k),
            if (view == 'day') ...dayGroupValues(k, l.range),
          },
          drill: _drillOf('$name · $cellLabel', cells[k]!),
        ),
      );
    }
  }
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: <String>[
      ..._warningsFor(ctx, _clinicSections),
      if (types == null && (payP || refP || expP))
        _derivedPartialWarning('«Результат»'),
    ],
    failedSections: _failedLabels(c, _clinicSections),
    partialColumns: <String>{
      if (payP) 'received',
      // «Платежей» — счёт найденных платежей: при усечённых платежах он
      // «не менее», как в отчётах 1 и 12. Раньше его «Итого» было точным
      // рядом с «Поступило не менее».
      if (payP) 'checks',
      if (accP) 'accrued',
      if (refP) 'refunds',
      if (expP) 'expenses',
    },
    notes: <String>[
      'Филиалы в системе ведутся как отдельные клиники. Сводку по всем '
          'клиникам видит владелец платформы (переключатель «все клиники» '
          'на полосе периода).',
      if (types == null)
        'Результат — кассовый: поступило − возвраты − расходы.',
      if (byMethod)
        'По способу оплаты делятся деньги, а не начисление: графы '
            '«Начислено» здесь нет. Смешанная оплата разложена по способам.',
      if (types != null)
        'Отбор «Вид операции»: графы другого вида и «Результат» не '
            'показаны — они к отбору не относятся.',
      if (view == 'clinic' && !showCash)
        'Остаток наличных показывается только без отборов: это остаток '
            'ящика кассы целиком.',
      if (showCash && !ctx.cashOnHandApplies)
        'Остаток наличных — величина «на сейчас»: за прошедший период он не '
            'показывается.',
      if (showCash && ctx.multiClinic)
        'Остатки наличных разных клиник в одно число не складываются.',
    ],
    emptyText: 'За период операций нет',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 12. По кассирам
// ─────────────────────────────────────────────────────────────────────────────

// Счета в долг входят в «Операций» (см. пояснение отчёта), поэтому и их
// раздел — раздел отчёта: раньше его здесь не было, и при упавших счетах
// отчёт молчал, а «Операций» считало без них.
const Set<String> _cashierSections = <String>{
  kSecPayments,
  kSecInvoices,
  kSecRefunds,
  kSecExpenses,
  kSecWithdrawals,
  kSecAdjustments,
};

/// Раздел расчёта, из которого приходят операции вида.
const Map<LedgerOpType, String> _sectionOfType = <LedgerOpType, String>{
  LedgerOpType.sale: kSecPayments,
  LedgerOpType.debtPayment: kSecPayments,
  LedgerOpType.invoice: kSecInvoices,
  LedgerOpType.refund: kSecRefunds,
  LedgerOpType.expense: kSecExpenses,
  LedgerOpType.withdrawal: kSecWithdrawals,
  LedgerOpType.deposit: kSecAdjustments,
  LedgerOpType.correctionIn: kSecAdjustments,
  LedgerOpType.correctionOut: kSecAdjustments,
};

final ReportDefinition kReportCashiers = ReportDefinition(
  id: 'cashiers',
  number: 12,
  title: 'По кассирам',
  description:
      'Кто сколько принял — наличными и безналичными, сколько вернул, '
      'потратил, изъял и внёс: итогом, по сменам или по дням.',
  group: kReportGroupSlices,
  sections: _cashierSections,
  filtersOf: (ctx) => <ReportFilter>[
    const ReportFilter(
      key: 'view',
      label: 'Разрез',
      defaultValue: 'cashier',
      options: <ReportFilterOption>[
        ReportFilterOption('cashier', 'По кассирам'),
        ReportFilterOption('shift', 'Кассир × смена'),
        ReportFilterOption('day', 'Кассир × день'),
      ],
    ),
    ReportFilter(
      key: 'method',
      label: 'Способ оплаты',
      options: _methodOptions(ctx.ledger.operations),
    ),
    const ReportFilter(
      key: 'type',
      label: 'Вид операции',
      options: _cashierTypeOptions,
    ),
    if (ctx.multiClinic)
      ReportFilter(
        key: 'clinic',
        label: 'Клиника',
        options: <ReportFilterOption>[
          for (final b in ctx.ledger.buckets(LedgerGroup.clinic))
            if (b.key.isNotEmpty) ReportFilterOption(b.key, b.label),
        ],
      ),
  ],
  build: _buildCashiers,
);

const List<ReportFilterOption> _cashierTypeOptions = <ReportFilterOption>[
  ReportFilterOption('sale', 'Оплаты'),
  ReportFilterOption('debt', 'Оплаты долгов'),
  ReportFilterOption('refund', 'Возвраты'),
  ReportFilterOption('expense', 'Расходы'),
  ReportFilterOption('withdrawal', 'Изъятия'),
  ReportFilterOption('deposit', 'Внесения'),
];

ReportData _buildCashiers(ReportContext ctx, Map<String, String?> f) {
  final l = ctx.ledger;
  final c = ctx.completeness;
  final view = f['view'] ?? 'cashier';
  final method = f['method'];
  final types = _typesOf(f['type']);
  final clinic = ctx.multiClinic ? f['clinic'] : null;
  final payF = c.isFailed(kSecPayments);
  final payP = _anyPartial(c, const <String>[kSecPayments]);
  bool has(String col) => _colApplies(col, types);
  // «Операций» складывает все виды в отборе: упал раздел хоть одного из
  // них — счёт неполон и «—». Раньше при упавших платежах здесь стоял счёт
  // одних расходов и возвратов, как будто платежей не было.
  final opsFailed = <String>{
    for (final t in types ?? LedgerOpType.values) _sectionOfType[t]!,
  }.any(c.isFailed);
  final cols = <ReportColumn>[
    ReportColumn(
      'name',
      'Сотрудник',
      primary: true,
      groupable: view != 'cashier',
    ),
    if (ctx.multiClinic)
      const ReportColumn('clinic', 'Клиника', groupable: true),
    if (view == 'shift')
      const ReportColumn('shift', 'Смена', groupable: true, width: 24),
    if (view == 'day')
      const ReportColumn(
        'day',
        'День',
        type: ReportValueType.date,
        groupable: true,
      ),
    if (has('checks'))
      const ReportColumn(
        'checks',
        'Платежей',
        type: ReportValueType.number,
        summable: true,
      ),
    if (has('received'))
      const ReportColumn(
        'received',
        'Поступило, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    if (has('cash') && method == null) ...const <ReportColumn>[
      ReportColumn(
        'cash',
        'наличными, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      ReportColumn(
        'noncash',
        'безналичными, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    ],
    if (has('refunds'))
      const ReportColumn(
        'refunds',
        'Возвраты, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    if (has('expenses'))
      const ReportColumn(
        'expenses',
        'Расходы, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    if (has('withdrawals'))
      const ReportColumn(
        'withdrawals',
        'Изъятия, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    if (has('deposits'))
      const ReportColumn(
        'deposits',
        'Внесения, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    const ReportColumn(
      'ops',
      'Операций',
      type: ReportValueType.number,
      summable: true,
    ),
    if (view == 'day') ...dayGroupColumns(l.range),
  ];

  bool keep(LedgerOperation o) =>
      (types == null || types.contains(o.type)) &&
      (clinic == null || (o.clinicId ?? '') == clinic);
  // Отбор способа — доля операции в этом способе (у смешанной оплаты — её
  // наличная или безналичная часть, а не весь чек).
  final source = <LedgerOperation>[
    for (final o
        in method == null
            ? l.operations
            : l.drill(LedgerGroup.method, method).operations)
      if (keep(o)) o,
  ];

  /// Сумма вида из раздела [section] — правилом _foundOr: неполный раздел
  /// и ни одной операции вида у сотрудника — «—», а не 0. Раньше «—» было
  /// только при сбое, и у завхоза, который платежей не принимает, при
  /// усечённых платежах стояло «Поступило 0» как факт.
  num? kind(String section, num v, int found) => _foundOr(
    c.isFailed(section),
    _anyPartial(c, <String>[section]),
    v,
    found,
  );

  Map<String, Object?> values(OpSums s) {
    final cash = s.receivedBy.cash;
    final received = _foundOr(payF, payP, s.received, s.checks);
    return <String, Object?>{
      // «Платежей», «наличными», «безналичными» — разбивка найденного, идут
      // за «Поступило».
      if (has('checks')) 'checks': received == null ? null : s.checks,
      if (has('received')) 'received': received,
      if (has('cash') && method == null) ...<String, Object?>{
        'cash': received == null ? null : cash,
        'noncash': received == null ? null : s.received - cash,
      },
      if (has('refunds')) 'refunds': kind(kSecRefunds, s.refunds, s.refundOps),
      if (has('expenses'))
        'expenses': kind(kSecExpenses, s.expenses, s.expenseOps),
      if (has('withdrawals'))
        'withdrawals': kind(kSecWithdrawals, s.withdrawals, s.withdrawalOps),
      if (has('deposits'))
        'deposits': kind(kSecAdjustments, s.deposits, s.depositOps),
      'ops': opsFailed ? null : s.ops,
    };
  }

  // Строка — сотрудник (а у владельца «все клиники» — сотрудник в клинике:
  // кассир работает в своей клинике, и сводить их по клиникам нужно без
  // пересчёта руками).
  final groups = <String, List<LedgerOperation>>{};
  final groupKeys = <String, (String, String)>{};
  for (final o in source) {
    final uid = o.by ?? '';
    final cl = ctx.multiClinic ? (o.clinicId ?? '') : '';
    final k = '$cl|$uid';
    groupKeys[k] = (cl, uid);
    (groups[k] ??= <LedgerOperation>[]).add(o);
  }
  final order = groups.keys.toList()
    ..sort((a, b) {
      final x = groupKeys[a]!, y = groupKeys[b]!;
      final n = ctx
          .staffName(x.$2)
          .toLowerCase()
          .compareTo(ctx.staffName(y.$2).toLowerCase());
      return n != 0 ? n : x.$1.compareTo(y.$1);
    });
  final rows = <ReportRow>[];
  for (final k in order) {
    final (cl, uid) = groupKeys[k]!;
    final ops = groups[k]!;
    final name = ctx.staffName(uid);
    final clinicName = ctx.multiClinic ? ctx.clinicName(cl) : null;
    final baseId = ctx.multiClinic
        ? '${cl.isEmpty ? '~none' : cl}|${uid.isEmpty ? '~none' : uid}'
        : (uid.isEmpty ? '~none' : uid);
    if (view == 'cashier') {
      rows.add(
        ReportRow(
          id: baseId,
          values: <String, Object?>{
            'name': name,
            'clinic': ?clinicName,
            ...values(OpSums.of(ops)),
          },
          drill: _drillOf(name, ops),
        ),
      );
      continue;
    }
    // Кассир × смена / день: каждая операция — в одной паре.
    final cells = <String, List<LedgerOperation>>{};
    for (final o in ops) {
      final cell = view == 'shift' ? (o.shiftId ?? '') : o.day;
      (cells[cell] ??= <LedgerOperation>[]).add(o);
    }
    final shiftOrder = <String, String>{
      for (final line in l.shiftLines)
        line.key:
            '2${line.shift?.openedAt?.toIso8601String() ?? line.shift?.day ?? line.key}',
    };
    final cellOrder = cells.keys.toList()
      ..sort(
        (a, b) => view == 'shift'
            ? (shiftOrder[a] ?? (a.isEmpty ? '0' : '1$a')).compareTo(
                shiftOrder[b] ?? (b.isEmpty ? '0' : '1$b'),
              )
            : a.compareTo(b),
      );
    for (final cell in cellOrder) {
      final shiftLabel = view == 'shift' ? _shiftName(ctx, cell) : null;
      rows.add(
        ReportRow(
          id: '$baseId|${cell.isEmpty ? '~none' : cell}',
          values: <String, Object?>{
            'name': name,
            'clinic': ?clinicName,
            if (view == 'shift')
              'shift': ReportText(
                shiftLabel!,
                sortKey: shiftOrder[cell] ?? (cell.isEmpty ? '0' : '1$cell'),
              ),
            if (view == 'day') 'day': cell,
            ...values(OpSums.of(cells[cell]!)),
            if (view == 'day') ...dayGroupValues(cell, l.range),
          },
          drill: _drillOf(
            '$name · ${shiftLabel ?? reportDate(cell)}',
            cells[cell]!,
          ),
        ),
      );
    }
  }
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: _warningsFor(ctx, _cashierSections),
    failedSections: _failedLabels(c, _cashierSections),
    partialColumns: _partialCols(c, <String, List<String>>{
      'received': const <String>[kSecPayments],
      'checks': const <String>[kSecPayments],
      'cash': const <String>[kSecPayments],
      'noncash': const <String>[kSecPayments],
      'refunds': const <String>[kSecRefunds],
      'expenses': const <String>[kSecExpenses],
      'withdrawals': const <String>[kSecWithdrawals],
      'deposits': const <String>[kSecAdjustments],
      'ops': <String>{
        for (final t in types ?? LedgerOpType.values) _sectionOfType[t]!,
      }.toList(),
    }),
    notes: <String>[
      'Сотрудник — тот, кто провёл операцию: принял оплату, оформил возврат, '
          'записал расход.',
      '«Операций» — вместе со сторнированными и счетами в долг.',
      if (method != null)
        'Отбор «Способ оплаты» берёт долю каждой операции в этом способе: у '
            'смешанной оплаты — только её часть.',
      if (types != null)
        'Отбор «Вид операции»: графы другого вида не показаны — они к отбору '
            'не относятся.',
      if (view != 'cashier')
        'Каждая операция — ровно в одной строке: подытоги по сотруднику и '
            'по ${view == 'shift' ? 'смене' : 'дню'} складываются без '
            'двойного счёта.',
    ],
    emptyText: 'За период операций нет',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 13. Финансовые операции (реестр)
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _registrySections = <String>{
  kSecPayments,
  kSecRefunds,
  kSecInvoices,
  kSecExpenses,
  kSecWithdrawals,
  kSecAdjustments,
};

const Set<LedgerOpType> _inflowTypes = <LedgerOpType>{
  LedgerOpType.sale,
  LedgerOpType.debtPayment,
  LedgerOpType.deposit,
  LedgerOpType.correctionIn,
};

const Set<LedgerOpType> _outflowTypes = <LedgerOpType>{
  LedgerOpType.refund,
  LedgerOpType.expense,
  LedgerOpType.withdrawal,
  LedgerOpType.correctionOut,
};

final ReportDefinition kReportRegistry = ReportDefinition(
  id: 'registry',
  number: 13,
  title: 'Финансовые операции (реестр)',
  description:
      'Все платежи, возвраты, счета, расходы, изъятия, внесения и '
      'корректировки периода — с отбором по виду.',
  group: kReportGroupJournals,
  sections: _registrySections,
  filtersOf: (ctx) {
    final types = <LedgerOpType>{for (final o in ctx.ledger.operations) o.type};
    return <ReportFilter>[
      ReportFilter(
        key: 'type',
        label: 'Вид операции',
        options: <ReportFilterOption>[
          for (final t in LedgerOpType.values)
            if (types.contains(t))
              ReportFilterOption(t.name, kLedgerOpTypeLabels[t]!),
        ],
      ),
      ReportFilter(
        key: 'method',
        label: 'Способ',
        options: _methodOptions(ctx.ledger.operations),
      ),
      _staffFilter(ctx, ctx.ledger.operations),
      const ReportFilter(
        key: 'mark',
        label: 'Пометки',
        options: <ReportFilterOption>[
          ReportFilterOption('voided', 'Погашенные'),
          ReportFilterOption('override', 'Без смены (исключение)'),
          ReportFilterOption('legacy', 'Старая схема'),
          ReportFilterOption('inferred', 'Смена — по времени'),
        ],
      ),
    ];
  },
  build: _buildRegistry,
);

ReportData _buildRegistry(ReportContext ctx, Map<String, String?> f) {
  final l = ctx.ledger;
  final c = ctx.completeness;
  final typeName = f['type'];
  final type = typeName == null
      ? null
      : LedgerOpType.values.firstWhere((t) => t.name == typeName);
  final method = f['method'];
  final staff = f['staff'];
  final mark = f['mark'];
  // Отбор способа — доля операции в этом способе (наличная часть
  // смешанной оплаты), а не весь чек.
  final source = method == null
      ? l.operations
      : l.drill(LedgerGroup.method, method).operations;
  bool keep(LedgerOperation o) {
    if (type != null && o.type != type) return false;
    if (!_byStaff(o, staff)) return false;
    return switch (mark) {
      'voided' => o.voided,
      'override' => o.isOverride,
      'legacy' => o.legacy,
      'inferred' => o.shiftInferred,
      _ => true,
    };
  }

  final cols = <ReportColumn>[
    const ReportColumn('when', 'Дата и время', width: 15),
    const ReportColumn('type', 'Вид', groupable: true, width: 14),
    const ReportColumn('subject', 'Пациент / статья', primary: true),
    if (type == null) ...const <ReportColumn>[
      ReportColumn(
        'inflow',
        'Приход, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      ReportColumn(
        'outflow',
        'Расход, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      ReportColumn(
        'debt',
        'Счёт в долг, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    ] else
      const ReportColumn(
        'amount',
        'Сумма, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    const ReportColumn('method', 'Способ', groupable: true),
    const ReportColumn('staff', 'Сотрудник', groupable: true),
    const ReportColumn('shift', 'Смена', groupable: true, width: 22),
    const ReportColumn('note', 'Комментарий', width: 24),
  ];
  final rows = <ReportRow>[];
  for (final o in source) {
    if (!keep(o)) continue;
    final at = o.at;
    final when = at == null
        ? ReportText(reportDate(o.day), sortKey: o.day)
        : ReportText(
            '${reportDate(o.day)} '
            '${at.hour.toString().padLeft(2, '0')}:'
            '${at.minute.toString().padLeft(2, '0')}',
            sortKey: '${o.day} ${at.toIso8601String()}',
          );
    final patient = (o.patientName ?? '').trim();
    final subject = patient.isNotEmpty
        ? patient
        : ((o.category ?? '').trim().isNotEmpty
              ? o.category!.trim()
              : o.typeLabel);
    final a = o.effectiveAmount;
    rows.add(
      ReportRow(
        id: '${o.collection}/${o.docId}',
        // Из трёх денежных колонок у операции заполнена одна; в двух других
        // ключа НЕТ — «не применимо», а не «неизвестно»: итог по колонке
        // складывает только свои операции и не помечается неполным.
        values: <String, Object?>{
          'when': when,
          'type': o.typeLabel,
          'subject': subject,
          if (type == null) ...<String, Object?>{
            if (_inflowTypes.contains(o.type)) 'inflow': a,
            if (_outflowTypes.contains(o.type)) 'outflow': a,
            if (o.type == LedgerOpType.invoice) 'debt': a,
          } else
            'amount': a,
          'method': o.methodLabel,
          'staff': ctx.staffName(o.by),
          'shift': _shiftName(ctx, o.shiftId),
          'note': o.note,
        },
        voided: o.voided,
        voidReason: o.voidReason,
        marks: opMarks(o, ctx),
        search: o.voidReason ?? '',
        drill: _drillOf(subject, <LedgerOperation>[o]),
      ),
    );
  }
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: _warningsFor(ctx, _registrySections),
    failedSections: _failedLabels(c, _registrySections),
    partialColumns: _partialCols(c, <String, List<String>>{
      'inflow': <String>{
        for (final t in _inflowTypes) _sectionOfType[t]!,
      }.toList(),
      'outflow': <String>{
        for (final t in _outflowTypes) _sectionOfType[t]!,
      }.toList(),
      'debt': const <String>[kSecInvoices],
      'amount': <String>[if (type != null) _sectionOfType[type]!],
    }),
    notes: const <String>[
      'Приход — оплаты, оплаты долгов, внесения и корректировки в плюс. '
          'Расход — возвраты, расходы, изъятия и корректировки в минус. Счёт '
          'в долг — начисление, а не деньги.',
      'Погашенные операции видны перечёркнутыми и в итоги не входят.',
    ],
    emptyText: 'За период операций нет',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 14. Аудит действий
// ─────────────────────────────────────────────────────────────────────────────

/// Модули журнала, относящиеся к деньгам: касса (платежи, возвраты, счета,
/// расходы, смены, ККМ), выработка, финансы, прайс и себестоимость.
const Set<String> kFinanceAuditModules = <String>{
  'payments',
  'payroll',
  'finance',
  'services',
  'service_costing',
};

/// Запись журнала — финансовая: модуль из [kFinanceAuditModules], оплата
/// приёма (она пишется модулем «Регистратура») или выгрузка старого отчёта
/// за период — в его файле поступления, возвраты, расходы и результат.
bool isFinanceAudit(AuditEntry e) =>
    kFinanceAuditModules.contains(e.module) ||
    (e.module == 'visits' && e.action == 'mark_paid') ||
    (e.module == 'reports' && e.action == 'export');

/// Подписи объектов журнала — вместо латинских кодов сущностей.
const Map<String, String> kAuditEntityLabels = <String, String>{
  'payment': 'Платёж',
  'payment_refund': 'Возврат',
  'invoice': 'Счёт',
  'cash_expense': 'Расход',
  'expense_category': 'Статья расходов',
  'cash_withdrawal': 'Изъятие',
  'cash_shift': 'Смена кассы',
  'cash_adjustment': 'Корректировка кассы',
  'cash_register': 'Касса',
  'kkm_shift': 'Смена ККМ',
  'payout': 'Выплата процента',
  'payroll_run': 'Начисление процента',
  'service': 'Услуга прайса',
  'visit': 'Приём',
  'report': 'Отчёт',
};

String auditEntityLabel(String code) => kAuditEntityLabels[code] ?? code;

/// Выбранная клиника журнала — у «все клиники» журнал только текущей.
final ReportDefinition kReportAudit = ReportDefinition(
  id: 'audit',
  number: 14,
  title: 'Аудит действий',
  description:
      'Журнал изменений по кассе, выработке и финансам за период: кто, когда '
      'и что сделал.',
  group: kReportGroupJournals,
  sections: const <String>{},
  permission: 'audit.read',
  module: kModAudit,
  deniedReason: 'нет права на журнал изменений',
  moduleOffReason: 'у клиники выключен модуль журнала',
  filtersOf: (ctx) {
    final entries = <AuditEntry>[
      for (final e in ctx.audit?.entries ?? const <AuditEntry>[])
        if (isFinanceAudit(e)) e,
    ];
    final modules = <String>{for (final e in entries) e.module};
    final actions = <String>{for (final e in entries) e.action};
    final who = <String, String>{
      for (final e in entries) (e.createdBy ?? ''): e.whoDisplay,
    };
    int byLabel(ReportFilterOption a, ReportFilterOption b) =>
        a.label.toLowerCase().compareTo(b.label.toLowerCase());
    return <ReportFilter>[
      ReportFilter(
        key: 'module',
        label: 'Модуль',
        options: <ReportFilterOption>[
          for (final m in modules) ReportFilterOption(m, auditModuleLabel(m)),
        ]..sort(byLabel),
      ),
      ReportFilter(
        key: 'action',
        label: 'Действие',
        options: <ReportFilterOption>[
          for (final a in actions) ReportFilterOption(a, auditActionLabel(a)),
        ]..sort(byLabel),
      ),
      ReportFilter(
        key: 'staff',
        label: 'Сотрудник',
        options: <ReportFilterOption>[
          for (final e in who.entries) ReportFilterOption(e.key, e.value),
        ]..sort(byLabel),
      ),
    ];
  },
  build: _buildAudit,
);

/// «Аудит действий» у владельца платформы без разрешения клиники на
/// медданные (фаза 5ж): финансовые записи журнала не читались.
const String kAuditReportMedClosedText =
    'Записи журнала о платежах, кассе и финансах этой клиники закрыты для '
    'владельца платформы вместе с медданными: без разрешения клиники '
    'читаются только записи о сотрудниках, ролях, клинике и настройках. '
    'Доступ открывает супер-админ клиники в «Настройках клиники». Суммы '
    'платежей, возвратов и смен — в других отчётах «Финансов».';

ReportData _buildAudit(ReportContext ctx, Map<String, String?> f) {
  final page = ctx.audit;
  if (page == null) {
    return const ReportData.unavailable('Журнал изменений не загружен.');
  }
  // Владелец платформы без разрешения клиники на медданные (фаза 5ж):
  // журнал прочитан только по модулям сотрудников, ролей, клиники и
  // настроек — финансовых записей среди них не бывает. Пустой отчёт читался
  // бы как «денежных действий за период не было» (ревью 5ж), поэтому —
  // «закрыто» с причиной.
  if (page.medClosed) {
    return const ReportData.unavailable(kAuditReportMedClosedText);
  }
  final module = f['module'];
  final action = f['action'];
  final staff = f['staff'];
  const cols = <ReportColumn>[
    ReportColumn('when', 'Дата и время', width: 15),
    ReportColumn('module', 'Модуль', groupable: true, width: 14),
    ReportColumn('action', 'Действие', groupable: true, width: 18),
    ReportColumn('entity', 'Объект', groupable: true, width: 16),
    ReportColumn('summary', 'Описание', primary: true, width: 34),
    ReportColumn('who', 'Сотрудник', groupable: true),
  ];
  final all = page.entries.where(isFinanceAudit).toList();
  final rows = <ReportRow>[];
  for (final e in all) {
    if (module != null && e.module != module) continue;
    if (action != null && e.action != action) continue;
    if (staff != null && (e.createdBy ?? '') != staff) continue;
    rows.add(
      ReportRow(
        id: e.id,
        values: <String, Object?>{
          'when': ReportText(
            e.whenDisplay,
            sortKey: e.createdAt?.toIso8601String() ?? '',
          ),
          'module': e.moduleLabel,
          'action': e.actionLabel,
          'entity': auditEntityLabel(e.entity),
          'summary': e.summary ?? '—',
          'who': e.whoDisplay,
        },
        search: <String>[
          e.entityId ?? '',
          for (final v in e.changes.values) v.toString(),
        ].join(' '),
        details: () => <(String, String)>[
          ('Когда', e.whenDisplay),
          ('Модуль', e.moduleLabel),
          ('Действие', e.actionLabel),
          (
            'Объект',
            '${auditEntityLabel(e.entity)}'
                '${e.entityId == null ? '' : ' · ${e.entityId}'}',
          ),
          ('Сотрудник', e.whoDisplay),
          if (e.summary != null) ('Описание', e.summary!),
          for (final ch in e.changes.entries) (ch.key, '${ch.value}'),
        ],
      ),
    );
  }
  return ReportData(
    columns: cols,
    rows: rows,
    warnings: <String>[
      if (page.truncated)
        'Журнал за период длиннее, чем удалось прочитать: показаны последние '
            'записи всех модулей, финансовые среди них — не все. Сузьте '
            'период.',
    ],
    notes: <String>[
      'Модули: касса (платежи, возвраты, счета, расходы, смены'
          '${ctx.kkm ? ', ККМ' : ''}), выработка, финансы, прайс-лист и '
          'себестоимость; плюс оплата приёмов в регистратуре.',
      if (ctx.multiClinic)
        'Журнал — только текущей клиники сессии: журналы других клиник '
            'здесь не читаются.',
    ],
    emptyText: 'За период финансовых записей в журнале нет',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Реестр отчётов
// ─────────────────────────────────────────────────────────────────────────────

/// Все 15 отчётов в порядке PLAN.md §5; 15-й — «Прибыльность услуг» (ТЗ
/// «KPI по услугам», этап 2).
final List<ReportDefinition> kFinanceReports = <ReportDefinition>[
  kReportIncome,
  kReportExpenses,
  kReportCashflow,
  kReportCashbook,
  kReportShifts,
  kReportMethods,
  kReportRefunds,
  kReportReceivables,
  kReportPerformers,
  kReportServices,
  kReportClinics,
  kReportCashiers,
  kReportRegistry,
  kReportAudit,
  kReportServiceKpi,
  // 16. Отклонение цены от прайса — единственная защита цены строки,
  // которую пишет клиент (docs/ibn_sina/PLAN.md §2.4, фаза 1).
  kReportPriceDeviation,
];

ReportDefinition? reportById(String id) {
  for (final r in kFinanceReports) {
    if (r.id == id) return r;
  }
  return null;
}

/// Строит отчёт [def] с действующими значениями фильтров.
ReportData buildReport(
  ReportDefinition def,
  ReportContext ctx, [
  Map<String, String?> raw = const <String, String?>{},
]) {
  final filters = def.filtersOf(ctx);
  return def.build(ctx, effectiveFilterValues(filters, raw));
}
