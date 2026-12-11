import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../payments/domain/payment.dart';
import '../../visits/domain/visit.dart';
import '../../orders/domain/lab_order.dart';
import '../domain/visit_journal_status.dart';
import '../domain/visit_lab_status.dart';
import '../../../core/auth/platform_med_access.dart';

/// Сколько посещений журнал берёт за одну страницу.
///
/// Месяц небольшой клиники укладывается в несколько страниц; больше — по
/// кнопке «Загрузить ещё», а итоги честно говорят, что они по загруженному.
const int kJournalPageSize = 200;

/// Сколько посещений и платежей показывает карта пациента за раз.
const int kPatientHistoryPageSize = 20;

/// Предел `whereIn` в Firestore — платежи посещений читаются пачками.
const int _kWhereInChunk = 30;

/// Страница посещений.
class JournalPage {
  const JournalPage({
    required this.visits,
    required this.hasMore,
    required this.cursor,
    required this.offline,
  });

  final List<Visit> visits;

  /// Сервер отдал на один документ больше страницы — посещений больше.
  final bool hasMore;

  /// Последний документ страницы — курсор следующей.
  final DocumentSnapshot<Map<String, dynamic>>? cursor;

  /// Ответ из офлайн-кэша устройства: в нём не всё.
  final bool offline;
}

/// Страница платежей пациента.
class PaymentsPage {
  const PaymentsPage({
    required this.payments,
    required this.unreadable,
    required this.hasMore,
    required this.cursor,
    required this.offline,
  });

  final List<Payment> payments;

  /// Сколько документов не разобралось ([FormatException] у битого платежа).
  /// Не ноль — список неполный, и экран это говорит.
  final int unreadable;
  final bool hasMore;
  final DocumentSnapshot<Map<String, dynamic>>? cursor;
  final bool offline;
}

final visitJournalRepositoryProvider = Provider<VisitJournalRepository>(
  (ref) => VisitJournalRepository(FirebaseFirestore.instance),
);

/// Чтения журнала посещений и истории пациента — ТОЛЬКО чтение.
///
/// Писать здесь нечего и нельзя: оплата посещения — путь Регистратуры
/// (один пакет «платёж + отметка», id попытки, чек), отмена —
/// `VisitRepository.close`. Второй путь записи денег разошёлся бы с первым
/// на первой же правке.
///
/// Каждый запрос — с фильтром клиники первым звеном
/// (test/clinic_query_guard_test.dart) и под индекс из
/// `firestore.indexes.json` (test/firestore_indexes_guard_test.dart).
class VisitJournalRepository {
  VisitJournalRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _visits =>
      platformMedDb(_db).collection('visits');

  CollectionReference<Map<String, dynamic>> get _payments =>
      _db.collection('payments');

  CollectionReference<Map<String, dynamic>> get _specialists =>
      _db.collection('specialists');

  CollectionReference<Map<String, dynamic>> get _orders =>
      platformMedDb(_db).collection('orders');

  CollectionReference<Map<String, dynamic>> get _analyses =>
      platformMedDb(_db).collection('analyses');

