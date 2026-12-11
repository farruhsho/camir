/// Этап результатов посещения: «Ожидает результатов» / «Результаты готовы»
/// (сверка 09.12, §2 строка 2; PLAN.md 2.4, этап 3 требований).
///
/// ЗАЧЕМ. Регистратор не видел, готовы ли анализы оплаченного посещения:
/// хранимый статус так и стоял «Оплачен», пока лаборатория брала материал,
/// работала и утверждала результаты. По PLAN 2.4 «Оплачен» — это «материал
/// ещё не взят», а дальше — «Ожидает результатов», пока все назначения
/// посещения не закрыты утверждёнными результатами.
///
/// ВЫВОДИТСЯ ПРИ ПОКАЗЕ, а не хранится: перехода в правилах нет и не будет
/// (запас выражений на путях посещения исчерпан). Источник — назначения
/// посещения (`orders`: статус и `result_id`) и, если роли видны результаты
/// (`analyses.read`), статусы самих результатов.
///
/// ЧЕСТНОСТЬ. Назначение «результат внесён» (`resulted`) правила ставят уже
/// у результата «готово» — ещё не проверенного и не утверждённого. Поэтому
/// «Результаты готовы» — ТОЛЬКО когда утверждение каждого результата
/// прочитано. Регистратору результаты не видны (нет `analyses.read`): ему
/// экран говорит «Результаты внесены» и словами — «утверждение не
/// проверено», а не «готовы». Назначения не загрузились — «статус
/// результатов неизвестен», а не «Оплачен».
///
/// Только клиника с «Лабораторным процессом»: у остальных факты не читаются
/// вовсе, и статус посещения прежний.
library;

import '../../../core/widgets/koz_widgets.dart' show BadgeKind;
import '../../orders/domain/lab_order.dart';

/// Утверждённый результат (`analyses.status`), см. `result_status.dart`.
const String _kApproved = 'approved';

/// Этап результатов посещения.
enum VisitLabStage {
  /// Ни по одному назначению материал ещё не взят — посещение «Оплачен».
  notStarted,

  /// Материал взят, в работе или результат не утверждён.
  awaitingResults,

  /// По всем назначениям результат внесён, но утверждение не проверено
  /// (роли результаты не видны или не прочитались).
  resultsEntered,

  /// Все назначения закрыты утверждёнными результатами.
  resultsReady,

  /// Назначения посещения не прочитаны.
  unknown,
}

/// Почему не прочитаны назначения посещения.
enum VisitLabUnknown {
  /// Запрос не выполнился (отказ правил, сбой).
  failed,

  /// Ответ из офлайн-кэша: взятие материала с другого места в нём может
  /// не быть.
  offline,
}

/// Почему не проверено утверждение результатов.
enum LabApprovalGap {
  /// Роли результаты не видны (нет `analyses.read` или модуля «Анализы»):
  /// правила не отдадут, и спрашивать незачем.
  noAccess,

  /// Запрос результатов не выполнился.
  failed,

  /// Результаты из офлайн-кэша.
  offline,

  /// Результаты ещё читаются.
  loading,
}

const Map<LabApprovalGap, String> _kApprovalGapText = <LabApprovalGap, String>{
  LabApprovalGap.loading: 'утверждение проверяется…',
  LabApprovalGap.noAccess:
      'утверждение не проверено — результаты вашей роли не видны',
  LabApprovalGap.failed: 'утверждение не проверено — результаты не загрузились',
  LabApprovalGap.offline: 'утверждение не проверено — нет связи',
};

/// Что известно о результате назначения (`analyses/{result_id}`).
class LabResultFact {
  const LabResultFact({
    required this.status,
    this.voided = false,
    this.superseded = false,
  });

  /// Из документа `analyses`.
  factory LabResultFact.fromMap(Map<String, dynamic> m) => LabResultFact(
    status: m['status']?.toString(),
    voided: m['voided'] == true,
    superseded: (m['superseded_by_id']?.toString() ?? '').trim().isNotEmpty,
  );

  final String? status;
  final bool voided;
  final bool superseded;

  /// Утверждён и действует (не погашен, не заменён редакцией).
  bool get approved => status == _kApproved && !voided && !superseded;
}

/// Назначения посещения (и результаты), какими их удалось прочитать.
class VisitLabFacts {
  /// Назначения прочитаны ([orders] — в том числе пустой список).
  /// [results] — `result_id` → факт результата; [approvalGap] — почему
  /// утверждение не проверено (тогда [results] не используются).
  const VisitLabFacts.known(
    this.orders, {
    this.results = const <String, LabResultFact>{},
    this.approvalGap,
  }) : unknown = null;

  /// Назначения не прочитаны — причина [unknown].
  const VisitLabFacts.unknown(VisitLabUnknown this.unknown)
    : orders = const <LabOrder>[],
      results = const <String, LabResultFact>{},
      approvalGap = null;

  final List<LabOrder> orders;
  final Map<String, LabResultFact> results;
  final LabApprovalGap? approvalGap;
  final VisitLabUnknown? unknown;
}

