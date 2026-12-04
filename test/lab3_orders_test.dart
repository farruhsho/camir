import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart' show GradientButton;
import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinic_settings/domain/clinic_settings.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:cadmir/features/lab_work/data/lab_work_providers.dart';
import 'package:cadmir/features/lab_work/domain/lab_queue.dart';
import 'package:cadmir/features/lab_work/domain/lab_search.dart';
import 'package:cadmir/features/lab_work/presentation/lab_collection_tab.dart';
import 'package:cadmir/features/lab_work/presentation/lab_direction_pdf.dart';
import 'package:cadmir/features/lab_work/presentation/lab_work_screen.dart';
import 'package:cadmir/features/orders/data/orders_repository.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/orders/domain/order_collection.dart';
import 'package:cadmir/features/orders/domain/specimen_code.dart';
import 'package:cadmir/features/orders/domain/study_number.dart';
import 'package:cadmir/features/orders/domain/visit_lab_orders.dart';
import 'package:cadmir/features/orders/presentation/reception_lab_orders.dart';
import 'package:cadmir/features/orders/presentation/specimen_label_pdf.dart';
import 'package:cadmir/features/orders/presentation/specimen_style.dart';
import 'package:cadmir/features/payments/data/services_repository.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/referrals/data/referral_kinds_repository.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/referrals/domain/service_lab_link.dart';
import 'package:cadmir/features/referrals/presentation/directions_screen.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'r8_reception_fakes.dart';

// Фаза 3 «Ибн Сина», группа O: назначения из регистрации (P1), взятие
// материала с номером исследования (P2), этикетки, поиск, экран
// «Лаборатория». И главное для живой клиники: у «Цадмир (основная)» (без
// «Лабораторного процесса») — ни одного назначения, ни одного лишнего
// чтения, префикс пробирки CDM- как всегда.

const _server = 'SERVER_TIME';

String _rules() =>
    File('firestore.rules').readAsStringSync().replaceAll('\r\n', '\n');

/// Список строк литерала функции правил `function <name>() { return [...] }`.
List<String> _rulesList(String rules, String fn) {
  final m = RegExp(
    'function $fn\\(\\)\\s*\\{\\s*return\\s*\\[([^\\]]*)\\]',
  ).firstMatch(rules);
  expect(m, isNotNull, reason: 'в правилах нет function $fn()');
  return RegExp(
    r"'([^']+)'",
  ).allMatches(m!.group(1)!).map((x) => x.group(1)!).toList();
}

/// Блок `match /orders/{id} { … }` правил.
String _ordersBlock(String rules) {
  final start = rules.indexOf('match /orders/{id}');
  expect(start, greaterThan(0));
  var depth = 0;
  for (var i = rules.indexOf('{', start + 18); i < rules.length; i++) {
    if (rules[i] == '{') depth++;
    if (rules[i] == '}') {
      depth--;
      if (depth == 0) return rules.substring(start, i + 1);
    }
  }
  fail('блок orders не закрыт');
}

AnalysisType _type(String id, String name, {bool archived = false}) =>
    AnalysisType(
      id: id,
      name: name,
      resultType: kResultQuantitative,
      archived: archived,
    );

const _labUser = AuthUser(
  id: 'u-reg',
  email: 'reg@ibs.kg',
  fullName: 'Регистратор ИБС',
  permissions: <String>[
    'patients.read',
    'patients.create',
    'visits.create',
    'visits.read',
    'visits.update',
    'services.read',
    'orders.read',
    'orders.write',
  ],
);

LabOrder _order({
  String id = 'o1',
  String status = kOrderOrdered,
  String? visitId = 'v1',
  String patientName = 'Асанова Айгуль',
  String patientId = 'p1',
  String name = 'ОАК',
  String day = '2026-12-04',
  int? studyNo,
  int? studyYear,
  String priority = kOrderRoutine,
  DateTime? orderedAt,
}) => LabOrder(
  id: id,
  patientId: patientId,
  patientName: patientName,
  mrn: '000777',
  visitId: visitId,
  kind: kOrderKindAnalysis,
  analysisTypeId: 't-$name',
  analysisTypeName: name,
  status: status,
  day: day,
  studyNo: studyNo,
  studyYear: studyYear,
  priority: priority,
  orderedAt: orderedAt,
);

