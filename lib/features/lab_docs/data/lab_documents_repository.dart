import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/pdf/document_number.dart';
import '../../../core/utils/date_range.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../analyses/domain/result_status.dart' show IssuedBlankFact;
import '../domain/lab_blank_snapshot.dart' show kLabBlankLayoutVersion;
import '../domain/lab_issue_plan.dart' show LabBlankIssueStep;
import '../domain/lab_issue_record.dart';
import '../domain/lab_issue_writes.dart';
import '../../staff/data/staff_media_repository.dart';
import '../../../core/auth/platform_med_access.dart';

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

/// Чем заменён бланк [LabReplacementKey.issueId], чей результат исправлен
/// редакцией, — для плитки заменённого бланка («Заменён: выдан № …», фаза
/// 4): выдача взамен и что с исследованием сейчас — действующий бланк, бланк
/// ещё не выдан или действующего результата нет
/// ([LabDocumentsRepository.replacementInfo]). autoDispose + family:
/// читается только у плиток заменённых бланков, если действующей новой
/// выдачи нет среди прочитанных за период. Ключ — запись (равенство по
/// полям).
final labBlankReplacementProvider = FutureProvider.autoDispose
    .family<LabBlankReplacement, LabReplacementKey>(
      (ref, k) => ref
          .watch(labDocumentsRepositoryProvider)
          .replacementInfo(
            k.issueId,
            revision: k.revision,
            supersededById: k.supersededById,
            orderId: k.orderId,
          ),
    );

/// Ключ [labBlankReplacementProvider]: выдача заменённого бланка, номер
/// исправившей редакции, id редакции, заменившей результат бланка, и
/// назначение исследования (по нему читаются все его результаты).
typedef LabReplacementKey = ({
  String issueId,
  int revision,
  String? supersededById,
  String? orderId,
});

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
/// Запись — только два пути: [issue] (номер, запись о выдаче — первичной
/// или взамен — и маркер результата ОДНИМ пакетом со счётчиком) и
/// [reprint] (дубликат с тем же номером). Правки и удаления записей о
/// выдаче и маркеров нет нигде: реестр, который можно переписать, ничего
/// не подтверждает.
class LabDocumentsRepository {
  LabDocumentsRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      platformMedDb(_db).collection('document_issues');

  /// Сколько записей реестра читается за период. Двести выдач — несколько
  /// дней работы лаборатории; больше — экран говорит «сузьте период».
  static const int kPeriodLimit = 200;

  // Имя коллекции — литералом: сторож изоляции клиник
  // (test/clinic_query_guard_test.dart) разбирает только collection('…');
  // через константу маркеры были для него слепым пятном. С константой
  // kLabIssueMarkersCollection литерал сверяет
  // test/lab4_issue_writes_test.dart.
  CollectionReference<Map<String, dynamic>> get _markers =>
      _db.collection('lab_issue_markers');

  /// Маркер выдачи по результату [analysisId] или `null` — бланк по нему
  /// не выдавали (фаза 4, контракт Q3).
  ///
  /// ЗАПРОСОМ по клинике сессии, а не чтением документа
  /// `lab_issue_markers/<id>`: запросу правила отвечают одинаково для «нет
  /// маркера» и «маркер есть» своей клиники. Чтение отсутствующего маркера
  /// документом правила тоже разрешают — но только по результату своей
  /// клиники (им пользуется транзакция [issue]); прежний комментарий здесь
  /// утверждал, что такое чтение отклоняется, и читатель мог «вернуть»
  /// правило — тогда отказ получала бы каждая первая выдача. С СЕРВЕРА:
  /// «не выдавали» по офлайн-кэшу значило бы выдавать второй номер. Только
  /// равенства — составной индекс не нужен.
  Future<LabIssueMarker?> markerFor(String analysisId) async {
    final snap = await _markers
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('analysis_id', isEqualTo: analysisId)
        .get(const GetOptions(source: Source.server));
    for (final d in snap.docs) {
      final m = LabIssueMarker.fromMap(d.id, d.data());
      if (m != null && d.id == labIssueMarkerId(analysisId)) return m;
    }
    return null;
  }

