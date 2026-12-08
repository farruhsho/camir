// Фаза 3 «Ибн Сина», группа D: журнал доступа к медданным (`access_log`,
// контракт P5, PLAN §2.8).
//
// Что проверено:
//  * запись — ровно поля контракта, ключи и действия — как в правилах;
//  * просмотр одной карты — не чаще раза в минуту на сотрудника и клинику,
//    печать и выгрузка — всегда;
//  * с фазы 5в журнал пишется в КАЖДОЙ клинике (решение владельца
//    06.12.2026, ответ 3), а не только с «Лабораторным процессом»;
//  * раздел «Журнал доступа» — ядро «Пациенты» и право audit.read.

import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/features/access_log/data/access_log_repository.dart';
import 'package:cadmir/features/access_log/domain/access_log_entry.dart';
import 'package:cadmir/features/access_log/presentation/access_log_screen.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

/// Журнал доступа на подставном вводе-выводе: [written] — каждая ушедшая
/// запись (с `session_id`, если он был), [touched] — обращения к базе мимо
/// подстановки (их быть не должно).
AccessLogRepository _repo({
  String? clinic = 'ibn',
  String? uid = 'u1',
  AccessLogThrottle? throttle,
  List<String>? touched,
  List<Map<String, dynamic>>? written,
  String? sessionId,
}) => AccessLogRepository(
  () {
    touched?.add('db');
    throw StateError('база в тесте не нужна');
  },
  clinicId: () => clinic,
  uid: () => uid,
  sessionId: () async => sessionId,
  add: (e) async => written?.add(e),
  addAll: (es) async => written?.addAll(es),
  report: (e, {required module, required operation, stack}) async {},
  throttle: throttle,
);

AuthUser _user(List<String> perms, {bool superuser = false}) => AuthUser(
  id: 'u',
  email: 'u@x',
  fullName: 'U',
  permissions: perms,
  isSuperuser: superuser,
);