void main() {
  // ── P1: назначения из посещения ─────────────────────────────────────────
  group('P1: назначения при регистрации посещения', () {
    // Посещение из пяти строк — как у «Ибн Сина».
    const items = <VisitItem>[
      VisitItem(
        serviceId: 's-oak',
        name: 'ОАК',
        price: 300,
        analysisTypeIds: <String>['t-oak'],
      ),
      VisitItem(
        serviceId: 's-glu',
        name: 'Глюкоза',
        price: 200,
        qty: 2,
        analysisTypeIds: <String>['t-glu'],
      ),
      VisitItem(
        serviceId: 's-rheum',
        name: 'Ревмотесты',
        price: 900,
        analysisTypeIds: <String>['t-crp', 't-rf'],
      ),
      VisitItem(serviceId: 's-urea', name: 'Мочевина', price: 250),
      VisitItem(serviceId: 's-cons', name: 'Консультация', price: 800),
    ];
    const catalog = <ServiceItem>[
      ServiceItem(id: 's-oak', name: 'ОАК', price: 300, kind: 'analysis'),
      ServiceItem(id: 's-glu', name: 'Глюкоза', price: 200, kind: 'analysis'),
      ServiceItem(
        id: 's-rheum',
        name: 'Ревмотесты',
        price: 900,
        kind: 'analysis',
      ),
      ServiceItem(id: 's-urea', name: 'Мочевина', price: 250, kind: 'analysis'),
      ServiceItem(
        id: 's-cons',
        name: 'Консультация',
        price: 800,
        kind: 'consultation',
      ),
    ];
    const names = <String, String>{
      't-oak': 'ОАК (панель)',
      't-glu': 'Глюкоза крови',
      't-crp': 'СРБ',
      't-rf': 'Ревматоидный фактор',
    };
    final sources = [
      for (final it in items) LabOrderSource.fromItem(it, catalog),
    ];

    test('5 строк: по одному назначению на вид и на единицу количества', () {
      final plan = planVisitLabOrders(sources, names);
      // ОАК ×1 + Глюкоза ×2 + Ревмотесты (2 вида) ×1 = 5.
      expect(plan.count, 5);
      expect(plan.drafts.map((d) => d.analysisTypeId), <String>[
        't-oak',
        't-glu',
        't-glu',
        't-crp',
        't-rf',
      ]);
      expect(plan.drafts.map((d) => d.serviceId), <String>[
        's-oak',
        's-glu',
        's-glu',
        's-rheum',
        's-rheum',
      ]);
      expect(plan.drafts.first.analysisTypeName, 'ОАК (панель)');
      // Анализ без связи — регистратору словами; консультация — нет.
      expect(plan.unlinkedServices, <String>['Мочевина']);
      expect(plan.missingTypeIds, isEmpty);
      final note = visitLabOrdersNote(plan)!;
      expect(note, contains('назначено анализов: 5'));
      expect(note, contains('Мочевина'));
      expect(note, isNot(contains('Консультация')));
    });

    test('документ назначения — контракт P1 и правила orders', () {
      final plan = planVisitLabOrders(sources, names);
      final doc = visitLabOrderDoc(
        draft: plan.drafts.first,
        visitId: 'v-new',
        clinicId: 'ibs',
        patientId: 'p1',
        patientName: 'Асанова Айгуль',
        mrn: '000777',
        day: '2026-12-04',
        uid: 'u-reg',
        serverTime: _server,
      );
      expect(doc.keys.toSet(), <String>{
        'clinic_id',
        'patient_id',
        'patient_name',
        'mrn',
        'visit_id',
        'kind',
        'analysis_type_id',
        'analysis_type_name',
        'service_id',
        'priority',
        'status',
        'day',
        'ordered_by',
        'ordered_at',
        'created_by',
        'created_at',
      });
      expect(doc['status'], kOrderOrdered);
      expect(doc['visit_id'], 'v-new');
      expect(doc['clinic_id'], 'ibs');
      expect(doc['analysis_type_id'], 't-oak');
      expect(doc['service_id'], 's-oak');
      // Автор и время — вошедший и сервер (labOrderBornOk).
      expect(doc['created_by'], 'u-reg');
      expect(doc['created_at'], _server);
      // Прежний рабочий список «Назначения» сортирует по ordered_at: без
      // поля Firestore исключил бы назначение из выборки молча.
      expect(doc['ordered_at'], _server);
      // Рождается без номера, без взятия и без результата — то, что
      // запрещает правило создания (labOrderKeys + result_id).
      final rules = _rules();
      final forbidden = [..._rulesList(rules, 'labOrderKeys'), 'result_id'];
      expect(doc.keys.toSet().intersection(forbidden.toSet()), isEmpty);
      expect(rules, contains('labOrderBornOk(request.resource.data)'));
    });

    test('услуга без связи с видами анализов — назначений нет, сказано', () {
      final plan = planVisitLabOrders(<LabOrderSource>[
        LabOrderSource.fromService(catalog[3]),
      ], names);
      expect(plan.count, 0);
      expect(plan.unlinkedServices, <String>['Мочевина']);
      expect(visitLabOrdersNote(plan), contains('Без назначения'));
      expect(
        sourcesNeedLab(<LabOrderSource>[
          LabOrderSource.fromService(catalog[3]),
        ]),
        isFalse,
      );
    });

    test('вида нет в справочнике — назначение не выдумывается', () {
      final plan = planVisitLabOrders(<LabOrderSource>[
        const LabOrderSource(
          serviceId: 's-x',
          serviceName: 'Х',
          qty: 1,
          analysisTypeIds: <String>['t-gone', 't-oak'],
          kind: 'analysis',
        ),
      ], names);
      expect(plan.drafts.map((d) => d.analysisTypeId), <String>['t-oak']);
      expect(plan.missingTypeIds, <String>['t-gone']);
      expect(visitLabOrdersNote(plan), contains('нет в справочнике: 1'));
    });

    test('клиника без «Лабораторного процесса»: ничего, даже при связях', () {
      for (final mod in <bool>[true, false]) {
        final d = decideReceptionLabOrders(
          state: LabWorkflowState.off,
          sources: sources,
          ordersModuleOn: mod,
          canWriteOrders: true,
          typeNames: names,
        );
        expect(d.drafts, isNull);
        expect(d.note, isNull);
        expect(d.blocked, isNull);
      }
      // И справочник не читается вовсе.
      expect(
        receptionLabNeedsTypes(
          state: LabWorkflowState.off,
          sources: sources,
          ordersModuleOn: true,
          canWriteOrders: true,
        ),
        isFalse,
      );
    });

    test('модуль неизвестен: без связей — как раньше; со связями — стоп', () {
      final plain = <LabOrderSource>[LabOrderSource.fromService(catalog[4])];
      final d1 = decideReceptionLabOrders(
        state: LabWorkflowState.unknown,
        sources: plain,
        ordersModuleOn: true,
        canWriteOrders: true,
        typeNames: null,
      );
      expect(d1.blocked, isNull);
      expect(d1.drafts, isNull);
      final d2 = decideReceptionLabOrders(
        state: LabWorkflowState.unknown,
        sources: sources,
        ordersModuleOn: true,
        canWriteOrders: true,
        typeNames: null,
      );
      expect(d2.blocked, kLabOrdersStateUnknownText);
    });

    test('лаборатория: модуль «Назначения», право, справочник, предел', () {
      LabOrderDecisionCase c(bool mod, bool perm, Map<String, String>? n) =>
          LabOrderDecisionCase(
            decideReceptionLabOrders(
              state: LabWorkflowState.on,
              sources: sources,
              ordersModuleOn: mod,
              canWriteOrders: perm,
              typeNames: n,
            ),
          );
      final noModule = c(false, true, names).d;
      expect(noModule.drafts, isNull);
      expect(noModule.warn, isTrue);
      expect(noModule.note, contains('модуль «Назначения»'));
      final noPerm = c(true, false, names).d;
      expect(noPerm.drafts, isNull);
      expect(noPerm.note, contains('«Назначения: оформление»'));
      expect(c(true, true, null).d.blocked, kLabOrdersTypesUnavailableText);
      final ok = c(true, true, names).d;
      expect(ok.drafts, hasLength(5));
      expect(ok.warn, isTrue); // Мочевина без связи
      final many = decideReceptionLabOrders(
        state: LabWorkflowState.on,
        sources: const <LabOrderSource>[
          LabOrderSource(
            serviceId: 's',
            serviceName: 'S',
            qty: 51,
            analysisTypeIds: <String>['t-oak', 't-glu'],
          ),
        ],
        ordersModuleOn: true,
        canWriteOrders: true,
        typeNames: names,
      );
      expect(many.blocked, contains('не больше $kVisitLabOrdersMax'));
    });

    test('строка плитки: назначено, взято, отменено; ноль — словами', () {
      expect(
        visitLabOrdersLine(const <LabOrder>[]),
        'Назначений в лабораторию нет',
      );
      expect(
        visitLabOrdersLine(<LabOrder>[
          _order(),
          _order(id: 'o2', status: kOrderCollected),
          _order(id: 'o3', status: kOrderCancelled),
        ]),
        'В лабораторию назначено анализов: 2 · материал взят: 1 · отменено: 1',
      );
      expect(receptionLabOrdersLine(null, 'v1'), isNull);
      // Плитки «Цадмир» назначений не читают вовсе.
      expect(
        receptionShowsLabOrders(
          labOn: false,
          ordersModuleOn: true,
          canReadOrders: true,
        ),
        isFalse,
      );
      expect(
        receptionShowsLabOrders(
          labOn: true,
          ordersModuleOn: true,
          canReadOrders: false,
        ),
        isFalse,
      );
      expect(
        receptionLabOrdersLine(const AsyncValue.loading(), 'v1'),
        contains('загрузка'),
      );
      expect(
        receptionLabOrdersLine(AsyncValue.error('x', StackTrace.empty), 'v1'),
        'Назначения в лабораторию не прочитаны',
      );
    });
  });

  // ── P2: взятие материала ────────────────────────────────────────────────
  group('P2: транзакция взятия материала против контракта правил', () {
    Map<String, dynamic> orderDoc({
      String status = kOrderOrdered,
      String clinic = 'ibs',
      Object? studyNo,
    }) => <String, dynamic>{
      'clinic_id': clinic,
      'patient_id': 'p1',
      'patient_name': 'Асанова Айгуль',
      'visit_id': 'v1',
      'analysis_type_id': 't-oak',
      'analysis_type_name': 'ОАК',
      'status': status,
      'day': '2026-12-04',
      'study_no': ?studyNo,
      if (studyNo != null) 'study_year': 2026,
    };

    CollectionTxOutcome plan({
      Map<String, dynamic>? order,
      Map<String, dynamic>? counter,
      Map<String, dynamic>? staff = const {'full_name': '  Лаборант Л.  '},
    }) => planOrderCollection(
      orderId: 'o1',
      orderData: order,
      counterData: counter,
      staffData: staff,
      clinicId: 'ibs',
      uid: 'u-lab',
      year: 2026,
      serverTime: _server,
    );

    test('первое исследование года: счётчик создаётся с 1', () {
      final w = plan(order: orderDoc()).writes!;
      expect(w.counterDocId, 'ibs__lab-2026');
      // last_order_id — кому выдан номер: правила сверяют его с назначением
      // пакета, иначе один шаг счётчика нумеровал бы два назначения.
      expect(w.counterData, <String, dynamic>{'seq': 1, 'last_order_id': 'o1'});
      expect(w.studyNo, 1);
      expect(w.studyYear, 2026);
    });

    test('номер — ровно следующий; запись — ровно контракт P2', () {
      final w = plan(order: orderDoc(), counter: {'seq': 41}).writes!;
      expect(w.counterData['seq'], 42);
      expect(w.orderUpdate, <String, dynamic>{
        'status': kOrderCollected,
        'study_no': 42,
        'study_year': 2026,
        'collected_at': _server,
        'collected_by': 'u-lab',
        // ФИО — из профиля, обрезанное (правило сравнивает с trim()).
        'collected_by_name': 'Лаборант Л.',
        'clinic_id': 'ibs',
        'updated_by': 'u-lab',
        'updated_at': _server,
      });
    });

    test('запись взятия проходит ветку лаборатории правил orders', () {
      final rules = _rules();
      final block = _ordersBlock(rules);
      final keys = plan(order: orderDoc()).writes!.orderUpdate.keys.toSet();
      // labCollectOk требует все ключи номера и взятия.
      expect(keys, containsAll(_rulesList(rules, 'labOrderKeys')));
      // Списки закреплённых ключей веток update: в ветке лаборатории
      // (без study_no в списке) запись взятия ничего закреплённого не
      // трогает; в ветке «Цадмир» номер закреплён — туда она не пройдёт.
      final pinned = [
        for (final m in RegExp(
          r'touched\(\)\.hasAny\(\[([^\]]*)\]',
        ).allMatches(block))
          RegExp(
            r"'([^']+)'",
          ).allMatches(m.group(1)!).map((x) => x.group(1)!).toSet(),
      ];
      final lab = pinned.where((p) => !p.contains('study_no')).toList();
      expect(lab, isNotEmpty, reason: 'нет ветки update лаборатории');
      for (final p in lab) {
        expect(keys.intersection(p), isEmpty, reason: '$p');
      }
      expect(pinned.any((p) => p.contains('study_no')), isTrue);
      // Счётчик — того вида, что пускают правила счётчиков.
      expect(rules, contains("matches('lab-[0-9]{4}')"));
      expect(
        RegExp(
          r'^lab-[0-9]{4}$',
        ).hasMatch(labCounterDocId('ibs', 2026).split('__')[1]),
        isTrue,
      );
    });

    test(
      'уже взято другим местом / уже с номером — второй номер не даётся',
      () {
        expect(
          plan(order: orderDoc(status: kOrderCollected)).refusal,
          contains('второй номер не присваивается'),
        );
        expect(
          plan(order: orderDoc(studyNo: 7)).refusal,
          contains('уже присвоен'),
        );
      },
    );

    test('нет назначения или оно чужое — одинаково «не найдено»', () {
      expect(plan(order: null).refusal, 'Назначение не найдено.');
      expect(
        plan(order: orderDoc(clinic: 'default')).refusal,
        'Назначение не найдено.',
      );
    });

    test('счётчик повреждён — номер не выдумывается', () {
      for (final bad in <Object?>['41', -1, 4.5, null]) {
        expect(
          plan(order: orderDoc(), counter: {'seq': bad}).refusal,
          contains('повреждён'),
          reason: '$bad',
        );
      }
    });

    test('без ФИО в профиле — материал не отмечается', () {
      expect(
        plan(order: orderDoc(), staff: const {'full_name': '  '}).refusal,
        contains('нет ФИО'),
      );
      expect(plan(order: orderDoc(), staff: null).refusal, contains('нет ФИО'));
    });

    test('год номера — по Бишкеку: 31.12 19:00 UTC — уже следующий год', () {
      expect(studyYearFor(DateTime.utc(2026, 12, 31, 19)), 2027);
      expect(studyYearFor(DateTime.utc(2026, 12, 31, 17)), 2026);
    });
  });

  // ── Номер исследования ─────────────────────────────────────────────────
  group('номер исследования: формат', () {
    test('с коротким кодом клиники', () {
      expect(formatStudyNo('IBS', 2026, 123), 'IBS-26-000123');
      expect(formatStudyNo('IBS', 2031, 1), 'IBS-31-000001');
    });

    test('без кода — «ЛАБ», а не id клиники', () {
      for (final code in <String?>[null, '', '  ', 'ibs', 'TOOLONGX', 'И-1']) {
        final n = formatStudyNo(code, 2026, 5);
        expect(n, 'ЛАБ-26-000005', reason: '$code');
        expect(n, isNot(contains('default')));
        expect(n, isNot(contains('Buz3jDs7G3rgQCFfwTbA')));
      }
    });

    test('разбор номера: полный, без кода, голый — с годом по умолчанию', () {
      final a = parseStudyNoQuery('IBS-26-000123', currentYear: 2026)!;
      expect((a.year, a.seq, a.yearAssumed), (2026, 123, false));
      final b = parseStudyNoQuery('ЛАБ-25-7', currentYear: 2026)!;
      expect((b.year, b.seq), (2025, 7));
      final c = parseStudyNoQuery('2026-42', currentYear: 2026)!;
      expect((c.year, c.seq), (2026, 42));
      final d = parseStudyNoQuery(' 123 ', currentYear: 2026)!;
      expect((d.year, d.seq, d.yearAssumed), (2026, 123, true));
      expect(parseStudyNoQuery('0', currentYear: 2026), isNull);
      expect(parseStudyNoQuery('Иванов', currentYear: 2026), isNull);
      expect(parseStudyNoQuery('', currentYear: 2026), isNull);
    });

    test('LabOrder читает номер только целыми', () {
      final o = LabOrder.fromMap(<String, dynamic>{
        'id': 'o1',
        'patient_id': 'p1',
        'analysis_type_name': 'ОАК',
        'status': kOrderCollected,
        'study_no': 12,
        'study_year': 2026,
        'collected_by_name': 'Лаборант',
      });
      expect(o.hasStudyNo, isTrue);
      expect(o.studyNo, 12);
      final bad = LabOrder.fromMap(<String, dynamic>{
        'id': 'o1',
        'study_no': '12',
        'study_year': 2026.5,
      });
      expect(bad.hasStudyNo, isFalse);
      expect(bad.studyNo, isNull);
    });
  });

  // ── Оплата: взятие только у оплаченного ─────────────────────────────────
  group('оплата приёма: взятие только у оплаченного', () {
    Visit visit(String status) => Visit(
      id: 'v1',
      patientId: 'p1',
      mrn: '000777',
      patientName: 'Асанова Айгуль',
      birthYear: 1980,
      status: status,
      queueNumber: 1,
      day: '2026-12-04',
    );

    test('состояния и слова', () {
      CollectGate g(Visit? v, {bool pay = true, String? vid = 'v1'}) =>
          collectGateFor(
            paymentsOn: pay,
            visitId: vid,
            visit: v,
            visitLoaded: v != null,
          );
      expect(g(visit(kVisitPaid)), CollectGate.paid);
      expect(g(visit(kVisitDone)), CollectGate.paid);
      expect(g(visit(kVisitAwaitingPayment)), CollectGate.unpaid);
      expect(g(visit(kVisitCancelled)), CollectGate.closed);
      expect(g(visit(kVisitNoShow)), CollectGate.closed);
      expect(g(null), CollectGate.unknown);
      expect(g(null, vid: null), CollectGate.noVisit);
      expect(g(visit(kVisitAwaitingPayment), pay: false), CollectGate.noCash);
      expect(
        collectGateText(CollectGate.unpaid),
        'не оплачено — взятие недоступно',
      );
      expect(collectAllowed(CollectGate.unpaid), isFalse);
      expect(collectAllowed(CollectGate.closed), isFalse);
      expect(collectAllowed(CollectGate.noVisit), isFalse);
      expect(collectAllowed(CollectGate.paid), isTrue);
      expect(collectAllowed(CollectGate.noCash), isTrue);
    });

    testWidgets('вкладка: неоплаченный — словами и без кнопки; '
        'оплаченный — «Взять материал» и «взять все»', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final worklist = OrdersWorklist(
        orders: <LabOrder>[
          _order(id: 'o-paid-1', visitId: 'v-paid', name: 'ОАК'),
          _order(id: 'o-paid-2', visitId: 'v-paid', name: 'Глюкоза'),
          _order(
            id: 'o-unpaid',
            visitId: 'v-unpaid',
            patientId: 'p2',
            patientName: 'Бекова Бермет',
          ),
        ],
        truncated: false,
      );
      Visit v(String id, String status) => Visit(
        id: id,
        patientId: 'p',
        mrn: '1',
        patientName: 'x',
        birthYear: 1990,
        status: status,
        queueNumber: 1,
        day: '2026-12-04',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            authControllerProvider.overrideWith(() => FakeAuth(_labTech)),
            currentClinicProvider.overrideWith(
              (ref) => Stream<Clinic?>.value(_ibs()),
            ),
            labQueueProvider.overrideWith(
              (ref, key) => Stream<OrdersWorklist>.value(worklist),
            ),
            labVisitProvider.overrideWith(
              (ref, id) => Stream<Visit?>.value(
                v(id, id == 'v-paid' ? kVisitPaid : kVisitAwaitingPayment),
              ),
            ),
            specimenStyleProvider.overrideWithValue(_ibsStyle),
          ],
          child: const MaterialApp(home: Scaffold(body: LabCollectionTab())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('не оплачено — взятие недоступно'), findsOneWidget);
      expect(find.text('оплачено'), findsOneWidget);
      expect(find.byKey(const Key('lab-collect-o-unpaid')), findsNothing);
      expect(find.byKey(const Key('lab-collect-o-paid-1')), findsOneWidget);
      expect(find.byKey(const Key('lab-collect-o-paid-2')), findsOneWidget);
      expect(find.text('Взять все анализы пациента (2)'), findsOneWidget);
      expect(find.text('Пациентов: 2 · назначений: 3'), findsOneWidget);
    });
  });

  // ── Этикетки и префикс ─────────────────────────────────────────────────
  group('этикетки: номер исследования, код пробирки, дата', () {
    test('«Цадмир» — как всегда: без номера исследования', () {
      final lines = specimenLabelLines(_order(id: 'abcdefghijkl'));
      expect(lines, <String>[
        'Асанова Айгуль',
        '№ 000777   04.12.2026',
        'ОАК',
        'GHIJKL',
      ]);
      expect(lines.join('|'), isNot(contains('Иссл.')));
    });

    test('лаборатория — номер исследования второй строкой', () {
      final lines = specimenLabelLines(
        _order(id: 'abcdefghijkl', studyNo: 123, studyYear: 2026),
        style: _ibsStyle,
      );
      expect(lines[1], 'Иссл. IBS-26-000123');
      expect(lines, contains('ОАК'));
      expect(lines, contains('№ 000777   04.12.2026'));
      final none = specimenLabelLines(_order(), style: _ibsStyle);
      expect(none[1], '№ исследования не присвоен');
    });

    test('стиль клиники: «Цадмир» — CDM-; лаборатория — код или LAB-', () {
      final off = specimenStyleFor(
        state: LabWorkflowState.off,
        settings: const AsyncValue.data(null),
        sessionClinicId: 'default',
      )!;
      expect(off.prefix, 'CDM-');
      expect(off.studyNumbers, isFalse);
      final on = specimenStyleFor(
        state: LabWorkflowState.on,
        settings: const AsyncValue.data(
          ClinicSettings(clinicId: 'ibs', shortCode: 'IBS'),
        ),
        sessionClinicId: 'ibs',
      )!;
      expect((on.prefix, on.studyNumbers, on.shortCode), ('IBS-', true, 'IBS'));
      final noCode = specimenStyleFor(
        state: LabWorkflowState.on,
        settings: const AsyncValue.data(null),
        sessionClinicId: 'ibs',
      )!;
      expect(noCode.prefix, kLabSpecimenFallbackPrefix);
      // Неизвестно — печатать нельзя, а не «LAB-» наугад.
      expect(
        specimenStyleFor(
          state: LabWorkflowState.on,
          settings: const AsyncValue.loading(),
          sessionClinicId: 'ibs',
        ),
        isNull,
      );
      expect(
        specimenStyleFor(
          state: LabWorkflowState.unknown,
          settings: const AsyncValue.data(null),
          sessionClinicId: 'ibs',
        ),
        isNull,
      );
      expect(
        specimenStyleFor(
          state: LabWorkflowState.on,
          settings: const AsyncValue.data(
            ClinicSettings(clinicId: 'default', shortCode: 'CDM'),
          ),
          sessionClinicId: 'ibs',
        ),
        isNull,
      );
    });

    test('префикс пробирки «Цадмир» не меняется', () {
      expect(specimenPrefixFor(labWorkflow: false, shortCode: 'IBS'), 'CDM-');
      expect(specimenPrefixFor(labWorkflow: false), kSpecimenPrefix);
      expect(kSpecimenPrefix, 'CDM-');
      expect(specimenCodeWith(kSpecimenPrefix, 'abc'), specimenCode('abc'));
      const style = SpecimenLabelStyle();
      expect(specimenScanPrefixes(style), <String>['CDM-']);
      expect(
        parseClinicSpecimen('CDM-abc', specimenScanPrefixes(style)),
        'abc',
      );
      expect(
        parseClinicSpecimen('IBS-abc', specimenScanPrefixes(style)),
        isNull,
      );
    });

    test('лаборатория узнаёт свои пробирки, а не «CDM-»', () {
      final p = specimenScanPrefixes(_ibsStyle);
      expect(p, <String>['IBS-', 'LAB-']);
      expect(parseClinicSpecimen('ibs-AbC123', p), 'AbC123');
      expect(parseClinicSpecimen('LAB-AbC123', p), 'AbC123');
      expect(parseClinicSpecimen('CDM-AbC123', p), isNull);
    });

    test('направление: номер у каждого анализа, нет номера — словами', () {
      final g = groupOrdersByVisit(<LabOrder>[
        _order(id: 'a', status: kOrderCollected, studyNo: 3, studyYear: 2026),
        _order(id: 'b', name: 'Глюкоза'),
      ]).single;
      final rows = labDirectionRows(g, _ibsStyle);
      expect(rows.map((r) => r.studyNo), <String>[
        'IBS-26-000003',
        '№ исследования не присвоен',
      ]);
      expect(labDirectionCollectors(g), 'не отмечено');
    });
  });

  // ── Поиск ──────────────────────────────────────────────────────────────
  group('поиск по номеру исследования и коду пробирки', () {
    const prefixes = <String>['IBS-', 'LAB-'];
    LabSearchQuery q(String raw) =>
        classifyLabSearch(raw, tubePrefixes: prefixes, currentYear: 2026);

    test('номер с этикетки и голый номер', () {
      final a = q('IBS-26-000123') as LabSearchStudy;
      expect(
        (a.query.year, a.query.seq, a.query.yearAssumed),
        (2026, 123, false),
      );
      final b = q('123') as LabSearchStudy;
      expect(b.query.yearAssumed, isTrue);
      // Голый номер — сказано, где искали.
      expect(
        labSearchNotFoundText(b),
        contains('Искали только в номерах 2026'),
      );
      expect(labSearchNotFoundText(a), isNot(contains('Искали только')));
    });

    test('код пробирки со сканера', () {
      final t = q('IBS-Xk29fLm4QaBc12De34') as LabSearchTube;
      expect(t.orderId, 'Xk29fLm4QaBc12De34');
      expect(q('LAB-Xk29fLm4QaBc12De34'), isA<LabSearchTube>());
    });

    test('чужой код и мусор — словами, а не «не найдено»', () {
      expect(q('CDM-Xk29fLm4QaBc12De34'), isA<LabSearchInvalid>());
      expect(q('4601234567890'), isA<LabSearchInvalid>());
      expect(q(''), isA<LabSearchInvalid>());
      expect((q('CDM-abc') as LabSearchInvalid).message, contains('IBS-'));
    });
  });

  // ── Группы и итог взятия ────────────────────────────────────────────────
  group('рабочий список: группы по посещению, итог «взять все»', () {
    test('срочные сверху, затем сегодняшние, затем по времени записи', () {
      final groups = groupOrdersByVisit(<LabOrder>[
        _order(id: 'old', visitId: 'v-old', day: '2026-12-03'),
        _order(
          id: 'late',
          visitId: 'v-late',
          orderedAt: DateTime.utc(2026, 12, 4, 5),
        ),
        _order(
          id: 'early',
          visitId: 'v-early',
          orderedAt: DateTime.utc(2026, 12, 4, 3),
        ),
        _order(
          id: 'cito',
          visitId: 'v-cito',
          day: '2026-12-02',
          priority: kOrderCito,
        ),
        _order(id: 'early-2', visitId: 'v-early'),
      ]);
      expect(groups.map((g) => g.visitId), <String?>[
        'v-cito',
        'v-early',
        'v-late',
        'v-old',
      ]);
      expect(groups[1].orders, hasLength(2));
    });

    test('частичный сбой — «взято 3 из 5» и причина у каждого', () {
      final r = BatchCollectReport(
        total: 5,
        done: <LabOrder>[_order(), _order(), _order()],
        failed: <({LabOrder order, String reason})>[
          (order: _order(name: 'Коагулограмма'), reason: 'приём не оплачен'),
        ],
      );
      final t = batchCollectText(r);
      expect(t, contains('Материал взят: 3 из 5.'));
      expect(t, contains('«Коагулограмма» — приём не оплачен'));
      expect(t, contains('Не обработано (остановлено): 1.'));
      expect(
        batchCollectText(
          BatchCollectReport(total: 2, done: [_order(), _order()], failed: []),
        ),
        'Материал взят по всем анализам пациента: 2.',
      );
    });

    test('период — бишкекские дни до сегодня включительно', () {
      final r = labPeriodRange(
        LabPeriod.week,
        now: DateTime.utc(2026, 12, 4, 20), // в Бишкеке уже 05.12
      );
      expect((r.fromIso, r.toIso), ('2026-11-29', '2026-12-05'));
      expect(
        labPeriodRange(
          LabPeriod.today,
          now: DateTime.utc(2026, 12, 4),
        ).isSingleDay,
        isTrue,
      );
    });
  });

  // ── Экран «Лаборатория» ────────────────────────────────────────────────
  group('экран «Лаборатория»: вкладки по правам', () {
    test('лаборант — без «Утверждения»; заведующий с явным правом — с ним', () {
      List<String> tabs(AuthUser u) => [
        for (final t in labWorkTabsFor(u)) t.label,
      ];
      expect(tabs(_labTech), <String>[
        'Взятие материала',
        'Результаты',
        'Выданные бланки',
      ]);
      expect(
        tabs(
          _labTech.copyWith(
            permissions: <String>[..._labTech.permissions, 'analyses.approve'],
          ),
        ),
        contains('Утверждение'),
      );
      // Супер-админ без явного кода не утверждает — и вкладки не видит.
      const superUser = AuthUser(
        id: 's',
        email: 's@x',
        fullName: 'Супер',
        isSuperuser: true,
      );
      expect(tabs(superUser), isNot(contains('Утверждение')));
      expect(labWorkTabsFor(null), isEmpty);
    });
  });

  // ── Регистратура: назначения в пакете посещения ─────────────────────────
  group('Регистратура: назначения уходят с посещением', () {
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
    useClinicScope();

    const services = <ServiceItem>[
      ServiceItem(
        id: 's-oak',
        name: 'ОАК',
        price: 300,
        referral: 'lab',
        kind: 'analysis',
        analysisTypeIds: <String>['t-oak'],
      ),
      ServiceItem(
        id: 's-coag',
        name: 'Коагулограмма',
        price: 500,
        referral: 'lab',
        kind: 'analysis',
        analysisTypeIds: <String>['t-pt', 't-inr'],
      ),
      ServiceItem(
        id: 's-urea',
        name: 'Мочевина',
        price: 250,
        referral: 'lab',
        kind: 'analysis',
      ),
    ];
    const lab = ReferralKind(id: 'c1__lab', key: 'lab', name: 'Анализы');
    final types = <AnalysisType>[
      _type('t-oak', 'ОАК (панель)'),
      _type('t-pt', 'Протромбиновое время'),
      _type('t-inr', 'МНО'),
    ];

    // Посещение в очереди дня — на его плитке строка о назначениях.
    const queued = Visit(
      id: 'v-q',
      patientId: 'p-q',
      mrn: '000100',
      patientName: 'Очередной Пациент',
      birthYear: 1990,
      status: kVisitAwaitingPayment,
      queueNumber: 3,
      day: '2026-12-04',
    );

    Widget app(Clinic clinic, FakeVisits visits) => receptionApp(
      user: _labUser,
      clinic: clinic,
      visits: visits,
      payments: FakePayments(),
      kinds: const <ReferralKind>[lab],
      services: services,
      queue: const <Visit>[queued],
      extraOverrides: <Override>[
        analysisTypesProvider.overrideWith((ref) async => types),
        todayLabOrdersByVisitProvider.overrideWith(
          (ref) => Stream<Map<String, List<LabOrder>>>.value(
            const <String, List<LabOrder>>{},
          ),
        ),
      ],
    );

    Future<void> register(WidgetTester tester) async {
      for (final id in <String>['s-oak', 's-coag', 's-urea']) {
        final f = find.byKey(Key('service-pick-$id'));
        await tester.ensureVisible(f);
        await tester.tap(f);
        await tester.pumpAndSettle();
      }
      final btn = find.byType(GradientButton);
      await tester.ensureVisible(btn);
      await tester.tap(btn);
      await tester.pumpAndSettle();
    }

    testWidgets('«Ибн Сина»: 3 назначения тем же вызовом, что посещение; '
        'анализ без связи — словами', (tester) async {
      tester.view.physicalSize = const Size(1400, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final visits = FakeVisits();
      await tester.pumpWidget(
        app(
          testClinic(
            modules: kAllModules.toSet(),
            receptionPayment: kReceptionPayCashier,
          ),
          visits,
        ),
      );
      await tester.pumpAndSettle();
      await register(tester);
      final created = visits.created.single;
      final drafts = created['lab_orders']! as List<LabOrderDraft>;
      expect(drafts.map((d) => d.analysisTypeName), <String>[
        'ОАК (панель)',
        'Протромбиновое время',
        'МНО',
      ]);
      expect(drafts.map((d) => d.serviceId), <String>[
        's-oak',
        's-coag',
        's-coag',
      ]);
      final note = tester.widget<Text>(
        find.byKey(const Key('reception-lab-note')),
      );
      expect(note.data, contains('В лабораторию назначено анализов: 3'));
      expect(note.data, contains('Мочевина'));
      // Плитка посещения говорит о назначениях словами.
      final pill = find.byKey(const Key('visit-tile-lab-orders'));
      expect(pill, findsOneWidget);
      expect(
        find.descendant(
          of: pill,
          matching: find.text('Назначений в лабораторию нет'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('«Цадмир» (без модуля): назначений нет даже у связанных '
        'услуг, слов о лаборатории нет', (tester) async {
      tester.view.physicalSize = const Size(1400, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final visits = FakeVisits();
      await tester.pumpWidget(
        app(
          testClinic(
            modules: kAllModules.toSet()..remove(kModLabWorkflow),
            receptionPayment: kReceptionPayCashier,
          ),
          visits,
        ),
      );
      await tester.pumpAndSettle();
      await register(tester);
      final created = visits.created.single;
      expect(created['lab_orders'], isNull);
      expect(find.byKey(const Key('reception-lab-note')), findsNothing);
      // Плитка — прежняя: ни строки, ни чтения назначений.
      expect(find.byKey(const Key('visit-tile-lab-orders')), findsNothing);
    });
  });

  // ── «Направления и услуги»: связь услуги с видами анализов ─────────────
  group('«Направления и услуги»: связь с видами анализов', () {
    useClinicScope();
    const services = <ServiceItem>[
      ServiceItem(
        id: 's-oak',
        name: 'ОАК',
        price: 300,
        referral: 'lab',
        kind: 'analysis',
        analysisTypeIds: <String>['t-oak', 't-gone'],
      ),
      ServiceItem(
        id: 's-urea',
        name: 'Мочевина',
        price: 250,
        referral: 'lab',
        kind: 'analysis',
      ),
      ServiceItem(
        id: 's-cons',
        name: 'Консультация',
        price: 800,
        referral: 'lab',
        kind: 'consultation',
      ),
    ];
    const lab = ReferralKind(id: 'c1__lab', key: 'lab', name: 'Анализы');

    Widget app(Set<String> modules) => ProviderScope(
      overrides: <Override>[
        authControllerProvider.overrideWith(() => FakeAuth(_admin)),
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(testClinic(modules: modules)),
        ),
        allReferralKindsProvider.overrideWith(
          (ref) async => const ReferralKindsLoad(
            kinds: <ReferralKind>[lab],
            standardFallback: false,
          ),
        ),
        allServicesProvider.overrideWith((ref) async => services),
        analysisTypesProvider.overrideWith(
          (ref) async => <AnalysisType>[
            _type('t-oak', 'ОАК (панель)'),
            _type('t-old', 'Старый вид', archived: true),
          ],
        ),
      ],
      child: const MaterialApp(home: DirectionsScreen()),
    );

    testWidgets('лаборатория: связанные виды названы, пропавший — словами, '
        'анализ без связи — предупреждение', (tester) async {
      tester.view.physicalSize = const Size(1200, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(kAllModules.toSet()));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const Key('service-lab-line-s-oak')))
            .data,
        'Анализы: ОАК (панель), вид не найден в справочнике',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const Key('service-lab-line-s-urea')))
            .data,
        kServiceNoLabLinkNote,
      );
      expect(find.byKey(const Key('service-lab-line-s-cons')), findsNothing);
    });

    testWidgets('«Цадмир»: строк связи нет, справочник анализов не нужен', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        app(kAllModules.toSet()..remove(kModLabWorkflow)),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('service-lab-line-s-oak')), findsNothing);
      expect(find.byKey(const Key('service-lab-line-s-urea')), findsNothing);
    });

    test('выбор видов — только для выбора, с поиском', () {
      final all = <AnalysisType>[
        _type('a', 'ОАК'),
        _type('b', 'Глюкоза крови'),
        _type('c', 'Старый', archived: true),
      ];
      expect(pickerAnalysisTypes(all, '').map((t) => t.id), <String>['b', 'a']);
      expect(pickerAnalysisTypes(all, 'глюк').map((t) => t.id), <String>['b']);
      expect(pickerAnalysisTypes(all, 'стар'), isEmpty);
      expect(
        linkedTypeLabel('c', {for (final t in all) t.id: t}),
        'Старый (в архиве)',
      );
    });
  });

  // ── Сторожа ────────────────────────────────────────────────────────────
  group('сторожа фазы 3 (O)', () {
    test('каждая запись посещения из lib передаёт назначения (labOrders)', () {
      expect(visitCreateCallsWithoutLabOrders(), isEmpty);
    });

    test('сторож записи посещения видит то, что охраняет', () {
      const bad = '''
  Future<void> f(WidgetRef ref) async {
    await ref.read(visitRepositoryProvider).create(
          mrn: '1',
          patientName: 'x',
          birthYear: 1,
        );
  }
''';
      const good = '''
  Future<void> f(WidgetRef ref) async {
    await ref.read(visitRepositoryProvider).create(
          mrn: '1',
          labOrders: lab.drafts,
        );
  }
''';
      expect(
        visitCreateCallsWithoutLabOrdersIn(<String, String>{'bad.dart': bad}),
        <String>['bad.dart'],
      );
      expect(
        visitCreateCallsWithoutLabOrdersIn(<String, String>{'good.dart': good}),
        isEmpty,
      );
    });

    test('«материал взят» пишет только транзакция взятия', () {
      expect(collectedWritersOutsideCollection(), isEmpty);
    });

    test('сторож «материал взят» видит то, что охраняет', () {
      expect(
        collectedWritersIn(<String, String>{
          'x.dart': "tx.update(ref, {'status': kOrderCollected});",
          'y.dart':
              "batch.update(ref, <String, dynamic>{'status': 'collected'});",
          'z.dart': "final s = kOrderCollected;",
          // Журнал действий и назначение, собранное в памяти, — не запись.
          'v.dart': "logAudit(changes: {'status': kOrderCollected});",
          'w.dart':
              "final o = LabOrder.fromMap(<String, dynamic>{'status': kOrderCollected});",
        }),
        <String>['x.dart', 'y.dart'],
      );
    });
  });
}

