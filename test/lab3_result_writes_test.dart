import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:flutter_test/flutter_test.dart';

/// Что пишется на каждом шаге результата лаборатории (контракт P3) — поле
/// за полем, без Firebase.
///
/// Правила сверяют ключи переходов поимённо: лишний ключ — отказ,
/// недостающий — отказ, и на экране это одно «Недостаточно прав». Поэтому
/// каждое множество ключей здесь задано ТОЧНО (`equals`), а не «содержит».

const _t = 'SERVER_TIME';
const _signer = ResultSigner(
  uid: 'u-tech',
  name: 'Лаборант Аня',
  position: 'Лаборант',
);
const _head = ResultSigner(uid: 'u-head', name: 'Заведующая Ольга');

/// Что пишется в value_editors (в приложении — FieldValue.arrayUnion).
String _union(String uid) => 'union:$uid';

const _order = ResultOrderLink(
  orderId: 'o1',
  status: 'collected',
  patientId: 'p1',
  visitId: 'v1',
  studyNo: 123,
  studyYear: 2026,
  collectedAtRaw: 'TS_COLLECTED',
);

AnalysisRecord _rec(
  String? status, {
  String? performedBy,
  String? comment,
  bool voided = false,
}) => AnalysisRecord.fromJson(<String, dynamic>{
  'id': 'r1',
  'clinic_id': 'ibs',
  'patient_id': 'p1',
  'full_name': 'Иванов',
  'birth_year': 1970,
  'analysis_type': 'Глюкоза',
  'date': '2026-12-01',
  'template_version': 1,
  'status': ?status,
  'performed_by': ?performedBy,
  'lab_comment': ?comment,
  if (voided) 'voided': true,
});

AuthUser _user(String id, List<String> perms, {bool superuser = false}) =>
    AuthUser(
      id: id,
      email: '$id@c.kg',
      fullName: 'Имя из сессии (устарело)',
      isSuperuser: superuser,
      permissions: perms,
    );

final _headUser = _user('u-head', permissionsForRole(roleLabHead));
final _techUser = _user('u-tech', permissionsForRole(roleLabTech));

Map<String, dynamic> _doc(String status, {String performedBy = 'u-tech'}) =>
    <String, dynamic>{
      'clinic_id': 'ibs',
      'full_name': 'Иванов',
      'birth_year': 1970,
      'analysis_type': 'Глюкоза',
      'date': '2026-12-01',
      'status': status,
      'performed_by': performedBy,
    };