/// Выведенный этап результатов посещения.
class VisitLabView {
  const VisitLabView({
    required this.stage,
    this.total = 0,
    this.resulted = 0,
    this.approved = 0,
    this.unchecked = 0,
    this.approvalGap,
    this.unknown,
  });

  final VisitLabStage stage;

  /// Живых (не отменённых) назначений посещения.
  final int total;

  /// Из них с внесённым результатом.
  final int resulted;

  /// Из них с прочитанным утверждённым результатом.
  final int approved;

  /// С внесённым результатом, утверждение которого не проверено (результат
  /// не прочитан).
  final int unchecked;

  /// Почему утверждение не проверено (у всех назначений).
  final LabApprovalGap? approvalGap;

  /// Почему назначения не прочитаны ([VisitLabStage.unknown]).
  final VisitLabUnknown? unknown;

  /// Значок: короткая подпись. `null` — этап не меняет подписи посещения
  /// ([VisitLabStage.notStarted]: остаётся «Оплачен»).
  String? get shortLabel => switch (stage) {
    VisitLabStage.notStarted => null,
    VisitLabStage.awaitingResults => 'Ожидает результатов',
    VisitLabStage.resultsEntered => 'Результаты внесены',
    VisitLabStage.resultsReady => 'Результаты готовы',
    VisitLabStage.unknown => 'Оплачен · анализы?',
  };

  /// Пояснение словами или `null`.
  String? get note {
    switch (stage) {
      case VisitLabStage.notStarted:
        return null;
      case VisitLabStage.unknown:
        return unknown == VisitLabUnknown.offline
            ? 'статус результатов неизвестен — нет связи'
            : 'статус результатов неизвестен — назначения не загрузились';
      case VisitLabStage.awaitingResults:
        final parts = <String>['результаты внесены: $resulted из $total'];
        final waiting = resulted - approved - unchecked;
        if (approvalGap == null && waiting > 0) {
          parts.add('ждут утверждения: $waiting');
        }
        return 'Анализы: ${parts.join(' · ')}';
      case VisitLabStage.resultsEntered:
        final gap = approvalGap;
        if (gap != null) return 'Анализы: ${_kApprovalGapText[gap]!}';
        return 'Анализы: утверждено $approved из $total, у $unchecked '
            'утверждение не проверено — результат не прочитан';
      case VisitLabStage.resultsReady:
        return 'Анализы: все результаты утверждены ($total)';
    }
  }

  BadgeKind get kind => switch (stage) {
    VisitLabStage.notStarted => BadgeKind.info,
    VisitLabStage.awaitingResults => BadgeKind.warning,
    VisitLabStage.resultsEntered => BadgeKind.info,
    VisitLabStage.resultsReady => BadgeKind.success,
    VisitLabStage.unknown => BadgeKind.warning,
  };
}

/// Этап результатов посещения [visitId] по [facts]; `null` — у посещения нет
/// живых назначений (этапа нет — статус прежний).
///
/// Отменённые назначения не считаются. Назначение не лабораторного вида
/// (эластометрия) закрывается своим документом без утверждения — у него
/// «результат внесён» и есть готовность.
VisitLabView? deriveVisitLab(String visitId, VisitLabFacts facts) {
  final why = facts.unknown;
  if (why != null) {
    return VisitLabView(stage: VisitLabStage.unknown, unknown: why);
  }
  final live = <LabOrder>[
    for (final o in facts.orders)
      if (o.visitId == visitId && o.status != kOrderCancelled) o,
  ];
  if (live.isEmpty) return null;
  final gap = facts.approvalGap;
  var resulted = 0, approved = 0, unchecked = 0;
  var started = false;
  for (final o in live) {
    if (o.status != kOrderOrdered) started = true;
    if (o.status != kOrderResulted) continue;
    resulted++;
    if (o.kind != kOrderKindAnalysis) {
      approved++;
      continue;
    }
    if (gap != null) continue;
    final rid = o.resultId;
    final fact = rid == null ? null : facts.results[rid];
    if (fact == null) {
      unchecked++;
    } else if (fact.approved) {
      approved++;
    }
  }
  final total = live.length;
  if (!started) {
    return VisitLabView(stage: VisitLabStage.notStarted, total: total);
  }
  final VisitLabStage stage;
  if (resulted < total) {
    stage = VisitLabStage.awaitingResults;
  } else if (approved == total) {
    stage = VisitLabStage.resultsReady;
  } else if (gap != null) {
    stage = VisitLabStage.resultsEntered;
  } else if (approved + unchecked == total) {
    // Неутверждённых среди прочитанных нет, но часть не прочитана.
    stage = VisitLabStage.resultsEntered;
  } else {
    stage = VisitLabStage.awaitingResults;
  }
  return VisitLabView(
    stage: stage,
    total: total,
    resulted: resulted,
    approved: approved,
    unchecked: unchecked,
    approvalGap: gap,
  );
}

/// `result_id` назначений, утверждение которых надо прочитать: внесённые
/// лабораторные результаты.
List<String> labResultIdsToCheck(Iterable<LabOrder> orders) => <String>{
  for (final o in orders)
    if (o.status == kOrderResulted &&
        o.kind == kOrderKindAnalysis &&
        (o.resultId ?? '').isNotEmpty)
      o.resultId!,
}.toList()..sort();
