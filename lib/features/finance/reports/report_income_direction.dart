/// Разрез «Доходы → По направлениям»: к какому направлению («Анализы»,
/// «Вакцинация», «Фиброскан»…) относится каждая строка чека и счёта.
///
/// ЗАЧЕМ. Владелец спросил прямо: сколько за период принесли анализы,
/// сколько вакцины. «По услугам» отвечал списком из десятков строк прайса —
/// сложить их по направлениям можно было только вручную в Excel, то есть уже
/// вне системы и без пометок о неполноте. Направление — свойство услуги в
/// «Направления и услуги» (`services.referral` → `referral_kinds`), и приём
/// хранит его снимок (`visits.referral`/`referral_name`, у посещения из
/// нескольких услуг — у каждой строки свой).
///
/// Здесь только чистая логика отнесения: ни одного чтения Firestore. Деньги —
/// те же операции [FinanceLedger], что у «По дням» и «По услугам», поэтому
/// итог разреза равен их итогу (каждая строка чека — ровно в одной строке
/// разреза, остаток «сумма чека ≠ сумма строк» — своей строкой). Проверяет
/// test/income_direction_report_test.dart.
library;

import '../../payments/domain/invoice.dart';
import '../../payments/domain/payment.dart';
import '../../reception/domain/reception_referrals.dart'
    show kServicesWithoutReferral;
import '../../referrals/domain/referral_kind.dart';
import '../../visits/domain/visit.dart';
import '../domain/finance_ledger.dart' show kUnallocatedRefundKey;
import '../domain/ledger_operation.dart';
import '../domain/service_contribution.dart' show KpiSourceState;
import 'report_context.dart';

/// Значение отбора «Разрез» отчёта «Доходы».
const String kIncomeViewDirection = 'direction';

/// Ключи строк, которые НЕ направления. Ключ направления — слаг
/// `[a-z0-9_-]` ([kReferralKeyPattern]), поэтому с `~…` он не совпадёт.
///
/// Услуга прайса, которой направление не назначено.
const String kDirNoneKey = '~none';

/// Строка чека без ссылки на прайс («своя услуга» со своей ценой).
const String kDirCustomKey = '~custom';

/// Строка ссылается на услугу, которой нет в прочитанном прайсе.
const String kDirMissingKey = '~missing';

/// Остаток «сумма чека не равна сумме строк» (правила их не связывают).
const String kDirRestKey = '~rest';

/// Возвраты, которые нельзя отнести к одному направлению, — тот же ключ,
/// что у «Возвратов без разбивки» разрезов ledger.
const String kDirRefundsKey = kUnallocatedRefundKey;

const String kDirNoneLabel = kServicesWithoutReferral;
const String kDirCustomLabel = 'Своя услуга (без направления)';
const String kDirMissingLabel = 'Услуга не найдена';
const String kDirMissingTruncatedLabel =
    'Услуга не найдена (прайс прочитан не весь)';
const String kDirRestLabel = 'Не разложено: сумма чека не равна сумме строк';
const String kDirRefundsLabel = 'Возвраты без разбивки по направлениям';

/// Строка разреза — настоящее направление, а не остаток.
bool isDirectionKey(String key) => key.isNotEmpty && !key.startsWith('~');

/// Порядок строк-остатков под направлениями.
const List<String> kDirResidualOrder = <String>[
  kDirNoneKey,
  kDirCustomKey,
  kDirMissingKey,
  kDirRestKey,
  kDirRefundsKey,
];

/// Откуда берутся направления: прайс клиники (`services.referral`) и
/// справочник направлений (`referral_kinds`) — оба читаются лениво, только
/// когда выбран этот разрез.
///
/// `null` в [ReportContext.directions] — не загружали (другие отчёты и
/// разрезы, тесты без прайса): разбивка недоступна, а не «пусто».
class DirectionSources {
  const DirectionSources({
    this.loading = false,
    this.catalog = KpiSourceState.notLoaded,
    this.serviceReferrals = const <String, String?>{},
    this.kinds = const <ReferralKind>[],
    this.kindsState = KpiSourceState.notLoaded,
  });

  /// Прайс или справочник ещё загружаются.
  final bool loading;

