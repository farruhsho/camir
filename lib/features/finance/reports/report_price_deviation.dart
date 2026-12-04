import '../../../core/utils/formatters.dart' show formatMoney;
import '../../payments/domain/payment.dart';
import '../../payments/domain/receipt.dart' show receiptShortNo;
import '../../visits/domain/visit.dart';
import '../domain/finance_ledger.dart'
    show kLedgerSectionLabels, kSecPayments, kSecVisits;
import '../domain/service_contribution.dart' show KpiSourceState;
import 'report_context.dart';
import 'report_definitions.dart';
import 'report_engine.dart';

/// Отчёт 16 «Отклонение цены от прайса» (docs/ibn_sina/PLAN.md §2.4, фаза 1).
///
/// ЗАЧЕМ. Цену строки посещения и платежа пишет КЛИЕНТ — снимком прайса на
/// момент записи. Правила Firestore сверить её с прайсом не могут: циклов
/// нет, а обращений к документам на пакет не больше двадцати (так же
/// устроены строки платежа). Значит, единственная защита цены строки — этот
/// отчёт: без него неверная цена (ошибка старой вкладки, ручная правка,
/// «своя услуга» с ценой от руки) не видна никому.
///
/// Что в нём — каждая строка за период, у которой:
///  * цена отличается от ТЕКУЩЕЙ цены её услуги (`service_id`);
///  * услуга с НЕфиксированной ценой (`services.price_fixed: false`), и
///    сумму ввели при регистрации не ту, что в прайсе, — отдельной группой
///    «Цена при регистрации (меняется)»: это не отклонение (цена такой
///    услуги и должна меняться), но и не пропуск — число и сумма сказаны;
///  * нет ссылки на прайс («своя услуга»);
///  * услуга скрыта из прайса, удалена или в прайсе без цены;
///  * сверить нельзя (прайс не загрузился, скрыт правами или прочитан не
///    весь) — словами, а не пропуском.
/// Совпадающие строки показывает отбор «Все строки».
///
/// Сравнение — с ТЕКУЩЕЙ ценой прайса: история цен не хранится, поэтому
/// строка, проданная до переоценки, тоже попадёт в отчёт. Это сказано в
/// пояснениях — отклонение не значит ошибку, оно значит «проверьте».

// ─────────────────────────────────────────────────────────────────────────────
// Состояния строки
// ─────────────────────────────────────────────────────────────────────────────

/// Чем строка отличается от прайса.
enum PriceLineState {
  /// Цена совпадает с текущей ценой услуги.
  same,

  /// Цена отличается.
  differs,

  /// Цена отличается, но у услуги она НЕ фиксированная: сумму вводит
  /// регистратор (фиброскан). Не отклонение — своя группа, с числом и
  /// суммой, чтобы ничего не пропало молча.
  variable,

  /// Нет `service_id` — «своя услуга», цену вписали от руки.
  custom,

  /// Услуга есть в прайсе, но скрыта (не продаётся).
  archived,

  /// Услуги с таким id в прочитанном прайсе нет (удалена или чужая).
  missing,

  /// В прайсе у услуги нет цены — сравнивать не с чем.
  noListPrice,

  /// Строку не прочитать (строки посещения не разобрались).
  unreadable,

  /// Прайс не загружался, скрыт правами или прочитан не весь — сверить
  /// нельзя.
  unknown,
}

/// Подписи состояний — в таблицу, выгрузку и группировку.
const Map<PriceLineState, String> kPriceLineStateLabels =
    <PriceLineState, String>{
      PriceLineState.same: 'Совпадает с прайсом',
      PriceLineState.differs: 'Цена отличается',
      PriceLineState.variable: 'Цена при регистрации (меняется)',
      PriceLineState.custom: 'Своя услуга — нет ссылки на прайс',
      PriceLineState.archived: 'Услуга скрыта из прайса',
      PriceLineState.missing: 'Услуги нет в прайсе',
      PriceLineState.noListPrice: 'В прайсе у услуги нет цены',
      PriceLineState.unreadable: 'Строки приёма не читаются',
      PriceLineState.unknown: 'Сверить нельзя: прайс неизвестен',
    };

/// Откуда строка: чек или приём, по которому чека нет.
const String kPriceSourcePayment = 'payment';
const String kPriceSourceVisit = 'visit';

