import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/trend.dart';
import 'package:cadmir/features/fibroscan/domain/fibroscan_record.dart';
import 'package:flutter_test/flutter_test.dart';

AnalysisRecord _a({
  String id = 'a1',
  String date = '2026-08-01',
  String? result,
  List<AnalysisValue> results = const <AnalysisValue>[],
  bool voided = false,
  String? voidReason,
}) => AnalysisRecord(
  id: id,
  fullName: 'Иванов',
  birthYear: 1980,
  analysisType: 'АЛТ',
  result: result,
  results: results,
  date: date,
  voided: voided,
  voidReason: voidReason,
);

FibroscanRecord _f({
  String id = 'f1',
  String date = '2026-08-01',
  num? lsm = 8.2,
  bool voided = false,
}) => FibroscanRecord(
  id: id,
  fullName: 'Иванов',
  birthYear: 1980,
  date: date,
  diagnosis: 'ХГC',
  lsm: lsm,
  voided: voided,
);

void main() {
  group('Погашенная запись анализа', () {
    test('хранит причину и не годится для расчётов', () {
      final r = _a(result: '120', voided: true, voidReason: 'дубликат');
      expect(r.voidReason, 'дубликат');
      // Результат у неё ЕСТЬ — именно поэтому нужен отдельный признак:
      // проверка «есть ли результат» её бы не отсеяла.
      expect(r.hasResult, isTrue);
      expect(r.isUsable, isFalse);
    });

    test('живая запись с результатом годится', () {
      expect(_a(result: '120').isUsable, isTrue);
    });

    test('живая запись без результата не годится', () {
      expect(_a().isUsable, isFalse);
    });

    test('переживает круг через JSON', () {
      final json = _a(
        result: '120',
        voided: true,
        voidReason: 'заведено дважды',
      ).toJson();
      final back = AnalysisRecord.fromJson({...json, 'id': 'a1'});
      expect(back.voided, isTrue);
      expect(back.voidReason, 'заведено дважды');
    });

    test('старый документ без полей гашения читается как живой', () {
      // В базе уже лежат записи, заведённые до появления гашения. Отсутствие
      // ключа не должно превращаться ни в ошибку разбора, ни в «погашено».
      final back = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'a1',
        'full_name': 'Иванов',
        'birth_year': 1980,
        'analysis_type': 'АЛТ',
        'date': '2026-08-01',
      });
      expect(back.voided, isFalse);
      expect(back.voidReason, isNull);
    });

    test('пустая причина читается как отсутствующая', () {
      final back = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'a1',
        'full_name': 'Иванов',
        'birth_year': 1980,
        'analysis_type': 'АЛТ',
        'date': '2026-08-01',
        'voided': true,
        'void_reason': '   ',
      });
      expect(back.voidReason, isNull);
    });
  });

  group('Погашенная запись фиброскана', () {
    test('не годится для расчётов, измерение при этом сохранено', () {
      final r = _f(voided: true);
      expect(r.lsm, 8.2, reason: 'значение остаётся в карте');
      expect(r.isUsable, isFalse);
    });

    test('старый документ без поля читается как живой', () {
      final back = FibroscanRecord.fromJson(<String, dynamic>{
        'id': 'f1',
        'full_name': 'Иванов',
        'birth_year': 1980,
        'date': '2026-08-01',
        'diagnosis': 'ХГC',
      });
      expect(back.voided, isFalse);
      expect(back.isUsable, isTrue);
    });
  });

  group('График динамики', () {
    test('погашенный анализ не даёт точку', () {
      // Точка на кривой АЛТ, за которой стоит задвоенный результат, опаснее
      // отсутствия точки: по динамике решают, работает ли терапия.
      final series = buildTrendSeries(
        labWorkflow: false,
        analyses: [
          _a(id: 'a1', date: '2026-07-01', result: '40'),
          _a(id: 'a2', date: '2026-08-01', result: '900', voided: true),
        ],
        fibroscans: const [],
      );
      final alt = series.firstWhere((s) => s.name == 'АЛТ');
      expect(alt.points.map((p) => p.value), [40]);
    });

    test('погашенная панель не даёт точек ни по одному показателю', () {
      final series = buildTrendSeries(
        labWorkflow: false,
        analyses: [
          _a(
            id: 'a1',
            results: const [
              AnalysisValue(code: 'alt', name: 'АЛТ', value: 900),
              AnalysisValue(code: 'ast', name: 'АСТ', value: 800),
            ],
            voided: true,
          ),
        ],
        fibroscans: const [],
      );
      expect(series, isEmpty);
    });

    test('погашенный фиброскан не даёт точку LSM', () {
      final series = buildTrendSeries(
        labWorkflow: false,
        analyses: const [],
        fibroscans: [
          _f(id: 'f1', date: '2026-07-01', lsm: 6.0),
          _f(id: 'f2', date: '2026-08-01', lsm: 22.0, voided: true),
        ],
      );
      final lsm = series.firstWhere((s) => s.code == kTrendLsm);
      expect(
        lsm.points.map((p) => p.value),
        [6.0],
        reason: 'иначе график покажет скачок к F4, которого не было',
      );
    });
  });

  group('Снимок заключения фиброскана', () {
    // Пороги стадий — справочник клиники, правится без кода. Пока стадия
    // выводилась из живого справочника при каждом показе, правка порога
    // переписывала уже выданные заключения: пациент держит бланк с F2, а
    // повторная печать той же записи даёт F3.
    FibroscanRecord rec({String? stage, String? steatosis}) => FibroscanRecord(
      id: 'f1',
      fullName: 'Иванов',
      birthYear: 1980,
      date: '2026-08-01',
      diagnosis: 'ХГC',
      lsm: 8.2,
      cap: 250,
      stageLabel: stage,
      steatosisLabel: steatosis,
    );

    test('снимок побеждает текущий справочник', () {
      final v = rec(stage: 'F2').stageForDisplay('F3');
      expect(v.label, 'F2', reason: 'выданное заключение не переписывается');
      expect(v.fromSnapshot, isTrue);
    });

    test('без снимка берётся текущий справочник, и это ПОМЕЧЕНО', () {
      // Старые записи снимка не имеют. Показать их стадию можно, выдать её
      // за зафиксированную — нет: вызывающий обязан раскрыть оговорку.
      final v = rec().stageForDisplay('F3');
      expect(v.label, 'F3');
      expect(v.fromSnapshot, isFalse);
    });

    test('пустая строка снимком не считается', () {
      // Firestore-документ может нести пустую строку вместо отсутствия поля;
      // пустой снимок хуже отсутствующего — он выглядел бы зафиксированным.
      expect(rec(stage: '').stageForDisplay('F4').fromSnapshot, isFalse);
      expect(rec(stage: '   ').stageForDisplay('F4').label, 'F4');
    });

    test('стеатоз фиксируется отдельно от фиброза', () {
      final r = rec(stage: 'F2');
      expect(r.stageForDisplay('F3').fromSnapshot, isTrue);
      expect(r.steatosisForDisplay('S2').fromSnapshot, isFalse);
      expect(r.steatosisForDisplay('S2').label, 'S2');
    });
  });
}