  /// Назначения оплаченных посещений [visits] и утверждение их результатов —
  /// для этапа «Ожидает результатов» / «Результаты готовы»
  /// ([deriveVisitLab]).
  ///
  /// Только клиника с «Лабораторным процессом» и роль, которой видны
  /// назначения ([canReadOrders]: `orders.read` при модуле «Назначения»);
  /// иначе — пустой ответ без единого запроса, и статус посещений прежний.
  /// Назначения — пачками по 30 посещений (`clinic_id + visit_id`, индекс
  /// есть). Результаты — по `result_id` внесённых назначений пачками по 30
  /// (`clinic_id + __name__`, составной индекс не нужен) и только при
  /// [canReadAnalyses]; без права — «утверждение не проверено» без запроса.
  ///
  /// Сбой пачки назначений помечает ТОЛЬКО её посещения.
  Future<Map<String, VisitLabFacts>> labFor(
    Iterable<Visit> visits, {
    required bool labOn,
    required bool canReadOrders,
    required bool canReadAnalyses,
  }) async {
    final out = <String, VisitLabFacts>{};
    if (!labOn || !canReadOrders) return out;
    final need = <String>[
      for (final v in visits)
        if (v.isPaid) v.id,
    ];
    if (need.isEmpty) return out;
    final known = <String, List<LabOrder>>{};
    for (var i = 0; i < need.length; i += _kWhereInChunk) {
      final chunk = need.sublist(
        i,
        i + _kWhereInChunk > need.length ? need.length : i + _kWhereInChunk,
      );
      try {
        final snap = await _orders
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('visit_id', whereIn: chunk)
            .get();
        if (snap.metadata.isFromCache) {
          for (final id in chunk) {
            out[id] = const VisitLabFacts.unknown(VisitLabUnknown.offline);
          }
          continue;
        }
        final byVisit = <String, List<LabOrder>>{
          for (final id in chunk) id: <LabOrder>[],
        };
        final broken = <String>{};
        for (final d in snap.docs) {
          final data = d.data();
          final vid = data['visit_id']?.toString();
          if (vid == null || !byVisit.containsKey(vid)) continue;
          try {
            byVisit[vid]!.add(
              LabOrder.fromMap(<String, dynamic>{...data, 'id': d.id}),
            );
          } catch (_) {
            // Нечитаемое назначение — не «назначения нет»: этап этого
            // посещения неизвестен.
            broken.add(vid);
          }
        }
        byVisit.forEach((id, list) {
          if (broken.contains(id)) {
            out[id] = const VisitLabFacts.unknown(VisitLabUnknown.failed);
          } else {
            known[id] = list;
          }
        });
      } catch (e, st) {
        await reportError(
          e,
          module: 'visits',
          operation: 'journal_visit_orders',
          stack: st,
        );
        for (final id in chunk) {
          out[id] = const VisitLabFacts.unknown(VisitLabUnknown.failed);
        }
      }
    }
    final ids = labResultIdsToCheck(known.values.expand((l) => l));
    LabApprovalGap? gap;
    var results = const <String, LabResultFact>{};
    if (ids.isNotEmpty) {
      if (!canReadAnalyses) {
        gap = LabApprovalGap.noAccess;
      } else {
        final read = await resultFacts(ids);
        gap = read.gap;
        results = read.facts;
      }
    }
    known.forEach((id, list) {
      out[id] = VisitLabFacts.known(list, results: results, approvalGap: gap);
    });
    return out;
  }

  /// Статусы результатов `analyses/{id}` для [ids] — пачками по 30, с
  /// фильтром клиники (без него правила отказали бы в списке). Не найден —
  /// ключа нет («утверждение не проверено»).
  Future<({Map<String, LabResultFact> facts, LabApprovalGap? gap})> resultFacts(
    List<String> ids,
  ) async {
    final facts = <String, LabResultFact>{};
    try {
      for (var i = 0; i < ids.length; i += _kWhereInChunk) {
        final chunk = ids.sublist(
          i,
          i + _kWhereInChunk > ids.length ? ids.length : i + _kWhereInChunk,
        );
        final snap = await _analyses
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where(FieldPath.documentId, whereIn: chunk)
            .get();
        if (snap.metadata.isFromCache) {
          return (
            facts: const <String, LabResultFact>{},
            gap: LabApprovalGap.offline,
          );
        }
        for (final d in snap.docs) {
          facts[d.id] = LabResultFact.fromMap(d.data());
        }
      }
    } catch (e, st) {
      await reportError(
        e,
        module: 'visits',
        operation: 'journal_visit_results',
        stack: st,
      );
      return (
        facts: const <String, LabResultFact>{},
        gap: LabApprovalGap.failed,
      );
    }
    return (facts: facts, gap: null);
  }

  /// То же, что [resultFacts], но живьём (ревью сверки 09.12.2026): плитка
  /// Регистратуры видит утверждение результата сразу, а не после «Обновить»
  /// — утверждение меняет только `analyses`, ключ назначений прежний.
  /// Слушатель на пачку из 30; значение — когда ответили все пачки. Пачка
  /// только из кэша — «offline», ошибка любой пачки — «failed».
  Stream<({Map<String, LabResultFact> facts, LabApprovalGap? gap})>
  watchResultFacts(List<String> ids) {
    final chunks = <List<String>>[
      for (var i = 0; i < ids.length; i += _kWhereInChunk)
        ids.sublist(
          i,
          i + _kWhereInChunk > ids.length ? ids.length : i + _kWhereInChunk,
        ),
    ];
    if (chunks.isEmpty) {
      return Stream.value((facts: const <String, LabResultFact>{}, gap: null));
    }
    final last = List<Map<String, LabResultFact>?>.filled(chunks.length, null);
    final cacheOnly = List<bool>.filled(chunks.length, false);
    final subs = <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];
    late final StreamController<
      ({Map<String, LabResultFact> facts, LabApprovalGap? gap})
    >
    out;
    var failed = false;
    void emit() {
      if (failed || last.any((m) => m == null)) return;
      if (cacheOnly.any((c) => c)) {
        out.add((
          facts: const <String, LabResultFact>{},
          gap: LabApprovalGap.offline,
        ));
        return;
      }
      out.add((
        facts: <String, LabResultFact>{for (final m in last) ...m!},
        gap: null,
      ));
    }