/// Помощник для таблицы решений.
class LabOrderDecisionCase {
  LabOrderDecisionCase(this.d);
  final ReceptionLabDecision d;
}

const _labTech = AuthUser(
  id: 'u-lab',
  email: 'lab@ibs.kg',
  fullName: 'Лаборант',
  permissions: <String>[
    'analyses.read',
    'analyses.write',
    'patients.read',
    'visits.read',
    'orders.read',
    'orders.write',
  ],
);

const _admin = AuthUser(
  id: 'u-adm',
  email: 'a@ibs.kg',
  fullName: 'Админ',
  isSuperuser: true,
);

const _ibsStyle = SpecimenLabelStyle(
  prefix: 'IBS-',
  studyNumbers: true,
  shortCode: 'IBS',
);

Clinic _ibs() => Clinic(
  id: kClinicId,
  name: 'Ибн Сина',
  type: 'laboratory',
  subtitle: 'Лаборатория',
  modules: kAllModules.toSet(),
);

// ── Сторожа: разбор исходников ────────────────────────────────────────────

Map<String, String> _libSources() => <String, String>{
  for (final f in Directory('lib').listSync(recursive: true))
    if (f is File && f.path.endsWith('.dart'))
      f.path.replaceAll('\\', '/'): f.readAsStringSync(),
};

