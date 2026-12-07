import 'dart:io';

import 'package:cadmir/core/pdf/document_number.dart'
    show kLabIssueKind, kLabReprintKind;
import 'package:cadmir/features/analyses/data/analyses_repository.dart'
    show resultStepDeniedText;
import 'package:cadmir/features/analyses/domain/result_status.dart'
    show ResultStep;
import 'package:cadmir/features/lab_docs/domain/lab_issue_record.dart';
import 'package:cadmir/features/lab_work/domain/lab_queue.dart';
import 'package:cadmir/features/lab_work/presentation/lab_direction_pdf.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/orders/domain/order_collection.dart';
import 'package:cadmir/features/orders/domain/study_number.dart';
import 'package:cadmir/features/referrals/domain/service_lab_link.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart'
    show kPermissionLabels;
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_test/flutter_test.dart';

/// Дефекты, найденные проверкой интеграции фазы 3 «Ибн Сина» в коде групп
/// O и D, — каждый тестом, который краснеет на прежнем поведении.
LabOrder _order(
  String id, {
  String status = kOrderCollected,
  String? visitId = 'v1',
  int? studyNo,
}) => LabOrder(
  id: id,
  patientId: 'p1',
  patientName: 'Асанова Айгуль',
  visitId: visitId,
  kind: kOrderKindAnalysis,
  analysisTypeName: 'Анализ $id',
  status: status,
  day: '2026-12-04',
  studyNo: studyNo,
  studyYear: studyNo == null ? null : 2026,
);

LabVisitGroup _group(List<LabOrder> orders, {String? visitId = 'v1'}) =>
    LabVisitGroup(
      key: visitId == null ? 'p:p1:2026-12-04' : 'v:$visitId',
      visitId: visitId,
      patientId: 'p1',
      patientName: 'Асанова Айгуль',
      mrn: '000777',
      day: '2026-12-04',
      orders: orders,
    );