  /// Выдача (первичная или взамен) по результату [analysisId] или `null` —
  /// бланк по нему ещё не выдавали.
  ///
  /// Сначала маркер (фаза 4): «один бланк на результат» теперь держат
  /// правила, и маркер указывает ровно на ту выдачу, что ушла пациенту.
  /// Маркера нет — запрос записей фазы 3, выданных до маркеров (у них
  /// маркера нет и не будет): если выдач несколько (две печати одновременно
  /// — правила фазы 3 этого не запрещали), берётся самая ранняя — её номер
  /// ушёл первым. С СЕРВЕРА — по той же причине, что [markerFor].
  Future<LabIssueRecord?> issueForAnalysis(String analysisId) async {
    final marker = await markerFor(analysisId);
    if (marker != null) {
      final issue = await getIssue(marker.issueId);
      if (issue == null) {
        // Маркер и выдача пишутся одним пакетом — расхождение значит
        // повреждение базы. Второй номер в таком состоянии не выдаётся.
        throw LabDocsException(
          'По результату выдан бланк № ${marker.number}, но его запись в '
          'реестре не найдена — новый номер не выдан. Сообщите '
          'администратору.',
        );
      }
      return issue;
    }
    return _earliestMarkerlessIssue(analysisId);
  }

  /// Самая ранняя первичная выдача по результату [analysisId] среди
  /// записей реестра — для выдач фазы 3, у которых маркера нет и не будет.
  /// С СЕРВЕРА. Только равенства — составной индекс не нужен.
  Future<LabIssueRecord?> _earliestMarkerlessIssue(String analysisId) async {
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

  /// Выдан ли пациенту номерной бланк по результату [analysisId] — для
  /// решения «гасить или исправлять редакцией» (решение владельца
  /// 04.12.2026, D1: выданный утверждённый не гасится).
  ///
  /// Маркер — тем же запросом, что [markerFor], но «выдан» — по самому
  /// документу маркера, а не по его разбору: повреждённый маркер правила
  /// всё равно видят (`existsAfter`) и гашение отклонят, а «не выдан» по
  /// нему предложило бы кнопку, которая получит «Недостаточно прав».
  /// Маркера нет — запись реестра фазы 3 без маркера
  /// ([IssuedBlankFact.markerless]): правила её не видят, но бланк у
  /// пациента тот же — клиент гашение не предлагает. С СЕРВЕРА (по кэшу «не
  /// выдан» — не доказательство); сбой чтения — исключение, вызывающий
  /// говорит «не удалось проверить».
  Future<IssuedBlankFact> issuedBlankFact(String analysisId) async {
    final snap = await _markers
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('analysis_id', isEqualTo: analysisId)
        .get(const GetOptions(source: Source.server));
    for (final d in snap.docs) {
      if (d.id != labIssueMarkerId(analysisId)) continue;
      return IssuedBlankFact.issued(
        number: LabIssueMarker.fromMap(d.id, d.data())?.number,
      );
    }
    final legacy = await _earliestMarkerlessIssue(analysisId);
    if (legacy == null) return const IssuedBlankFact.notIssued();
    return IssuedBlankFact.issued(
      number: legacy.number.trim().isEmpty ? null : legacy.number,
      markerless: true,
    );
  }

  /// Выдача взамен бланка [issueId] или `null` — новый бланк не выдан.
  ///
  /// С сервера и по всему реестру клиники: «новый бланк не выдан» по кэшу
  /// или по одному периоду было бы неправдой. Только равенства.
  Future<LabIssueRecord?> replacementOf(String issueId) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('replaces_issue_id', isEqualTo: issueId)
        .get(const GetOptions(source: Source.server));
    final found = <LabIssueRecord>[
      for (final d in snap.docs)
        if (d.data()['kind'] == kLabReplacementKind)
          LabIssueRecord.fromMap(d.id, d.data()),
    ]..sort((a, b) => a.number.compareTo(b.number));
    return found.isEmpty ? null : found.first;
  }