const Map<String, String> kPriceSourceLabels = <String, String>{
  kPriceSourcePayment: 'Чек',
  kPriceSourceVisit: 'Приём без чека',
};

/// Строка документа, которую сверяем с прайсом.
class PriceLine {
  const PriceLine({
    required this.id,
    required this.source,
    required this.day,
    required this.document,
    required this.patient,
    required this.service,
    required this.qty,
    required this.price,
    this.serviceId,
    this.unreadable = false,
  });

  /// [kPriceSourcePayment] или [kPriceSourceVisit].
  final String source;

  /// Устойчивый id строки: `payments/<id>#<n>` или `visits/<id>#<n>`.
  final String id;
  final String day;

  /// «Чек ABC123» / «Приём № 12».
  final String document;
  final String patient;

  /// Название услуги так, как оно записано в строке.
  final String service;
  final num qty;

  /// Цена ОДНОЙ единицы в строке; `null` — не записана или не читается.
  final num? price;
  final String? serviceId;

  /// Строку не удалось прочитать (у посещения «строк не читается»).
  final bool unreadable;
}

/// Прайс для сверки: состояние источника, цены и действующие услуги.
class PriceCatalog {
  const PriceCatalog({
    required this.state,
    this.prices = const <String, num?>{},
    this.active = const <String, bool>{},
    this.fixed = const <String, bool>{},
  });

  /// Из источников отчёта 15 ([ReportContext.serviceKpi]); `null` — прайс не
  /// загружался.
  factory PriceCatalog.of(ReportContext ctx) {
    final k = ctx.serviceKpi;
    if (k == null) {
      return const PriceCatalog(state: KpiSourceState.notLoaded);
    }
    return PriceCatalog(
      state: k.catalog,
      prices: k.servicePrices,
      active: k.serviceActive,
      fixed: k.servicePriceFixed,
    );
  }

  final KpiSourceState state;
  final Map<String, num?> prices;
  final Map<String, bool> active;

  /// id услуги → фиксированная ли цена; нет ключа — фиксированная (как у
  /// документа без поля).
  final Map<String, bool> fixed;

  bool get usable =>
      state == KpiSourceState.loaded || state == KpiSourceState.truncated;
}

/// Состояние строки [l] против прайса [c].
///
/// Порядок важен: «своя услуга» и нечитаемая строка известны без прайса;
/// дальше — без прайса ничего не утверждаем; услуга, не найденная в
/// УСЕЧЁННОМ прайсе, — не «нет в прайсе», а «сверить нельзя»: она могла
/// оказаться за потолком выборки.
PriceLineState priceLineState(PriceLine l, PriceCatalog c) {
  if (l.unreadable) return PriceLineState.unreadable;
  final id = l.serviceId;
  if (id == null || id.isEmpty) return PriceLineState.custom;
  if (!c.usable) return PriceLineState.unknown;
  if (!c.prices.containsKey(id)) {
    return c.state == KpiSourceState.truncated
        ? PriceLineState.unknown
        : PriceLineState.missing;
  }
  if (c.active[id] == false) return PriceLineState.archived;
  final list = c.prices[id];
  if (list == null) return PriceLineState.noListPrice;
  final price = l.price;
  if (price == null) return PriceLineState.unreadable;
  if (sameMoney(price, list)) return PriceLineState.same;
  // Нефиксированная цена СЕЙЧАС: истории выключателя нет, как и истории
  // цен (см. пояснения отчёта).
  return c.fixed[id] == false
      ? PriceLineState.variable
      : PriceLineState.differs;
}

/// Строки платежей периода: по одной на строку чека.
List<PriceLine> paymentPriceLines(Iterable<Payment> payments) => <PriceLine>[
  for (final p in payments)
    for (var i = 0; i < p.items.length; i++)
      PriceLine(
        id: 'payments/${p.id}#$i',
        source: kPriceSourcePayment,
        day: p.day,
        document: 'Чек ${receiptShortNo(p.id)}',
        patient: p.patientName.trim().isEmpty
            ? 'Без карты'
            : p.patientName.trim(),
        service: p.items[i].service.trim().isEmpty
            ? 'Услуга без названия'
            : p.items[i].service.trim(),
        qty: p.items[i].qty,
        price: p.items[i].price,
        serviceId: _blank(p.items[i].serviceId),
      ),
];