  /// Состояние прайса — те же состояния, что у отчётов 15 и 16 (нет права,
  /// не загрузился, «все клиники», усечён).
  final KpiSourceState catalog;

  /// Прайс: id услуги → ключ её направления СЕЙЧАС; значение `null` —
  /// направление не назначено; нет ключа — услуги нет среди прочитанных.
  final Map<String, String?> serviceReferrals;

  /// Справочник направлений клиники (включая скрытые — их строки в истории
  /// есть). Пусто, если не загрузился ([kindsState]).
  final List<ReferralKind> kinds;
  final KpiSourceState kindsState;

  /// По прайсу можно раскладывать (весь или часть).
  bool get catalogUsable =>
      catalog == KpiSourceState.loaded || catalog == KpiSourceState.truncated;

  // Равенство — по тем же объектам, что пришли из загрузки: экран отчёта
  // кэширует построенную таблицу и строит её заново только при новых
  // данных, а не на каждую букву в поиске.
  @override
  bool operator ==(Object other) =>
      other is DirectionSources &&
      other.loading == loading &&
      other.catalog == catalog &&
      identical(other.serviceReferrals, serviceReferrals) &&
      identical(other.kinds, kinds) &&
      other.kindsState == kindsState;

  @override
  int get hashCode => Object.hash(
    loading,
    catalog,
    identityHashCode(serviceReferrals),
    identityHashCode(kinds),
    kindsState,
  );
}

/// Почему разбить по направлениям нельзя — словами; `null` — можно.
///
/// Без прайса строки по направлениям НЕ раскладываются вовсе: собрать их
/// по названиям услуг значило бы выдумать направление, а показать только
/// строки со снимком приёма — выдать часть выручки за всю.
String? directionsUnavailableReason(DirectionSources? s) {
  if (s == null) {
    return 'Направления не загружались — разбивка недоступна.';
  }
  if (s.loading) {
    return 'Прайс и направления загружаются — разбивка появится, когда они '
        'придут.';
  }
  return switch (s.catalog) {
    KpiSourceState.loaded || KpiSourceState.truncated => null,
    KpiSourceState.denied =>
      'Направления не загрузились — разбивка недоступна: прайс скрыт правами '
          '(нужно право «Услуги: просмотр» или приём оплаты).',
    KpiSourceState.failed =>
      'Направления не загрузились — разбивка недоступна: прайс не '
          'загрузился. Это не значит, что выручки по направлениям нет.',
    KpiSourceState.allClinics =>
      'Направления не загрузились — разбивка недоступна: в режиме «Все '
          'клиники» у каждой клиники свои прайс и направления. Выберите '
          'клинику.',
    KpiSourceState.moduleOff || KpiSourceState.notLoaded =>
      'Направления не загружались — разбивка недоступна.',
  };
}

/// Предупреждения о неполных источниках, когда разбивка есть.
List<String> directionSourceWarnings(DirectionSources s) => <String>[
  if (s.catalog == KpiSourceState.truncated)
    'Прайс прочитан не весь (услуг больше, чем читается за раз): строки, '
        'чьей услуги нет среди прочитанных, — строкой «$kDirMissingTruncatedLabel», '
        'их направление неизвестно.',
  if (s.kindsState == KpiSourceState.failed)
    'Справочник направлений не загрузился: названия направлений — по '
        'снимкам приёмов и стандартному списку, переименованное направление '
        'может быть подписано прежним названием.',
];

/// Доля операции в строке разреза.
class DirectionPortion {
  const DirectionPortion(this.key, this.op);

  final String key;

  /// Операция целиком или её доля ([LedgerOperation.slice]).
  final LedgerOperation op;
}

/// Направление строк чеков и счетов периода.
///
/// Порядок выбора направления строки:
///  1. снимок в приёме, за который платят: у посещения из нескольких услуг —
///     снимок строки с той же услугой, у прежнего приёма с одной услугой —
///     направление приёма (так его записал регистратор; переименование или
///     перенос услуги в другое направление историю не переписывают);
///  2. иначе направление услуги в текущем прайсе;
///  3. услуги без направления — «Без направления», строки без ссылки на
///     прайс — «Своя услуга», услуги, которой нет в прайсе, — «Услуга не
///     найдена». Ни одна строка не пропадает молча.
class DirectionResolver {
  DirectionResolver({
    required this.sources,
    Map<String, Visit> visits = const <String, Visit>{},
    Map<String, Payment> payments = const <String, Payment>{},
    Map<String, Invoice> invoices = const <String, Invoice>{},
  }) : _visits = visits,
       _payments = payments,
       _invoices = invoices;

