import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/presentation/analyses_journal_pdf.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter_test/flutter_test.dart';

/// Статус результата, права на проверку/утверждение и «четыре глаза»
/// (фаза 3 «Ибн Сина», контракт P3) — без Firebase.
///
/// Граница — правила Firestore; здесь проверяется, что клиент НЕ
/// показывает кнопку, которую правила отклонят, и не прячет ту, что они
/// пустят, — и что старая запись без статуса никогда не выглядит
/// утверждённой.

/// Запись «Цадмир» — ровно та форма, что лежит в её базе сегодня.
Map<String, dynamic> _cadmirDoc() => <String, dynamic>{
  'id': 'c1',
  'patient_id': 'p1',
  'full_name': 'Иванов Иван',
  'birth_year': 1970,
  'phone': '+996700000000',
  'analysis_type': 'АЛТ',
  'result': '42',
  'order_id': 'o1',
  'date': '2026-12-01',
  'analysis_type_id': 'alt',
};

/// Запись лаборатории со всеми полями P3.
Map<String, dynamic> _labDoc({
  String status = 'approved',
  String performedBy = 'tech',
}) => <String, dynamic>{
  ..._cadmirDoc(),
  'id': 'l1',
  'template_version': 2,
  'status': status,
  'visit_id': 'v1',
  'study_no': 123,
  'study_year': 2026,
  'collected_at': Timestamp.fromDate(DateTime.utc(2026, 12, 1, 3, 15)),
  'performed_by': performedBy,
  'performed_by_name': 'Лаборант Аня',
  'performed_at': DateTime.utc(2026, 12, 1, 5),
  'verified_by': 'head',
  'verified_by_name': 'Заведующая Ольга',
  'verified_at': DateTime.utc(2026, 12, 1, 6),
  'approved_by': 'head',
  'approved_by_name': 'Заведующая Ольга',
  'approved_position': 'Заведующая лабораторией',
  'approved_at': DateTime.utc(2026, 12, 1, 6),
  'lab_comment': 'гемолиз',
  'lab_comment_by': 'tech',
  'lab_comment_at': DateTime.utc(2026, 12, 1, 5),
  'conclusion': 'Без особенностей',
  'conclusion_by': 'head',
  'conclusion_at': DateTime.utc(2026, 12, 1, 6),
};

AnalysisRecord _rec(
  String? status, {
  String? performedBy,
  bool voided = false,
}) {
  final m = <String, dynamic>{
    ..._cadmirDoc(),
    'id': 'r_$status',
    'template_version': 1,
    'status': ?status,
    'performed_by': ?performedBy,
    if (voided) 'voided': true,
    if (voided) 'void_reason': 'ошибка',
  };
  return AnalysisRecord.fromJson(m);
}

AuthUser _user(String id, List<String> perms, {bool superuser = false}) =>
    AuthUser(
      id: id,
      email: '$id@c.kg',
      fullName: id,
      isSuperuser: superuser,
      permissions: perms,
    );

final _tech = _user('tech', permissionsForRole(roleLabTech));
final _head = _user('head', permissionsForRole(roleLabHead));
final _head2 = _user('head2', permissionsForRole(roleLabHead));
final _doctor = _user('doc', permissionsForRole(roleDoctor));
final _director = _user('dir', permissionsForRole(roleDirector));
final _reception = _user('rec', permissionsForRole(roleReception));
final _super = _user('super', const <String>[], superuser: true);
final _superWithCodes = _user('super2', const <String>[
  'analyses.verify',
  'analyses.approve',
], superuser: true);
const _platform = AuthUser(
  id: 'owner',
  email: 'o@c.kg',
  fullName: 'Владелец',
  isSuperuser: true,
  isPlatformAdmin: true,
  permissions: <String>['clinics.manage'],
);

