import 'package:cadmir/features/audit/data/audit_writer.dart';
import 'package:cadmir/features/audit/domain/audit_diff.dart';
import 'package:cadmir/features/staff/data/staff_change.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

/// Запись журнала фазы 5б: единая форма «было/стало», пакетный писатель
/// сотрудника и `session_id` (ТЗ 3.3, 4.2, 5.6, 5.10, 7).

/// Сбор записей пакета вместо Firestore.
class _Sink implements AuditWriteSink {
  final writes =
      <({String op, String col, String id, Map<String, dynamic> data})>[];

  @override
  void set(String collection, String id, Map<String, dynamic> data) =>
      writes.add((op: 'set', col: collection, id: id, data: data));

  @override
  void update(String collection, String id, Map<String, dynamic> data) =>
      writes.add((op: 'update', col: collection, id: id, data: data));
}

FirebaseException _denied() => FirebaseException(
  plugin: 'cloud_firestore',
  code: 'permission-denied',
  message: 'Missing or insufficient permissions.',
);

/// Ввод-вывод logAudit в памяти.
class _Io {
  int sessionCalls = 0;
  String? nextSession = 'u1__1700000000';
  final added = <Map<String, dynamic>>[];
  final reports = <({Object error, String module, String operation})>[];

  /// Отказывать записи с `session_id` (как правило после продления сеанса).
  bool denyWithSession = false;

  /// Отказывать любой записи.
  Object? failAlways;

  AuditIo get io => AuditIo(
    uid: () => 'u1',
    sessionId: () async {
      sessionCalls++;
      return nextSession;
    },
    add: (data) async {
      if (failAlways != null) throw failAlways!;
      if (denyWithSession && data.containsKey('session_id')) throw _denied();
      added.add(data);
    },
    report: (e, {required module, required operation, stack}) async =>
        reports.add((error: e, module: module, operation: operation)),
  );
}

const _draft = AuditDraft(
  clinicId: 'c1',
  module: 'patients',
  entity: 'patient',
  entityId: 'p1',
  action: 'update',
  summary: '№ 15 · Иванов Иван',
);

