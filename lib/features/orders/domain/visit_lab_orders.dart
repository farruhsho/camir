/// Назначения в лабораторию при регистрации посещения (фаза 3 «Ибн Сина»,
/// контракт P1).
///
/// ЗАЧЕМ. До фазы 3 «назначение» не создавал ни один экран: регистратор
/// продавал «ОАК, Глюкоза, Коагулограмма», а лаборатория узнавала об этом
/// только от пациента у окна. Теперь услуга прайса, связанная с видами
/// анализов (`services.analysis_type_ids`), при регистрации в клинике с
/// «Лабораторным процессом» порождает назначения — по ОДНОМУ на вид анализа
/// и на единицу количества — тем же пакетом, что и само посещение: посещения
/// без своих назначений (или назначений без посещения) не бывает.
///
/// Всё здесь — чистые функции: что именно уйдёт в `orders`, сверяет тест
/// против контракта правил, а не подделка репозитория.
library;

import '../../lab_refs/domain/lab_workflow_gate.dart' show LabWorkflowState;
import '../../payments/domain/service_item.dart'
    show kServiceKindAnalysis, ServiceItem;
import '../../visits/domain/visit.dart' show VisitItem;
import 'lab_order.dart';

/// Не больше стольких назначений одним посещением.
///
/// Пакет Firestore — до 500 записей, а строк посещения до 40 с количеством до
/// 99 и до 20 видов на услугу. Сотня назначений в одном посещении — это уже
/// ошибка набора (количество вместо 1 набрали 10), а не работа лаборатории;
/// регистратор узнаёт об этом словами до записи.
const int kVisitLabOrdersMax = 100;

/// Строка посещения, из которой могут родиться назначения: услуга, её вид,
/// количество и связанные с ней виды анализов.
class LabOrderSource {
  const LabOrderSource({
    required this.serviceId,
    required this.serviceName,
    required this.qty,
    required this.analysisTypeIds,
    this.kind,
  });

  /// Строка посещения из нескольких услуг. Вид услуги берётся из прайса
  /// [catalog] (в строке его нет); услуги, пропавшей из прайса, — `null`.
  factory LabOrderSource.fromItem(VisitItem it, List<ServiceItem> catalog) {
    String? kind;
    for (final s in catalog) {
      if (s.id == it.serviceId) kind = s.kind;
    }
    return LabOrderSource(
      serviceId: it.serviceId,
      serviceName: it.name,
      qty: it.qty,
      analysisTypeIds: it.analysisTypeIds,
      kind: kind,
    );
  }

  /// Посещение с одной услугой прайса.
  factory LabOrderSource.fromService(ServiceItem s) => LabOrderSource(
    serviceId: s.id,
    serviceName: s.name,
    qty: 1,
    analysisTypeIds: s.analysisTypeIds,
    kind: s.kind,
  );

  final String serviceId;
  final String serviceName;
  final int qty;
  final List<String> analysisTypeIds;

  /// Вид услуги (`services.kind`); `null` — не указан или услуги нет в прайсе.
  final String? kind;
}

/// Одно назначение, ещё без посещения: вид анализа и услуга, его породившая.
class LabOrderDraft {
  const LabOrderDraft({
    required this.analysisTypeId,
    required this.analysisTypeName,
    required this.serviceId,
  });

  final String analysisTypeId;

  /// Название вида на момент записи — назначение читается и после
  /// переименования вида.
  final String analysisTypeName;
  final String serviceId;
}

/// Что получится из строк посещения.
class VisitLabOrdersPlan {
  const VisitLabOrdersPlan({
    required this.drafts,
    required this.unlinkedServices,
    required this.missingTypeIds,
  });

  /// Нечего назначать — ни одна строка не связана с видами анализов.
  static const VisitLabOrdersPlan empty = VisitLabOrdersPlan(
    drafts: <LabOrderDraft>[],
    unlinkedServices: <String>[],
    missingTypeIds: <String>[],
  );

  /// Назначения — по одному на вид и на единицу количества.
  final List<LabOrderDraft> drafts;

  /// Услуги-анализы (или без указанного вида), НЕ связанные ни с одним видом
  /// анализа: из них назначений не будет, и регистратор должен это видеть.
  /// Консультации и процедуры сюда не попадают — им лаборатория не нужна.
  final List<String> unlinkedServices;

  /// Связанные виды, которых нет в справочнике анализов клиники: по ним
  /// назначение не создаётся (название неизвестно — подставлять нечего).
  final List<String> missingTypeIds;

  int get count => drafts.length;

  /// Назначений больше предела ([kVisitLabOrdersMax]).
  bool get tooMany => drafts.length > kVisitLabOrdersMax;
}

