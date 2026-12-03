import 'dart:io';

import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/lab_blank_templates.dart';
import 'package:cadmir/features/analysis_types/domain/template_validation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Шесть бумажных бланков = таблицы docs/ibn_sina/PLAN.md §4.1–4.6, строка в
/// строку (контракт L7 фазы 2).
///
/// ЗАЧЕМ СВЕРКА С ФАЙЛОМ ПЛАНА, А НЕ СО СПИСКОМ В ТЕСТЕ. Таблицы плана
/// сверены с фотографиями бланков построчно («Проверка плана», п. 33–36).
/// Список, переписанный в тест руками, проверял бы код против второй копии
/// тех же опечаток; разбор плана ловит и пропущенную строку, и сдвиг порядка,
/// и «исправленную» единицу, которую бумага печатает иначе.
///
/// И главное — правило владельца «не придумывать медицинские нормы»: в
/// черновиках нет ни одной нормы, ни одного текста нормы для печати, ни
/// одного «нормального ответа», а единицы, которые PLAN называет заведомо
/// неверными, пусты.

class _PlanRow {
  _PlanRow(this.no, this.name, this.type, this.unit, this.norm);
  final int no;
  final String name;
  final String type;
  final String unit;
  final String norm;
}

/// Таблицы §4.1–4.6: раздел → строки.
Map<String, List<_PlanRow>> _planTables() {
  final out = <String, List<_PlanRow>>{};
  String? section;
  final head = RegExp(r'^### (4\.\d) ');
  final row = RegExp(r'^\| (\d+) \| (.+?) \| (.+?) \| (.+?) \| (.+?) \|\s*$');
  for (final line in File('docs/ibn_sina/PLAN.md').readAsLinesSync()) {
    final h = head.firstMatch(line);
    if (h != null) {
      section = h.group(1);
      continue;
    }
    if (line.startsWith('## ') || line.startsWith('### 4.7')) {
      if (section != null && line.startsWith('### 4.7')) section = null;
      continue;
    }
    if (section == null || !section.startsWith('4.')) continue;
    final m = row.firstMatch(line);
    if (m == null) continue;
    (out[section] ??= <_PlanRow>[]).add(
      _PlanRow(
        int.parse(m.group(1)!),
        m.group(2)!,
        m.group(3)!,
        m.group(4)!,
        m.group(5)!,
      ),
    );
  }
  return out;
}

/// Колонка «Норма как напечатано» → (напечатано, пояснение плана).
(String, String?) _splitNorm(String cell) {
  final c = cell.replaceAll('**', '').trim();
  final dash = c.indexOf(' — ');
  if (dash >= 0) return (c.substring(0, dash), c.substring(dash + 3));
  final strict = RegExp(r'^(.*) \((строг[^)]*)\)$').firstMatch(c);
  if (strict != null) return (strict.group(1)!, strict.group(2));
  return (c, null);
}

/// Строки, где PLAN §4 п. 1 называет напечатанную единицу заведомо неверной:
/// «все пять строк HUMA FIA, мочевина, холестерин, «г/л» у плотности мочи».
bool _unitKnownWrong(String section, String printedName) =>
    section == '4.5' ||
    (section == '4.4' && printedName == 'Мочевина') ||
    (section == '4.2' && printedName == 'Холестерин') ||
    (section == '4.3' && printedName == 'Плотность');

/// Все ключи карты на любой глубине.
Set<String> _deepKeys(Object? v) {
  final out = <String>{};
  void walk(Object? x) {
    if (x is Map) {
      for (final e in x.entries) {
        out.add(e.key.toString());
        walk(e.value);
      }
    } else if (x is List) {
      x.forEach(walk);
    }
  }

  walk(v);
  return out;
}