void main() {
  group('Модель: поля P3', () {
    test('запись лаборатории читается целиком — номер, подписи, время', () {
      final r = AnalysisRecord.fromJson(_labDoc());
      expect(r.status, 'approved');
      expect(r.isApproved, isTrue);
      expect(r.statusTracked, isTrue);
      expect(r.visitId, 'v1');
      expect(r.studyNo, 123);
      expect(r.studyYear, 2026);
      expect(
        r.collectedAt!.isAtSameMomentAs(DateTime.utc(2026, 12, 1, 3, 15)),
        isTrue,
      );
      expect(r.performedBy, 'tech');
      expect(r.performedByName, 'Лаборант Аня');
      expect(r.verifiedByName, 'Заведующая Ольга');
      expect(r.approvedBy, 'head');
      expect(r.approvedByPosition, 'Заведующая лабораторией');
      expect(r.labComment, 'гемолиз');
      expect(r.conclusion, 'Без особенностей');
      expect(r.conclusionBy, 'head');
    });

    test('должность по имени правил (approved_position), прежнее имя — '
        'запасным', () {
      final m = _labDoc()..remove('approved_position');
      expect(AnalysisRecord.fromJson(m).approvedByPosition, isNull);
      m['approved_by_position'] = 'Врач КЛД';
      expect(AnalysisRecord.fromJson(m).approvedByPosition, 'Врач КЛД');
      // Сериализация — под именем правил.
      final out = AnalysisRecord.fromJson(_labDoc()).toJson();
      expect(out['approved_position'], 'Заведующая лабораторией');
      expect(out.containsKey('approved_by_position'), isFalse);
    });

    test('без статуса — «статус не вёлся», НЕ утверждено', () {
      final r = AnalysisRecord.fromJson(_cadmirDoc());
      expect(r.status, isNull);
      expect(r.isApproved, isFalse);
      expect(r.statusTracked, isFalse);
      expect(resultStatusLabel(r), kResultStatusNotTracked);
      expect(resultStatusLabel(r), 'статус не вёлся');
    });

    test('слово вне списка — не статус и тем более не «утверждено»', () {
      for (final bad in <Object>['APPROVED', 'approved ', 'утверждено', 5]) {
        final r = AnalysisRecord.fromJson(<String, dynamic>{
          ..._cadmirDoc(),
          'status': bad,
        });
        expect(r.status, isNull, reason: '$bad');
        expect(r.isApproved, isFalse, reason: '$bad');
      }
    });

    test('номер исследования — только целое ≥ 1', () {
      for (final bad in <Object>[0, -3, 1.5, '123']) {
        final r = AnalysisRecord.fromJson(<String, dynamic>{
          ..._cadmirDoc(),
          'study_no': bad,
        });
        expect(r.studyNo, isNull, reason: '$bad');
      }
    });

    test('запись «Цадмир» сериализуется БЕЗ новых ключей (байт в байт)', () {
      final out = AnalysisRecord.fromJson(_cadmirDoc()).toJson();
      expect(out.keys.toSet(), <String>{
        'id',
        'patient_id',
        'full_name',
        'birth_year',
        'phone',
        'analysis_type',
        'result',
        'order_id',
        'date',
        'analysis_type_id',
      });
    });

    test('копия (журнал, показ без флагов) не теряет подписи и статус', () {
      final r = AnalysisRecord.fromJson(_labDoc());
      final c = r.copyWith(voided: false);
      expect(c.status, r.status);
      expect(c.approvedByName, r.approvedByName);
      expect(c.performedBy, r.performedBy);
      expect(c.studyNo, r.studyNo);
      expect(c.conclusion, r.conclusion);
    });
  });

  group('Подписи статусов', () {
    test('каждый статус — словами, что с ним и чего он ждёт', () {
      expect(resultStatusLabel(_rec('draft')), 'Черновик');
      expect(resultStatusLabel(_rec('done')), 'Готово — ждёт проверки');
      expect(
        resultStatusLabel(_rec('verified')),
        'Проверено — ждёт утверждения',
      );
      expect(resultStatusLabel(_rec('approved')), 'Утверждено');
      expect(kResultStatusLabels.keys, kResultStatusKeys);
    });
  });

  group('Права: матрица ролей (те же условия, что в правилах)', () {
    final draft = _rec('draft');
    final done = _rec('done', performedBy: 'tech');
    final verified = _rec('verified', performedBy: 'tech');
    final approved = _rec('approved', performedBy: 'tech');
    final legacy = _rec(null);

    test('лаборант: вносит и правит черновик/готово; не проверяет и не '
        'утверждает; утверждённое не гасит', () {
      expect(canEdit(draft, _tech, labWorkflow: true), isTrue);
      expect(canEdit(done, _tech, labWorkflow: true), isTrue);
      expect(canEdit(verified, _tech, labWorkflow: true), isFalse);
      expect(canEdit(approved, _tech, labWorkflow: true), isFalse);
      expect(canEdit(legacy, _tech, labWorkflow: true), isTrue);
      expect(canVerify(done, _tech), isFalse);
      expect(canApprove(verified, _tech, fourEyes: false), isFalse);
      expect(canApprove(done, _tech, fourEyes: false), isFalse);
      expect(canVoid(done, _tech, labWorkflow: true), isTrue);
      // Гасить утверждённое — решение ответственного (analyses.approve).
      expect(canVoid(approved, _tech, labWorkflow: true), isFalse);
    });

    test('заведующий: проверяет, утверждает, «проверить и утвердить»', () {
      expect(canVerify(done, _head), isTrue);
      expect(canVerify(verified, _head), isFalse);
      expect(canApprove(verified, _head, fourEyes: true), isTrue);
      expect(canApprove(done, _head, fourEyes: true), isTrue);
      expect(
        approvalStepFor(done, _head, fourEyes: true),
        ResultStep.verifyAndApprove,
      );
      expect(
        approvalStepFor(verified, _head, fourEyes: true),
        ResultStep.approve,
      );
      expect(canApprove(approved, _head, fourEyes: true), isFalse);
      expect(canApprove(draft, _head, fourEyes: true), isFalse);
      expect(canApprove(legacy, _head, fourEyes: true), isFalse);
      expect(canVoid(approved, _head, labWorkflow: true), isTrue);
    });

    test('супер-админ БЕЗ явных кодов: ни проверки, ни утверждения '
        '(can сказал бы «да»)', () {
      expect(_super.can('analyses.approve'), isTrue);
      expect(canVerify(done, _super), isFalse);
      expect(canApprove(verified, _super, fourEyes: false), isFalse);
      expect(canApprove(done, _super, fourEyes: false), isFalse);
      expect(
        approvalBlock(verified, _super, fourEyes: false),
        kNoApproveRightText,
      );
      // Гасить утверждённое — тоже нет; правку живого — да (флаг).
      expect(canVoid(approved, _super, labWorkflow: true), isFalse);
      expect(canEdit(done, _super, labWorkflow: true), isTrue);
    });

    test('супер-админ С явными кодами — может (выдал себе — это смена '
        'прав в журнале)', () {
      expect(canVerify(done, _superWithCodes), isTrue);
      expect(canApprove(verified, _superWithCodes, fourEyes: true), isTrue);
    });

    test('владелец платформы явных кодов не получает', () {
      expect(canVerify(done, _platform), isFalse);
      expect(canApprove(verified, _platform, fourEyes: false), isFalse);
    });

    test('врач и директор — только чтение: ни правки, ни гашения', () {
      for (final u in [_doctor, _director]) {
        for (final r in [draft, done, verified, approved, legacy]) {
          expect(
            canEdit(r, u, labWorkflow: true),
            isFalse,
            reason: '${u.id} ${r.status}',
          );
          expect(
            canVoid(r, u, labWorkflow: true),
            isFalse,
            reason: '${u.id} ${r.status}',
          );
          expect(canVerify(r, u), isFalse, reason: '${u.id} ${r.status}');
          expect(
            canApprove(r, u, fourEyes: false),
            isFalse,
            reason: '${u.id} ${r.status}',
          );
        }
      }
    });

    test('Ресепшен «Цадмир» (analyses.write): запись без статуса правит и '
        'гасит как раньше', () {
      expect(canEdit(legacy, _reception, labWorkflow: true), isTrue);
      expect(canVoid(legacy, _reception, labWorkflow: true), isTrue);
    });

    // Фаза 5а: права клиента — сохранённые staff.permissions, те же, что
    // у правил, поэтому и у «Цадмир» (модуль выключен) запись без статуса —
    // по правам. До 5а здесь кнопки были у каждого: права клиента шли из
    // РОЛИ, и врач с «Анализы: ввод результатов» по галочке иначе терял их
    // (ревью фазы 3); теперь эту галочку клиент видит сам.
    test('«Цадмир»: запись без статуса — по правам (фаза 5а); запись '
        'процесса и лаборатория — тоже', () {
      for (final u in [_doctor, _director]) {
        expect(canEdit(legacy, u, labWorkflow: false), isFalse, reason: u.id);
        expect(canVoid(legacy, u, labWorkflow: false), isFalse, reason: u.id);
        expect(
          canLinkToCard(legacy, u, labWorkflow: false),
          isFalse,
          reason: u.id,
        );
      }
      // Лаборант — с вводом по роли.
      expect(canEdit(legacy, _tech, labWorkflow: false), isTrue);
      expect(canVoid(legacy, _tech, labWorkflow: false), isTrue);
      expect(canLinkToCard(legacy, _tech, labWorkflow: false), isTrue);
      // Врач с «Анализы: ввод результатов» галочкой сверх роли.
      final doctorWithWrite = _user('doc2', [
        ...permissionsForRole(roleDoctor),
        'analyses.write',
      ]);
      expect(canEdit(legacy, doctorWithWrite, labWorkflow: false), isTrue);
      expect(canVoid(legacy, doctorWithWrite, labWorkflow: false), isTrue);
      // Запись со статусом — по роли при любых воротах.
      expect(canEdit(draft, _doctor, labWorkflow: false), isFalse);
      expect(canVoid(done, _doctor, labWorkflow: false), isFalse);
      expect(canVoid(approved, _tech, labWorkflow: false), isFalse);
      // Погашенное — ни у кого.
      final v = _rec(null, voided: true);
      expect(canEdit(v, _doctor, labWorkflow: false), isFalse);
      expect(canVoid(v, _doctor, labWorkflow: false), isFalse);
    });

    test('погашенное — ничего, кроме просмотра', () {
      final v = _rec('done', performedBy: 'tech', voided: true);
      for (final u in [_tech, _head, _super]) {
        expect(canEdit(v, u, labWorkflow: true), isFalse);
        expect(canVoid(v, u, labWorkflow: true), isFalse);
        expect(canVerify(v, u), isFalse);
        expect(canApprove(v, u, fourEyes: false), isFalse);
      }
    });

    test('«Проверить и утвердить» из «готово» без права проверки — нет, и '
        'сказано почему', () {
      final approveOnly = _user('a', const ['analyses.approve']);
      expect(canApprove(done, approveOnly, fourEyes: false), isFalse);
      expect(
        approvalBlock(done, approveOnly, fourEyes: false),
        contains('Проверка результатов анализов'),
      );
      expect(canApprove(verified, approveOnly, fourEyes: false), isTrue);
    });
  });

  group('Карта пациента: статус в истории (сценарий 12)', () {
    test('лаборатория — статус и «не утверждено» словами; «Цадмир» — '
        'прежняя строка', () {
      expect(
        patientCardStatusLine(_rec('draft'), labWorkflow: true),
        'Черновик, не утверждено',
      );
      expect(
        patientCardStatusLine(_rec('verified'), labWorkflow: true),
        'Проверено — ждёт утверждения, не утверждено',
      );
      expect(
        patientCardStatusLine(_rec('approved'), labWorkflow: true),
        'Утверждено',
      );
      // Старая запись лаборатории — не «утверждено».
      expect(
        patientCardStatusLine(_rec(null), labWorkflow: true),
        kResultStatusNotTracked,
      );
      // «Цадмир»: ни слова — экран живой клиники не меняется.
      expect(patientCardStatusLine(_rec(null), labWorkflow: false), isNull);
      // Погашенная — своя строка причины.
      expect(
        patientCardStatusLine(_rec('done', voided: true), labWorkflow: true),
        isNull,
      );
    });
  });

  group('«Четыре глаза»', () {
    test('нет сохранённого значения — ВКЛЮЧЕНО (решение владельца 2)', () {
      expect(effectiveFourEyes(null), isTrue);
      expect(effectiveFourEyes(true), isTrue);
      expect(effectiveFourEyes(false), isFalse);
    });

    test('заведующий, внёсший результат сам: при включённых — нельзя и '
        'сказано словами; при выключенных — можно', () {
      final own = _rec('done', performedBy: 'head');
      expect(isOwnResult(own, _head), isTrue);
      expect(canApprove(own, _head, fourEyes: true), isFalse);
      expect(approvalBlock(own, _head, fourEyes: true), kFourEyesOwnResultText);
      // Формулировка задания — словами, с причиной и где это включено.
      expect(
        kFourEyesOwnResultText.toLowerCase(),
        contains(
          'утверждает не тот, кто вносил — включено в настройках клиники',
        ),
      );
      expect(canApprove(own, _head, fourEyes: false), isTrue);
      // Другой заведующий — может и при включённых.
      expect(canApprove(own, _head2, fourEyes: true), isTrue);
      // Проверку «четыре глаза» не ограничивают (P3).
      expect(canVerify(own, _head), isTrue);
    });

    test('автор записи — тоже «вносил»: правка одного комментария не делает '
        'его результат чужим (интеграция фазы 3, как fourEyesOk)', () {
      // Заведующий завёл запись и внёс цифры, лаборант дописал комментарий
      // и «готово» стоит за ним — утвердить сам заведующий не может.
      final made = AnalysisRecord.fromJson(<String, dynamic>{
        ..._cadmirDoc(),
        'id': 'r_made',
        'template_version': 1,
        'status': 'done',
        'performed_by': 'tech',
        'created_by': 'head',
      });
      expect(made.createdBy, 'head');
      expect(isOwnResult(made, _head), isTrue);
      expect(
        approvalBlock(made, _head, fourEyes: true),
        kFourEyesOwnResultText,
      );
      expect(canApprove(made, _head, fourEyes: false), isTrue);
      expect(canApprove(made, _head2, fourEyes: true), isTrue);
    });

    // Ревью фазы 3: черновик правился без подписи — заведующий вписывал
    // цифры в черновик лаборанта, лаборант без правки нажимал «Готово», и
    // заведующий утверждал свои цифры. Клиент сверяет value_editors, как
    // правила (fourEyesOk), — кнопки нет, и сказано почему.
    test('вписавший значения в черновик — тоже «вносил» (value_editors)', () {
      final edited = AnalysisRecord.fromJson(<String, dynamic>{
        ..._cadmirDoc(),
        'id': 'r_ed',
        'template_version': 1,
        'status': 'done',
        'performed_by': 'tech',
        'created_by': 'tech',
        'value_editors': <Object?>['tech', 'head', 5, null, '  '],
      });
      // Мусор в списке не читается за людей.
      expect(edited.valueEditors, ['tech', 'head']);
      expect(isOwnResult(edited, _head), isTrue);
      expect(canApprove(edited, _head, fourEyes: true), isFalse);
      expect(
        approvalBlock(edited, _head, fourEyes: true),
        kFourEyesOwnResultText,
      );
      expect(canApprove(edited, _head, fourEyes: false), isTrue);
      expect(canApprove(edited, _head2, fourEyes: true), isTrue);
      // Запись «Цадмир» списка не несёт и в журнал его не пишет.
      expect(_rec(null).valueEditors, isEmpty);
      expect(edited.toJson().containsKey('value_editors'), isFalse);
    });

    test('исполнитель не записан (старый документ) — решают правила', () {
      final unknown = _rec('verified');
      expect(canApprove(unknown, _head, fourEyes: true), isTrue);
    });
  });

  group('Порядок «На утверждение»: самые давние сверху', () {
    AnalysisRecord r(String id, String date, {DateTime? at, int? no}) =>
        AnalysisRecord.fromJson(<String, dynamic>{
          ..._cadmirDoc(),
          'id': id,
          'date': date,
          'status': 'done',
          'performed_at': ?at,
          'study_no': ?no,
          'study_year': 2026,
        });

    test('по дате, внутри дня — по времени выполнения, затем по номеру', () {
      final list = [
        r('today', '2026-12-04', at: DateTime.utc(2026, 12, 4, 3)),
        r('old', '2026-12-02', at: DateTime.utc(2026, 12, 2, 9)),
        r('noTime', '2026-12-03', no: 1),
        r('late', '2026-12-03', at: DateTime.utc(2026, 12, 3, 8)),
        r('early', '2026-12-03', at: DateTime.utc(2026, 12, 3, 2)),
      ]..sort(compareForApproval);
      expect(list.map((e) => e.id), [
        'old',
        'early',
        'late',
        'noTime',
        'today',
      ]);
    });
  });

  group('Журнал (PDF и Excel): неутверждённое не выглядит выданным', () {
    test('черновик/готово/проверено — «НЕ УТВЕРЖДЁН» со статусом словами', () {
      for (final s in ['draft', 'done', 'verified']) {
        final cell = journalResultCell(_rec(s), null, labWorkflow: true);
        expect(
          cell,
          contains('НЕ УТВЕРЖДЁН (${resultStatusLabel(_rec(s))})'),
          reason: s,
        );
      }
    });

    test('утверждённое и запись «Цадмир» — без пометки (строка прежняя)', () {
      expect(
        journalResultCell(_rec('approved'), null, labWorkflow: true),
        isNot(contains('НЕ УТВЕРЖДЁН')),
      );
      final cadmir = AnalysisRecord.fromJson(_cadmirDoc());
      expect(journalResultCell(cadmir, null, labWorkflow: false), '42');
    });
  });

  group('Номер исследования и время — словами', () {
    test('нет номера — «не присвоен», а не «№ 0»', () {
      expect(studyNoLabel('IBS'), kStudyNoMissingText);
      expect(studyNoLabel('IBS', year: 2026), kStudyNoMissingText);
    });

    test('с кодом клиники и без него (id клиники не печатается)', () {
      expect(studyNoLabel('IBS', year: 2026, seq: 123), 'IBS-26-000123');
      expect(studyNoLabel(null, year: 2026, seq: 7), 'ЛАБ-26-000007');
      expect(studyNoLabel('default', year: 2026, seq: 7), 'ЛАБ-26-000007');
    });

    test('время — по Бишкеку, а не по поясу устройства', () {
      expect(
        labMomentLabel(DateTime.utc(2026, 12, 31, 20, 5)),
        '01.01.2027 02:05',
      );
      expect(labMomentLabel(null), 'не отмечено');
    });
  });
}
