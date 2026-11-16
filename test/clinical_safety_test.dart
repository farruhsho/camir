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
}