void main() {
  final plan = _planTables();

  test('разбор плана нашёл все шесть таблиц', () {
    expect(plan.keys.toList(), <String>[
      '4.1',
      '4.2',
      '4.3',
      '4.4',
      '4.5',
      '4.6',
    ]);
    expect(
      <String, int>{for (final e in plan.entries) e.key: e.value.length},
      <String, int>{
        '4.1': 7,
        '4.2': 12,
        '4.3': 20,
        '4.4': 4,
        '4.5': 5,
        '4.6': 1,
      },
    );
    // Список заведомо неверных единиц — тот, что в плане, а не придуманный.
    final text = File(
      'docs/ibn_sina/PLAN.md',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      text.contains(
        'все пять строк HUMA FIA, мочевина, холестерин, «г/л» у плотности мочи',
      ),
      isTrue,
    );
  });

  test('шесть бланков в порядке плана', () {
    expect(kLabBlankTemplates.map((t) => t.planSection).toList(), <String>[
      '4.1',
      '4.2',
      '4.3',
      '4.4',
      '4.5',
      '4.6',
    ]);
    expect(kLabBlankTemplates.map((t) => t.code).toSet(), hasLength(6));
    expect(
      kLabBlankTemplates.map((t) => labTemplateNameKey(t.name)).toSet(),
      hasLength(6),
    );
  });

  for (final t in kLabBlankTemplates) {
    group('§${t.planSection} «${t.name}»', () {
      final rows = plan[t.planSection]!;

      test('строк столько же и в том же порядке (все ${rows.length})', () {
        expect(t.rows, hasLength(rows.length));
        for (var i = 0; i < rows.length; i++) {
          final p = rows[i];
          final r = t.rows[i];
          final why = '§${t.planSection} строка ${p.no}';
          expect(p.no, i + 1, reason: why);
          expect(r.printedName, p.name, reason: why);
          expect(r.printedUnit, p.unit, reason: why);
          final (printed, note) = _splitNorm(p.norm);
          expect(r.printedNorm, printed, reason: why);
          expect(r.note, note, reason: why);
        }
      });

      test('вид значения и варианты — по колонке «Тип» плана', () {
        for (var i = 0; i < rows.length; i++) {
          final p = rows[i];
          final c = t.toType().components[i];
          final why = '§${t.planSection} строка ${p.no} «${p.name}»: ${p.type}';
          final type = p.type;
          if (type.startsWith('число')) {
            expect(c.valueType, kValueNumber, reason: why);
            if (type.contains('или «отсутствует»')) {
              expect(c.options, <String>['отсутствует'], reason: why);
            } else {
              expect(c.options, isEmpty, reason: why);
            }
          } else if (type.startsWith('выбор (')) {
            // «выбор (−/+/++/+++)» — шкала, варианты ровно как в плане.
            final inner = RegExp(r'\((.+)\)').firstMatch(type)!.group(1)!;
            expect(c.valueType, kValueSemiQuant, reason: why);
            expect(c.options, inner.split('/'), reason: why);
          } else if (type.startsWith('выбор')) {
            expect(c.valueType, kValueChoice, reason: why);
            // Вариантов в плане нет — и в черновике их нет: их утверждает
            // специалист (§4.3, «Утвердить»).
            expect(c.options, isEmpty, reason: why);
          } else if (type.startsWith('текст')) {
            expect(c.valueType, kValueText, reason: why);
            expect(c.options, isEmpty, reason: why);
          } else if (type == '«+/−»') {
            expect(c.valueType, kValuePosNeg, reason: why);
            expect(c.answerOptions, kPosNegOptions, reason: why);
          } else {
            fail('неизвестный тип в плане: $why');
          }
          final digits = RegExp(r'(\d) знака').firstMatch(type);
          if (digits != null) {
            expect(c.decimals, int.parse(digits.group(1)!), reason: why);
          }
          expect(c.order, i + 1, reason: why);
        }
      });

      test('единицы: как напечатано, кроме заведомо неверных — там пусто', () {
        final comps = t.toType().components;
        for (var i = 0; i < rows.length; i++) {
          final p = rows[i];
          final c = comps[i];
          final why = '§${t.planSection} «${p.name}»';
          if (_unitKnownWrong(t.planSection, p.name)) {
            expect(c.unit, isNull, reason: '$why: единица не утверждена');
            // Напечатанная единица не теряется — она в подсказке.
            expect(c.paperLabel, contains('«${p.unit}»'), reason: why);
          } else if (p.unit.startsWith('—')) {
            expect(c.unit, isNull, reason: why);
          } else {
            expect(c.unit, p.unit, reason: why);
          }
        }
      });

      test(
        'норм нет: ни правил, ни текста для печати, ни нормальных ответов',
        () {
          final type = t.toType();
          expect(type.refLow, isNull);
          expect(type.refHigh, isNull);
          expect(type.currentVersion, isNull);
          expect(type.currentVersionId, isNull);
          for (final c in type.components) {
            expect(c.refs, isEmpty, reason: c.code);
            expect(c.printLabel, isNull, reason: c.code);
            expect(c.normalOptions, isEmpty, reason: c.code);
            expect(c.formula, isNull, reason: c.code);
          }
          final keys = _deepKeys(templateCreateFields(type));
          for (final banned in <String>[
            'refs',
            'print_label',
            'normal_options',
            'ref_low',
            'ref_high',
            'low',
            'high',
            'ref_text',
            'current_version',
            'current_version_id',
          ]) {
            expect(keys.contains(banned), isFalse, reason: banned);
          }
        },
      );

      test('напечатанная норма — только в «как на бумаге»', () {
        final comps = t.toType().components;
        for (var i = 0; i < rows.length; i++) {
          final c = comps[i];
          final r = t.rows[i];
          expect(c.paperLabel, contains('«${r.printedNorm}»'), reason: c.code);
          expect(
            c.paperLabel!.length,
            lessThanOrEqualTo(kComponentPaperLabelMax),
          );
          // В снимок утверждённой версии подсказка не уходит.
          final snap = draftSnapshotMap(t.toType());
          for (final m in (snap['components'] as List).cast<Map>()) {
            expect(m.containsKey('paper_label'), isFalse);
          }
        }
      });

      test('шаблон проходит проверку записи (пределы правил)', () {
        expect(validateTemplate(t.toType()), isEmpty);
        expect(
          t.toType().components.map((c) => c.code).toSet(),
          hasLength(t.rows.length),
          reason: 'коды строк не повторяются',
        );
        for (final k in t.headerFields) {
          expect(kLabHeaderFields, contains(k));
        }
      });
    });
  }

  test('моча: все 20 строк вводятся — 16 из них не числа', () {
    final urine = kLabBlankTemplates.firstWhere((t) => t.code == 'URINE');
    final comps = urine.toType().components;
    expect(comps, hasLength(20));
    // До фазы 2 вносились только числа (PLAN §4.3: «16 из 20 строк сегодня
    // не вводятся»). Теперь у каждой строки есть способ ввода: число (в том
    // числе со словом «отсутствует»), текст, выбор или шкала.
    final notPlainNumbers = comps.where(
      (c) => !c.isNumber || c.options.isNotEmpty,
    );
    expect(notPlainNumbers.length, greaterThanOrEqualTo(14));
    expect(
      comps.where((c) => c.valueType == kValueChoice).map((c) => c.code),
      containsAll(<String>['U_COLOR', 'U_CLARITY', 'U_ODOR']),
    );
  });

  test('персональных данных с фото нет: ни телефонов, ни ИНН, ни ФИО', () {
    final src = File(
      'lib/features/analysis_types/domain/lab_blank_templates.dart',
    ).readAsStringSync();
    expect(RegExp(r'\d{7,}').hasMatch(src), isFalse, reason: 'телефон/ИНН');
    expect(src.contains('+996'), isFalse);
    expect(
      src.contains('Зелёный Мир'),
      isFalse,
      reason: 'реквизиты чужой лаборатории',
    );
    for (final t in kLabBlankTemplates) {
      for (final s in t.signers) {
        // Подпись — должность: без заглавного слова-фамилии после неё.
        expect(s.split(' ').length, lessThanOrEqualTo(2), reason: s);
        expect(s.length, lessThanOrEqualTo(kSignerMax));
      }
    }
  });

  group('заведение без дублей', () {
    AnalysisType existing(
      String id,
      String name, {
      String? code,
      bool archived = false,
    }) => AnalysisType(
      id: id,
      name: name,
      resultType: kResultPanel,
      code: code,
      archived: archived,
    );

    test('совпадение по коду, по названию и по архивному виду', () {
      final plan = planLabBlankSeed([
        existing('a', 'Моча общая', code: 'urine'),
        existing('b', '  АНАЛИЗ   крови на сахар '),
        existing('c', 'Сахар крови'),
        existing('d', 'Коагулограмма', archived: true),
        existing('e', 'Печёночный  тест'),
      ]);
      final there = {
        for (final r in plan)
          if (r.alreadyThere) r.template.code: r.existing!.id,
      };
      expect(there, <String, String>{
        'URINE': 'a',
        'GLU': 'c',
        'COAG': 'd',
        'LIVER_TEST': 'e',
      });
      expect(
        plan.where((r) => !r.alreadyThere).map((r) => r.template.code),
        <String>['RENAL', 'HUMA_FIA'],
      );
    });

    test('«печеночный» через «е» — тот же вид', () {
      final plan = planLabBlankSeed([existing('x', 'Печеночный тест')]);
      expect(
        plan.firstWhere((r) => r.template.code == 'LIVER_TEST').alreadyThere,
        isTrue,
      );
    });

    test('пустой справочник — всё доступно; id документа — клиника и код', () {
      expect(planLabBlankSeed(const []).every((r) => !r.alreadyThere), isTrue);
      expect(
        labBlankDocId('Buz3jDs7G3rgQCFfwTbA', 'URINE'),
        'Buz3jDs7G3rgQCFfwTbA__URINE',
      );
    });

    // Черновик пишется batch.set на id '<клиника>__<код>'. Специалист
    // переименовал заведённый бланк мочи в «ОАМ» и сменил код на OAM —
    // ни код, ни название больше не совпадают, но документ тот же. Первая
    // версия предлагала завести URINE снова, и «Завести» перезаписывало
    // правленый вид голым черновиком.
    test('документ бланка под своим id «есть», даже переименованный', () {
      const clinic = 'Buz3jDs7G3rgQCFfwTbA';
      final renamed = existing(
        labBlankDocId(clinic, 'URINE'),
        'ОАМ',
        code: 'OAM',
      );
      final withClinic = planLabBlankSeed([renamed], clinicId: clinic);
      final urine = withClinic.firstWhere((r) => r.template.code == 'URINE');
      expect(urine.alreadyThere, isTrue);
      expect(urine.existing!.id, 'Buz3jDs7G3rgQCFfwTbA__URINE');
      // Документ ДРУГОЙ клиники с тем же кодом — не помеха (его id другой).
      final foreign = planLabBlankSeed([
        existing(labBlankDocId('other', 'URINE'), 'ОАМ', code: 'OAM'),
      ], clinicId: clinic);
      expect(
        foreign.firstWhere((r) => r.template.code == 'URINE').alreadyThere,
        isFalse,
      );
    });
  });
}
