import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/pdf/document_number.dart';
import '../../../core/utils/date_range.dart';
import '../../analyses/domain/analysis_record.dart';
import '../domain/lab_blank_snapshot.dart' show kLabBlankLayoutVersion;
import '../domain/lab_issue_record.dart';

final labDocumentsRepositoryProvider = Provider<LabDocumentsRepository>(
  (ref) => LabDocumentsRepository(FirebaseFirestore.instance),
);

/// Реестр выданных бланков за период — экран «Выданные бланки».
///
/// autoDispose + family по периоду: как журнал изменений — повторный выбор
/// того же периода отдаётся из кэша Riverpod, а в памяти не копятся
/// снимки бланков всех когда-либо открытых периодов.
final labIssuesForPeriodProvider = FutureProvider.autoDispose
    .family<LabIssuesPage, DateRange>(
      (ref, range) =>
          ref.watch(labDocumentsRepositoryProvider).forPeriod(range),
    );

/// Результат, по которому выдан бланк, — для отметки «бланк недействителен»
/// в реестре (ревью фазы 3). autoDispose + family по id результата: читается
/// только у плиток, которые построены (список ленивый), и не копится.
final labIssueAnalysisProvider = FutureProvider.autoDispose
    .family<AnalysisRecord?, String>(
      (ref, analysisId) =>
          ref.watch(labDocumentsRepositoryProvider).analysisOf(analysisId),
    );

/// Страница реестра вместе с признаком «прочитаны не все».
///
/// Молчание об усечении — это утверждение «других выдач не было»: бланк,
/// который ищут по ФИО, мог лежать в непрочитанном хвосте.
class LabIssuesPage {
  const LabIssuesPage({
    required this.items,
    required this.truncated,
    this.unreadable = 0,
  });

  final List<LabIssueRecord> items;
  final bool truncated;

  /// Сколько записей не разобралось (повреждены) — сказано на экране.
  final int unreadable;
}

/// Выдача бланков лаборатории и реестр (`document_issues`, контракт P4).
///
/// Запись — только два пути: [issue] (номер и запись о выдаче ОДНИМ пакетом
/// со счётчиком) и [reprint] (дубликат с тем же номером). Правки и
/// удаления записей о выдаче нет нигде: реестр, который можно переписать,
/// ничего не подтверждает.
class LabDocumentsRepository {
  LabDocumentsRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('document_issues');

  /// Сколько записей реестра читается за период. Двести выдач — несколько
  /// дней работы лаборатории; больше — экран говорит «сузьте период».
  static const int kPeriodLimit = 200;