  /// Что известно о бланке, заменившем выдачу [issueId], — для пометки
  /// «Заменён» на плитке реестра, дубликате и Word-копии. [revision] —
  /// редакция, которой исправлен результат; [supersededById] — её id
  /// (`superseded_by_id` результата бланка); [orderId] — назначение
  /// исследования. Не прочиталось — так и сказано
  /// ([LabBlankReplacement.lookupFailed]), а не «новый бланк не выдан».
  ///
  /// Выдача «взамен» этого бланка и что с исследованием СЕЙЧАС — по всем
  /// результатам назначения ([resolveBlankReplacement], ревью фазы 4а).
  /// Раньше шли по цепочке редакций и останавливались на первом выданном
  /// бланке и на погашенной редакции: «действующим» называли бланк
  /// редакции, заменённой следующей, а после погашенной редакции и
  /// результата, внесённого заново и выданного, — «действующего результата
  /// нет». Номер «взамен» недействительного бланка (его редакцию погасили)
  /// назван «взамен», но действующим — только бланк действующего результата.
  Future<LabBlankReplacement> replacementInfo(
    String issueId, {
    required int revision,
    String? supersededById,
    String? orderId,
  }) async {
    try {
      return await resolveBlankReplacement(
        revision: revision,
        supersededById: supersededById,
        orderId: orderId,
        direct: () => replacementOf(issueId),
        resultsOfOrder: resultsOfOrder,
        issuedNumberOf: (id) async => (await markerFor(id))?.number,
        limit: kRevisionChainLimit,
      );
    } catch (_) {
      return LabBlankReplacement(revision: revision, lookupFailed: true);
    }
  }

  /// Сколько редакций подряд проходит [replacementInfo]: исправление
  /// утверждённого — событие редкое, двадцать редакций одного исследования
  /// — уже повреждение данных; сказано «не прочитан».
  static const int kRevisionChainLimit = 20;