/// Вызовы записи посещения (`visitRepositoryProvider).create(`) без
/// `labOrders:` — путь регистрации, который забыл назначения в лабораторию.
///
/// ЗАЧЕМ. Назначения уходят ТЕМ ЖЕ пакетом, что посещение (P1). Второй путь
/// записи посещения (например, «новое посещение» из журнала), написанный
/// без них, молча оставил бы лабораторию без назначений — у «Цадмир» это
/// незаметно, у «Ибн Сина» пациент оплатил бы анализы, которых лаборатория
/// не увидит.
List<String> visitCreateCallsWithoutLabOrders() =>
    visitCreateCallsWithoutLabOrdersIn(_libSources());

List<String> visitCreateCallsWithoutLabOrdersIn(Map<String, String> files) {
  final out = <String>[];
  final call = RegExp(r'visitRepositoryProvider\)\s*\.create\(');
  for (final e in files.entries) {
    for (final m in call.allMatches(e.value)) {
      final args = _parenBody(e.value, m.end - 1);
      if (!args.contains('labOrders:')) out.add(e.key);
    }
  }
  return out;
}

String _parenBody(String src, int open) {
  var depth = 0;
  for (var i = open; i < src.length; i++) {
    if (src[i] == '(') depth++;
    if (src[i] == ')') {
      depth--;
      if (depth == 0) return src.substring(open, i + 1);
    }
  }
  return src.substring(open);
}

