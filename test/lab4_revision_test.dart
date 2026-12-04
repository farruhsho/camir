import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/lab_revision.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:flutter_test/flutter_test.dart';

/// Редакции результата лаборатории (фаза 4 «Ибн Сина», контракт Q1/Q2):
/// что пишет пакет «новая редакция + пометка старого + замок назначения» —
/// поле за полем, без Firebase; когда исправлять нельзя — словами; замок
/// назначения у КАЖДОГО создания результата.
///
/// Правила сверяют ключи поимённо (`hasOnly`/`hasAll`, `getAfter` нового
/// документа из правки старого): лишний ключ — отказ, недостающий — отказ,
/// а на экране одно «Недостаточно прав». Поэтому множества ключей здесь
/// заданы ТОЧНО.

const _t = 'SERVER_TIME';
const _tech = ResultSigner(uid: 'u-tech2', name: 'Лаборант Белла');

/// Утверждённый результат лаборатории — как его пишет фаза 3.
Map<String, dynamic> _approvedDoc({
  String id = 'r1',
  int? revision,
  bool voided = false,
  String? supersededById,
  String? status = 'approved',
  String? orderId = 'o1',
  int? templateVersion = 3,
}) => <String, dynamic>{
  'id': id,
  'clinic_id': 'ibs',
  'patient_id': 'p1',
  'full_name': 'Иванов Иван',
  'birth_year': 1970,
  'phone': '+996700000001',
  'analysis_type': 'Биохимия печени',
  'analysis_type_id': 'liver',
  'template_version': templateVersion,
  'date': '2026-12-01',
  'order_id': ?orderId,
  'visit_id': 'v1',
  'study_no': 123,
  'study_year': 2026,
  'status': ?status,
  'results': <Map<String, dynamic>>[
    const AnalysisValue(code: 'ALT', name: 'АЛТ', value: 900).toMap(),
    const AnalysisValue(code: 'AST', name: 'АСТ', value: 40).toMap(),
  ],
  'performed_by': 'u-tech',
  'performed_by_name': 'Лаборант Аня',
  'approved_by': 'u-head',
  'approved_by_name': 'Заведующая Ольга',
  'approved_at': DateTime.utc(2026, 12, 1, 6),
  'created_by': 'u-tech',
  'value_editors': <String>['u-tech'],
  'voided': voided,
  'revision': ?revision,
  'superseded_by_id': ?supersededById,
};

AnalysisRecord _rec(Map<String, dynamic> d) => AnalysisRecord.fromJson(d);

final _old = _rec(_approvedDoc());

const _orderResulted = ResultOrderLink(
  orderId: 'o1',
  status: 'resulted',
  patientId: 'p1',
  visitId: 'v1',
  studyNo: 123,
  studyYear: 2026,
  collectedAtRaw: 'TS_COLLECTED',
  analysisTypeId: 'liver',
  resultId: 'r1',
);

ResultOrderLink _order({
  String status = 'resulted',
  String? resultId = 'r1',
  int studyNo = 123,
  String patientId = 'p1',
  String? typeId = 'liver',
  String orderId = 'o1',
}) => ResultOrderLink(
  orderId: orderId,
  status: status,
  patientId: patientId,
  visitId: 'v1',
  studyNo: studyNo,
  studyYear: 2026,
  collectedAtRaw: 'TS_COLLECTED',
  analysisTypeId: typeId,
  resultId: resultId,
);

final _fixed = RevisionValues(
  results: const [
    AnalysisValue(code: 'ALT', name: 'АЛТ', value: 90),
    AnalysisValue(code: 'AST', name: 'АСТ', value: 40),
  ],
);

RevisionPlan _plan({
  AnalysisRecord? old,
  RevisionValues? values,
  String reason = '  ошибка ввода: 900 вместо 90  ',
  ResultOrderLink order = _orderResulted,
  List<AnalysisRecord>? forOrder,
  bool done = false,
  String newId = 'r2',
  bool oldIssued = false,
}) => buildRevisionWrites(
  old ?? _old,
  values ?? _fixed,
  reason,
  _tech,
  newId: newId,
  order: order,
  forOrder: forOrder ?? [old ?? _old],
  clinicId: 'ibs',
  done: done,
  serverTime: _t,
  oldIssued: oldIssued,
);