  /// Из контекста отчёта: приёмы периода (снимки), платежи периода и
  /// дочитанные для возвратов, счета периода.
  factory DirectionResolver.of(ReportContext ctx) => DirectionResolver(
    sources: ctx.directions ?? const DirectionSources(),
    visits: <String, Visit>{
      for (final v in ctx.input.visits)
        if (v.id.isNotEmpty) v.id: v,
    },
    payments: ctx.paymentsById,
    invoices: <String, Invoice>{for (final i in ctx.input.invoices) i.id: i},
  );

  final DirectionSources sources;
  final Map<String, Visit> _visits;
  final Map<String, Payment> _payments;
  final Map<String, Invoice> _invoices;

  /// Название направления по снимку приёма — первое встреченное, то есть
  /// самое свежее (операции идут от новых к старым); нужно, когда
  /// направления нет в справочнике клиники или справочник не загрузился.
  final Map<String, String> _snapshotNames = <String, String>{};

  /// Приём, за который платят документом операции [op]: платёж — свой,
  /// счёт — свой, возврат — возвращённого платежа.
  Visit? visitOf(LedgerOperation op) {
    final String? visitId = switch (op.collection) {
      'payments' => _payments[op.docId]?.visitId,
      'invoices' => _invoices[op.docId]?.visitId,
      _ => op.paymentId == null ? null : _payments[op.paymentId!]?.visitId,
    };
    if (visitId == null || visitId.isEmpty) return null;
    return _visits[visitId];
  }

  /// Ключ строки разреза для строки чека [it] документа с приёмом [visit].
  String lineKey(PaymentItem it, Visit? visit) {
    final snap = _snapshot(it, visit);
    if (snap != null) return snap;
    final id = it.serviceId?.trim() ?? '';
    if (id.isEmpty) return kDirCustomKey;
    if (!sources.serviceReferrals.containsKey(id)) return kDirMissingKey;
    final ref = sources.serviceReferrals[id]?.trim() ?? '';
    return ref.isEmpty ? kDirNoneKey : ref;
  }

  /// Ключ направления по снимку приёма или `null` — снимка нет.
  String? _snapshot(PaymentItem it, Visit? visit) {
    if (visit == null) return null;
    String? key;
    String? name;
    if (visit.hasItems) {
      // Строка платежа за посещение — та же услуга с тем же service_id
      // (visitPaymentItems): по нему и находится строка посещения.
      final id = it.serviceId?.trim() ?? '';
      if (id.isEmpty) return null;
      for (final v in visit.items ?? const <VisitItem>[]) {
        if (v.serviceId.trim() == id) {
          key = v.referral;
          name = v.referralName;
          break;
        }
      }
    } else {
      // Прежний приём с одной услугой: направление приёма — направление ЕГО
      // услуги. Строка с другой услугой (дописали в окне оплаты) его не
      // наследует.
      if ((it.serviceId?.trim() ?? '') != (visit.serviceId?.trim() ?? '')) {
        return null;
      }
      key = visit.referral;
      name = visit.referralName;
    }
    final k = key?.trim() ?? '';
    if (k.isEmpty) return null;
    final n = name?.trim() ?? '';
    if (n.isNotEmpty) _snapshotNames.putIfAbsent(k, () => n);
    return k;
  }