void main() {
  group('Запись журнала', () {
    test('ровно поля контракта; object_id — только когда есть', () {
      final e = buildAccessLogEntry(
        clinicId: 'ibn',
        uid: 'u1',
        patientId: 'p1',
        action: kAccessPrint,
        objectId: ' 2026-000042 ',
        serverTime: 'T',
      );
      expect(e, <String, dynamic>{
        'clinic_id': 'ibn',
        'uid': 'u1',
        'patient_id': 'p1',
        'action': 'print',
        'object_id': '2026-000042',
        'at': 'T',
      });
      final v = buildAccessLogEntry(
        clinicId: 'ibn',
        uid: 'u1',
        patientId: 'p1',
        action: kAccessView,
        serverTime: 'T',
      );
      expect(v.containsKey('object_id'), isFalse);
      expect(kAccessLogKeys.toSet().containsAll(e.keys), isTrue);
    });

    test('ключи и действия совпадают с firestore.rules', () {
      final rules = File('firestore.rules').readAsStringSync();
      final at = rules.indexOf('match /access_log/{id}');
      expect(at, greaterThan(0), reason: 'в правилах нет access_log');
      final block = rules.substring(at, rules.indexOf('function', at));
      final keysAt = block.indexOf('keys().hasOnly([');
      expect(keysAt, greaterThan(0));
      final keys = RegExp(r"'([a-z_]+)'")
          .allMatches(block.substring(keysAt, block.indexOf(']', keysAt)))
          .map((m) => m.group(1))
          .toSet();
      // session_id (фаза 5б в правилах, 5в в клиенте) — необязательный
      // ключ: правила сверяют его с токеном.
      expect(keys, kAccessLogKeys.toSet());
      final actAt = block.indexOf("get('action', '') in [");
      expect(actAt, greaterThan(0));
      final actions = RegExp(r"'([a-z]+)'")
          .allMatches(block.substring(actAt + 20, block.indexOf(']', actAt)))
          .map((m) => m.group(1))
          .toSet();
      expect(actions, kAccessActions.toSet());
      // Время — серверное, автор — сам вошедший.
      expect(block, contains("get('at', null) == request.time"));
      expect(block, contains("get('uid', '') == request.auth.uid"));
    });
  });

  group('Не чаще раза в минуту — только просмотр', () {
    test('повтор карты в течение минуты гасится, через минуту — пишется', () {
      var now = DateTime(2026, 12, 4, 10);
      final t = AccessLogThrottle(now: () => now);
      bool view(String p, {String uid = 'u1', String clinic = 'ibn'}) =>
          t.shouldLog(
            clinicId: clinic,
            uid: uid,
            patientId: p,
            action: kAccessView,
          );
      expect(view('p1'), isTrue);
      now = now.add(const Duration(seconds: 59));
      expect(view('p1'), isFalse);
      // Другой пациент, другой сотрудник, другая клиника — свои минуты.
      expect(view('p2'), isTrue);
      expect(view('p1', uid: 'u2'), isTrue);
      expect(view('p1', clinic: 'other'), isTrue);
      now = now.add(const Duration(seconds: 1));
      expect(view('p1'), isTrue);
    });

    test('печать и выгрузка не гасятся никогда', () {
      final t = AccessLogThrottle(now: () => DateTime(2026));
      for (var i = 0; i < 3; i++) {
        expect(
          t.shouldLog(
            clinicId: 'ibn',
            uid: 'u1',
            patientId: 'p1',
            action: kAccessPrint,
          ),
          isTrue,
        );
        expect(
          t.shouldLog(
            clinicId: 'ibn',
            uid: 'u1',
            patientId: 'p1',
            action: kAccessExport,
          ),
          isTrue,
        );
      }
    });
  });

  group('Запись: в каждой клинике (фаза 5в)', () {
    test('без «Лабораторного процесса» («Цадмир») — пишет', () async {
      final written = <Map<String, dynamic>>[];
      final touched = <String>[];
      final r = _repo(clinic: 'default', written: written, touched: touched);
      await r.log(patientId: 'p1', action: kAccessView);
      await r.log(patientId: 'p1', action: kAccessPrint, objectId: 'x');
      await r.logExport(patientIds: ['p1', null], objectId: 'j');
      await pumpEventQueue();
      expect(written, hasLength(4));
      expect(written.map((e) => e['clinic_id']).toSet(), {'default'});
      expect(touched, isEmpty);
    });

    test(
      'повторный просмотр той же карты в течение минуты — без записи',
      () async {
        final written = <Map<String, dynamic>>[];
        final r = _repo(
          throttle: AccessLogThrottle(now: () => DateTime(2026)),
          written: written,
        );
        await r.log(patientId: 'p1', action: kAccessView);
        await r.log(patientId: 'p1', action: kAccessView);
        await pumpEventQueue();
        expect(written, hasLength(1));
      },
    );

    test('без пациента, с неизвестным действием, без клиники или входа — '
        'без записи', () async {
      final written = <Map<String, dynamic>>[];
      await _repo(written: written).log(patientId: '  ', action: kAccessView);
      await _repo(written: written).log(patientId: 'p1', action: 'delete');
      await _repo(
        clinic: null,
        written: written,
      ).log(patientId: 'p1', action: kAccessView);
      await _repo(
        uid: null,
        written: written,
      ).log(patientId: 'p1', action: kAccessView);
      await pumpEventQueue();
      expect(written, isEmpty);
    });

    test('выгрузка: пустой список — без записи', () async {
      final written = <Map<String, dynamic>>[];
      await _repo(
        written: written,
      ).logExport(patientIds: const <String?>[], objectId: 'j');
      await pumpEventQueue();
      expect(written, isEmpty);
    });
  });

  group('Пустой журнал — словами по фильтрам', () {
    test('фильтр действия: записи с другими действиями названы, не «нет '
        'записей» (интеграция фазы 3)', () {
      final t = accessLogEmptyText(
        rangeLabel: 'за 04.12.2026',
        who: '',
        actionLabel: 'Выгрузил медданные',
        read: 30,
        truncated: false,
      );
      expect(t, contains('с действием «Выгрузил медданные» нет'));
      expect(t, contains('С другими действиями — 30'));
      expect(
        accessLogEmptyText(
          rangeLabel: 'за 04.12.2026',
          who: '',
          read: 0,
          truncated: false,
        ),
        'Записей за 04.12.2026 нет.',
      );
      expect(
        accessLogEmptyText(
          rangeLabel: 'за 04.12.2026',
          who: '',
          actionLabel: 'Напечатал',
          read: 400,
          truncated: true,
        ),
        contains('НЕ значит, что доступа не было'),
      );
    });
  });

  group('Раздел «Журнал доступа»', () {
    test('ядро «Пациенты», право audit.read — в обеих клиниках (5в)', () {
      expect(kRouteModule['/access-log'], kModPatients);
      const lab = <String>{kModAnalyses, kModLabWorkflow, kModPatients};
      const cadmir = <String>{kModAnalyses, kModPatients, kModAudit};
      expect(
        shellRouteAllowed('/access-log', _user(['audit.read']), lab),
        isTrue,
      );
      expect(shellRouteAllowed('/access-log', _user([]), lab), isFalse);
      // «Цадмир»: журнал ведётся и у неё (ответ владельца 3) — раздел есть.
      expect(
        shellRouteAllowed('/access-log', _user(['audit.read']), cadmir),
        isTrue,
      );
      // Документ клиники не загружен — раздел ядра открыт: журнал ведётся
      // в любой клинике, ждать модуль незачем.
      expect(
        shellRouteAllowed('/access-log', _user(['audit.read']), null),
        isTrue,
      );
      // Супер-админ клиники видит (как журнал изменений).
      expect(
        shellRouteAllowed('/access-log', _user([], superuser: true), lab),
        isTrue,
      );
    });

    test('экран говорит честно, кто ведёт журнал', () {
      expect(
        kAccessLogHonestyText,
        startsWith('Журнал ведёт приложение: изменённый клиент его не пишет'),
      );
      expect(canReadAccessLog(_user(['audit.read'])), isTrue);
      expect(canReadAccessLog(_user(['analyses.read'])), isFalse);
      expect(canReadAccessLog(null), isFalse);
    });
  });

  test('карта пациента пишет «открыл карту» — при ЛЮБОМ пути открытия', () {
    // Карту открывают из списка «Пациенты», из recall-листа, из проверки
    // дублей; запись стоит в самой странице карты (initState), а не в
    // каждом месте открытия — новый путь открытия её не обойдёт.
    final src = File(
      'lib/features/patients/presentation/patients_screen.dart',
    ).readAsStringSync();
    final at = src.indexOf('class PatientCardPageState');
    expect(at, greaterThan(0));
    final init = src.substring(at, src.indexOf('Future<void> _edit()', at));
    expect(init, contains('void initState()'));
    expect(
      init.replaceAll(RegExp(r'\s+'), ''),
      contains(
        '.read(accessLogRepositoryProvider)'
        '.log(patientId:widget.patient.id,action:kAccessView)',
      ),
    );
  });

  test('запись журнала разбирается без падения на неполном документе', () {
    final e = AccessLogEntry.fromMap('id1', <String, dynamic>{
      'uid': 'u1',
      'patient_id': 'p1',
      'action': 'view',
      'at': Timestamp.fromDate(DateTime.utc(2026, 12, 4, 4)),
    });
    expect(e.actionLabel, 'Открыл карту пациента');
    expect(e.objectId, isNull);
    expect(e.at!.isAtSameMomentAs(DateTime.utc(2026, 12, 4, 4)), isTrue);
    final pending = AccessLogEntry.fromMap('id2', const <String, dynamic>{});
    expect(pending.at, isNull, reason: 'время неизвестно, а не «сейчас»');
  });
}