void main() {
  setUp(() {
    AuditSession.clear();
    AuditSession.section = null;
  });

  group('auditDiff — единая форма {поле: {from, to}}', () {
    test('только изменённые поля, пара обоими ключами', () {
      expect(
        auditDiff(
          <String, Object?>{
            'a': 1,
            'b': 'x',
            'l': <Object?>['p', 'q'],
          },
          <String, Object?>{
            'a': 1,
            'b': 'y',
            'l': <Object?>['p', 'q'],
          },
        ),
        <String, Object?>{
          'b': <String, Object?>{'from': 'x', 'to': 'y'},
        },
      );
    });

    test('нет ключа и null — одно и то же; появление — from: null', () {
      expect(auditDiff(null, <String, Object?>{'x': null}), isEmpty);
      expect(auditDiff(<String, Object?>{}, <String, Object?>{'x': 5}), {
        'x': {'from': null, 'to': 5},
      });
      expect(
        auditDiff(<String, Object?>{'x': 5}, <String, Object?>{'x': null}),
        {
          'x': {'from': 5, 'to': null},
        },
      );
    });

    test('списки — по порядку, карты — глубоко', () {
      expect(
        auditDiff(
          <String, Object?>{
            'l': <Object?>['a', 'b'],
          },
          <String, Object?>{
            'l': <Object?>['b', 'a'],
          },
        ).keys,
        <String>['l'],
      );
      expect(
        auditDiff(
          <String, Object?>{
            'm': <String, Object?>{'k': 1},
          },
          <String, Object?>{
            'm': <String, Object?>{'k': 1},
          },
        ),
        isEmpty,
      );
    });

    test('служебные метки и FieldValue в разницу не идут', () {
      expect(
        auditDiff(<String, Object?>{}, <String, Object?>{
          'updated_at': FieldValue.serverTimestamp(),
          'updated_by': 'u',
          'change_id': 'a1',
          'blocked_at': FieldValue.serverTimestamp(),
        }),
        isEmpty,
      );
    });
  });

  group('писатель сотрудника — staffChange + stageAuditedChange', () {
    final before = <String, dynamic>{
      'full_name': 'Петров',
      'role': 'Кассир',
      'permissions': <dynamic>['payments.create'],
      'clinic_id': 'c1',
      'disabled': false,
      'salary_percent': 20,
    };

    test('в пакете ОДНА запись staff и одна запись журнала, change_id = id '
        'записи журнала', () {
      final change = staffChange(
        uid: 'x1',
        before: before,
        fields: <String, Object?>{
          'permissions': <String>['payments.create', 'payments.refund'],
        },
        action: 'update',
        summary: 'Права',
        actorUid: 'boss',
      );
      final sink = _Sink();
      stageAuditedChange(
        sink,
        change,
        auditId: 'A1',
        createdBy: 'boss',
        sessionId: 'boss__1',
      );
      expect(sink.writes.where((w) => w.col == 'staff'), hasLength(1));
      expect(sink.writes, hasLength(2));
      final staff = sink.writes.firstWhere((w) => w.col == 'staff');
      final audit = sink.writes.firstWhere((w) => w.col == 'audit');
      expect(staff.op, 'update');
      expect(staff.id, 'x1');
      expect(staff.data['change_id'], 'A1');
      expect(audit.id, 'A1');
      expect(audit.op, 'set');
      expect(audit.data['module'], 'staff');
      expect(audit.data['entity_id'], 'x1');
      expect(audit.data['session_id'], 'boss__1');
      // «Было/стало» — ровно то, что в профиле до и после.
      expect(audit.data['changes'], <String, Object?>{
        'permissions': <String, Object?>{
          'from': <dynamic>['payments.create'],
          'to': <String>['payments.create', 'payments.refund'],
        },
      });
    });

    test('пакетный писатель кладёт clinic_id клиники сотрудника — после '
        'записи, а не текущей сессии', () {
      // Владелец сидит в своей клинике, правит сотрудника «Ибн Сина».
      final own = staffChange(
        uid: 'x1',
        before: <String, dynamic>{...before, 'clinic_id': 'ibs'},
        fields: <String, Object?>{'salary_percent': 25},
        action: 'update',
        summary: 's',
        actorUid: 'owner',
      );
      expect(own.audit.clinicId, 'ibs');
      // Перевод — журнал клиники, КУДА.
      final moved = staffChange(
        uid: 'x1',
        before: before,
        fields: <String, Object?>{'clinic_id': 'ibs'},
        action: 'update',
        summary: 's',
        actorUid: 'owner',
      );
      expect(moved.audit.clinicId, 'ibs');
      expect(moved.audit.changes, <String, Object?>{
        'clinic_id': <String, Object?>{'from': 'c1', 'to': 'ibs'},
      });
      // Создание — журнал клиники нового профиля.
      final created = staffChange(
        uid: 'n1',
        before: null,
        fields: <String, Object?>{
          'full_name': 'Новый',
          'clinic_id': 'ibs',
          'permissions': <String>[],
        },
        action: 'create',
        summary: 's',
        actorUid: 'owner',
      );
      expect(created.audit.clinicId, 'ibs');
      expect(created.audit.module, 'staff');
      expect(created.target.create, isTrue);
      expect(created.target.data['created_by'], 'owner');
      expect(created.target.data.containsKey('updated_at'), isFalse);
    });

    test('снятие ставки: в профиль — удаление поля, в журнал — to: null', () {
      final c = staffChange(
        uid: 'x1',
        before: before,
        fields: <String, Object?>{'salary_percent': null},
        action: 'update',
        summary: 's',
        actorUid: 'boss',
      );
      expect(c.target.data['salary_percent'], isA<FieldValue>());
      expect(c.audit.changes, <String, Object?>{
        'salary_percent': <String, Object?>{'from': 20, 'to': null},
      });
    });

    test('удаление ключа, лежащего как null: пара {null, null} — правила '
        'видят ключ изменённым', () {
      final c = staffChange(
        uid: 'x1',
        before: <String, dynamic>{'clinic_id': 'c1', 'salary_percent': null},
        fields: <String, Object?>{'salary_percent': null},
        action: 'update',
        summary: 's',
        actorUid: 'boss',
      );
      expect(c.target.data['salary_percent'], isA<FieldValue>());
      expect(c.audit.changes, <String, Object?>{
        'salary_percent': <String, Object?>{'from': null, 'to': null},
      });
      // Ключа не было вовсе — удалять нечего, пары нет.
      final none = staffChange(
        uid: 'x1',
        before: <String, dynamic>{'clinic_id': 'c1'},
        fields: <String, Object?>{'salary_percent': null},
        action: 'update',
        summary: 's',
        actorUid: 'boss',
      );
      expect(none.audit.changes, isEmpty);
    });

    test('блокировка: вид, причина, кто — одним набором; время сервера в '
        'пары не идёт; профиль без ключа disabled — from: null', () {
      final fields = staffBlockFields(
        kind: StaffDisableKind.blocked,
        reason: '  нарушение регламента  ',
        actorUid: 'boss',
        actorName: ' Директор ',
        actorIsSuperuser: true,
      );
      expect(fields['disabled'], isTrue);
      expect(fields['disabled_kind'], 'blocked');
      expect(fields['blocked_reason'], 'нарушение регламента');
      expect(fields['blocked_by'], 'boss');
      expect(fields['blocked_by_name'], 'Директор');
      expect(fields['blocked_by_super'], isTrue);
      expect(fields['blocked_at'], isA<FieldValue>());
      expect(fields.containsKey('sessions_valid_after'), isFalse);
      final noKey = Map<String, dynamic>.of(before)..remove('disabled');
      final c = staffChange(
        uid: 'x1',
        before: noKey,
        fields: fields,
        action: 'block',
        summary: 's',
        reason: 'нарушение регламента',
        actorUid: 'boss',
      );
      expect(c.audit.changes!['disabled'], <String, Object?>{
        'from': null,
        'to': true,
      });
      expect(c.audit.changes!['disabled_kind'], <String, Object?>{
        'from': null,
        'to': 'blocked',
      });
      expect(c.audit.changes!.containsKey('blocked_at'), isFalse);
      expect(c.audit.reason, 'нарушение регламента');
      // Ключи профиля — ровно те, что ветка «только просмотр» пропускает.
      expect(c.target.data.keys.toSet()..add('change_id'), <String>{
        'disabled',
        'updated_at',
        'updated_by',
        'change_id',
        'disabled_kind',
        'blocked_reason',
        'blocked_at',
        'blocked_by',
        'blocked_by_name',
        'blocked_by_super',
      });
    });

    test('разблокировка: причина в журнале, blocked_* не трогаются', () {
      final c = staffChange(
        uid: 'x1',
        before: <String, dynamic>{
          ...before,
          'disabled': true,
          'disabled_kind': 'blocked',
          'blocked_reason': 'было',
        },
        fields: const <String, Object?>{'disabled': false},
        action: 'unblock',
        summary: 's',
        reason: 'разобрались',
        actorUid: 'boss',
      );
      expect(c.target.data.keys.toSet(), <String>{
        'disabled',
        'updated_at',
        'updated_by',
      });
      expect(c.audit.reason, 'разобрались');
      final data = c.audit.toData(createdBy: 'boss', sessionId: null);
      expect(data['reason'], 'разобрались');
      expect(data.containsKey('session_id'), isFalse);
    });
  });

  group('запись журнала: автор, раздел, сборка', () {
    test('имя автора — из подписки на свой профиль, а не чтением', () {
      AuditSession.setAuthor(
        uid: 'u1',
        fullName: '  Иванова А.  ',
        isSuperuser: false,
      );
      AuditSession.section = '/staff';
      final d = _draft.toData(createdBy: 'u1', sessionId: 'u1__5');
      expect(d['created_by_name'], 'Иванова А.');
      expect(d['section'], '/staff');
      expect(d['session_id'], 'u1__5');
      expect(d['created_at'], isA<FieldValue>());
      // Другой uid — имя не его: пишется uid (правило принимает и его).
      expect(
        _draft.toData(createdBy: 'u2', sessionId: null)['created_by_name'],
        'u2',
      );
    });

    test('раздел — маршрут без параметров', () {
      expect(auditSectionOf('/patients/:id'), '/patients');
      expect(auditSectionOf('/staff'), '/staff');
      expect(auditSectionOf('/a/:x/b?q=1'), '/a');
      expect(auditSectionOf(null), isNull);
    });
  });

  group('session_id: перед каждой записью; отказ — повтор без него', () {
    test('logAudit берёт session_id ПЕРЕД КАЖДОЙ записью', () async {
      final x = _Io();
      await writeAuditEntry(_draft, io: x.io);
      x.nextSession = 'u1__1700009999'; // продлили сеанс паролем
      await writeAuditEntry(_draft, io: x.io);
      expect(x.sessionCalls, 2);
      expect(x.added.map((d) => d['session_id']), <String>[
        'u1__1700000000',
        'u1__1700009999',
      ]);
      expect(x.reports, isEmpty);
    });

    test('отказ с session_id — один повтор без него и reportError без '
        'персональных данных', () async {
      final x = _Io()..denyWithSession = true;
      await writeAuditEntry(_draft, io: x.io);
      expect(x.added, hasLength(1));
      expect(x.added.single.containsKey('session_id'), isFalse);
      expect(x.added.single['summary'], '№ 15 · Иванов Иван');
      expect(x.reports, hasLength(1));
      final text = x.reports.single.error.toString();
      expect(x.reports.single.module, 'audit');
      expect(text, contains('permission-denied'));
      expect(text, contains('patients/update'));
      expect(text.contains('Иванов'), isFalse);
      expect(text.contains('p1'), isFalse);
      expect(text.contains('u1__'), isFalse);
    });

    test('сбой не по правилам (сеть) не повторяется; запись не бросает, '
        'но не пропадает молча', () async {
      final x = _Io()..failAlways = StateError('нет сети');
      await writeAuditEntry(_draft, io: x.io); // не бросает
      expect(x.added, isEmpty);
      expect(x.sessionCalls, 1);
      expect(x.reports, hasLength(1));
      expect(x.reports.single.operation, 'write');
      expect(x.reports.single.error.toString().contains('Иванов'), isFalse);
    });

    test('без session_id (токен не ответил) отказ не повторяется', () async {
      var attempts = 0;
      final reports = <Object>[];
      await expectLater(
        withSessionFallback<void>(
          sessionId: () async => null,
          what: 'staff/update',
          report: (e, {required module, required operation, stack}) async =>
              reports.add(e),
          attempt: (sid) async {
            attempts++;
            throw _denied();
          },
        ),
        throwsA(isA<FirebaseException>()),
      );
      expect(attempts, 1);
      expect(reports, isEmpty);
    });

    test('пакетный писатель: отказ — тот же пакет без session_id; второй '
        'отказ доходит до экрана', () async {
      final sids = <String?>[];
      final reports = <Object>[];
      await withSessionFallback<void>(
        sessionId: () async => 'boss__1',
        what: 'staff/block',
        report: (e, {required module, required operation, stack}) async =>
            reports.add(e),
        attempt: (sid) async {
          sids.add(sid);
          if (sid != null) {
            throw Exception('[cloud_firestore/permission-denied]');
          }
        },
      );
      expect(sids, <String?>['boss__1', null]);
      expect(reports, hasLength(1));
      expect(reports.single.toString(), contains('staff/block'));

      await expectLater(
        withSessionFallback<void>(
          sessionId: () async => 'boss__1',
          what: 'staff/block',
          report: (e, {required module, required operation, stack}) async {},
          attempt: (sid) async => throw _denied(),
        ),
        throwsA(isA<FirebaseException>()),
      );
    });

    // Проверено поломкой вручную (08.12.2026): `return attempt(null)` в
    // withSessionFallback заменён на `rethrow` — два теста выше красные.
  });
}