/// Нужен ли справочник видов анализов, чтобы записать посещение из
/// [sources]: хотя бы одна строка связана с видом.
///
/// Нет связей — нет и назначений, справочник не читается, и запись идёт
/// ровно как раньше (у «Цадмир» связей нет вовсе).
bool sourcesNeedLab(Iterable<LabOrderSource> sources) =>
    sources.any((s) => s.analysisTypeIds.isNotEmpty);

/// Назначения из строк [sources] по справочнику [typeNames] (id вида →
/// название; архивные виды тоже — связь услуги с ними есть, и пациент
/// оплатил анализ).
VisitLabOrdersPlan planVisitLabOrders(
  List<LabOrderSource> sources,
  Map<String, String> typeNames,
) {
  final drafts = <LabOrderDraft>[];
  final unlinked = <String>[];
  final missing = <String>[];
  for (final s in sources) {
    final ids = <String>[
      for (final id in s.analysisTypeIds)
        if (id.trim().isNotEmpty) id.trim(),
    ];
    if (ids.isEmpty) {
      if (s.kind == null || s.kind == kServiceKindAnalysis) {
        unlinked.add(s.serviceName.trim());
      }
      continue;
    }
    final qty = s.qty < 1 ? 1 : s.qty;
    for (var unit = 0; unit < qty; unit++) {
      for (final id in ids) {
        final name = typeNames[id]?.trim();
        if (name == null || name.isEmpty) {
          if (!missing.contains(id)) missing.add(id);
          continue;
        }
        drafts.add(
          LabOrderDraft(
            analysisTypeId: id,
            analysisTypeName: name,
            serviceId: s.serviceId,
          ),
        );
      }
    }
  }
  return VisitLabOrdersPlan(
    drafts: List<LabOrderDraft>.unmodifiable(drafts),
    unlinkedServices: List<String>.unmodifiable(unlinked),
    missingTypeIds: List<String>.unmodifiable(missing),
  );
}

/// Документ назначения [draft] посещения [visitId] — то, что уходит в
/// `orders` тем же пакетом, что посещение.
///
/// Поля — контракт P1 (`visit_id`, `patient_id`, `analysis_type_id`,
/// `analysis_type_name`, `service_id`, `clinic_id`, `created_by/at`) плюс
/// поля, которые читает прежний рабочий список «Назначения»
/// (`ordered_by/at`, `day`, `kind`, `priority`, ФИО и карта): его запрос
/// сортирует по `ordered_at`, и назначение без этого поля Firestore из
/// выборки молча исключил бы. Статус — всегда `ordered`: деньги ещё не взяты,
/// и брать материал можно только после оплаты (правило `orderPaidUp`).
Map<String, dynamic> visitLabOrderDoc({
  required LabOrderDraft draft,
  required String visitId,
  required String clinicId,
  required String patientId,
  required String patientName,
  required String? mrn,
  required String day,
  required String? uid,
  required Object serverTime,
}) {
  final m = mrn?.trim();
  return <String, dynamic>{
    'clinic_id': clinicId,
    'patient_id': patientId,
    'patient_name': patientName,
    if (m != null && m.isNotEmpty) 'mrn': m,
    'visit_id': visitId,
    'kind': kOrderKindAnalysis,
    'analysis_type_id': draft.analysisTypeId,
    'analysis_type_name': draft.analysisTypeName,
    'service_id': draft.serviceId,
    'priority': kOrderRoutine,
    'status': kOrderOrdered,
    'day': day,
    'ordered_by': uid,
    'ordered_at': serverTime,
    'created_by': uid,
    'created_at': serverTime,
  };
}

/// Слова для регистратора: сколько анализов ушло в лабораторию и что не ушло.
///
/// `null` — сказать нечего (связей нет и услуг-анализов без связи нет: у
/// «Цадмир» так всегда).
String? visitLabOrdersNote(VisitLabOrdersPlan plan) {
  final parts = <String>[];
  if (plan.count > 0) {
    parts.add('В лабораторию назначено анализов: ${plan.count}.');
  }
  if (plan.unlinkedServices.isNotEmpty) {
    parts.add(
      'Без назначения в лабораторию (услуга не связана с видами анализов в '
      '«Направлениях и услугах»): ${plan.unlinkedServices.join(', ')}.',
    );
  }
  if (plan.missingTypeIds.isNotEmpty) {
    parts.add(
      'Не назначено видов анализов, которых нет в справочнике: '
      '${plan.missingTypeIds.length}.',
    );
  }
  return parts.isEmpty ? null : parts.join(' ');
}

/// Что делать с назначениями при регистрации посещения — решение Регистратуры.
class ReceptionLabDecision {
  const ReceptionLabDecision({
    this.drafts,
    this.note,
    this.warn = false,
    this.blocked,
  });

  /// Ничего не делать: клиника без «Лабораторного процесса» (или связей нет,
  /// пока это неизвестно) — запись ровно прежняя.
  static const ReceptionLabDecision none = ReceptionLabDecision();