AuthUser _user(String id, List<String> perms, {bool superuser = false}) =>
    AuthUser(
      id: id,
      email: '$id@c.kg',
      fullName: 'ФИО $id',
      isSuperuser: superuser,
      permissions: perms,
    );

void main() {
  group('Q1: пакет новой редакции — ключи поимённо', () {
    test('черновик редакции: документ создания фазы 3 + supersedes_id, '
        'revision, correction_reason', () {
      final p = _plan();
      expect(p.refusal, isNull);
      final d = p.newResult!;
      expect(d.keys.toSet(), <String>{
        'clinic_id',
        'patient_id',
        'full_name',
        'full_name_norm',
        'birth_year',
        'phone',
        'analysis_type',
        'results',
        'order_id',
        'date',
        'analysis_type_id',
        'template_version',
        'status',
        'voided',
        'value_editors',
        'visit_id',
        'study_no',
        'study_year',
        'collected_at',
        'supersedes_id',
        'revision',
        'correction_reason',
        'created_by',
        'created_at',
      });
      expect(d['status'], 'draft');
      expect(d['voided'], false);
      // В value_editors — начавший редакцию И все, кто вносил значения
      // исправляемого (ревью фазы 4а): утвердить редакцию при «четырёх
      // глазах» не сможет никто из них.
      expect(
        d['value_editors'],
        unorderedEquals(<String>['u-tech', 'u-tech2']),
      );
      expect(d['created_by'], 'u-tech2');
      expect(d['created_at'], _t);
      expect(d['supersedes_id'], 'r1');
      // Ключа revision у первой записи нет — это редакция 1, исправление — 2.
      expect(d['revision'], 2);
      expect(d['correction_reason'], 'ошибка ввода: 900 вместо 90');
      // Личность — та же, что у исправляемого (правила сверяют с
      // назначением и с исправляемым).
      expect(d['order_id'], 'o1');
      expect(d['study_no'], 123);
      expect(d['study_year'], 2026);
      expect(d['patient_id'], 'p1');
      expect(d['analysis_type_id'], 'liver');
      expect(d['clinic_id'], 'ibs');
      expect(d['date'], '2026-12-01');
      // Нормы — версии исправляемого: бланк «взамен» отличается только
      // исправленным.
      expect(d['template_version'], 3);
      expect(d['collected_at'], 'TS_COLLECTED');
      expect((d['results'] as List).first, containsPair('value', 90));
    });

    test('«Готово» сразу: исполнитель — автор редакции, время сервера', () {
      final d = _plan(done: true).newResult!;
      expect(d['status'], 'done');
      expect(d['performed_by'], 'u-tech2');
      expect(d['performed_by_name'], 'Лаборант Белла');
      expect(d['performed_at'], _t);
      // Подписи проверки и утверждения прежней редакции в новую не
      // переносятся: её проверяют и утверждают заново.
      for (final k in [
        'verified_by',
        'approved_by',
        'approved_by_name',
        'approved_at',
        'conclusion',
        'superseded_by_id',
        'void_reason',
      ]) {
        expect(d.containsKey(k), isFalse, reason: k);
      }
    });

    test('правка старого — ТОЛЬКО superseded_by_id / _at / _by', () {
      final p = _plan();
      expect(p.oldUpdate, <String, dynamic>{
        'superseded_by_id': 'r2',
        'superseded_at': _t,
        'superseded_by': 'u-tech2',
      });
    });

    test('назначение: замок result_id переставлен на редакцию, статус — '
        'прежний «результат внесён»', () {
      expect(_plan().orderUpdate, <String, dynamic>{
        'status': 'resulted',
        'result_id': 'r2',
        'clinic_id': 'ibs',
        'updated_by': 'u-tech2',
        'updated_at': _t,
      });
    });

    test('редакция редакции: revision = N + 1', () {
      final rev2 = _rec(_approvedDoc(id: 'r2', revision: 2));
      final p = _plan(
        old: rev2,
        order: _order(resultId: 'r2'),
        newId: 'r3',
      );
      expect(p.refusal, isNull);
      expect(p.newResult!['revision'], 3);
      expect(p.newResult!['supersedes_id'], 'r2');
    });

    test('бланк не трогали — значения исправляемого как есть', () {
      // Исправляется только комментарий: значения — исправляемого.
      final d = buildRevisionWrites(
        _old,
        RevisionValues.copyOf(_old),
        'ошибка в комментарии',
        _tech,
        newId: 'r2',
        order: _orderResulted,
        forOrder: [_old],
        clinicId: 'ibs',
        done: false,
        serverTime: _t,
        oldIssued: false,
        labComment: 'Гемолиз',
      ).newResult!;
      expect((d['results'] as List).first, containsPair('value', 900));
    });
  });

  // Ревью фазы 4а: «четыре глаза» редакции и «взамен» по выданному
  // предшественнику — то, что правила сверяют на пометке «заменён»
  // (revisionOf): иначе пакет клиента правила отклоняли бы.
  group('Ревью фазы 4а: авторы значений и выданный предшественник', () {
    test('value_editors редакции = редакторы, исполнитель и автор '
        'исправляемого + начавший', () {
      final old = _rec(<String, dynamic>{
        ..._approvedDoc(),
        'created_by': 'u-creator',
        'performed_by': 'u-head',
        'value_editors': <String>['u-editor'],
      });
      final d = _plan(old: old).newResult!;
      expect(
        d['value_editors'],
        unorderedEquals(<String>['u-creator', 'u-head', 'u-editor', 'u-tech2']),
      );
      expect(revisionValueEditors(old, 'u-tech2').toSet(), <String>{
        'u-creator',
        'u-head',
        'u-editor',
        'u-tech2',
      });
      // Без исполнителя и автора в записи — без добавки (как умолчание
      // правил: a.get('performed_by', uid)).
      final bare = _rec(
        <String, dynamic>{..._approvedDoc()}
          ..remove('performed_by')
          ..remove('created_by')
          ..['value_editors'] = <String>[],
      );
      expect(revisionValueEditors(bare, 'u-tech2'), <String>['u-tech2']);
    });

    test('исправляемый выдан — он предшественник; не выдан — его '
        'предшественник; нет ни того, ни другого — ключа нет', () {
      expect(_plan(oldIssued: true).newResult!['issued_ancestor_id'], 'r1');
      final inherited = _rec(<String, dynamic>{
        ..._approvedDoc(),
        'issued_ancestor_id': 'r0',
      });
      expect(_plan(old: inherited).newResult!['issued_ancestor_id'], 'r0');
      expect(
        _plan(old: inherited, oldIssued: true).newResult!['issued_ancestor_id'],
        'r1',
      );
      expect(_plan().newResult!.containsKey('issued_ancestor_id'), isFalse);
      // Тот же выбор — у результата, вносимого заново после погашенного.
      final voided = _rec(_approvedDoc(voided: true));
      expect(issuedAncestorAfter(voided, prevIssued: true), 'r1');
      expect(issuedAncestorAfter(voided, prevIssued: false), isNull);
      expect(issuedAncestorAfter(inherited, prevIssued: false), 'r0');
    });
  });

  group('Q1: когда исправлять новой редакцией нельзя — словами', () {
    test('не утверждённый, погашенный, уже заменённый, без назначения', () {
      expect(
        _plan(old: _rec(_approvedDoc(status: 'verified'))).refusal,
        contains('только утверждённый'),
      );
      expect(
        _plan(old: _rec(_approvedDoc(voided: true))).refusal,
        contains('погашен'),
      );
      expect(
        _plan(old: _rec(_approvedDoc(supersededById: 'rX'))).refusal,
        contains('уже заменён редакцией 2'),
      );
      expect(
        _plan(old: _rec(_approvedDoc(orderId: null))).refusal,
        contains('без назначения'),
      );
      // «Цадмир»: статус не вёлся — редакций нет.
      expect(
        _plan(old: _rec(_approvedDoc(status: null))).refusal,
        contains('статус не вёлся'),
      );
    });

    test(
      'причина короче 5 или длиннее 500 символов — отказ (как в правилах)',
      () {
        expect(_plan(reason: '  ош  ').refusal, contains('не короче 5'));
        expect(_plan(reason: 'x' * 501).refusal, contains('не длиннее 500'));
        expect(_plan(reason: 'ошибк').refusal, isNull);
        expect(_plan(reason: 'x' * 500).refusal, isNull);
        expect(kCorrectionReasonMin, 5);
        expect(kCorrectionReasonMax, 500);
      },
    );

    test('личность назначения не совпадает с исправляемым — отказ', () {
      expect(
        _plan(order: _order(orderId: 'o2')).refusal,
        contains('Назначение не совпадает'),
      );
      expect(
        _plan(order: _order(studyNo: 124)).refusal,
        contains('Номер исследования'),
      );
      expect(
        _plan(order: _order(patientId: 'p2')).refusal,
        contains('Пациент назначения'),
      );
      expect(
        _plan(order: _order(typeId: 'other')).refusal,
        contains('Вид анализа'),
      );
    });

    test('ещё один действующий результат по назначению — отказ', () {
      final draft = _rec(_approvedDoc(id: 'rD', status: 'draft'));
      expect(
        _plan(forOrder: [_old, draft]).refusal,
        contains('ещё действующий'),
      );
    });

    test('замок назначения: на чужом действующем — отказ; на исправляемом, '
        'пустой или на погашенном — можно', () {
      final other = _rec(_approvedDoc(id: 'rO', status: 'done'));
      final otherVoided = _rec(_approvedDoc(id: 'rV', voided: true));
      // Сборка пакета отказывает раньше — «ещё действующий результат»
      // (тест выше); сам замок проверяется функцией напрямую: раньше здесь
      // стоял только isNotNull, и отказ шёл не от замка (проверка
      // интеграции фазы 4а).
      expect(
        _plan(
          order: _order(resultId: 'rO'),
          forOrder: [_old, other],
        ).refusal,
        contains('ещё действующий'),
      );
      expect(
        orderResultLockRefusal(
          orderResultId: 'rO',
          forOrder: [_old, other],
          supersedesId: 'r1',
        ),
        contains('уже есть действующий результат'),
      );
      expect(
        orderResultLockRefusal(
          orderResultId: 'r1',
          forOrder: [_old, other],
          supersedesId: 'r1',
        ),
        isNull,
      );
      expect(_plan(order: _order(resultId: 'r1')).refusal, isNull);
      expect(_plan(order: _order(resultId: null)).refusal, isNull);
      expect(
        _plan(
          order: _order(resultId: 'rV'),
          forOrder: [_old, otherVoided],
        ).refusal,
        isNull,
      );
      // Замок на документе, которого среди прочитанных нет, — не угадываем.
      expect(
        _plan(order: _order(resultId: 'ghost')).refusal,
        contains('нет среди'),
      );
    });

    test('«Готово» без значений — отказ', () {
      expect(
        _plan(done: true, values: const RevisionValues()).refusal,
        contains('Нет ни одного значения'),
      );
    });

    test('назначение отменено или материал не взят — отказ', () {
      expect(
        _plan(order: _order(status: 'cancelled')).refusal,
        contains('отменено'),
      );
      expect(
        _plan(order: _order(status: 'ordered')).refusal,
        kOrderNotCollectedText,
      );
    });
  });

  group('Q2: каждое создание результата переставляет замок назначения', () {
    OrderStepPlan p(String status, {required bool done, bool create = true}) =>
        planOrderStep(
          orderStatus: status,
          done: done,
          resultId: 'rN',
          clinicId: 'ibs',
          uid: 'u',
          serverTime: _t,
          create: create,
        );

    test('создание: result_id = новый результат при любом допустимом '
        'статусе назначения', () {
      for (final s in ['collected', 'paid', 'in_progress', 'resulted']) {
        for (final done in [false, true]) {
          final x = p(s, done: done);
          expect(x.refusal, isNull, reason: '$s/$done');
          expect(x.withResult?['result_id'], 'rN', reason: '$s/$done');
          expect(x.withResult?['clinic_id'], 'ibs', reason: '$s/$done');
        }
      }
    });

    test('создание при неизменном статусе: статус пишется прежним, меняется '
        'только замок (и подпись правки)', () {
      expect(p('in_progress', done: false).withResult, <String, dynamic>{
        'status': 'in_progress',
        'result_id': 'rN',
        'clinic_id': 'ibs',
        'updated_by': 'u',
        'updated_at': _t,
      });
      expect(p('resulted', done: true).withResult, <String, dynamic>{
        'status': 'resulted',
        'result_id': 'rN',
        'clinic_id': 'ibs',
        'updated_by': 'u',
        'updated_at': _t,
      });
    });

    test('правка существующего — как в фазе 3: назначение трогается только '
        'переходом', () {
      expect(p('in_progress', done: false, create: false).withResult, isNull);
      expect(p('resulted', done: true, create: false).withResult, isNull);
    });
  });

  group('Q2: замок словами до записи (orderResultLockRefusal)', () {
    final draft = _rec(_approvedDoc(id: 'rD', status: 'draft'));
    final voided = _rec(_approvedDoc(id: 'rV', voided: true));
    final superseded = _rec(_approvedDoc(id: 'rS', supersededById: 'rX'));

    test('пусто или погашенный — можно', () {
      expect(
        orderResultLockRefusal(orderResultId: null, forOrder: const []),
        isNull,
      );
      expect(
        orderResultLockRefusal(orderResultId: '  ', forOrder: const []),
        isNull,
      );
      expect(
        orderResultLockRefusal(orderResultId: 'rV', forOrder: [voided]),
        isNull,
      );
    });

    test('действующий — второй результат не вносится', () {
      expect(
        orderResultLockRefusal(orderResultId: 'rD', forOrder: [draft]),
        contains('уже есть действующий результат'),
      );
    });

    test('заменённый, а редакции среди действующих нет — отказ', () {
      expect(
        orderResultLockRefusal(orderResultId: 'rS', forOrder: [superseded]),
        contains('заменён редакцией'),
      );
    });

    test('редакция, заменяющая именно его, — можно', () {
      expect(
        orderResultLockRefusal(
          orderResultId: 'r1',
          forOrder: [_old],
          supersedesId: 'r1',
        ),
        isNull,
      );
    });

    test('planLabEntry: без действующего, но с чужим замком — отказ до '
        'бланка', () {
      final x = planLabEntry(
        orderStatus: 'in_progress',
        forOrder: const [],
        orderResultId: 'ghost',
      );
      expect(x.refusal, contains('нет среди'));
    });

    test('planLabEntry: заменённый + действующая редакция — правится '
        'редакция, второй результат не заводится', () {
      final old = _rec(_approvedDoc(supersededById: 'r2'));
      final rev = _rec(
        _approvedDoc(id: 'r2', status: 'draft', revision: 2)
          ..['supersedes_id'] = 'r1',
      );
      final x = planLabEntry(
        orderStatus: 'resulted',
        forOrder: [old, rev],
        orderResultId: 'r2',
      );
      expect(x.edit?.id, 'r2');
    });

    test('planLabEntry: утверждённый — отказ с путём «новая редакция»', () {
      final x = planLabEntry(
        orderStatus: 'resulted',
        forOrder: [_old],
        orderResultId: 'r1',
      );
      expect(x.refusal, contains('Исправить (новая редакция)'));
    });

    test('planLabEntry: погашенная редакция над заменённым — вносится '
        'новый (замок на погашенной)', () {
      final old = _rec(_approvedDoc(supersededById: 'r2'));
      final rev = _rec(
        _approvedDoc(id: 'r2', status: 'draft', revision: 2, voided: true)
          ..['supersedes_id'] = 'r1',
      );
      final x = planLabEntry(
        orderStatus: 'resulted',
        forOrder: [old, rev],
        orderResultId: 'r2',
      );
      expect(x.isCreate, isTrue);
    });
  });

  group('Модель: ключи редакции', () {
    test('разбор и запись — ключи как в контракте', () {
      final r = AnalysisRecord.fromJson(<String, dynamic>{
        ..._approvedDoc(id: 'r2', status: 'done', revision: 2),
        'supersedes_id': 'r1',
        'correction_reason': ' ошибка ввода ',
      });
      expect(r.supersedesId, 'r1');
      expect(r.revision, 2);
      expect(r.revisionNo, 2);
      expect(r.correctionReason, 'ошибка ввода');
      expect(r.isRevision, isTrue);
      expect(r.isSuperseded, isFalse);
      final j = r.toJson();
      expect(j['supersedes_id'], 'r1');
      expect(j['revision'], 2);
      expect(j['correction_reason'], 'ошибка ввода');

      final old = AnalysisRecord.fromJson(<String, dynamic>{
        ..._approvedDoc(),
        'superseded_by_id': 'r2',
        'superseded_by': 'u-tech2',
        'superseded_at': DateTime.utc(2026, 12, 2, 4, 30),
      });
      expect(old.isSuperseded, isTrue);
      expect(old.supersededBy, 'u-tech2');
      expect(old.supersededAt, DateTime.utc(2026, 12, 2, 4, 30));
      expect(old.revisionNo, 1);
      expect(old.replacedByRevisionNo, 2);
      expect(old.toJson()['superseded_by_id'], 'r2');
    });

    test('заменённый выбывает из учёта, как погашенный', () {
      final old = _rec(_approvedDoc(supersededById: 'r2'));
      expect(old.outOfUse, isTrue);
      expect(old.isUsable, isFalse);
      expect(_old.isUsable, isTrue);
      expect(_rec(_approvedDoc(voided: true)).outOfUse, isTrue);
    });

    test('битое значение revision — «редакция 1», а не ноль и не дробь', () {
      for (final bad in [0, -1, 1.5, 'два']) {
        final r = AnalysisRecord.fromJson(<String, dynamic>{
          ..._approvedDoc(),
          'revision': bad,
        });
        expect(r.revision, isNull, reason: '$bad');
        expect(r.revisionNo, 1, reason: '$bad');
      }
    });

    test('копия без пометок — для ячейки значений выгрузки', () {
      final old = _rec(_approvedDoc(supersededById: 'r2'));
      final bare = old.withoutRetirementMarks();
      expect(bare.isSuperseded, isFalse);
      expect(bare.voided, isFalse);
      expect(bare.results.first.value, 900);
      // copyWith не снимает замену: копия для показа не «отменяет» её.
      expect(old.copyWith(voided: false).isSuperseded, isTrue);
    });
  });

  group('Кто может начать редакцию', () {
    final tech = _user('tech', permissionsForRole(roleLabTech));
    final head = _user('head', permissionsForRole(roleLabHead));
    final doctor = _user('doc', permissionsForRole(roleDoctor));

    test('лаборант (ввод + назначения) в лаборатории — да', () {
      expect(canStartRevision(_old, tech, labWorkflow: true), isTrue);
      expect(canStartRevision(_old, head, labWorkflow: true), isTrue);
    });

    test('«Цадмир» (модуля нет) — нет никогда', () {
      expect(canStartRevision(_old, tech, labWorkflow: false), isFalse);
    });

    test('врач без ввода, чужая клиника, без назначений — нет', () {
      expect(canStartRevision(_old, doctor, labWorkflow: true), isFalse);
      expect(
        canStartRevision(_old, tech, labWorkflow: true, foreign: true),
        isFalse,
      );
      final noOrders = _user('x', ['analyses.read', 'analyses.write']);
      expect(canStartRevision(_old, noOrders, labWorkflow: true), isFalse);
      expect(canStartRevision(_old, null, labWorkflow: true), isFalse);
    });

    test('не утверждённый, заменённый, погашенный — нет', () {
      expect(
        canStartRevision(
          _rec(_approvedDoc(status: 'done')),
          tech,
          labWorkflow: true,
        ),
        isFalse,
      );
      expect(
        canStartRevision(
          _rec(_approvedDoc(supersededById: 'r2')),
          tech,
          labWorkflow: true,
        ),
        isFalse,
      );
      expect(
        canStartRevision(
          _rec(_approvedDoc(voided: true)),
          tech,
          labWorkflow: true,
        ),
        isFalse,
      );
    });
  });

  group('Цепочка редакций и подписи на экране', () {
    final old = AnalysisRecord.fromJson(<String, dynamic>{
      ..._approvedDoc(),
      'superseded_by_id': 'r2',
      'superseded_by': 'u-tech2',
      'superseded_at': DateTime.utc(2026, 12, 2, 4, 30),
    });
    final rev2 = AnalysisRecord.fromJson(<String, dynamic>{
      ..._approvedDoc(id: 'r2', status: 'draft', revision: 2),
      'supersedes_id': 'r1',
      'correction_reason': 'ошибка ввода: 900 вместо 90',
      'performed_by': null,
      'performed_by_name': null,
    });

    test('«Редакция N — исправление: причина»', () {
      expect(
        revisionLine(rev2),
        'Редакция 2 — исправление: ошибка ввода: '
        '900 вместо 90',
      );
      expect(revisionLine(old), isNull);
    });

    test('«Заменён редакцией N · дата по Бишкеку · кто»', () {
      // 04:30 UTC — 10:30 по Бишкеку.
      expect(
        supersededLine(old, meId: 'u-tech2', meName: 'Лаборант Белла'),
        'Заменён редакцией 2 · 02.12.2026 10:30 · Лаборант Белла',
      );
      expect(supersededLine(rev2), isNull);
    });

    test('кто — без чужого имени наугад', () {
      // Исполнитель редакции — тот же, кто её начал: имя известно.
      final done = AnalysisRecord.fromJson(<String, dynamic>{
        ..._approvedDoc(id: 'r2', status: 'done', revision: 2),
        'supersedes_id': 'r1',
        'performed_by': 'u-tech2',
        'performed_by_name': 'Лаборант Белла',
      });
      expect(revisionWhoLabel(old, revision: done), 'Лаборант Белла');
      // Не известно — сказано, где искать.
      expect(revisionWhoLabel(old), contains('журнале действий'));
      expect(revisionWhoLabel(_old), 'кто — не записано');
    });

    test('карта пациента: статус заменённого — «Заменён редакцией 2»', () {
      expect(
        patientCardStatusLine(old, labWorkflow: true),
        'Заменён редакцией 2',
      );
    });

    test('цепочка: от первой к действующей; оборванная — так и сказано', () {
      final chain = revisionChain(rev2, [rev2, old]);
      expect(chain.items.map((r) => r.id), ['r1', 'r2']);
      expect(chain.broken, isFalse);
      expect(revisionChainRow(chain.items.first), contains('заменена'));
      expect(revisionChainRow(chain.items.last), contains('исправление:'));
      final broken = revisionChain(rev2, [rev2]);
      expect(broken.items.map((r) => r.id), ['r2']);
      expect(broken.broken, isTrue);
    });
  });

  group('Заменённый заморожен: правка, гашение, проверка, утверждение', () {
    final old = _rec(_approvedDoc(supersededById: 'r2'));
    final head = _user('u-head2', permissionsForRole(roleLabHead));
    final tech = _user('tech', permissionsForRole(roleLabTech));

    test('кнопок нет', () {
      expect(canEdit(old, tech, labWorkflow: true), isFalse);
      expect(canVoid(old, head, labWorkflow: true), isFalse);
      expect(canVerify(old, head), isFalse);
      expect(
        approvalBlock(old, head, fourEyes: true),
        contains('заменён редакцией'),
      );
    });

    test('шаг утверждения по свежему документу — отказ словами', () {
      final plan = planResultStep(
        step: ResultStep.approve,
        seenStatus: 'approved',
        recordId: 'r1',
        data: _approvedDoc(supersededById: 'r2'),
        clinicId: 'ibs',
        user: head,
        staffData: const {'full_name': 'Заведующая Вера'},
        storedFourEyes: null,
        serverTime: _t,
      );
      expect(plan.refusal, contains('заменён редакцией'));
    });
  });
}