/// Статусы приёмов, по которым денег не было: сверять нечего.
const Set<String> _visitNoMoney = <String>{'cancelled', 'no_show'};

/// Статусы оплаченного приёма.
const Set<String> _visitPaid = <String>{'paid', 'done'};

/// Строки приёмов периода, по которым ЧЕКА НЕТ: ждут оплаты или отмечены
/// оплаченными без ссылки на платёж (клиника без «Кассы», старые записи).
/// Оплаченный приём с платежом сверяется по строкам чека — оплата
/// посещения пишет строку чека на каждую его услугу (C3), и вторая строка
/// того же приёма задвоила бы суммы отчёта.
///
/// У посещения из нескольких услуг — по строке на услугу, у прежнего
/// приёма — одна (его услуга и цена). Возвращает ещё, сколько приёмов
/// пропущено и почему, — пропуск говорится словами.
({List<PriceLine> lines, int noMoney, int noService, int paid}) visitPriceLines(
  Iterable<Visit> visits,
) {
  final lines = <PriceLine>[];
  var noMoney = 0;
  var noService = 0;
  var paid = 0;
  for (final v in visits) {
    if (_visitNoMoney.contains(v.status)) {
      noMoney++;
      continue;
    }
    if (_visitPaid.contains(v.status) && _blank(v.paymentId) != null) {
      paid++;
      continue;
    }
    final patient = v.patientName.trim().isEmpty
        ? 'Без имени'
        : v.patientName.trim();
    final doc = 'Приём № ${v.queueNumber}';
    if (v.hasItems) {
      final items = v.items ?? const <VisitItem>[];
      for (var i = 0; i < items.length; i++) {
        lines.add(
          PriceLine(
            id: 'visits/${v.id}#$i',
            source: kPriceSourceVisit,
            day: v.day,
            document: doc,
            patient: patient,
            service: items[i].name,
            qty: items[i].qty,
            price: items[i].price,
            serviceId: _blank(items[i].serviceId),
          ),
        );
      }
      if (v.itemsUnreadable > 0) {
        lines.add(
          PriceLine(
            id: 'visits/${v.id}#unreadable',
            source: kPriceSourceVisit,
            day: v.day,
            document: doc,
            patient: patient,
            service: 'Строк не читается: ${v.itemsUnreadable}',
            qty: v.itemsUnreadable,
            price: null,
            unreadable: true,
          ),
        );
      }
      continue;
    }
    // Прежний приём: услуга и цена — поля самого приёма. Ни услуги, ни
    // цены — бесплатный приём без прайса, сверять нечего (сказано словами).
    if (_blank(v.serviceId) == null && v.servicePrice == null) {
      noService++;
      continue;
    }
    final name = v.serviceName?.trim() ?? '';
    lines.add(
      PriceLine(
        id: 'visits/${v.id}#0',
        source: kPriceSourceVisit,
        day: v.day,
        document: doc,
        patient: patient,
        service: name.isEmpty ? 'Услуга без названия' : name,
        qty: 1,
        price: v.servicePrice,
        serviceId: _blank(v.serviceId),
      ),
    );
  }
  return (lines: lines, noMoney: noMoney, noService: noService, paid: paid);
}

String? _blank(String? s) {
  final t = s?.trim();
  return (t == null || t.isEmpty) ? null : t;
}

// ─────────────────────────────────────────────────────────────────────────────
// Определение
// ─────────────────────────────────────────────────────────────────────────────

const String _showIssues = 'issues';
const String _showAll = 'all';

const Set<String> _priceSections = <String>{kSecPayments, kSecVisits};

/// Слова о прайсе, когда сверить нельзя, — по состоянию источника.
String? priceCatalogWarning(KpiSourceState s) => switch (s) {
  KpiSourceState.loaded => null,
  KpiSourceState.truncated =>
    'Прайс прочитан не весь (услуг больше, чем читается за раз): строки, '
        'чьей услуги нет среди прочитанных, помечены «сверить нельзя», а не '
        '«нет в прайсе».',
  KpiSourceState.denied =>
    'Прайс скрыт правами (нужно право «Услуги: просмотр» или приём '
        'оплаты): ни одну строку со ссылкой на прайс сверить нельзя.',
  KpiSourceState.failed =>
    'Прайс не загрузился: строки со ссылкой на прайс не сверены — это не '
        'значит, что отклонений нет.',
  KpiSourceState.allClinics =>
    'Режим «Все клиники»: у каждой клиники свой прайс, сверка — только по '
        'одной клинике. Выберите клинику.',
  KpiSourceState.moduleOff || KpiSourceState.notLoaded =>
    'Прайс не загружался: строки со ссылкой на прайс не сверены.',
};