void main() {
  group('Создание результата лаборатории', () {
    test('черновик: статус и поля назначения — без исполнителя', () {
      final f = labResultCreateFields(
        status: kResultDraft,
        signer: _signer,
        order: _order,
        serverTime: _t,
      );
      expect(f, <String, dynamic>{
        'status': 'draft',
        // Рабочие списки ищут voided == false (иначе погашенные занимали бы
        // окно выборки навсегда).
        'voided': false,
        // Кто вносил значения — автор (ревью фазы 3: «четыре глаза»
        // против каждого, кто вносил).
        'value_editors': <String>['u-tech'],
        'order_id': 'o1',
        'visit_id': 'v1',
        'study_no': 123,
        'study_year': 2026,
        'collected_at': 'TS_COLLECTED',
      });
    });

    test('«Готово»: исполнитель — вошедший, ФИО из профиля, время сервера', () {
      final f = labResultCreateFields(
        status: kResultDone,
        signer: _signer,
        order: _order,
        labComment: '  гемолиз  ',
        serverTime: _t,
      );
      expect(f.keys.toSet(), <String>{
        'status',
        'voided',
        'value_editors',
        'order_id',
        'visit_id',
        'study_no',
        'study_year',
        'collected_at',
        'performed_by',
        'performed_by_name',
        'performed_at',
        'lab_comment',
        'lab_comment_by',
        'lab_comment_at',
      });
      expect(f['status'], 'done');
      expect(f['performed_by'], 'u-tech');
      expect(f['performed_by_name'], 'Лаборант Аня');
      expect(f['performed_at'], _t);
      expect(f['lab_comment'], 'гемолиз');
      expect(f['lab_comment_by'], 'u-tech');
      expect(f['lab_comment_at'], _t);
    });

    test('чего нет в назначении — нет и в результате (не ноль)', () {
      const bare = ResultOrderLink(
        orderId: 'o2',
        status: 'collected',
        patientId: 'p1',
      );
      expect(
        labResultCreateFields(
          status: kResultDraft,
          signer: _signer,
          order: bare,
          serverTime: _t,
        ),
        <String, dynamic>{
          'status': 'draft',
          'voided': false,
          'value_editors': <String>['u-tech'],
          'order_id': 'o2',
        },
      );
    });

    test('созданием «проверено» или «утверждено» не получить', () {
      for (final s in [kResultVerified, kResultApproved, 'x']) {
        expect(
          () =>
              labResultCreateFields(status: s, signer: _signer, serverTime: _t),
          throwsArgumentError,
          reason: s,
        );
      }
    });

    test('документ «Цадмир» — прежние ключи, ни одного ключа процесса', () {
      final doc = buildAnalysisCreateDoc(
        clinicId: 'default',
        uid: 'u1',
        patientId: 'p1',
        fullName: 'Алёшин Пётр',
        birthYear: 1970,
        phone: '+996700000000',
        analysisType: 'АЛТ',
        result: '42',
        orderId: 'o1',
        date: '2026-12-01',
        analysisTypeId: 'alt',
        serverTime: _t,
      );
      expect(doc.keys.toList(), <String>[
        'clinic_id',
        'patient_id',
        'full_name',
        'full_name_norm',
        'birth_year',
        'phone',
        'analysis_type',
        'result',
        'order_id',
        'date',
        'analysis_type_id',
        'created_by',
        'created_at',
      ]);
      expect(doc['full_name_norm'], 'алешин петр');
    });

    test('документ лаборатории: ключ версии и поля процесса', () {
      final doc = buildAnalysisCreateDoc(
        clinicId: 'ibs',
        uid: 'u-tech',
        patientId: 'p1',
        fullName: 'Иванов',
        birthYear: 1970,
        analysisType: 'Глюкоза',
        results: const <AnalysisValue>[
          AnalysisValue(code: 'GLU', name: 'Глюкоза', value: 5.1),
          AnalysisValue(code: 'X', name: 'пусто'),
        ],
        orderId: 'o1',
        date: '2026-12-01',
        analysisTypeId: 'glu',
        trackTemplate: true,
        templateVersion: null,
        extra: labResultCreateFields(
          status: kResultDraft,
          signer: _signer,
          order: _order,
          serverTime: _t,
        ),
        serverTime: _t,
      );
      expect(doc.containsKey('template_version'), isTrue);
      expect(doc['template_version'], isNull);
      expect(doc['status'], 'draft');
      expect(doc['study_no'], 123);
      // Пустой показатель — не значение.
      expect((doc['results'] as List), hasLength(1));
      expect(doc['created_by'], 'u-tech');
    });
  });

  group('Правка результата лаборатории', () {
    test('черновик → «Готово»: статус и исполнитель', () {
      expect(
        labResultEditFields(
          current: _rec(kResultDraft),
          markDone: true,
          valuesChanged: true,
          signer: _signer,
          serverTime: _t,
          editorAdded: _union,
        ),
        <String, dynamic>{
          'status': 'done',
          'performed_by': 'u-tech',
          'performed_by_name': 'Лаборант Аня',
          'performed_at': _t,
          'value_editors': 'union:u-tech',
        },
      );
    });

    test('черновик остаётся черновиком — без исполнителя, но правящий в '
        'value_editors (ревью фазы 3)', () {
      expect(
        labResultEditFields(
          current: _rec(kResultDraft),
          markDone: false,
          valuesChanged: true,
          signer: _head,
          serverTime: _t,
          editorAdded: _union,
        ),
        <String, dynamic>{'value_editors': 'union:u-head'},
      );
    });

    test('«Готово», правка значений другим — исполнитель переподписан на '
        'правящего (иначе «четыре глаза» обходились бы правкой цифр)', () {
      final f = labResultEditFields(
        current: _rec(kResultDone, performedBy: 'u-tech'),
        markDone: true,
        valuesChanged: true,
        signer: _head,
        serverTime: _t,
        editorAdded: _union,
      );
      expect(f, <String, dynamic>{
        'performed_by': 'u-head',
        'performed_by_name': 'Заведующая Ольга',
        'performed_at': _t,
        'value_editors': 'union:u-head',
      });
    });

    // Интеграция фазы 3 сменила прежнее «только комментарий — тоже
    // переподпись»: лаборант, дописавший комментарий к цифрам заведующего,
    // становился «Исполнителем», и заведующий утверждал свои значения при
    // «четырёх глазах». Правила (labWorkOk) теперь требуют обратного:
    // правка одного комментария в done исполнителя не трогает.
    test('«Готово», только комментарий — исполнитель прежний, у '
        'комментария своя подпись', () {
      final f = labResultEditFields(
        current: _rec(kResultDone, performedBy: 'u-head', comment: 'было'),
        markDone: true,
        valuesChanged: false,
        signer: _signer,
        labComment: 'стало',
        serverTime: _t,
        editorAdded: _union,
      );
      expect(f.keys.toSet(), <String>{
        'lab_comment',
        'lab_comment_by',
        'lab_comment_at',
      });
    });

    test('стёртый комментарий — пустая строка (правила принимают только '
        'строку), модель читает её как «нет»', () {
      final f = labResultEditFields(
        current: _rec(kResultDraft, comment: 'было'),
        markDone: false,
        valuesChanged: false,
        signer: _signer,
        labComment: '   ',
        serverTime: _t,
        editorAdded: _union,
      );
      expect(f['lab_comment'], '');
      expect(
        AnalysisRecord.fromJson(<String, dynamic>{
          ..._doc('draft'),
          'id': 'x',
          'lab_comment': '',
        }).labComment,
        isNull,
      );
    });

    test('без изменений — правка не отправляется', () {
      final done = _rec(kResultDone, performedBy: 'u-tech', comment: 'к');
      expect(
        labResultEditIsEmpty(
          current: done,
          markDone: true,
          valuesChanged: false,
          labComment: 'к',
        ),
        isTrue,
      );
      expect(
        labResultEditIsEmpty(
          current: _rec(kResultDraft),
          markDone: true,
          valuesChanged: false,
        ),
        isFalse,
      );
      expect(
        labResultEditIsEmpty(
          current: done,
          markDone: true,
          valuesChanged: false,
          labComment: 'другой',
        ),
        isFalse,
      );
    });

    test('проверенное и утверждённое не правится', () {
      for (final s in [kResultVerified, kResultApproved, null]) {
        expect(
          () => labResultEditFields(
            current: _rec(s),
            markDone: true,
            valuesChanged: true,
            signer: _signer,
            serverTime: _t,
            editorAdded: _union,
          ),
          throwsStateError,
          reason: '$s',
        );
      }
    });
  });

  group('Проверка и утверждение — ключи шага', () {
    test('проверка: статус и подпись проверившего — и только', () {
      expect(
        resultStepFields(ResultStep.verify, signer: _head, serverTime: _t),
        <String, dynamic>{
          'status': 'verified',
          'verified_by': 'u-head',
          'verified_by_name': 'Заведующая Ольга',
          'verified_at': _t,
        },
      );
    });

    test('проверка не пишет заключение, даже если его передали', () {
      expect(
        resultStepFields(
          ResultStep.verify,
          signer: _head,
          conclusion: 'текст',
          serverTime: _t,
        ).containsKey('conclusion'),
        isFalse,
      );
    });

    test('утверждение: подпись, должность (null — не указана) и время', () {
      expect(
        resultStepFields(ResultStep.approve, signer: _head, serverTime: _t),
        <String, dynamic>{
          'status': 'approved',
          'approved_by': 'u-head',
          'approved_by_name': 'Заведующая Ольга',
          'approved_position': null,
          'approved_at': _t,
        },
      );
    });

    test('утверждение с заключением — с автором и временем', () {
      final f = resultStepFields(
        ResultStep.approve,
        signer: _signer,
        conclusion: ' Без особенностей ',
        serverTime: _t,
      );
      expect(f['approved_position'], 'Лаборант');
      expect(f['conclusion'], 'Без особенностей');
      expect(f['conclusion_by'], 'u-tech');
      expect(f['conclusion_at'], _t);
    });

    test('«Проверить и утвердить» — обе подписи одним шагом', () {
      expect(
        resultStepFields(
          ResultStep.verifyAndApprove,
          signer: _head,
          serverTime: _t,
        ).keys.toSet(),
        <String>{
          'status',
          'verified_by',
          'verified_by_name',
          'verified_at',
          'approved_by',
          'approved_by_name',
          'approved_position',
          'approved_at',
        },
      );
    });
  });

  group('Шаг утверждения в транзакции — решение по свежему документу', () {
    ResultStepPlan plan(
      ResultStep step, {
      String seen = 'done',
      Map<String, dynamic>? data,
      AuthUser? user,
      Map<String, dynamic>? staff = const <String, dynamic>{
        'full_name': '  Заведующая Ольга  ',
        'position': 'Заведующая лабораторией',
      },
      bool? fourEyes,
      String? conclusion,
    }) => planResultStep(
      step: step,
      seenStatus: seen,
      recordId: 'r1',
      data: data ?? _doc('done'),
      clinicId: 'ibs',
      user: user ?? _headUser,
      staffData: staff,
      storedFourEyes: fourEyes,
      conclusion: conclusion,
      serverTime: _t,
    );

    test('ФИО и должность — из ПРОФИЛЯ, а не из сессии', () {
      final p = plan(ResultStep.verifyAndApprove);
      expect(p.refusal, isNull);
      expect(p.update!['approved_by_name'], 'Заведующая Ольга');
      expect(p.update!['verified_by_name'], 'Заведующая Ольга');
      expect(p.update!['approved_position'], 'Заведующая лабораторией');
      expect(p.update!['approved_by'], 'u-head');
    });

    test('заключение другого держателя права утверждающий подписывает '
        'тем же шагом (правила: conclusion_by — утверждающий)', () {
      final withOther = <String, dynamic>{
        ..._doc('verified'),
        'conclusion': 'Без особенностей',
        'conclusion_by': 'u-other',
      };
      final p = plan(ResultStep.approve, seen: 'verified', data: withOther);
      expect(p.refusal, isNull);
      expect(p.update!['conclusion'], 'Без особенностей');
      expect(p.update!['conclusion_by'], 'u-head');
      expect(p.update!['conclusion_at'], _t);
      // Своё новое заключение — пишется оно.
      final mine = plan(
        ResultStep.approve,
        seen: 'verified',
        data: withOther,
        conclusion: 'Новое',
      );
      expect(mine.update!['conclusion'], 'Новое');
      // Заключение уже его — не переписывается.
      final own = plan(
        ResultStep.approve,
        seen: 'verified',
        data: {...withOther, 'conclusion_by': 'u-head'},
      );
      expect(own.update!.containsKey('conclusion'), isFalse);
      // Проверка заключения не касается.
      expect(
        plan(
          ResultStep.verify,
          data: {..._doc('done'), 'conclusion': 'x', 'conclusion_by': 'u-o'},
        ).update!.containsKey('conclusion'),
        isFalse,
      );
    });

    test('документа нет / чужая клиника — отказ словами', () {
      expect(
        planResultStep(
          step: ResultStep.verify,
          seenStatus: 'done',
          recordId: 'r1',
          data: null,
          clinicId: 'ibs',
          user: _headUser,
          staffData: const {'full_name': 'О'},
          storedFourEyes: null,
          serverTime: _t,
        ).refusal,
        isNotNull,
      );
      expect(
        plan(
          ResultStep.verify,
          data: {..._doc('done'), 'clinic_id': 'default'},
        ).refusal,
        contains('не найден'),
      );
    });

    test('пока смотрели, статус сменился — повторной подписи нет', () {
      final p = plan(
        ResultStep.approve,
        seen: 'verified',
        data: _doc('approved'),
      );
      expect(p.update, isNull);
      expect(p.refusal, contains('статус результата изменился'));
    });

    test('погашенный — отказ', () {
      expect(
        plan(
          ResultStep.verify,
          data: {..._doc('done'), 'voided': true},
        ).refusal,
        contains('погашен'),
      );
    });

    test('лаборант не проверяет и не утверждает', () {
      expect(plan(ResultStep.verify, user: _techUser).refusal, isNotNull);
      expect(
        plan(ResultStep.verifyAndApprove, user: _techUser).refusal,
        kNoApproveRightText,
      );
    });

    test('супер-админ без явных кодов — отказ', () {
      final sup = _user('u-sup', const [], superuser: true);
      expect(plan(ResultStep.verify, user: sup).refusal, isNotNull);
      expect(
        plan(
          ResultStep.approve,
          seen: 'verified',
          data: _doc('verified'),
          user: sup,
        ).refusal,
        kNoApproveRightText,
      );
    });

    test('«четыре глаза»: настроек нет (null) и true — своё не утвердить; '
        'false — можно', () {
      final own = _doc('done', performedBy: 'u-head');
      expect(
        plan(ResultStep.verifyAndApprove, data: own).refusal,
        kFourEyesOwnResultText,
      );
      expect(
        plan(ResultStep.verifyAndApprove, data: own, fourEyes: true).refusal,
        kFourEyesOwnResultText,
      );
      expect(
        plan(ResultStep.verifyAndApprove, data: own, fourEyes: false).refusal,
        isNull,
      );
      // Проверка своего результата «четыре глаза» не ограничивают.
      expect(plan(ResultStep.verify, data: own).refusal, isNull);
    });

    test('в профиле нет ФИО — подписи без имени нет', () {
      expect(
        plan(ResultStep.verify, staff: const {'full_name': '  '}).refusal,
        kSignerNoNameText,
      );
      expect(plan(ResultStep.verify, staff: null).refusal, kSignerNoNameText);
    });

    test('шаг не своего статуса — отказ', () {
      expect(
        plan(ResultStep.approve, seen: 'done').refusal,
        contains('проверенный'),
      );
      expect(
        plan(
          ResultStep.verifyAndApprove,
          seen: 'verified',
          data: _doc('verified'),
        ).refusal,
        contains('«Готово»'),
      );
    });
  });

  group('Шаг назначения вместе с результатом', () {
    OrderStepPlan p(String status, {required bool done}) => planOrderStep(
      orderStatus: status,
      done: done,
      resultId: 'r1',
      clinicId: 'ibs',
      uid: 'u-tech',
      serverTime: _t,
    );

    test('черновик: «материал взят» → «в работе» тем же пакетом', () {
      final x = p('collected', done: false);
      expect(x.refusal, isNull);
      expect(x.before, isNull);
      expect(x.withResult, <String, dynamic>{
        'status': 'in_progress',
        'result_id': 'r1',
        'clinic_id': 'ibs',
        'updated_by': 'u-tech',
        'updated_at': _t,
      });
      // Уже «в работе» — ПРАВКА черновика назначение не трогает (шаг на
      // месте правила маршрута отклонили бы). Новый результат с фазы 4
      // переставляет замок result_id всегда — lab4_revision_test.dart.
      final y = p('in_progress', done: false);
      expect(y.withResult, isNull);
      expect(y.before, isNull);
    });

    test('«Готово»: назначение закрывается результатом тем же пакетом', () {
      for (final s in ['collected', 'in_progress']) {
        final x = p(s, done: true);
        expect(x.before, isNull, reason: s);
        expect(x.withResult!['status'], 'resulted', reason: s);
        expect(x.withResult!['result_id'], 'r1', reason: s);
      }
    });

    test('устаревший «оплачено» — сначала «в работу» отдельной записью', () {
      final x = p('paid', done: true);
      expect(x.before!['status'], 'in_progress');
      expect(x.before!.containsKey('result_id'), isFalse);
      expect(x.withResult!['status'], 'resulted');
    });

    test('правка при закрытом назначении — не трогается; новый результат '
        '(фаза 4, Q2) — переставляет только замок', () {
      final x = p('resulted', done: true);
      expect(x.refusal, isNull);
      expect(x.before, isNull);
      expect(x.withResult, isNull);
      final y = planOrderStep(
        orderStatus: 'resulted',
        done: true,
        resultId: 'r2',
        clinicId: 'ibs',
        uid: 'u-tech',
        serverTime: _t,
        create: true,
      );
      expect(y.withResult?['status'], 'resulted');
      expect(y.withResult?['result_id'], 'r2');
    });

    test('материал не взят / отменено / неизвестно — отказ словами', () {
      expect(p('ordered', done: false).refusal, kOrderNotCollectedText);
      expect(p('cancelled', done: true).refusal, contains('отменено'));
      expect(p('???', done: true).refusal, contains('Неизвестный статус'));
    });
  });

  group('Ввод по назначению: править, вносить или отказать', () {
    test('нет результата — новый', () {
      final x = planLabEntry(orderStatus: 'collected', forOrder: const []);
      expect(x.isCreate, isTrue);
      expect(x.note, isNull);
    });

    test('черновик или «готово» — правится он, второй не заводится', () {
      for (final s in [kResultDraft, kResultDone]) {
        final x = planLabEntry(orderStatus: 'in_progress', forOrder: [_rec(s)]);
        expect(x.edit?.status, s);
      }
    });

    test('проверенный/утверждённый — отказ: утверждённый исправляется '
        'новой редакцией (фаза 4), проверенный — после утверждения', () {
      final x = planLabEntry(
        orderStatus: 'resulted',
        forOrder: [_rec(kResultApproved)],
      );
      expect(x.refusal, contains('Исправить (новая редакция)'));
      final y = planLabEntry(
        orderStatus: 'resulted',
        forOrder: [_rec(kResultVerified)],
      );
      expect(y.refusal, contains('ждёт утверждения'));
    });

    test('прежний погашен — вносится новый, и это сказано', () {
      final x = planLabEntry(
        orderStatus: 'resulted',
        forOrder: [_rec(kResultApproved, voided: true)],
      );
      expect(x.isCreate, isTrue);
      expect(x.note, contains('погашен'));
    });

    test('два действующих — не угадываем', () {
      final x = planLabEntry(
        orderStatus: 'in_progress',
        forOrder: [_rec(kResultDraft), _rec(kResultDone)],
      );
      expect(x.refusal, contains('действующих'));
    });

    test('материал не взят — отказ', () {
      expect(
        planLabEntry(orderStatus: 'ordered', forOrder: const []).refusal,
        kOrderNotCollectedText,
      );
    });
  });

  group('Подписант и назначение из документов', () {
    test('ФИО из профиля без пробелов; пусто — подписи нет', () {
      final s = ResultSigner.fromStaff('u1', const {
        'full_name': '  Анна  ',
        'position': ' ',
      });
      expect(s!.name, 'Анна');
      expect(s.position, isNull);
      expect(ResultSigner.fromStaff('u1', const {'full_name': ''}), isNull);
      expect(ResultSigner.fromStaff('', const {'full_name': 'А'}), isNull);
    });

    test('назначение: время взятия — как лежит, номер — целым', () {
      final when = DateTime.utc(2026, 12, 1, 3);
      final l = ResultOrderLink.fromOrderData('o1', <String, dynamic>{
        'status': 'collected',
        'patient_id': 'p1',
        'study_no': 7,
        'study_year': 2026,
        'collected_at': when,
        'analysis_type_id': 'glu',
      }, toDate: (v) => v is DateTime ? v : null);
      expect(l.resultFields(), <String, dynamic>{
        'order_id': 'o1',
        'study_no': 7,
        'study_year': 2026,
        'collected_at': when,
      });
      expect(l.collectedAt, when);
      expect(l.analysisTypeId, 'glu');
    });
  });
}
