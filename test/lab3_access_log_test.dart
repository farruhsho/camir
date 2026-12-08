// Фаза 3 «Ибн Сина», группа D: журнал доступа к медданным (`access_log`,
// контракт P5, PLAN §2.8).
//
// Что проверено:
//  * запись — ровно поля контракта, ключи и действия — как в правилах;
//  * просмотр одной карты — не чаще раза в минуту на сотрудника и клинику,
//    печать и выгрузка — всегда;
//  * вне клиники с «Лабораторным процессом» журнал НЕ ТРОГАЕТ базу вовсе
//    (у «Цадмир» открытие карты как было), в лаборатории — пишет;
//  * раздел «Журнал доступа» — только модуль lab_workflow и право
//    audit.read, закрыт, пока документ клиники не загружен.

import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/features/access_log/data/access_log_repository.dart';
import 'package:cadmir/features/access_log/domain/access_log_entry.dart';
import 'package:cadmir/features/access_log/presentation/access_log_screen.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

/// Обращение к базе в тесте без Firebase — признак «журнал попытался
/// записать». Бросается синхронно из геттера коллекции.
class _WriteAttempted implements Exception {}

AccessLogRepository _repo({
  required bool labOn,
  String? clinic = 'ibn',
  String? uid = 'u1',
  AccessLogThrottle? throttle,
  List<String>? touched,
}) => AccessLogRepository(
  () {
    touched?.add('db');
    throw _WriteAttempted();
  },
  clinicId: () => clinic,
  uid: () => uid,
  labWorkflowOn: () async => labOn,
  throttle: throttle,
);

AuthUser _user(List<String> perms, {bool superuser = false}) => AuthUser(
  id: 'u',
  email: 'u@x',
  fullName: 'U',
  permissions: perms,
  isSuperuser: superuser,
);

Clinic _clinic(Set<String> stored, {String id = 'c1'}) => Clinic(
  id: id,
  name: 'Клиника',
  type: 'general',
  subtitle: '',
  modules: effectiveModules(stored),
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
      // session_id (фаза 5б) — необязательный ключ: правила сверяют его с
      // токеном, клиент журнала доступа его пока не пишет.
      expect(keys.difference(<String>{'session_id'}), kAccessLogKeys.toSet());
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

  group('Ворота: только клиника с «Лабораторным процессом»', () {
    test('модуль выключен («Цадмир») — базу не трогает вовсе', () async {
      final touched = <String>[];
      final r = _repo(labOn: false, touched: touched);
      await r.log(patientId: 'p1', action: kAccessView);
      await r.log(patientId: 'p1', action: kAccessPrint, objectId: 'x');
      await r.logExport(patientIds: ['p1', null], objectId: 'j');
      expect(touched, isEmpty);
    });

    test('модуль включён — пишет (попытка записи видна)', () async {
      final r = _repo(labOn: true);
      expect(
        r.log(patientId: 'p1', action: kAccessView),
        throwsA(isA<_WriteAttempted>()),
      );
      expect(
        _repo(labOn: true).logExport(patientIds: ['p1'], objectId: 'j'),
        throwsA(isA<_WriteAttempted>()),
      );
    });

    test(
      'повторный просмотр той же карты в течение минуты — без записи',
      () async {
        final touched = <String>[];
        final r = _repo(
          labOn: true,
          throttle: AccessLogThrottle(now: () => DateTime(2026)),
          touched: touched,
        );
        await expectLater(
          r.log(patientId: 'p1', action: kAccessView),
          throwsA(isA<_WriteAttempted>()),
        );
        await r.log(patientId: 'p1', action: kAccessView);
        expect(touched, hasLength(1));
      },
    );

    test('без пациента, с неизвестным действием, без клиники или входа — '
        'без записи', () async {
      final touched = <String>[];
      await _repo(
        labOn: true,
        touched: touched,
      ).log(patientId: '  ', action: kAccessView);
      await _repo(
        labOn: true,
        touched: touched,
      ).log(patientId: 'p1', action: 'delete');
      await _repo(
        labOn: true,
        clinic: null,
        touched: touched,
      ).log(patientId: 'p1', action: kAccessView);
      await _repo(
        labOn: true,
        uid: null,
        touched: touched,
      ).log(patientId: 'p1', action: kAccessView);
      expect(touched, isEmpty);
    });

    // Ворота провайдера — то, что держит «Цадмир» без единой записи
    // журнала. Прежние тесты подставляли готовый ответ «да/нет» и ворот не
    // видели: поломка `off → true` оставляла их зелёными (проверка
    // интеграции фазы 3).
    test('ворота провайдера: off — нет и документ клиники не читается; on — '
        'да', () async {
      var reads = 0;
      Future<Clinic?> clinic() async {
        reads++;
        return _clinic({kModAnalyses, kModOrders, kModLabWorkflow});
      }

      expect(
        await accessLogGateOpen(
          state: LabWorkflowState.off,
          clinic: clinic,
          sessionClinicId: () => 'c1',
        ),
        isFalse,
      );
      expect(reads, 0);
      expect(
        await accessLogGateOpen(
          state: LabWorkflowState.on,
          clinic: clinic,
          sessionClinicId: () => 'c1',
        ),
        isTrue,
      );
    });

    test('ворота провайдера: состояние неизвестно — по документу клиники; '
        'не дождались или сбой — нет', () async {
      Future<bool> unknown(
        Future<Clinic?> Function() clinic, {
        Duration timeout = const Duration(seconds: 15),
      }) => accessLogGateOpen(
        state: LabWorkflowState.unknown,
        clinic: clinic,
        sessionClinicId: () => 'c1',
        timeout: timeout,
      );
      expect(
        await unknown(
          () async => _clinic({kModAnalyses, kModOrders, kModLabWorkflow}),
        ),
        isTrue,
      );
      // «Цадмир»: модуля нет.
      expect(await unknown(() async => _clinic({kModAnalyses})), isFalse);
      // Документ другой клиники (сессию только что переключили).
      expect(
        await unknown(
          () async =>
              _clinic({kModAnalyses, kModOrders, kModLabWorkflow}, id: 'other'),
        ),
        isFalse,
      );
      expect(await unknown(() async => null), isFalse);
      expect(await unknown(() async => throw StateError('нет связи')), isFalse);
      expect(
        await unknown(
          () => Completer<Clinic?>().future,
          timeout: const Duration(milliseconds: 20),
        ),
        isFalse,
      );
    });

    test('выгрузка: пустой список — без записи', () async {
      final touched = <String>[];
      await _repo(
        labOn: true,
        touched: touched,
      ).logExport(patientIds: const <String?>[], objectId: 'j');
      expect(touched, isEmpty);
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
    test('модуль «Лабораторный процесс», право audit.read', () {
      expect(kRouteModule['/access-log'], kModLabWorkflow);
      const lab = <String>{kModAnalyses, kModLabWorkflow, kModPatients};
      const cadmir = <String>{kModAnalyses, kModPatients, kModAudit};
      expect(
        shellRouteAllowed('/access-log', _user(['audit.read']), lab),
        isTrue,
      );
      expect(shellRouteAllowed('/access-log', _user([]), lab), isFalse);
      // «Цадмир»: модуля нет — раздела нет, даже с правом.
      expect(
        shellRouteAllowed('/access-log', _user(['audit.read']), cadmir),
        isFalse,
      );
      // Документ клиники не загружен — закрыт (не мелькает у «Цадмир»).
      expect(
        shellRouteAllowed('/access-log', _user(['audit.read']), null),
        isFalse,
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