final ReportDefinition kReportPriceDeviation = ReportDefinition(
  id: 'price_deviation',
  number: 16,
  title: 'Отклонение цены от прайса',
  description:
      'Строки чеков и приёмов, чья цена расходится с текущим прайсом, «свои '
      'услуги» без ссылки на прайс и услуги, скрытые из прайса или удалённые.',
  group: kReportGroupJournals,
  sections: _priceSections,
  filtersOf: (ctx) => <ReportFilter>[
    ReportFilter(
      key: 'source',
      label: 'Строки',
      options: <ReportFilterOption>[
        for (final e in kPriceSourceLabels.entries)
          ReportFilterOption(e.key, e.value),
      ],
    ),
    const ReportFilter(
      key: 'show',
      label: 'Показать',
      defaultValue: _showIssues,
      options: <ReportFilterOption>[
        ReportFilterOption(_showIssues, 'Отклонения и несверенное'),
        ReportFilterOption(_showAll, 'Все строки'),
      ],
    ),
  ],
  build: _buildPriceDeviation,
);

const List<ReportColumn> _columns = <ReportColumn>[
  ReportColumn('day', 'День', type: ReportValueType.date),
  ReportColumn('source', 'Откуда', groupable: true, width: 12),
  ReportColumn('document', 'Документ', width: 14),
  ReportColumn('patient', 'Пациент', width: 20),
  ReportColumn('service', 'Услуга в строке', primary: true, groupable: true),
  ReportColumn('state', 'Сверка с прайсом', groupable: true, width: 24),
  ReportColumn('qty', 'Кол-во', type: ReportValueType.number, summable: true),
  ReportColumn('linePrice', 'Цена в строке, сом', type: ReportValueType.money),
  ReportColumn(
    'listPrice',
    'Цена в прайсе сейчас, сом',
    type: ReportValueType.money,
  ),
  ReportColumn(
    'diff',
    'Разница за ед., сом',
    type: ReportValueType.money,
    signed: true,
  ),
  // Отклонение бывает и в плюс, и в минус: неизвестная строка могла бы
  // итог и поднять, и опустить — «не менее» было бы неправдой.
  ReportColumn(
    'diffTotal',
    'Отклонение по строке, сом',
    type: ReportValueType.money,
    signed: true,
    summable: true,
    unknownBlanksTotal: true,
  ),
  ReportColumn(
    'amount',
    'Сумма строки, сом',
    type: ReportValueType.money,
    summable: true,
  ),
];

