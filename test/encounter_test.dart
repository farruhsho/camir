import 'package:cadmir/features/encounters/domain/encounter.dart';
import 'package:flutter_test/flutter_test.dart';

Encounter _enc({
  String status = kEncounterDraft,
  String? complaints,
  String? diagnosisText,
  String? icdCode,
  String? exam,
}) => Encounter(
  id: 'e1',
  patientId: 'p1',
  patientName: 'Иванов И.',
  day: '2026-08-07',
  status: status,
  complaints: complaints,
  diagnosisText: diagnosisText,
  icdCode: icdCode,
  exam: exam,
);

void main() {
  group('Статус приёма', () {
    test('черновик и подпись различаются', () {
      expect(_enc().isDraft, isTrue);
      expect(_enc().isSigned, isFalse);
      expect(_enc(status: kEncounterSigned).isSigned, isTrue);
    });

    test('у каждого статуса есть подпись и цвет', () {
      for (final st in <String>[kEncounterDraft, kEncounterSigned]) {
        expect(kEncounterStatusLabels[st], isNotNull, reason: st);
        expect(kEncounterStatusKind[st], isNotNull, reason: st);
      }
    });

    test('неизвестный статус отдаётся как есть и не считается подписанным', () {
      final e = Encounter.fromMap(<String, dynamic>{
        'id': 'x',
        'patient_id': 'p1',
        'patient_name': 'Петров',
        'day': '2026-08-07',
        'status': 'legacy',
      });
      expect(e.statusLabel, 'legacy');
      expect(e.isSigned, isFalse);
      expect(e.isDraft, isFalse);
    });
  });

  group('Готовность к подписи', () {
    test('пустой приём подписать нельзя', () {
      expect(_enc().hasContent, isFalse);
      expect(_enc().canSign, isFalse);
    });

    test('без диагноза подписать нельзя', () {
      // Приём без диагноза не даёт ни повода для назначений, ни строки в
      // отчётность.
      final e = _enc(complaints: 'слабость', exam: 'печень +2 см');
      expect(e.hasContent, isTrue);
      expect(e.canSign, isFalse);
    });

    test('достаточно кода МКБ-10 ЛИБО текстового диагноза', () {
      expect(_enc(exam: 'осмотр', icdCode: 'B18.2').canSign, isTrue);
      expect(_enc(exam: 'осмотр', diagnosisText: 'ХГС').canSign, isTrue);
    });

    test('подписанный приём повторно не подписывается', () {
      final e = _enc(
        status: kEncounterSigned,
        exam: 'осмотр',
        icdCode: 'B18.2',
      );
      expect(e.canSign, isFalse);
    });

    test('пробелы не считаются содержимым', () {
      expect(_enc(complaints: '   ', diagnosisText: '  ').canSign, isFalse);
    });
  });

  group('Сводка для списка', () {
    test('приоритет у диагноза', () {
      expect(
        _enc(complaints: 'слабость', diagnosisText: 'ХГС, генотип 1b').summary,
        'ХГС, генотип 1b',
      );
    });

    test('без диагноза берутся жалобы', () {
      expect(
        _enc(complaints: 'тяжесть в правом подреберье').summary,
        'тяжесть в правом подреберье',
      );
    });

    test('длинные жалобы обрезаются', () {
      final long = 'ж' * 200;
      final s = _enc(complaints: long).summary;
      expect(s.length, lessThanOrEqualTo(80));
      expect(s, endsWith('…'));
    });

    test('пустой приём честно сообщает об этом', () {
      expect(_enc().summary, 'без описания');
    });
  });

  group('Сериализация', () {
    test('round-trip сохраняет все разделы осмотра', () {
      const e = Encounter(
        id: 'e1',
        patientId: 'p1',
        patientName: 'Иванов И.',
        mrn: '00042',
        visitId: 'v1',
        doctorUid: 'uid-doc',
        doctorName: 'Сидорова А. А.',
        day: '2026-08-07',
        complaints: 'слабость',
        anamnesis: 'ВГС с 2019 г.',
        exam: 'печень +2 см',
        diagnosisText: 'ХГС, генотип 1b',
        icdCode: 'B18.2',
        plan: 'ПЦР количественно, эластометрия',
        recommendations: 'диета, контроль через 6 мес',
        status: kEncounterSigned,
        supersedesId: 'e0',
      );
      final back = Encounter.fromMap({...e.toMap(), 'id': e.id});
      expect(back.complaints, 'слабость');
      expect(back.anamnesis, 'ВГС с 2019 г.');
      expect(back.exam, 'печень +2 см');
      expect(back.icdCode, 'B18.2');
      expect(back.plan, contains('эластометрия'));
      expect(back.recommendations, contains('контроль'));
      expect(back.doctorName, 'Сидорова А. А.');
      expect(back.supersedesId, 'e0', reason: 'ссылка на исправляемый приём');
      expect(back.isSigned, isTrue);
    });

    test('незаполненные разделы не пишутся в документ', () {
      // null и пустая строка в медицинской записи означают одно и то же.
      final m = _enc().toMap();
      for (final k in <String>[
        'complaints',
        'anamnesis',
        'exam',
        'diagnosis_text',
        'icd_code',
        'plan',
        'recommendations',
      ]) {
        expect(m.containsKey(k), isFalse, reason: k);
      }
    });

    test('copyWith не теряет служебные поля', () {
      const e = Encounter(
        id: 'e1',
        patientId: 'p1',
        patientName: 'Иванов',
        day: '2026-08-07',
        status: kEncounterDraft,
        doctorName: 'Сидорова',
        supersedesId: 'e0',
      );
      final upd = e.copyWith(complaints: 'слабость');
      expect(upd.doctorName, 'Сидорова');
      expect(upd.supersedesId, 'e0');
      expect(upd.patientId, 'p1');
    });
  });
}
