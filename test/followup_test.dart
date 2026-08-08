import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/fibroscan/domain/fibroscan_record.dart';
import 'package:cadmir/features/followup/domain/followup.dart';
import 'package:flutter_test/flutter_test.dart';

final _today = DateTime(2026, 8, 5);

PatientObservations _obs({
  String id = 'p1',
  String name = 'Иванов И.',
  String? elastography,
  String? stage,
  String? viralLoad,
  String? transaminases,
  String? afp,
}) => PatientObservations(
  patientId: id,
  patientName: name,
  phone: '+996700000000',
  lastElastographyIso: elastography,
  lastFibrosisStage: stage,
  lastViralLoadIso: viralLoad,
  lastTransaminaseIso: transaminases,
  lastAfpIso: afp,
);

void main() {
  group('Recall-лист — базовые правила', () {
    test('эластометрия год назад — просрочена', () {
      final tasks = buildFollowUpTasks([
        _obs(elastography: '2025-01-10'),
      ], today: _today);
      final t = tasks.firstWhere((t) => t.kind == FollowUpKind.elastography);
      expect(t.dueDateIso, '2026-01-10');
      expect(t.isOverdue, isTrue);
      expect(t.daysLate, 207);
      expect(t.dueLabel, contains('просрочено'));
    });

    test('свежая эластометрия в список не попадает', () {
      final tasks = buildFollowUpTasks([
        _obs(elastography: '2026-06-01'),
      ], today: _today);
      expect(tasks, isEmpty, reason: 'срок ещё далеко за горизонтом');
    });

    test('срок в пределах горизонта попадает как «скоро»', () {
      // 12 месяцев от 2025-08-20 → 2026-08-20, это через 15 дней.
      final tasks = buildFollowUpTasks([
        _obs(elastography: '2025-08-20'),
      ], today: _today);
      expect(tasks.single.isOverdue, isFalse);
      expect(tasks.single.urgency, FollowUpUrgency.soon);
      expect(tasks.single.dueLabel, 'через 15 дней');
    });

    test('исследование, которого не делали ни разу, задачи не создаёт', () {
      // Иначе в recall-листе оказалась бы вся картотека: система напоминает о
      // ПОВТОРЕ по протоколу, а не назначает обследование.
      expect(buildFollowUpTasks([_obs()], today: _today), isEmpty);
    });

    test('битая дата не роняет расчёт', () {
      expect(
        buildFollowUpTasks([_obs(elastography: 'не дата')], today: _today),
        isEmpty,
      );
    });
  });

  group('Recall-лист — интервалы по видам', () {
    test('ПЦР и трансаминазы — 6 месяцев', () {
      expect(FollowUpKind.viralLoad.months, 6);
      expect(FollowUpKind.transaminases.months, 6);
      expect(FollowUpKind.elastography.months, 12);

      final tasks = buildFollowUpTasks([
        _obs(viralLoad: '2025-12-01', transaminases: '2026-01-01'),
      ], today: _today);
      expect(tasks.length, 2);
      expect(
        tasks.map((t) => t.kind),
        containsAll(<FollowUpKind>[
          FollowUpKind.viralLoad,
          FollowUpKind.transaminases,
        ]),
      );
    });
  });

  group('АФП-скрининг при выраженном фиброзе', () {
    test('F4 порождает скрининг, отсчитываемый от эластометрии', () {
      final tasks = buildFollowUpTasks([
        _obs(elastography: '2025-06-01', stage: 'F4'),
      ], today: _today);
      final afp = tasks.firstWhere((t) => t.kind == FollowUpKind.afpScreening);
      expect(afp.dueDateIso, '2025-12-01');
      expect(afp.isOverdue, isTrue);
      expect(afp.note, contains('F4'));
    });

    test('F0-F1 и F2 скрининг НЕ порождают', () {
      for (final stage in <String>['F0-F1', 'F2']) {
        final tasks = buildFollowUpTasks([
          _obs(elastography: '2025-01-01', stage: stage),
        ], today: _today);
        expect(
          tasks.any((t) => t.kind == FollowUpKind.afpScreening),
          isFalse,
          reason: stage,
        );
      }
    });

    test('если АФП уже сдавали, отсчёт идёт от него, а не от эластометрии', () {
      // Горизонт расширен намеренно: с обычными 30 днями срок 2026-11-01 ещё
      // не показывался бы — и это правильно, см. следующий тест.
      final tasks = buildFollowUpTasks(
        [_obs(elastography: '2025-01-01', stage: 'F3', afp: '2026-05-01')],
        today: _today,
        horizonDays: 120,
      );
      final afp = tasks.firstWhere((t) => t.kind == FollowUpKind.afpScreening);
      expect(afp.lastDateIso, '2026-05-01');
      expect(afp.dueDateIso, '2026-11-01');
      expect(afp.isOverdue, isFalse);
    });

    test('срок за горизонтом в recall-лист не тянется', () {
      final tasks = buildFollowUpTasks([
        _obs(elastography: '2025-01-01', stage: 'F3', afp: '2026-05-01'),
      ], today: _today);
      expect(
        tasks.any((t) => t.kind == FollowUpKind.afpScreening),
        isFalse,
        reason: 'АФП только через 88 дней — звонить рано',
      );
      // При этом просроченная эластометрия из того же набора остаётся.
      expect(tasks.any((t) => t.kind == FollowUpKind.elastography), isTrue);
    });
  });

  group('Сортировка', () {
    test('самые просроченные — сверху', () {
      final tasks = buildFollowUpTasks([
        _obs(id: 'a', name: 'Алексеев', elastography: '2025-06-01'),
        _obs(id: 'b', name: 'Борисов', elastography: '2024-01-01'),
      ], today: _today);
      expect(tasks.first.patientName, 'Борисов');
      expect(tasks.first.daysLate, greaterThan(tasks.last.daysLate));
    });
  });

  group('Склонение дней', () {
    test('русские окончания', () {
      String label(int days) => FollowUpTask(
        patientId: 'p',
        patientName: 'n',
        kind: FollowUpKind.viralLoad,
        lastDateIso: '2026-01-01',
        dueDateIso: '2026-07-01',
        daysLate: days,
      ).dueLabel;

      expect(label(1), 'просрочено на 1 день');
      expect(label(3), 'просрочено на 3 дня');
      expect(label(5), 'просрочено на 5 дней');
      expect(label(11), 'просрочено на 11 дней');
      expect(label(21), 'просрочено на 21 день');
      expect(label(112), 'просрочено на 112 дней');
      expect(label(0), 'срок сегодня');
      expect(label(-2), 'через 2 дня');
    });
  });

  group('Сбор наблюдений из журналов', () {
    AnalysisRecord analysis(
      String date,
      String type, {
      String? result = 'ок',
      String? patientId = 'p1',
    }) => AnalysisRecord(
      id: '$type-$date',
      patientId: patientId,
      fullName: 'Иванов И.',
      birthYear: 1980,
      analysisType: type,
      result: result,
      date: date,
    );

    FibroscanRecord fibro(String date, {num? lsm, String? patientId = 'p1'}) =>
        FibroscanRecord(
          id: 'f-$date',
          patientId: patientId,
          fullName: 'Иванов И.',
          birthYear: 1980,
          date: date,
          diagnosis: 'ВГС',
          lsm: lsm,
        );

    const patients = <String, ({String name, String? phone})>{
      'p1': (name: 'Иванов Иван', phone: '+996700111222'),
    };

    test('берётся САМАЯ СВЕЖАЯ дата по каждому виду', () {
      final obs = collectObservations(
        analyses: [
          analysis('2025-01-01', 'ПЦР ВГС количество'),
          analysis('2026-03-01', 'ПЦР ВГС количество'),
          analysis('2026-01-15', 'АЛТ'),
        ],
        fibroscans: [fibro('2025-05-05', lsm: 14), fibro('2024-01-01', lsm: 8)],
        patients: patients,
        stageOf: (lsm) => lsm > 12.5 ? 'F4' : 'F0-F1',
      ).single;

      expect(obs.lastViralLoadIso, '2026-03-01');
      expect(obs.lastTransaminaseIso, '2026-01-15');
      expect(obs.lastElastographyIso, '2025-05-05');
      expect(obs.lastFibrosisStage, 'F4', reason: 'стадия от свежего скана');
      expect(obs.patientName, 'Иванов Иван');
      expect(obs.phone, '+996700111222');
    });

    test('записи без результата точкой отсчёта не становятся', () {
      final obs = collectObservations(
        analyses: [
          analysis('2026-07-01', 'АЛТ', result: null),
          analysis('2026-01-01', 'АЛТ'),
        ],
        fibroscans: const [],
        patients: patients,
      ).single;
      expect(obs.lastTransaminaseIso, '2026-01-01');
    });

    test('записи без привязки к карте пропускаются', () {
      final obs = collectObservations(
        analyses: [analysis('2026-01-01', 'АЛТ', patientId: null)],
        fibroscans: [fibro('2026-01-01', lsm: 9, patientId: '')],
        patients: patients,
      );
      expect(obs, isEmpty, reason: 'позвонить «висячей» записи нельзя');
    });

    test('панель биохимии засчитывается как контроль трансаминаз', () {
      final obs = collectObservations(
        analyses: [analysis('2026-02-02', 'Биохимия печени (панель)')],
        fibroscans: const [],
        patients: patients,
      ).single;
      expect(obs.lastTransaminaseIso, '2026-02-02');
    });

    test('без stageOf стадия не выдумывается', () {
      final obs = collectObservations(
        analyses: const [],
        fibroscans: [fibro('2026-01-01', lsm: 20)],
        patients: patients,
      ).single;
      expect(obs.lastFibrosisStage, isNull);
    });
  });

  group('SVR12 из курса терапии', () {
    ({
      String patientId,
      String patientName,
      String? phone,
      String dueIso,
      String regimen,
    })
    point(String dueIso) => (
      patientId: 'p1',
      patientName: 'Иванов',
      phone: '+996700123456',
      dueIso: dueIso,
      regimen: 'Софосбувир + даклатасвир',
    );

    test('просроченный SVR12 попадает в лист', () {
      final t = buildSvr12Tasks(
        points: [point('2026-06-18')],
        today: DateTime(2026, 7, 1),
      );
      expect(t.single.kind, FollowUpKind.svr12);
      expect(t.single.daysLate, 13);
      expect(t.single.isOverdue, isTrue);
    });

    test('срок в пределах горизонта — зовём заранее', () {
      final t = buildSvr12Tasks(
        points: [point('2026-07-10')],
        today: DateTime(2026, 7, 1),
      );
      expect(t.single.daysLate, -9);
      expect(t.single.isOverdue, isFalse);
    });

    test('слишком далёкий срок пока не тревожит', () {
      final t = buildSvr12Tasks(
        points: [point('2026-12-01')],
        today: DateTime(2026, 7, 1),
      );
      expect(t, isEmpty);
    });

    test('схема терапии подсказывает, о чём звонок', () {
      final t = buildSvr12Tasks(
        points: [point('2026-06-18')],
        today: DateTime(2026, 7, 1),
      );
      expect(t.single.note, contains('Софосбувир'));
    });

    test('битая дата не роняет расчёт', () {
      final t = buildSvr12Tasks(
        points: [point('не дата')],
        today: DateTime(2026, 7, 1),
      );
      expect(t, isEmpty);
    });
  });
}