  /// Все результаты назначения [orderId] С СЕРВЕРА: «действующего
  /// результата нет» и «бланк не выдан» по офлайн-кэшу были бы неправдой.
  /// Запись, которая не разобралась, — исключение: по части результатов
  /// действующий не определить. Только равенства — составной индекс не
  /// нужен.
  Future<List<AnalysisRecord>> resultsOfOrder(String orderId) async {
    final snap = await _db
        .collection('analyses')
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('order_id', isEqualTo: orderId)
        .get(const GetOptions(source: Source.server));
    return <AnalysisRecord>[
      for (final d in snap.docs)
        AnalysisRecord.fromJson(<String, dynamic>{...d.data(), 'id': d.id}),
    ];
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

  /// Выдаёт номерной бланк: ОДНОЙ транзакцией шаг счётчика
  /// `counters/<клиника>__docs-<год>`, запись о выдаче со снимком
  /// (первичная или взамен) и маркер результата
  /// `lab_issue_markers/<analysisId>` (фаза 4, контракты Q3, Q4).
  ///
  /// В транзакции читаются счётчик, результат, свой профиль, маркер ЭТОГО
  /// результата и — у результата с выданным предшественником — маркер
  /// предшественника. Маркер этого результата уже есть (другое рабочее
  /// место выдало бланк, пока этот искал) —
  /// [LabBlankIssueOutcome.alreadyIssued], а не второй номер: транзакция,
  /// чей прочитанный маркер изменился до записи, повторяется и видит его.
  /// Отсутствие маркера держат и правила (`!exists` до пакета). Маркер
  /// предшественника читается ЗДЕСЬ, по `issued_ancestor_id` из прочитанного
  /// в транзакции результата (ревью фазы 4а; раньше — по `supersedes_id`,
  /// и «взамен» знала только редакция ближайшего заменённого), — выдача
  /// «взамен» решается по тем же данным, что сверят правила. Чтение
  /// отсутствующего маркера правила разрешают (`resource == null`). [plan]
  /// по прочитанному решает, выдавать ли и как. Транзакции нужен сервер:
  /// офлайн она отказывает сразу.
  ///
  /// Ошибки связи и отказ правил — исключением (их показывают
  /// `friendlyError`); отказ по существу — [LabBlankIssueOutcome.refused].
  Future<LabBlankIssueOutcome> issue({
    required String clinicId,
    required int year,
    required String uid,
    required String analysisId,
    required int layoutVersion,
    required LabBlankIssueStep Function(
      Map<String, dynamic>? analysis,
      Map<String, dynamic>? staff,
      String? lookedUpFor,
      LabIssueMarker? previous,
    )
    plan,
  }) {
    final counterRef = _db
        .collection('counters')
        .doc(labDocsCounterId(clinicId, year));
    final analysisRef = _db.collection('analyses').doc(analysisId);
    final staffRef = _db.collection('staff').doc(uid);
    final ownMarkerRef = _markers.doc(labIssueMarkerId(analysisId));
    return _db.runTransaction<LabBlankIssueOutcome>((tx) async {
      final counter = await tx.get(counterRef);
      final analysis = await tx.get(analysisRef);
      final staff = await tx.get(staffRef);
      final own = await tx.get(ownMarkerRef);
      if (own.exists) {
        final m = LabIssueMarker.fromMap(own.id, own.data());
        return m == null
            ? const LabBlankIssueOutcome.refused(
                'Маркер выдачи по этому результату повреждён — новый номер не '
                'выдан. Сообщите администратору.',
              )
            : LabBlankIssueOutcome.alreadyIssued(m);
      }
      final data = analysis.exists ? analysis.data() : null;
      final previousId = labIssuedAncestorIdOf(data);
      LabIssueMarker? previous;
      if (previousId != null) {
        final pm = await tx.get(_markers.doc(labIssueMarkerId(previousId)));
        previous = pm.exists ? LabIssueMarker.fromMap(pm.id, pm.data()) : null;
        if (pm.exists && previous == null) {
          return const LabBlankIssueOutcome.refused(
            'Маркер выдачи прежнего результата повреждён — бланк взамен не '
            'выдан. Сообщите администратору.',
          );
        }
      }
      final step = plan(
        data,
        staff.exists ? staff.data() : null,
        previousId,
        previous,
      );
      if (step.refusal != null) {
        return LabBlankIssueOutcome.refused(step.refusal!);
      }
      final w = buildLabBlankIssueWrites(
        clinicId: clinicId,
        year: year,
        counterSeq: (counter.data()?['seq'] as num?)?.toInt(),
        analysisId: analysisId,
        patientId: step.patientId!,
        revision: step.revision,
        snapshot: step.snapshot!,
        layoutVersion: layoutVersion,
        issuedBy: uid,
        issuedByName: step.issuedByName!,
        serverTime: FieldValue.serverTimestamp(),
        replaces: step.replaces,
      );
      tx.set(counterRef, w.counterDoc, SetOptions(merge: true));
      tx.set(_col.doc(w.issueId), w.issueDoc);
      tx.set(_markers.doc(w.markerId), w.markerDoc);
      return LabBlankIssueOutcome.issued(w);
    });
  }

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
      // Дубликат — у выдачи с новым номером: первичной или взамен (фаза 4).
      if (!fresh.exists ||
          data == null ||
          (data['kind'] != kLabIssueKind &&
              data['kind'] != kLabReplacementKind)) {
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

  /// Факсимиле подписанта [uid] для бланка: из `staff_media` (фаза 5в —
  /// его читает вся своя клиника, в том числе лаборант), иначе из профиля
  /// ([signatureOf]; у себя — [ownProfileSignature] из сессии, без чтения).
  /// Нет нигде, а `staff_media` ответил отказом — с пояснением «ещё не
  /// сохранил в новом месте» (ТЗ 4.3).
  Future<FacsimileLookup> facsimileOf(
    String uid, {
    bool self = false,
    String? ownProfileSignature,
  }) => lookupFacsimile(
    media: () => StaffMediaRepository(() => _db).read(uid),
    profile: self ? () async => ownProfileSignature : () => signatureOf(uid),
  );

  /// Факсимиле сотрудника [uid] из ПРОФИЛЯ (base64) или `null` — запасной
  /// путь для подписей, сохранённых до 5в.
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

/// Итог транзакции выдачи: либо записи, либо отказ словами.
///
/// ЗНАЧЕНИЕМ, а не исключением из обработчика: на Flutter web исключение
/// изнутри `runTransaction` приходит из JS-обёртки нетипизированным, и
/// человек видел бы «проверьте соединение» вместо причины.
class LabBlankIssueOutcome {
  const LabBlankIssueOutcome.refused(String this.refusal)
    : writes = null,
      existing = null;
  const LabBlankIssueOutcome.issued(LabBlankIssueWrites this.writes)
    : refusal = null,
      existing = null;

  /// По результату бланк уже выдан (маркер есть) — печатается дубликат.
  const LabBlankIssueOutcome.alreadyIssued(LabIssueMarker this.existing)
    : refusal = null,
      writes = null;

  final String? refusal;
  final LabBlankIssueWrites? writes;
  final LabIssueMarker? existing;
}

/// Отказ выдачи или дубликата — словами для человека.
class LabDocsException implements Exception {
  const LabDocsException(this.message);

  final String message;

  @override
  String toString() => message;
}
