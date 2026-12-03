import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_result_view.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter_test/flutter_test.dart';

/// Переименование вида и правка нормы в справочнике НЕ меняют уже внесённые
/// результаты (PLAN «Фаза 2», тесты: «переименование вида не меняет старые
/// результаты», «правка нормы не меняет флаг уже внесённого результата»).
///
/// Результат хранит СНИМОК: название вида, у каждого значения — название,
/// единицу, норму и флаг на момент ввода, плюс `analysis_type_id`, по
/// которому вид находится и после переименования. Справочник после этого
/// может меняться как угодно — запись в базе остаётся той же.
///
/// Чтение записи и поиск вида по id — код группы результатов
/// (`AnalysisRecord`, `findAnalysisTypeFor`); здесь проверяется, что правка
/// шаблона в справочнике (код этой группы) с ними сходится.
void main() {
  const alt = AnalysisComponent(
    code: 'ALT',
    name: 'АЛТ',
    unit: 'МЕ/л',
    decimals: 0,
    refs: [RefRule(high: 31)],
  );
  const type = AnalysisType(
    id: 'ibs__LIVER_TEST',
    name: 'Печёночный тест',
    resultType: kResultPanel,
    components: [alt],
    currentVersion: 1,
  );

  /// Запись так, как её положили в базу в момент ввода.
  Map<String, dynamic> savedRecord({String? typeId}) => AnalysisRecord(
    id: 'r1',
    fullName: 'Пациент',
    birthYear: 1980,
    analysisType: type.name,
    analysisTypeId: typeId,
    date: '2026-12-04',
    results: [AnalysisValue.measure(alt, value: 40, patientSex: kSexFemale)],
  ).toJson();

  test('после переименования вида и строки запись читается как была', () {
    final stored = savedRecord(typeId: type.id);
    // Справочник: вид и строку переименовали, единицу и норму поправили.
    final renamed = type.copyWith(
      name: 'Печёночные пробы',
      components: [
        alt.copyWith(
          name: 'Аланинаминотрансфераза',
          unit: 'Ед/л',
          refs: const [RefRule(high: 41)],
        ),
      ],
    );
    final back = AnalysisRecord.fromJson(stored);
    expect(back.analysisType, 'Печёночный тест');
    expect(back.analysisTypeId, type.id);
    final v = back.results.single;
    expect(v.name, 'АЛТ');
    expect(v.unit, 'МЕ/л');
    expect(v.refLabel, '≤ 31');
    expect(v.flag, kFlagHigh, reason: '40 > 31 — флаг на момент ввода');
    // Вид находится по id, хотя названия больше не совпадают.
    expect(findAnalysisTypeFor([renamed], back)?.id, type.id);
    // Запись в базе после правки справочника — та же самая карта.
    expect(back.toJson(), stored);
  });

  test('старая запись без id ищет вид по названию — как раньше', () {
    final legacy = AnalysisRecord.fromJson(savedRecord());
    expect(legacy.analysisTypeId, isNull);
    expect(findAnalysisTypeFor([type], legacy)?.id, type.id);
    // После переименования запись без id вид по названию не найдёт: поэтому
    // новые записи и несут analysis_type_id, а окно правки вида
    // предупреждает о переименовании.
    expect(findAnalysisTypeFor([type.copyWith(name: 'Иное')], legacy), isNull);
    // Сами значения при этом целы — они в записи.
    expect(legacy.results.single.unit, 'МЕ/л');
  });
}