    out = StreamController(
      onListen: () {
        for (var i = 0; i < chunks.length; i++) {
          final q = _analyses
              .where('clinic_id', isEqualTo: ClinicScope.current)
              .where(FieldPath.documentId, whereIn: chunks[i]);
          subs.add(
            q
                .snapshots(includeMetadataChanges: true)
                .listen(
                  (snap) {
                    final fromCache = snap.metadata.isFromCache;
                    // Пачка, уже ответившая с сервера, при обрыве связи держит
                    // последние факты (кэш-снимок их не стирает).
                    if (fromCache && last[i] != null && !cacheOnly[i]) return;
                    cacheOnly[i] = fromCache;
                    last[i] = <String, LabResultFact>{
                      for (final d in snap.docs)
                        d.id: LabResultFact.fromMap(d.data()),
                    };
                    emit();
                  },
                  onError: (Object e, StackTrace st) {
                    if (failed) return;
                    failed = true;
                    unawaited(
                      reportError(
                        e,
                        module: 'visits',
                        operation: 'reception_visit_results',
                        stack: st,
                      ),
                    );
                    out.add((
                      facts: const <String, LabResultFact>{},
                      gap: LabApprovalGap.failed,
                    ));
                  },
                ),
          );
        }
      },
      onCancel: () async {
        for (final s in subs) {
          await s.cancel();
        }
      },
    );
    return out.stream;
  }

  /// Посещения периода, свежие дни сверху, внутри дня — по номеру талона.
  ///
  /// [statuses] — отбор по ХРАНИМОМУ статусу на сервере
  /// ([kJournalStoredStatuses]): «неоплаченные за месяц» тогда полные, а не
  /// «неоплаченные среди первых двухсот посещений». `null` — все статусы.
  Future<JournalPage> periodPage(
    DateRange range, {
    Set<String>? statuses,
    int limit = kJournalPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async {
    final r = range.normalized();
    // Два запроса — двумя операторами, а не одной цепочкой с условием:
    // сторож индексов разбирает цепочку до `;`.
    Query<Map<String, dynamic>> q;
    if (statuses == null || statuses.isEmpty) {
      q = _visits
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('day', isGreaterThanOrEqualTo: r.fromIso)
          .where('day', isLessThanOrEqualTo: r.toIso)
          .orderBy('day', descending: true)
          .orderBy('queue_number');
    } else {
      q = _visits
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('status', whereIn: statuses.toList())
          .where('day', isGreaterThanOrEqualTo: r.fromIso)
          .where('day', isLessThanOrEqualTo: r.toIso)
          .orderBy('day', descending: true)
          .orderBy('queue_number');
    }
    return _page(q, limit: limit, after: after);
  }

  /// Посещения ОДНОГО пациента за период — поиск журнала по пациенту.
  ///
  /// Серверной выборкой по `patient_id`, а не фильтром загруженной страницы:
  /// фильтр нашёл бы пациента только среди первых двухсот посещений периода
  /// и молчал бы о нём, если он дальше.
  Future<JournalPage> patientPeriodPage(
    String patientId,
    DateRange range, {
    int limit = kJournalPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async {
    final r = range.normalized();
    final q = _visits
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true);
    return _page(q, limit: limit, after: after);
  }

  /// Все посещения пациента в этой клинике, свежие сверху — карта пациента.
  Future<JournalPage> patientPage(
    String patientId, {
    int limit = kPatientHistoryPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async {
    final q = _visits
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .orderBy('day', descending: true);
    return _page(q, limit: limit, after: after);
  }

  /// Одна страница: на документ больше [limit] — так видно, что есть ещё.
  Future<JournalPage> _page(
    Query<Map<String, dynamic>> query, {
    required int limit,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async {
    final paged = after == null ? query : query.startAfterDocument(after);
    final snap = await paged.limit(limit + 1).get();
    final docs = snap.docs.length > limit
        ? snap.docs.sublist(0, limit)
        : snap.docs;
    return JournalPage(
      visits: <Visit>[
        for (final d in docs)
          Visit.fromMap(<String, dynamic>{...d.data(), 'id': d.id}),
      ],
      hasMore: snap.docs.length > limit,
      cursor: docs.isEmpty ? after : docs.last,
      offline: snap.metadata.isFromCache,
    );
  }

  /// Платежи посещений [visits] — для статуса «оплачен / возвращено».
  ///
  /// Только тех, кому статус без платежа не назвать ([visitNeedsMoneyFacts]).
  /// Без права кассы ([canReadPayments]) не спрашиваем вовсе: правила
  /// откажут, а «возвраты не проверены — касса вашей роли не видна» —
  /// честный ответ без запроса.
  ///
  /// Пачка, которая не прочиталась или пришла из кэша, помечает ТОЛЬКО свои
  /// посещения: сбой одной пачки не делает непроверенным весь журнал.
  Future<Map<String, VisitMoneyFacts>> moneyFor(
    Iterable<Visit> visits, {
    required bool cashModuleOn,
    required bool canReadPayments,
  }) async {
    final need = <String>[
      for (final v in visits)
        if (visitNeedsMoneyFacts(v, cashModuleOn: cashModuleOn)) v.id,
    ];
    final out = <String, VisitMoneyFacts>{};
    if (need.isEmpty) return out;
    if (!canReadPayments) {
      for (final id in need) {
        out[id] = const VisitMoneyFacts.unknown(VisitMoneyUnknown.noAccess);
      }
      return out;
    }
    for (var i = 0; i < need.length; i += _kWhereInChunk) {
      final chunk = need.sublist(
        i,
        i + _kWhereInChunk > need.length ? need.length : i + _kWhereInChunk,
      );
      try {
        final snap = await _payments
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('visit_id', whereIn: chunk)
            .get();
        if (snap.metadata.isFromCache) {
          for (final id in chunk) {
            out[id] = const VisitMoneyFacts.unknown(VisitMoneyUnknown.offline);
          }
          continue;
        }
        final byVisit = <String, List<Payment>>{
          for (final id in chunk) id: <Payment>[],
        };
        final broken = <String>{};
        for (final d in snap.docs) {
          final data = d.data();
          final vid = data['visit_id']?.toString();
          if (vid == null || !byVisit.containsKey(vid)) continue;
          try {
            byVisit[vid]!.add(
              Payment.fromMap(<String, dynamic>{...data, 'id': d.id}),
            );
          } on FormatException {
            // Нечитаемый платёж — не «платежа нет»: статус этого посещения
            // неизвестен, остальные пачки не страдают.
            broken.add(vid);
          }
        }
        byVisit.forEach((id, list) {
          out[id] = broken.contains(id)
              ? const VisitMoneyFacts.unknown(VisitMoneyUnknown.failed)
              : VisitMoneyFacts.known(list);
        });
      } catch (e, st) {
        await reportError(
          e,
          module: 'visits',
          operation: 'journal_visit_payments',
          stack: st,
        );
        for (final id in chunk) {
          out[id] = const VisitMoneyFacts.unknown(VisitMoneyUnknown.failed);
        }
      }
    }
    return out;
  }

  /// Платежи пациента, свежие сверху — раздел «Платежи и долги» карты.
  Future<PaymentsPage> patientPayments(
    String patientId, {
    int limit = kPatientHistoryPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async {
    final q = _payments
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .orderBy('created_at', descending: true);
    final paged = after == null ? q : q.startAfterDocument(after);
    final snap = await paged.limit(limit + 1).get();
    final docs = snap.docs.length > limit
        ? snap.docs.sublist(0, limit)
        : snap.docs;
    final out = <Payment>[];
    var unreadable = 0;
    for (final d in docs) {
      try {
        out.add(Payment.fromMap(<String, dynamic>{...d.data(), 'id': d.id}));
      } on FormatException {
        unreadable++;
      }
    }
    return PaymentsPage(
      payments: out,
      unreadable: unreadable,
      hasMore: snap.docs.length > limit,
      cursor: docs.isEmpty ? after : docs.last,
      offline: snap.metadata.isFromCache,
    );
  }

  /// Имена сотрудников клиники по uid — колонка «Кто записал».
  ///
  /// Из зеркала `specialists`, ВКЛЮЧАЯ отключённых: посещения, записанные
  /// уволенным регистратором, иначе остались бы без автора. `null` — прочитать
  /// не удалось (нет права или сбой): экран пишет это словами, а не прячет
  /// колонку.
  Future<Map<String, String>?> staffNames() async {
    try {
      final snap = await _specialists
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .get();
      return <String, String>{
        for (final d in snap.docs)
          if (((d.data()['full_name'] as String?) ?? '').trim().isNotEmpty)
            d.id: (d.data()['full_name'] as String).trim(),
      };
    } catch (e, st) {
      await reportError(
        e,
        module: 'visits',
        operation: 'journal_staff_names',
        stack: st,
      );
      return null;
    }
  }
}
