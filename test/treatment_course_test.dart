import 'package:cadmir/features/therapy/domain/treatment_course.dart';
import 'package:flutter_test/flutter_test.dart';

TreatmentCourse _c({
  String status = kCourseActive,
  int weeks = 12,
  String start = '2026-01-01',
}) => TreatmentCourse(
  id: 'c1',
  patientId: 'p1',
  patientName: 'Иванов',
  regimen: 'Софосбувир 400 мг + даклатасвир 60 мг',
  weeks: weeks,
  startIso: start,
  status: status,
);

void main() {
  group('Даты курса', () {
    test('окончание считается от начала по неделям', () {
      expect(_c(weeks: 12, start: '2026-01-01').endIso, '2026-03-26');
    });

    test('SVR12 считается от ОКОНЧАНИЯ, а не от начала', () {
      // Разные даты; ошибка здесь означает анализ, сданный не вовремя, то есть
      // непригодный для суждения об излечении.
      final c = _c(weeks: 12, start: '2026-01-01');
      expect(c.endIso, '2026-03-26');
      expect(c.svr12Iso, '2026-06-18');
    });

    test('переход через границу месяца и года', () {
      final c = _c(weeks: 8, start: '2026-11-20');
      expect(c.endIso, '2027-01-15');
    });

    test('битая дата не роняет расчёт', () {
      final c = _c(start: 'не дата');
      expect(c.endIso, 'не дата');
    });
  });

  group('Контрольные точки', () {
    test('идущий курс: 4-я неделя и окончание, SVR12 ещё нет', () {
      final p = coursePoints(_c(status: kCourseActive, start: '2026-01-01'));
      expect(p.map((x) => x.kind), [kPointWeek4, kPointEot]);
      expect(p.first.dueIso, '2026-01-29');
    });

    test('завершённый курс добавляет SVR12', () {
      final p = coursePoints(_c(status: kCourseCompleted, start: '2026-01-01'));
      expect(p.map((x) => x.kind), [kPointWeek4, kPointEot, kPointSvr12]);
      expect(p.last.dueIso, '2026-06-18');
      expect(p.last.why, contains('КРИТЕРИЙ ИЗЛЕЧЕНИЯ'));
    });

    test('у ПРЕРВАННОГО курса контрольных точек нет вовсе', () {
      // Терапия не доведена до конца: «устойчивый ответ через 12 недель после
      // окончания» для неё не определён, и звать пациента на такой анализ
      // значит просить сдать то, что нечего интерпретировать.
      expect(coursePoints(_c(status: kCourseStopped)), isEmpty);
    });
  });

  group('Маршрут статусов', () {
    test('обычный ход: запланирован → идёт → завершён', () {
      expect(canTransitionCourse(kCourseePlanned, kCourseActive), isTrue);
      expect(canTransitionCourse(kCourseActive, kCourseCompleted), isTrue);
    });

    test('прервать можно с любого незакрытого', () {
      expect(canTransitionCourse(kCourseePlanned, kCourseStopped), isTrue);
      expect(canTransitionCourse(kCourseActive, kCourseStopped), isTrue);
    });

    test('из завершённого и прерванного выхода нет', () {
      // Курс — свершившийся факт лечения; повторную терапию оформляют НОВЫМ
      // курсом, а не воскрешением старого.
      expect(canTransitionCourse(kCourseCompleted, kCourseActive), isFalse);
      expect(canTransitionCourse(kCourseStopped, kCourseActive), isFalse);
      expect(canTransitionCourse(kCourseCompleted, kCourseStopped), isFalse);
    });

    test('нельзя перескочить сразу в завершённый', () {
      expect(canTransitionCourse(kCourseePlanned, kCourseCompleted), isFalse);
    });
  });

  group('Проверка курса', () {
    test('схема обязательна', () {
      expect(
        validateCourse(regimen: '', weeks: 12, startIso: '2026-01-01'),
        contains('схему'),
      );
    });

    test('нулевая длительность отклоняется', () {
      expect(
        validateCourse(regimen: 'Софосбувир', weeks: 0, startIso: '2026-01-01'),
        contains('больше нуля'),
      );
    });

    test('опечатка в числе недель ловится', () {
      // «120» вместо «12» сдвинуло бы SVR12 на годы вперёд.
      expect(
        validateCourse(
          regimen: 'Софосбувир',
          weeks: 120,
          startIso: '2026-01-01',
        ),
        contains('опечатку'),
      );
    });

    test('нормальный курс проходит', () {
      expect(
        validateCourse(
          regimen: 'Софосбувир 400 мг + даклатасвир 60 мг',
          weeks: 12,
          startIso: '2026-01-01',
        ),
        isNull,
      );
    });

    test('причина прерывания не может быть отпиской', () {
      expect(isValidStopReason(null), isFalse);
      expect(isValidStopReason('-'), isFalse);
      expect(isValidStopReason('непереносимость'), isTrue);
    });
  });
}
