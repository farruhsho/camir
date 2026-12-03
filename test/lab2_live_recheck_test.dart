import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/cbc_panel.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/analysis_types/domain/template_validation.dart';
import 'package:cadmir/features/analysis_types/presentation/panel_template_editor.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Повторная проверка «Цадмир» после фазы 2: что нашли и что закрепили.
///
/// «Цадмир (основная)» живёт без «Лабораторного процесса», и её путь оценки
/// значений, экран анализов и справочник обязаны вести себя как до фазы 2.
/// Тесты правил (старая вкладка меняет название вида) — в
/// test/rules/rules.test.js, «у записи со связью по id название вида не
/// меняется».

const Clinic _cadmir = Clinic(
  id: 'default',
  name: 'Цадмир (основная)',
  type: 'hepatology',
  subtitle: '',
  modules: <String>{kModAnalyses},
);

void main() {
  group('правило только с критической границей не даёт «норма»', () {
    test('evaluate: без нормы — только критический флаг, иначе «не '
        'оценивается»', () {
      const r = RefRule(criticalHigh: 200);
      expect(r.evaluate(60), isNull);
      expect(r.evaluate(199.9), isNull);
      expect(r.evaluate(200), kFlagCriticalHigh);
      const low = RefRule(criticalLow: 70);
      expect(low.evaluate(85), isNull);
      expect(low.evaluate(70), kFlagCriticalLow);
      // Норма словами без чисел — число по ней не оценить.
      expect(const RefRule(refText: 'Отсутствует').evaluate(5), isNull);
    });

    test('путь «Цадмир» (AnalysisValue.measure): HGB 60 при общем правиле '
        '«критически ≥ 200» — без флага, а не «норма»', () {
      const hgb = AnalysisComponent(
        code: 'HGB',
        name: 'Гемоглобин',
        unit: 'г/л',
        refs: <RefRule>[
          RefRule(sex: kSexMale, low: 130, high: 170, criticalLow: 70),
          RefRule(criticalHigh: 200),
        ],
      );
      final v = AnalysisValue.measure(hgb, value: 60);
      expect(v.flag, isNull);
      expect(v.flag, isNot(kFlagNormal));
      // Мужчине — по-прежнему его норма с критической границей.
      expect(
        AnalysisValue.measure(hgb, value: 60, patientSex: kSexMale).flag,
        kFlagCriticalLow,
      );
    });

    test('все нормы ОАК и печёночной панели в коде — с диапазоном: их флаги '
        'не изменились (evaluate == classify на сетке значений)', () {
      for (final c in <AnalysisComponent>[
        ...kCbcComponents,
        ...kLiverComponents,
      ]) {
        for (final r in c.refs) {
          expect(r.hasRange, isTrue, reason: '${c.code}: $r без диапазона');
          for (var v = -10.0; v <= 1200; v += 0.5) {
            expect(r.evaluate(v), r.classify(v), reason: '${c.code} $v');
          }
        }
      }
    });

    test('справочник не принимает критическую границу без нормы — словами', () {
      final errors = validateRefRule(
        const RefRule(sex: kSexMale, ageFrom: 18, criticalHigh: 1000),
      );
      expect(errors.join(), contains('критическая граница без нормы'));
      expect(
        validateRefRule(const RefRule(low: 0, high: 41, criticalHigh: 1000)),
        isEmpty,
      );
    });
  });

  group('документ клиники: сбой потока не останавливает работу', () {
    test('сбой ПОСЛЕ загрузки — последнее известное значение', () async {
      // Как в приложении: поток документа клиники сначала отдаёт документ,
      // затем падает (прерванная подписка Firestore).
      final ctl = StreamController<Clinic?>();
      final provider = StreamProvider<Clinic?>((ref) => ctl.stream);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      addTearDown(ctl.close);
      final sub = container.listen(provider, (_, _) {});
      addTearDown(sub.close);
      ctl.add(_cadmir);
      await Future<void>.delayed(Duration.zero);
      ctl.addError('permission-denied');
      await Future<void>.delayed(Duration.zero);
      final afterError = container.read(provider);
      expect(afterError.hasError, isTrue);
      expect(
        labWorkflowState(clinic: afterError, sessionClinicId: 'default'),
        LabWorkflowState.off,
      );
    });

    test('ни разу не загрузилось — по-прежнему «неизвестно»', () {
      expect(
        labWorkflowState(
          clinic: const AsyncValue<Clinic?>.error('сбой', StackTrace.empty),
          sessionClinicId: 'default',
        ),
        LabWorkflowState.unknown,
      );
      expect(
        labWorkflowState(
          clinic: const AsyncValue<Clinic?>.loading(),
          sessionClinicId: 'default',
        ),
        LabWorkflowState.unknown,
      );
    });

    test('у «Повторить» свои слова: «не загрузились», а не «загружаются»', () {
      expect(kLabWorkflowFailedText, contains('не загрузились'));
      expect(kLabWorkflowFailedText, contains('Повторить'));
    });
  });

  group('удаление строки бланка', () {
    test('АСТ, АЛТ и тромбоциты — предупреждение про FIB-4/APRI', () {
      for (final code in <String>['AST', 'ALT', 'PLT', 'plt']) {
        expect(componentRemovalMessage(code), contains('FIB-4'), reason: code);
        expect(componentRemovalMessage(code), contains('APRI'), reason: code);
      }
    });

    test('остальные строки — прежний текст без индексов', () {
      final m = componentRemovalMessage('HGB');
      expect(m, contains('Уже внесённые результаты не изменятся'));
      expect(m, isNot(contains('FIB-4')));
    });

    test('коды индексов совпадают с теми, что читает fibrosis_index.dart', () {
      // Индексы ищут значения по коду; код, добавленный в расчёт без правки
      // этого списка, снова сделал бы удаление строки молчаливым.
      final src = File(
        'lib/features/analyses/domain/fibrosis_index.dart',
      ).readAsStringSync();
      final read = RegExp(
        r"(?:numByCode|valueByCode)\(values, '([A-Z]+)'\)",
      ).allMatches(src).map((m) => m.group(1)!).toSet();
      expect(read, isNotEmpty);
      expect(kFibrosisInputCodes, read);
    });
  });
}
