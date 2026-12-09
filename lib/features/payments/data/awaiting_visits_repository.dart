/// Посещения, ждущие оплаты, — вкладка «К оплате» «Кассы» (фаза 4б «Ибн
/// Сина», K4).
///
/// ЗАЧЕМ. У «Ибн Сина» регистратор записывает пациента, а деньги принимает
/// отдельный кассир. Ждущие оплаты посещения он видел только в очереди
/// Регистратуры — а там их нет за вчера, и экран не его. Здесь — посещения
/// периода в статусе «ждёт оплаты», платные; оплата — общим путём
/// (`VisitPaymentController`), как у Регистратуры.
///
/// Запрос — тот же, что у журнала посещений (`clinic_id`, диапазон `day`,
/// порядок «свежие дни сверху, по номеру талона»): его индекс уже есть, а
/// отбор «ждёт оплаты» — на клиенте. Поэтому выборка ограничена ПОСЕЩЕНИЯМИ
/// периода, а не ждущими: если посещений больше потолка, старшие дни не
/// прочитаны, и экран говорит это словами ([AwaitingVisitsPage.truncated]),
/// а не «ждущих оплаты нет».
library;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../visits/domain/visit.dart';
import '../../../core/auth/platform_med_access.dart';

/// Сколько посещений периода читается за раз. Обычный день «Ибн Сина» —
/// десятки посещений; месяц укладывается.
const int kAwaitingVisitsScan = 1500;

/// Ждущие оплаты посещения периода и честность выборки.
class AwaitingVisitsPage {
  const AwaitingVisitsPage({
    required this.visits,
    required this.scanned,
    required this.truncated,
    this.unreadable = 0,
    this.fromCache = false,
  });

  /// Платные посещения «ждёт оплаты», свежие дни сверху.
  final List<Visit> visits;

  /// Сколько посещений периода прочитано (всех статусов).
  final int scanned;

  /// Посещений в периоде больше потолка: старшие дни не прочитаны.
  final bool truncated;

  /// Документов посещений, которые не удалось разобрать.
  final int unreadable;

  /// Ответ из кэша устройства (нет связи): оплаченное на другом месте
  /// может ещё значиться ждущим.
  final bool fromCache;
}

final awaitingVisitsRepositoryProvider = Provider<AwaitingVisitsRepository>(
  (ref) => AwaitingVisitsRepository(FirebaseFirestore.instance),
);

/// Ждущие оплаты за последние `days` дней (1 — сегодня) — ЖИВАЯ подписка.
///
/// Первая версия читала список один раз: отдельный кассир, открывший
/// вкладку утром, видел «Посещений, ждущих оплаты, нет», а пациент,
/// записанный минуту назад, в список не попадал, пока не нажать «Обновить»,
/// — утверждение об отсутствии было устаревшим. Подписка читает документы
/// периода один раз (как и разовый запрос) и дальше — только изменившиеся.
final awaitingVisitsProvider = StreamProvider.autoDispose
    .family<AwaitingVisitsPage, int>(
      (ref, days) => ref
          .watch(awaitingVisitsRepositoryProvider)
          .watch(DateRange.lastDays(days)),
    );

/// Отбор «ждёт оплаты»: платное посещение в статусе `awaiting_payment`.
/// Бесплатное «ждёт оплаты» только по форме документа — платить нечего.
List<Visit> awaitingPaymentOf(Iterable<Visit> visits) => <Visit>[
  for (final v in visits)
    if (v.isAwaitingPayment && (v.servicePrice ?? 0) > 0) v,
];

class AwaitingVisitsRepository {
  AwaitingVisitsRepository(this._db);

  final FirebaseFirestore _db;

  /// Ждущие оплаты посещения периода [range] — с признаком усечения: берётся
  /// на документ больше потолка [limit].
  Future<AwaitingVisitsPage> list(
    DateRange range, {
    int limit = kAwaitingVisitsScan,
  }) async => pageOf(await _query(range, limit).get(), limit);

  /// То же живой подпиской: новое посещение и оплата на другом месте
  /// меняют список сами. С изменениями метаданных — ответ «из кэша»
  /// сменяется ответом сервера, даже если документы те же.
  Stream<AwaitingVisitsPage> watch(
    DateRange range, {
    int limit = kAwaitingVisitsScan,
  }) => _query(
    range,
    limit,
  ).snapshots(includeMetadataChanges: true).map((snap) => pageOf(snap, limit));

  Query<Map<String, dynamic>> _query(DateRange range, int limit) {
    final r = range.normalized();
    // Медданные чужой клиники без разрешения (5ж) — запрос не делается.
    return platformMedDb(_db)
        .collection('visits')
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .orderBy('queue_number')
        .limit(limit + 1);
  }

  /// Страница из ответа запроса (взят на документ больше [limit]).
  static AwaitingVisitsPage pageOf(
    QuerySnapshot<Map<String, dynamic>> snap,
    int limit,
  ) {
    final truncated = snap.docs.length > limit;
    final docs = truncated ? snap.docs.sublist(0, limit) : snap.docs;
    final all = <Visit>[];
    var bad = 0;
    for (final d in docs) {
      try {
        all.add(Visit.fromMap(<String, dynamic>{...d.data(), 'id': d.id}));
      } catch (_) {
        bad++;
      }
    }
    return AwaitingVisitsPage(
      visits: awaitingPaymentOf(all),
      scanned: docs.length,
      truncated: truncated,
      unreadable: bad,
      fromCache: snap.metadata.isFromCache,
    );
  }
}