void main() {
  group('Услуга ↔ виды анализов: предел правил', () {
    test('kServiceAnalysisTypesMax — ровно число в serviceFieldsOk', () {
      final rules = File('firestore.rules').readAsStringSync();
      final m = RegExp(
        r'd\.analysis_type_ids\.size\(\) <= (\d+)',
      ).firstMatch(rules);
      expect(m, isNotNull, reason: 'предел analysis_type_ids в правилах');
      expect(kServiceAnalysisTypesMax, int.parse(m!.group(1)!));
    });

    test('на пределе отметить ещё один нельзя', () {
      final ids = [for (var i = 0; i < kServiceAnalysisTypesMax; i++) 't$i'];
      expect(serviceAnalysisTypesFull(ids), isTrue);
      expect(serviceAnalysisTypesFull(ids.sublist(1)), isFalse);
    });
  });

  group('Номер исследования в журнале действий', () {
    test('код клиники известен — как на пробирке; нет кода — «ЛАБ», как '
        'на пробирке', () {
      expect(
        studyNoForAudit(2026, 123, settingsKnown: true, shortCode: 'IBS'),
        'IBS-26-000123',
      );
      expect(
        studyNoForAudit(2026, 123, settingsKnown: true),
        formatStudyNo(null, 2026, 123),
      );
    });

    test('настройки не прочитаны — только общая часть, а не «ЛАБ» наугад', () {
      final s = studyNoForAudit(2026, 123, settingsKnown: false);
      expect(s, '26-000123');
      expect(formatStudyNo('IBS', 2026, 123), endsWith(s));
    });
  });

  group('Взятие: приём прочитан, но его нет', () {
    test('не «ещё не прочитан» и не доступная кнопка', () {
      final g = collectGateFor(
        paymentsOn: true,
        visitId: 'v1',
        visit: null,
        visitLoaded: true,
      );
      expect(g, CollectGate.missing);
      expect(collectAllowed(g), isFalse);
      expect(collectGateText(g), contains('не найден'));
      // Ещё не прочитан — по-прежнему «неизвестно».
      expect(
        collectGateFor(
          paymentsOn: true,
          visitId: 'v1',
          visit: null,
          visitLoaded: false,
        ),
        CollectGate.unknown,
      );
      // Прочитан и оплачен — как раньше.
      expect(
        collectGateFor(
          paymentsOn: true,
          visitId: 'v1',
          visit: const Visit(
            id: 'v1',
            patientId: 'p1',
            mrn: '1',
            patientName: 'А',
            birthYear: 1980,
            status: kVisitPaid,
            queueNumber: 1,
            day: '2026-12-04',
          ),
          visitLoaded: true,
        ),
        CollectGate.paid,
      );
    });
  });

  group('Направление в лабораторию — все назначения посещения', () {
    test('из вкладки «Материал взят» — плюс не взятые и отменённые', () {
      final tab = _group([_order('a', studyNo: 1), _order('b', studyNo: 2)]);
      final all = [
        _order('a', studyNo: 1),
        _order('b', studyNo: 2),
        _order('c', status: kOrderOrdered),
        _order('d', status: kOrderCancelled),
        _order('x', visitId: 'v2'), // чужое посещение
      ];
      final c = labDirectionContent(tab, all);
      expect(c.note, isNull);
      expect(c.group.orders.map((o) => o.id), ['a', 'b', 'c', 'd']);
    });

    test('прочие назначения не прочитаны — лист говорит, что он неполный', () {
      final tab = _group([_order('a', studyNo: 1)]);
      final c = labDirectionContent(tab, null);
      expect(c.group.orders.map((o) => o.id), ['a']);
      expect(c.note, contains('неполное'));
    });

    test('назначение без посещения — как было, без пометки', () {
      final tab = _group([_order('a', visitId: null)], visitId: null);
      final c = labDirectionContent(tab, null);
      expect(c.note, isNull);
      expect(c.group.orders.single.id, 'a');
    });
  });

  group('Реестр: дубликат находится по ФИО и номеру исследования выдачи', () {
    const issue = LabIssueRecord(
      id: 'c__docs-2026__7',
      number: '2026-000007',
      kind: kLabIssueKind,
      snapshot: <String, dynamic>{
        'patient': <String, dynamic>{'full_name': 'Асанова Айгуль'},
        'analysis': <String, dynamic>{'title': 'Коагулограмма'},
        'study': <String, dynamic>{'number': 'IBS-26-000123'},
      },
    );
    const dup = LabIssueRecord(
      id: 'c__docs-2026__7__dup1',
      number: '2026-000007',
      kind: kLabReprintKind,
      refIssueId: 'c__docs-2026__7',
    );

    test('без исходной выдачи — не находился; с ней — находится', () {
      expect(labIssueMatches(dup, 'асанова'), isFalse);
      final originals = labIssueOriginals([issue, dup]);
      expect(originals.keys, ['c__docs-2026__7']);
      final orig = originals[dup.refIssueId];
      expect(labIssueMatches(dup, 'асанова', original: orig), isTrue);
      expect(labIssueMatches(dup, '000123', original: orig), isTrue);
      expect(labIssueMatches(dup, 'иванов', original: orig), isFalse);
    });
  });

  group('Отказ правил в проверке/утверждении — что делать', () {
    test('названо право, где его выдают, и что ничего не записано — без '
        'убранной в 5а кнопки «Привести права к ролям»', () {
      // До 5а права клиента шли из роли, а правил — из базы, и текст
      // отправлял супер-админа к массовому «Привести права к ролям». В 5а
      // кнопку убрали (5.3), а кнопки клиента читают тот же список, что
      // правила. На ещё не перезагруженной вкладке супера старая кнопка
      // есть и стёрла бы у всех сотрудников клиники права сверх роли —
      // в том числе выданные коды утверждения.
      for (final step in ResultStep.values) {
        final t = resultStepDeniedText(step);
        expect(t, isNot(contains('Привести права')), reason: '$step');
        expect(t, isNot(contains('отстали от роли')), reason: '$step');
        expect(
          t,
          contains('«Сотрудники» → меню ⋮ у сотрудника → «Права»'),
          reason: '$step',
        );
        expect(t, contains('себе права не меняет никто'), reason: '$step');
        expect(t, contains('«только просмотр»'), reason: '$step');
        expect(t, contains('Ничего не записано'), reason: '$step');
      }
      final verifyLabel = '«${kPermissionLabels['analyses.verify']}»';
      final approveLabel = '«${kPermissionLabels['analyses.approve']}»';
      final verify = resultStepDeniedText(ResultStep.verify);
      expect(verify, contains('проверке'));
      expect(verify, contains(verifyLabel));
      expect(verify, isNot(contains(approveLabel)));
      final approve = resultStepDeniedText(ResultStep.approve);
      expect(approve, contains('утверждении'));
      expect(approve, contains(approveLabel));
      expect(approve, isNot(contains(verifyLabel)));
      // «Проверить и утвердить» одним шагом правила пускают только с
      // обоими кодами.
      final both = resultStepDeniedText(ResultStep.verifyAndApprove);
      expect(both, contains('утверждении'));
      expect(both, contains(verifyLabel));
      expect(both, contains(approveLabel));
      expect(both, contains('нужны оба'));
    });

    test('applyResultStep переводит отказ правил в эти слова', () {
      final src = File(
        'lib/features/analyses/data/analyses_repository.dart',
      ).readAsStringSync();
      final start = src.indexOf('Future<void> applyResultStep(');
      final end = src.indexOf('Future<void> linkToPatient(', start);
      final body = src.substring(start, end);
      expect(
        body,
        contains('throw LabResultRefused(resultStepDeniedText(step));'),
      );
      expect(body, contains('if (isPermissionDenied(e))'));
    });
  });

  group('Этикетка из снэка взятия — день ВЗЯТИЯ', () {
    test('collectNumbered возвращает назначение со временем взятия', () {
      // Без него этикетка из снэка, после «взять все» и из поиска печатала
      // день назначения, а повтор из списка — день взятия: две даты на
      // одной пробирке.
      final src = File(
        'lib/features/orders/data/orders_repository.dart',
      ).readAsStringSync();
      final start = src.indexOf('Future<LabOrder> collectNumbered(');
      final ret = src.indexOf('return LabOrder.fromMap(', start);
      final end = src.indexOf('});', ret);
      expect(start, greaterThan(0));
      expect(
        src.substring(ret, end),
        contains("'collected_at': Timestamp.now()"),
      );
    });
  });
}
