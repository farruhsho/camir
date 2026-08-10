import 'package:cadmir/features/patients/domain/cohort.dart';
import 'package:flutter_test/flutter_test.dart';

String _title(String code) => switch (code) {
  'B18.2' => 'Хронический гепатит C',
  'B18.1' => 'Хронический гепатит B',
  _ => code,
};

void main() {
  group('Сборка регистра', () {
    test('крупнейшая когорта сверху', () {
      // С неё начинается разговор о загрузке центра и закупке препаратов.
      final c = buildCohorts(
        patientsByIcd: <String, int>{'B18.1': 12, 'B18.2': 40},
        activeCoursesByIcd: const <String, int>{},
        titleOf: _title,
      );
      expect(c.first.icdCode, 'B18.2');
      expect(c.first.title, 'Хронический гепатит C');
    });

    test('пустые когорты в регистр не попадают', () {
      // Нулевая строка в списке нозологий — шум, а не информация.
      final c = buildCohorts(
        patientsByIcd: <String, int>{'B18.2': 5, 'K70.3': 0},
        activeCoursesByIcd: const <String, int>{},
        titleOf: _title,
      );
      expect(c.map((x) => x.icdCode), ['B18.2']);
    });

    test('доля на терапии считается по когорте', () {
      final c = buildCohorts(
        patientsByIcd: <String, int>{'B18.2': 40},
        activeCoursesByIcd: <String, int>{'B18.2': 10},
        titleOf: _title,
      );
      expect(c.single.onTherapy, 10);
      expect(c.single.therapyShare, closeTo(0.25, 0.001));
    });

    test('нет курсов по коду — это ноль, а не «неизвестно»', () {
      // Источник доступен и сказал: таких курсов нет.
      final c = buildCohorts(
        patientsByIcd: <String, int>{'B18.2': 40},
        activeCoursesByIcd: const <String, int>{},
        titleOf: _title,
      );
      expect(c.single.onTherapy, 0);
      expect(c.single.hasTherapyData, isTrue);
    });

    test('источник курсов недоступен — НЕ ноль', () {
      // «Никто не лечится» и «мы не смогли посмотреть» — разные утверждения,
      // и второе нельзя выдавать за первое в цифре, которую понесут в отчёт.
      final c = buildCohorts(
        patientsByIcd: <String, int>{'B18.2': 40},
        activeCoursesByIcd: null,
        titleOf: _title,
      );
      expect(c.single.onTherapy, isNull);
      expect(c.single.therapyShare, isNull);
      expect(c.single.hasTherapyData, isFalse);
    });

    test('код без названия показывается сам собой', () {
      final c = buildCohorts(
        patientsByIcd: <String, int>{'Z99.9': 3},
        activeCoursesByIcd: const <String, int>{},
        titleOf: _title,
      );
      expect(c.single.title, 'Z99.9');
    });

    test('доля не делит на ноль', () {
      const l = CohortLine(
        icdCode: 'B18.2',
        title: 'ВГС',
        patients: 0,
        onTherapy: 0,
      );
      expect(l.therapyShare, isNull);
    });
  });

  group('Итог по регистру', () {
    test('суммирует пациентов и терапию', () {
      final c = buildCohorts(
        patientsByIcd: <String, int>{'B18.2': 40, 'B18.1': 12},
        activeCoursesByIcd: <String, int>{'B18.2': 10, 'B18.1': 2},
        titleOf: _title,
      );
      final s = summarizeCohorts(c);
      expect(s.withDiagnosis, 52);
      expect(s.onTherapy, 12);
      expect(s.cohorts, 2);
    });

    test('без данных о курсах итог по терапии неизвестен', () {
      final c = buildCohorts(
        patientsByIcd: <String, int>{'B18.2': 40},
        activeCoursesByIcd: null,
        titleOf: _title,
      );
      expect(summarizeCohorts(c).onTherapy, isNull);
    });

    test('пустой регистр не падает', () {
      final s = summarizeCohorts(const []);
      expect(s.withDiagnosis, 0);
      expect(s.cohorts, 0);
      expect(s.onTherapy, isNull);
    });
  });
}