/// Файлы lib, которые пишут статус «материал взят» не транзакцией взятия.
///
/// ЗАЧЕМ. В клинике-лаборатории материал берут только с номером
/// исследования (P2): запись `'status': kOrderCollected` мимо
/// `planOrderCollection` давала бы пробирку без номера, а правила — отказ
/// «недостаточно прав» без объяснения. Прежний путь «Цадмир» идёт через
/// `_move(…, kOrderCollected, …)` в репозитории назначений и сюда не
/// попадает.
List<String> collectedWritersOutsideCollection() {
  final found = collectedWritersIn(_libSources());
  return found
      .where(
        (f) => !f.endsWith('lib/features/orders/domain/order_collection.dart'),
      )
      .toList();
}

List<String> collectedWritersIn(Map<String, String> files) {
  final re = RegExp(
    r"""['"]status['"]\s*:\s*(kOrderCollected|['"]collected['"])""",
  );
  return <String>[
    for (final e in files.entries)
      if (re
          .allMatches(e.value)
          .any((m) => !_notWrites.contains(_enclosingCall(e.value, m.start))))
        e.key,
  ];
}

/// Вызовы, внутри которых «статус: материал взят» — не запись назначения:
/// назначение, собранное в памяти, и запись журнала действий.
const Set<String> _notWrites = <String>{'LabOrder.fromMap', 'logAudit'};

/// Имя вызова, внутри скобок которого стоит позиция [at] (`LabOrder.fromMap`
/// у назначения, собранного в памяти, — это не запись в базу).
String _enclosingCall(String src, int at) {
  var depth = 0;
  for (var i = at; i >= 0; i--) {
    final c = src[i];
    if (c == ')') depth++;
    if (c == '(') {
      if (depth == 0) {
        final m = RegExp(r'([\w.]+)\s*$').firstMatch(src.substring(0, i));
        return m?.group(1) ?? '';
      }
      depth--;
    }
  }
  return '';
}
