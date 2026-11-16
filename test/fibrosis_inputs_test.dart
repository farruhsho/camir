import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/fibrosis_index.dart';
import 'package:flutter_test/flutter_test.dart';

AnalysisValue _v(String code, num value, {String? ref}) =>
    AnalysisValue(code: code, name: code, value: value, refLabel: ref);

AnalysisRecord _rec({
  required String id,
  required String date,
  required List<AnalysisValue> results,
  bool voided = false,
}) => AnalysisRecord(
  id: id,
  patientId: 'p1',
  fullName: 'Иванов',
  birthYear: 1976,
  analysisType: 'Панель',
  date: date,
  results: results,
  voided: voided,
);

void main() {
  group('Сбор входа для FIB-4 из нескольких записей', () {
    // ПРОШЛЫЙ ТЕСТ ПРОВЕРЯЛ НЕ ТОТ ПУТЬ. Он строил плоский список
    // [ALT, AST, PLT] и убеждался, что calcFibrosisIndexes его считает — а
    // реальные вызывающие подавали значения ОДНОЙ записи, где этих трёх
    // показателей не бывает никогда: тромбоциты в панели ОАК, АЛТ и АСТ — в
    // «Биохимии печени». Функция работала, экран — нет.

    final cbc = _rec(
      id: 'cbc',
      date: '2026-08-10',
      results: [_v('PLT', 200), _v('WBC', 6.0)],
    );
    final liver = _rec(
      id: 'liver',
      date: '2026-08-12',
      results: [
        _v('ALT', 40, ref: '0–40'),
        _v('AST', 35, ref: '0–40'),
      ],
    );

    test('две панели разных дней дают полный вход', () {
      final inputs = collectFibrosisInputs(
        records: [cbc, liver],
        asOfIso: '2026-08-12',
      );
      expect(
        inputs.values.map((v) => v.code).toSet(),
        containsAll(<String>['PLT', 'ALT', 'AST']),
      );
      final idx = calcFibrosisIndexes(values: inputs.values, age: 50);
      expect(
        idx.map((i) => i.name),
        containsAll(<String>['FIB-4', 'APRI']),
        reason: 'это и есть главное обещание модуля',
      );
    });

    test('разные дни названы вслух', () {
      // Формула предполагает, что показатели сняты примерно одновременно.
      // Если это не так, врач обязан увидеть разброс.
      final inputs = collectFibrosisInputs(
        records: [cbc, liver],
        asOfIso: '2026-08-12',
      );
      expect(inputs.sameDay, isFalse);
      expect(inputs.earliest, '2026-08-10');
      expect(inputs.latest, '2026-08-12');
    });

    test('один день — оговорки нет', () {
      final sameDay = _rec(
        id: 'both',
        date: '2026-08-12',
        results: [_v('PLT', 200), _v('ALT', 40), _v('AST', 35)],
      );
      final inputs = collectFibrosisInputs(
        records: [sameDay],
        asOfIso: '2026-08-12',
      );
      expect(inputs.sameDay, isTrue);
    });

    test('значения старше окна не склеиваются', () {
      // АСТ этого месяца и тромбоциты прошлогодние не означают ничего.
      final old = _rec(
        id: 'old',
        date: '2025-01-01',
        results: [_v('PLT', 200)],
      );
      final inputs = collectFibrosisInputs(
        records: [old, liver],
        asOfIso: '2026-08-12',
      );
      expect(inputs.values.map((v) => v.code), isNot(contains('PLT')));
      expect(calcFibrosisIndexes(values: inputs.values, age: 50), isEmpty);
      expect(
        fibrosisIndexGaps(values: inputs.values, age: 50).first,
        contains('тромбоциты'),
      );
    });

    test('анализы ПОЗЖЕ опорной даты не участвуют', () {
      // Иначе индекс архивной записи менялся бы задним числом от результатов,
      // которых на тот момент ещё не было.
      final later = _rec(
        id: 'later',
        date: '2026-09-01',
        results: [_v('PLT', 90)],
      );
      final inputs = collectFibrosisInputs(
        records: [cbc, liver, later],
        asOfIso: '2026-08-12',
      );
      expect(inputs.sources['PLT'], '2026-08-10');
    });

    test('погашенная запись в расчёт не идёт', () {
      final voided = _rec(
        id: 'bad',
        date: '2026-08-11',
        results: [_v('PLT', 50)],
        voided: true,
      );
      final inputs = collectFibrosisInputs(
        records: [cbc, voided, liver],
        asOfIso: '2026-08-12',
      );
      expect(
        inputs.sources['PLT'],
        '2026-08-10',
        reason: 'берём живую запись, а не более свежую погашенную',
      );
    });

    test('самое свежее значение внутри окна побеждает', () {
      final fresher = _rec(
        id: 'fresh',
        date: '2026-08-11',
        results: [_v('PLT', 150)],
      );
      final inputs = collectFibrosisInputs(
        records: [cbc, fresher, liver],
        asOfIso: '2026-08-12',
      );
      expect(inputs.sources['PLT'], '2026-08-11');
      expect(inputs.values.firstWhere((v) => v.code == 'PLT').value, 150);
    });
  });
}