ReportData _buildPriceDeviation(ReportContext ctx, Map<String, String?> f) {
  final catalog = PriceCatalog.of(ctx);
  final source = f['source'];
  final all = f['show'] == _showAll;
  final c = ctx.completeness;
  final sections = <String>{
    if (source != kPriceSourceVisit) kSecPayments,
    if (source != kPriceSourcePayment) kSecVisits,
  };

  final visits = visitPriceLines(ctx.input.visits);
  final lines = <PriceLine>[
    if (source != kPriceSourceVisit) ...paymentPriceLines(ctx.input.payments),
    if (source != kPriceSourcePayment) ...visits.lines,
  ];
  final showVisits = source != kPriceSourcePayment;

  final counts = <PriceLineState, int>{};
  // Сумма строк «цена при регистрации» — по ВСЕМ строкам периода, а не по
  // показанным: её говорит пояснение.
  num variableSum = 0;
  final rows = <ReportRow>[];
  for (final l in lines) {
    final st = priceLineState(l, catalog);
    counts.update(st, (n) => n + 1, ifAbsent: () => 1);
    if (st == PriceLineState.variable) variableSum += l.price! * l.qty;
    if (!all && st == PriceLineState.same) continue;
    final id = l.serviceId;
    // Цена прайса применима, только если у строки есть услуга; известна —
    // если прайс прочитан и услуга в нём есть.
    final hasRef = id != null && !l.unreadable;
    final list = hasRef && catalog.usable ? catalog.prices[id] : null;
    final known = list != null && l.price != null;
    final diff = known ? l.price! - list : null;
    // Нефиксированная цена — не отклонение: графы отклонения к строке не
    // применимы (ключа нет), и в итог «Отклонение по строке» она не входит.
    final deviation = hasRef && st != PriceLineState.variable;
    rows.add(
      ReportRow(
        id: l.id,
        values: <String, Object?>{
          'day': l.day,
          'source': kPriceSourceLabels[l.source],
          'document': l.document,
          'patient': l.patient,
          'service': l.service,
          'state': kPriceLineStateLabels[st],
          'qty': l.unreadable ? null : l.qty,
          'linePrice': l.price,
          // «Своя услуга» — сравнивать не с чем: графы не применимы (ключа
          // нет), а не «неизвестны».
          if (hasRef) 'listPrice': list,
          if (deviation) 'diff': diff,
          if (deviation) 'diffTotal': diff == null ? null : diff * l.qty,
          'amount': l.price == null ? null : l.price! * l.qty,
        },
        marks: <String>[
          if (st == PriceLineState.differs && diff != null)
            diff > 0 ? 'дороже прайса' : 'дешевле прайса',
          if (st == PriceLineState.custom) 'цена вписана от руки',
          if (st == PriceLineState.variable) 'сумма введена при регистрации',
        ],
        search: '${l.document} ${id ?? ''}',
      ),
    );
  }

  String n(PriceLineState s) => '${counts[s] ?? 0}';
  final partial = sections.any(c.isPartial);
  return ReportData(
    columns: _columns,
    rows: rows,
    warnings: <String>[
      ...sectionWarnings(c, sections),
      ?priceCatalogWarning(catalog.state),
      if (showVisits && visits.noMoney > 0)
        'Отменённых приёмов и неявок за период: ${visits.noMoney} — не '
            'сверялись: денег по ним не было.',
      if (showVisits && visits.noService > 0)
        'Приёмов без услуги и без цены: ${visits.noService} — сверять не с '
            'чем.',
    ],
    failedSections: <String>[
      for (final s in sections)
        if (c.isFailed(s)) kLedgerSectionLabels[s] ?? s,
    ],
    partialColumns: partial
        ? const <String>{'qty', 'amount', 'diffTotal'}
        : const <String>{},
    notes: <String>[
      'Сверка — с ТЕКУЩЕЙ ценой прайса: истории цен нет, поэтому строка, '
          'проданная до переоценки, тоже покажется отклонением. Отклонение — '
          'повод проверить, а не доказательство ошибки.',
      'Скидка — не отклонение: цена в строке сравнивается до скидки.',
      'Всего строк: ${lines.length}; совпадают — ${n(PriceLineState.same)}, '
          'цена отличается — ${n(PriceLineState.differs)}, цена при '
          'регистрации — ${n(PriceLineState.variable)}, своих услуг — '
          '${n(PriceLineState.custom)}, скрыты из прайса — '
          '${n(PriceLineState.archived)}, нет в прайсе — '
          '${n(PriceLineState.missing)}, без цены в прайсе — '
          '${n(PriceLineState.noListPrice)}, не читаются — '
          '${n(PriceLineState.unreadable)}, сверить нельзя — '
          '${n(PriceLineState.unknown)}.',
      if ((counts[PriceLineState.variable] ?? 0) > 0)
        'Цена при регистрации (меняется): ${n(PriceLineState.variable)} '
            'строк на ${formatMoney(variableSum.toString())}. У этих услуг '
            'цена не фиксированная — сумму вводит регистратор, поэтому '
            'расхождение с прайсом не отклонение и в «Отклонение по строке» '
            'не входит. Выключатель смотрится по прайсу СЕЙЧАС.',
      if (showVisits)
        'Оплаченный приём сверяется по строкам своего чека '
            '(${visits.paid} за период), приём без чека — по своим строкам: '
            'одна услуга не считается дважды.',
    ],
    emptyText: lines.isEmpty || all
        ? 'За период строк нет'
        : 'За период все строки совпадают с прайсом',
    sortPresets: const <ReportSortPreset>[
      ReportSortPreset('Сильнее всего дороже прайса', 'diffTotal'),
      ReportSortPreset(
        'Сильнее всего дешевле прайса',
        'diffTotal',
        ascending: true,
      ),
    ],
  );
}
