import 'package:cadmir/features/fibroscan/domain/fibroscan_record.dart';
import 'package:cadmir/features/fibroscan_refs/domain/fibro_ref.dart';
import 'package:cadmir/features/followup/domain/followup.dart';
import 'package:cadmir/features/therapy/domain/treatment_course.dart';
import 'package:flutter_test/flutter_test.dart';

TreatmentCourse _course({
  String status = kCourseCompleted,
  String startIso = '2026-01-01',
  int weeks = 12,
  String? actualEndIso,
}) => TreatmentCourse(
  id: 'c1',
  patientId: 'p1',
  patientName: 'Иванов',
  regimen: 'СОФ/ВЕЛ',
  weeks: weeks,
  startIso: startIso,
  status: status,
  actualEndIso: actualEndIso,
);

void main() {
  group('Показание к АФП-скринингу ГЦК', () {
    test('решает ЧИСЛО, а не подпись стадии', () {
      // Подпись бэнда правится в справочнике клиники без кода. Пока показание
      // сверялось строкой, администратор, переименовавший «F3» в
      // «F3 (выраженный)», МОЛЧА отключал скрининг рака печени.
      expect(
        needsAfpScreening(lsm: 12.0, stageLabel: 'F3 (выраженный)'),
        isTrue,
      );
      expect(needsAfpScreening(lsm: 12.0, stageLabel: 'что угодно'), isTrue);
      expect(needsAfpScreening(lsm: 12.0, stageLabel: null), isTrue);
    });

    test('порог — нижняя граница F3, включительно', () {
      expect(needsAfpScreening(lsm: 9.4, stageLabel: null), isFalse);
      expect(needsAfpScreening(lsm: 9.5, stageLabel: null), isTrue);
      expect(
        needsAfpScreening(lsm: kAdvancedFibrosisLsmMin, stageLabel: null),
        isTrue,
      );
    });

    test('умеренный фиброз скрининга не требует даже с грозной подписью', () {
      // Обратная сторона: число главнее подписи и в эту сторону тоже, иначе
      // список утонет в тех, кому скрининг не показан.
      expect(needsAfpScreening(lsm: 7.5, stageLabel: 'F4'), isFalse);
    });

    test('без числа подпись всё же учитывается', () {
      // Старые записи и перенос из бумажного журнала: числа нет, подпись есть.
      // Потерять такого пациента нельзя — пропущенный рак печени дороже
      // лишнего визита.
      expect(needsAfpScreening(lsm: null, stageLabel: 'F4'), isTrue);
      expect(needsAfpScreening(lsm: null, stageLabel: 'F1'), isFalse);
      expect(needsAfpScreening(lsm: null, stageLabel: null), isFalse);
    });
  });

  group('Дата окончания курса и SVR12', () {
    test('без фактической даты берётся плановая', () {
      final c = _course(status: kCourseActive);
      expect(c.plannedEndIso, '2026-03-26');
      expect(c.endIso, c.plannedEndIso);
      expect(c.endShifted, isFalse);
    });

    test('фактическая дата побеждает плановую, и SVR12 съезжает за ней', () {
      // Курс редко заканчивается ровно в срок: препарат не пришёл, пациент
      // пропустил приём. Отсчёт от плановой даты назначал контрольный ПЦР
      // раньше, чем пройдут 12 недель от реального окончания, — такая проба
      // для суждения об излечении непригодна.
      final planned = _course();
      final shifted = _course(actualEndIso: '2026-04-20');
      expect(shifted.endIso, '2026-04-20');
      expect(shifted.endShifted, isTrue);
      expect(
        shifted.svr12Iso.compareTo(planned.svr12Iso) > 0,
        isTrue,
        reason: 'контроль обязан сдвинуться вместе с окончанием',
      );
      // Ровно 12 недель = 84 дня после фактического окончания.
      expect(shifted.svr12Iso, '2026-07-13');
    });

    test('совпадение фактической и плановой сдвигом не считается', () {
      final c = _course(actualEndIso: '2026-03-26');
      expect(c.endShifted, isFalse);
      expect(c.endIso, '2026-03-26');
    });

    test('точка SVR12 строится только у ЗАВЕРШЁННОГО курса', () {
      // У незакрытого курса понятия «через 12 недель после окончания» не
      // существует, и показать такую дату значило бы её выдумать.
      final active = coursePoints(_course(status: kCourseActive));
      expect(active.any((p) => p.kind == kPointSvr12), isFalse);

      final done = coursePoints(_course(actualEndIso: '2026-04-20'));
      final svr = done.where((p) => p.kind == kPointSvr12).toList();
      expect(svr.length, 1);
      expect(svr.first.dueIso, '2026-07-13');
    });
  });

  group('Порог скрининга ГЦК из справочника клиники', () {
    FibroRef band(String label, num min) =>
        FibroRef(id: label, kind: kFibroKindFibrosis, label: label, min: min);

    test('стандартный справочник — 9.5 кПа', () {
      expect(afpScreeningThreshold(kDefaultFibroRefs), 9.5);
    });

    test('клиника ОПУСТИЛА границу F3 — порог опускается за ней', () {
      // Пациент с LSM 9.0 получал подпись «F3», а скрининга рака печени — нет.
      final refs = [
        band('F0-F1', 0),
        band('F2', 7.0),
        band('F3', 8.8),
        band('F4', 12.0),
      ];
      final t = afpScreeningThreshold(refs);
      expect(t, 8.8);
      expect(
        needsAfpScreening(lsm: 9.0, stageLabel: 'F3', threshold: t),
        isTrue,
      );
    });

    test('клиника ПОДНЯЛА границу F3 — порог не выше 9.5', () {
      // Пропущенный пациент при скрининге ГЦК дороже лишнего визита.
      final refs = [
        band('F0-F1', 0),
        band('F2', 7.0),
        band('F3', 11.0),
        band('F4', 14.0),
      ];
      expect(afpScreeningThreshold(refs), 9.5);
    });

    test('подпись переименована — бэнд находится по положению', () {
      final refs = [
        band('норма', 0),
        band('умеренный', 7.0),
        band('выраженный', 9.0),
        band('цирроз', 12.5),
      ];
      expect(afpScreeningThreshold(refs), 9.0);
    });

    test('пустой справочник — стандартный порог, а не «нет скрининга»', () {
      expect(afpScreeningThreshold(const []), 9.5);
    });
  });

  group('Ненадёжный скан не стирает стадию', () {
    FibroscanRecord scan({
      required String id,
      required String date,
      required num lsm,
      num? iqrMed,
      bool voided = false,
    }) => FibroscanRecord(
      id: id,
      patientId: 'p1',
      fullName: 'Иванов',
      birthYear: 1970,
      date: date,
      diagnosis: 'ХГC',
      lsm: lsm,
      iqrMed: iqrMed,
      voided: voided,
    );

    String stageOf(num lsm) => lsm >= 12.5 ? 'F4' : (lsm >= 9.5 ? 'F3' : 'F1');

    test('свежая плохая серия НЕ затирает стадию прошлой надёжной', () {
      // Пациент с циррозом приходит на контроль, у него асцит, серия выходит
      // с IQR/Med 35 %. Пока стадия писалась в той же ветке, что и дата, он
      // молча пропадал из АФП-скрининга ГЦК до следующего планового
      // напоминания через год — худший исход для наблюдения за раком печени.
      final obs = collectObservations(
        analyses: const [],
        fibroscans: [
          scan(id: 'a', date: '2025-06-01', lsm: 18.0, iqrMed: 12),
          scan(id: 'b', date: '2026-06-01', lsm: 7.0, iqrMed: 35),
        ],
        stageOf: stageOf,
      ).single;

      expect(
        obs.lastElastographyIso,
        '2026-06-01',
        reason: 'исследование состоялось — дата новая',
      );
      expect(
        obs.lastFibrosisStage,
        'F4',
        reason: 'стадия остаётся от последней НАДЁЖНОЙ серии',
      );
      expect(obs.lastFibrosisLsm, 18.0);
      expect(
        needsAfpScreening(
          lsm: obs.lastFibrosisLsm,
          stageLabel: obs.lastFibrosisStage,
        ),
        isTrue,
        reason: 'пациент с циррозом остаётся под скринингом ГЦК',
      );
    });

    test('ненадёжная последняя серия зовёт на ПОВТОР немедленно', () {
      // Обещание «вернёт пациента на повторное исследование» жило в
      // комментарии, а кода за ним не стояло.
      final obs = collectObservations(
        analyses: const [],
        fibroscans: [scan(id: 'b', date: '2026-06-01', lsm: 7.0, iqrMed: 35)],
        stageOf: stageOf,
      ).single;
      expect(obs.unreliableElastographyIso, '2026-06-01');

      final tasks = buildFollowUpTasks([obs], today: DateTime(2026, 6, 2));
      expect(
        tasks.any((t) => t.kind == FollowUpKind.unreliableElastography),
        isTrue,
      );
    });

    test('надёжная свежая серия стадию обновляет', () {
      // Обратная сторона: защита от затирания не должна заморозить стадию.
      final obs = collectObservations(
        analyses: const [],
        fibroscans: [
          scan(id: 'a', date: '2025-06-01', lsm: 18.0, iqrMed: 12),
          scan(id: 'b', date: '2026-06-01', lsm: 7.0, iqrMed: 10),
        ],
        stageOf: stageOf,
      ).single;
      expect(obs.lastFibrosisStage, 'F1', reason: 'лечение подействовало');
      expect(obs.lastFibrosisLsm, 7.0);
      expect(obs.unreliableElastographyIso, isNull);
      expect(
        needsAfpScreening(
          lsm: obs.lastFibrosisLsm,
          stageLabel: obs.lastFibrosisStage,
        ),
        isFalse,
      );
    });

    test('погашенная запись не влияет ни на дату, ни на стадию', () {
      final obs = collectObservations(
        analyses: const [],
        fibroscans: [
          scan(id: 'a', date: '2025-06-01', lsm: 18.0, iqrMed: 12),
          scan(id: 'b', date: '2026-06-01', lsm: 7.0, iqrMed: 10, voided: true),
        ],
        stageOf: stageOf,
      ).single;
      expect(obs.lastElastographyIso, '2025-06-01');
      expect(obs.lastFibrosisStage, 'F4');
    });
  });
}