  /// Доли операции [op] по строкам разреза. Сумма долей всегда равна сумме
  /// операции — иначе итог разреза разошёлся бы с «По дням».
  ///
  /// Оплата долга — деньги, а не начисление (её начислил счёт), и к строкам
  /// прайса не привязана: в разрез не входит, как и в «По услугам».
  List<DirectionPortion> portions(LedgerOperation op) {
    final accrual =
        op.type == LedgerOpType.sale || op.type == LedgerOpType.invoice;
    final refund = op.type == LedgerOpType.refund;
    if (!accrual && !refund) return const <DirectionPortion>[];
    if (refund && op.items.isEmpty) {
      final whole = _refundDirection(op);
      return <DirectionPortion>[DirectionPortion(whole ?? kDirRefundsKey, op)];
    }
    final visit = visitOf(op);
    final sums = <String, ({num amount, int qty})>{};
    num allocated = 0;
    for (final it in op.items) {
      final key = lineKey(it, visit);
      final cur = sums[key];
      sums[key] = (
        amount: (cur?.amount ?? 0) + it.subtotal,
        // Часть строки K2 — не вторая услуга (PaymentItem.partUnits).
        qty: (cur?.qty ?? 0) + it.units,
      );
      allocated += it.subtotal;
    }
    final rest = op.amount - allocated;
    if (!sameMoney(rest, 0)) {
      final cur = sums[kDirRestKey];
      sums[kDirRestKey] = (
        amount: (cur?.amount ?? 0) + rest,
        qty: cur?.qty ?? 0,
      );
    }
    // Доля несёт количество услуг (sliceQty) — его считает колонка
    // «Количество»; доля, равная всему документу, в расшифровке не
    // помечается «частью» (operations_sheet).
    return <DirectionPortion>[
      for (final e in sums.entries)
        DirectionPortion(
          e.key,
          op.slice(amount: e.value.amount, qty: e.value.qty),
        ),
    ];
  }

  /// Направление возврата без строк (частичный, оплаты долга, платёж не
  /// загружен) или `null` — отнести нельзя.
  ///
  /// Частичный возврат прямой продажи, у которой ВСЕ строки из одного
  /// направления (и сумма строк равна сумме чека), принадлежит этому
  /// направлению точно — какая бы часть ни вернулась. В «По услугам» такой
  /// возврат уходит в «без разбивки»: услуг в чеке может быть несколько.
  /// Возврат оплаты долга не относится никуда: оплата долга к строкам
  /// прайса не привязана.
  String? _refundDirection(LedgerOperation op) {
    final id = op.paymentId;
    if (id == null) return null;
    final pay = _payments[id];
    if (pay == null || pay.isDebtPayment || pay.items.isEmpty) return null;
    final lines = pay.items.fold<num>(0, (s, it) => s + it.subtotal);
    if (!sameMoney(lines, pay.total)) return null;
    final visit = pay.visitId == null ? null : _visits[pay.visitId!];
    final keys = <String>{for (final it in pay.items) lineKey(it, visit)};
    return keys.length == 1 ? keys.single : null;
  }

  /// Подпись строки разреза [key].
  ///
  /// Направление — его название в справочнике клиники (включая скрытые);
  /// нет в справочнике — снимок из приёма; нет и снимка — подписи прежних
  /// версий и стандартного набора или «Направление «key»», но никогда не
  /// голый слаг ([referralLabel]).
  String labelOf(String key) {
    switch (key) {
      case kDirNoneKey:
        return kDirNoneLabel;
      case kDirCustomKey:
        return kDirCustomLabel;
      case kDirMissingKey:
        return sources.catalog == KpiSourceState.truncated
            ? kDirMissingTruncatedLabel
            : kDirMissingLabel;
      case kDirRestKey:
        return kDirRestLabel;
      case kDirRefundsKey:
        return kDirRefundsLabel;
    }
    for (final k in sources.kinds) {
      if (k.key == key && k.name.trim().isNotEmpty) return k.name.trim();
    }
    final snap = _snapshotNames[key];
    if (snap != null) return snap;
    return referralLabel(key, const <ReferralKind>[]);
  }
}

/// Строки разреза в порядке показа: направления по убыванию начисленного
/// (равные — по подписи), затем остатки в постоянном порядке
/// [kDirResidualOrder].
List<String> orderDirectionKeys(
  Iterable<String> keys, {
  required num Function(String key) accrued,
  required String Function(String key) label,
}) {
  final dirs = keys.where(isDirectionKey).toList()
    ..sort((a, b) {
      final x = accrued(b).compareTo(accrued(a));
      return x != 0 ? x : label(a).compareTo(label(b));
    });
  final rest = <String>[
    for (final k in kDirResidualOrder)
      if (keys.contains(k)) k,
  ];
  return <String>[...dirs, ...rest];
}