  /// Первая выдача по результату [analysisId] или `null` — бланк по нему ещё
  /// не выдавали.
  ///
  /// С СЕРВЕРА: «не выдавали» по кэшу офлайн значило бы выдать второй номер
  /// тому же результату. Только фильтры равенства — составной индекс не
  /// нужен. Если выдач несколько (две печати одновременно — правила не умеют
  /// запретить второй номер тому же результату), берётся самая ранняя: её
  /// номер — тот, что ушёл первым.
  Future<LabIssueRecord?> issueForAnalysis(String analysisId) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('analysis_id', isEqualTo: analysisId)
        .where('kind', isEqualTo: kLabIssueKind)
        .get(const GetOptions(source: Source.server));
    final found = <LabIssueRecord>[
      for (final d in snap.docs) LabIssueRecord.fromMap(d.id, d.data()),
    ]..sort((a, b) => a.number.compareTo(b.number));
    return found.isEmpty ? null : found.first;
  }

  /// Запись о выдаче [issueId] с сервера; `null` — её нет.
  Future<LabIssueRecord?> getIssue(String issueId) async {
    final d = await _col
        .doc(issueId)
        .get(const GetOptions(source: Source.server));
    final data = d.data();
    if (!d.exists || data == null) return null;
    return LabIssueRecord.fromMap(d.id, data);
  }

  /// Выдаёт номерной бланк — см. [issueLabDocumentNumber].
  Future<LabIssueOutcome> issue({
    required String clinicId,
    required int year,
    required String uid,
    required String analysisId,
    required int layoutVersion,
    required LabIssuePlan Function(
      Map<String, dynamic>? analysis,
      Map<String, dynamic>? staff,
    )
    plan,
  }) => issueLabDocumentNumber(
    _db,
    clinicId: clinicId,
    year: year,
    uid: uid,
    analysisId: analysisId,
    layoutVersion: layoutVersion,
    plan: plan,
  );

  /// Записывает дубликат выдачи [issue] и возвращает его id.
  ///
  /// Номер дубликата — по уже записанным ([nextLabReprintIndex]); запрос с
  /// сервера. Транзакцией: ей нужен сервер (офлайн — отказ сразу, а не
  /// дубликат «в очереди», напечатанный раньше записи), и ФИО выдающего
  /// берётся из профиля в той же транзакции. Если тот же дубликат в эту
  /// секунду записал другой сотрудник, правила отклонят запись как правку
  /// существующего — человек увидит отказ и нажмёт ещё раз. ФИО выдающего
  /// — из профиля как есть (пустое, если в профиле его нет: так сверяют
  /// правила; в реестре тогда «выдал: не указано»).
  Future<String> reprint(LabIssueRecord issue, {required String uid}) async {
    final existing = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('ref_issue_id', isEqualTo: issue.id)
        .get(const GetOptions(source: Source.server));
    final k = nextLabReprintIndex(issue.id, existing.docs.map((d) => d.id));
    final dupRef = _col.doc(labReprintDocId(issue.id, k));
    final issueRef = _col.doc(issue.id);
    final staffRef = _db.collection('staff').doc(uid);
    final refusal = await _db.runTransaction<String?>((tx) async {
      final fresh = await tx.get(issueRef);
      final staff = await tx.get(staffRef);
      final data = fresh.data();
      if (!fresh.exists || data == null || data['kind'] != kLabIssueKind) {
        return 'Исходная запись о выдаче не найдена — дубликат не напечатан.';
      }
      final name = staff.data()?['full_name'];
      tx.set(
        dupRef,
        buildLabReprintDoc(
          issueId: issue.id,
          issue: data,
          layoutVersion: kLabBlankLayoutVersion,
          issuedBy: uid,
          issuedByName: name is String ? name : '',
          serverTime: FieldValue.serverTimestamp(),
        ),
      );
      return null;
    });
    if (refusal != null) throw LabDocsException(refusal);
    return dupRef.id;
  }

  /// Реестр за период [range], новые сверху.
  ///
  /// Индекс `document_issues (clinic_id ↑, issued_at ↓)`. Границы
  /// включительно: конец периода — конец дня.
  Future<LabIssuesPage> forPeriod(
    DateRange range, {
    int limit = kPeriodLimit,
  }) async {
    final r = range.normalized();
    final from = DateTime.parse('${r.fromIso}T00:00:00');
    final to = DateTime.parse('${r.toIso}T23:59:59');
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('issued_at', isGreaterThanOrEqualTo: Timestamp.fromDate(from))
        .where('issued_at', isLessThanOrEqualTo: Timestamp.fromDate(to))
        .orderBy('issued_at', descending: true)
        .limit(limit + 1)
        // С СЕРВЕРА: из офлайн-кэша реестр молча показал бы часть выдач как
        // все (интеграция фазы 3). Нет связи — ошибка словами и «Повторить».
        .get(const GetOptions(source: Source.server));
    final truncated = snap.docs.length > limit;
    final docs = truncated ? snap.docs.sublist(0, limit) : snap.docs;
    final items = <LabIssueRecord>[];
    var unreadable = 0;
    for (final d in docs) {
      try {
        items.add(LabIssueRecord.fromMap(d.id, d.data()));
      } catch (_) {
        unreadable++;
      }
    }
    return LabIssuesPage(
      items: items,
      truncated: truncated,
      unreadable: unreadable,
    );
  }

  /// Все записи с номером [number] — во ВСЁМ реестре клиники, не только за
  /// период: по номеру сверяют предъявленный бланк, и «не найдено» обязано
  /// значить «такого номера мы не выдавали». Только равенства — без
  /// составного индекса.
  Future<List<LabIssueRecord>> byNumber(String number) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('number', isEqualTo: number.trim())
        // С СЕРВЕРА: по пустому кэшу экран сказал бы «такой номер не
        // выдавался», не спросив реестр (интеграция фазы 3).
        .get(const GetOptions(source: Source.server));
    return <LabIssueRecord>[
      for (final d in snap.docs) LabIssueRecord.fromMap(d.id, d.data()),
    ];
  }

  /// Результат [analysisId] С СЕРВЕРА; `null` — нет или чужой клиники.
  ///
  /// С сервера: по кэшу погашенный после выдачи результат выглядел бы
  /// действующим, и реестр назвал бы бланк действительным.
  Future<AnalysisRecord?> analysisOf(String analysisId) async {
    final d = await _db
        .collection('analyses')
        .doc(analysisId)
        .get(const GetOptions(source: Source.server));
    final data = d.data();
    if (!d.exists || data == null || data['clinic_id'] != ClinicScope.current) {
      return null;
    }
    return AnalysisRecord.fromJson(<String, dynamic>{...data, 'id': d.id});
  }

  /// Факсимиле сотрудника [uid] (base64) или `null`.
  ///
  /// Профиль сотрудника читают сам сотрудник, супер-админ и директор;
  /// лаборант, печатающий бланк, чужой профиль не прочтёт — тогда на бланке
  /// линия для подписи от руки, а не ошибка печати.
  Future<String?> signatureOf(String uid) async {
    try {
      final d = await _db.collection('staff').doc(uid).get();
      final s = d.data()?['signature_png'];
      return s is String && s.trim().isNotEmpty ? s.trim() : null;
    } catch (_) {
      return null;
    }
  }
}

/// Отказ выдачи или дубликата — словами для человека.
class LabDocsException implements Exception {
  const LabDocsException(this.message);

  final String message;

  @override
  String toString() => message;
}