  /// Назначения в пакет посещения; `null` — ни одного (параметр не
  /// передаётся вовсе).
  final List<LabOrderDraft>? drafts;

  /// Что сказать регистратору после записи; `null` — нечего.
  final String? note;

  /// [note] — предупреждение (что-то в лабораторию НЕ ушло).
  final bool warn;

  /// Посещение НЕ записывать — причина словами.
  final String? blocked;
}

/// Отказ записать посещение со связанными анализами, пока неизвестно,
/// включён ли у клиники «Лабораторный процесс».
const String kLabOrdersStateUnknownText =
    'Настройки клиники ещё не загрузились — неизвестно, нужно ли создавать '
    'назначения в лабораторию. Посещение не записано: подождите несколько '
    'секунд и повторите.';

/// Отказ: справочник анализов не прочитан, а назначения нужны.
const String kLabOrdersTypesUnavailableText =
    'Справочник анализов не загрузился — без него назначения в лабораторию '
    'не создать. Посещение не записано: проверьте связь и повторите.';

/// Нужен ли справочник видов анализов для решения (см.
/// [decideReceptionLabOrders]): модуль включён, связи есть, назначать можно.
bool receptionLabNeedsTypes({
  required LabWorkflowState state,
  required List<LabOrderSource> sources,
  required bool ordersModuleOn,
  required bool canWriteOrders,
}) =>
    state == LabWorkflowState.on &&
    sourcesNeedLab(sources) &&
    ordersModuleOn &&
    canWriteOrders;

/// Решение Регистратуры о назначениях для строк [sources].
///
/// [typeNames] — справочник видов (id → название); `null` — не прочитан.
/// Клиника без модуля ([LabWorkflowState.off]) получает [ReceptionLabDecision
/// .none] БЕЗ чтения справочника — у «Цадмир» запись не меняется ни на одно
/// чтение. Пока состояние модуля неизвестно, а связи есть, посещение не
/// записывается: молча записать его без назначений значило бы потерять
/// анализы лаборатории, а с назначениями — рискнуть клиникой без модуля.
ReceptionLabDecision decideReceptionLabOrders({
  required LabWorkflowState state,
  required List<LabOrderSource> sources,
  required bool ordersModuleOn,
  required bool canWriteOrders,
  required Map<String, String>? typeNames,
}) {
  if (state == LabWorkflowState.off) return ReceptionLabDecision.none;
  final linked = sourcesNeedLab(sources);
  if (!linked) {
    if (state != LabWorkflowState.on) return ReceptionLabDecision.none;
    final note = visitLabOrdersNote(
      planVisitLabOrders(sources, const <String, String>{}),
    );
    return ReceptionLabDecision(note: note, warn: note != null);
  }
  if (state == LabWorkflowState.unknown) {
    return const ReceptionLabDecision(blocked: kLabOrdersStateUnknownText);
  }
  if (!ordersModuleOn) {
    return const ReceptionLabDecision(
      note:
          'Назначения в лабораторию НЕ созданы: у клиники выключен модуль '
          '«Назначения» — лаборатория не увидит анализы этого посещения. '
          'Сообщите администратору.',
      warn: true,
    );
  }
  if (!canWriteOrders) {
    return const ReceptionLabDecision(
      note:
          'Назначения в лабораторию НЕ созданы: у вас нет права «Назначения: '
          'оформление» — лаборатория не увидит анализы этого посещения. '
          'Сообщите администратору.',
      warn: true,
    );
  }
  if (typeNames == null) {
    return const ReceptionLabDecision(blocked: kLabOrdersTypesUnavailableText);
  }
  final plan = planVisitLabOrders(sources, typeNames);
  if (plan.tooMany) {
    return ReceptionLabDecision(
      blocked:
          'Слишком много назначений в одном посещении (${plan.count}, не '
          'больше $kVisitLabOrdersMax) — проверьте количество. Посещение не '
          'записано.',
    );
  }
  return ReceptionLabDecision(
    drafts: plan.drafts.isEmpty ? null : plan.drafts,
    note: visitLabOrdersNote(plan),
    warn: plan.unlinkedServices.isNotEmpty || plan.missingTypeIds.isNotEmpty,
  );
}

/// Слова на плитке посещения о его назначениях [orders] (все назначения
/// этого посещения; отменённые считаются отдельно).
String visitLabOrdersLine(List<LabOrder> orders) {
  if (orders.isEmpty) return 'Назначений в лабораторию нет';
  final cancelled = orders.where((o) => o.status == kOrderCancelled).length;
  final live = orders.length - cancelled;
  final collected = orders
      .where((o) => o.status != kOrderOrdered && o.status != kOrderCancelled)
      .length;
  final parts = <String>['В лабораторию назначено анализов: $live'];
  if (collected > 0) parts.add('материал взят: $collected');
  if (cancelled > 0) parts.add('отменено: $cancelled');
  return parts.join(' · ');
}
