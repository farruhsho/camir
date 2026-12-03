import 'dart:io';

import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/lab_refs/domain/analysis_type_version.dart';
import 'package:cadmir/features/lab_refs/domain/lab_refs_approval.dart';
import 'package:cadmir/features/patients/domain/patient.dart'
    show kSexFemale, kSexMale;
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter_test/flutter_test.dart';

/// Утверждение версии норм: пакет записей (контракт L3), нумерация,
/// предупреждения утверждающему, статус вида, изменения после версии и
/// история.
///
/// Пакет проверяется ЧИСТОЙ функцией, ключ за ключом и против текста
/// firestore.rules: правила проверяют поля поимённо, и опечатка в имени
/// означает отказ заведующему со всеми правами — а без эмулятора её не
/// увидеть.
void main() {
  const marker = 'SERVER_TIME';

  ApprovalWrites build({
    int? current,
    String source = 'HUMA FIA, инструкция, лот 2311',
    String kind = 'reagent_insert',
    String note = '',
    String name = 'Иванова Анна',
    Map<String, dynamic>? snapshot,
  }) => buildApprovalWrites(
    typeId: 'T1',
    clinicId: 'ibn',
    currentVersion: current,
    snapshot: snapshot ?? const <String, dynamic>{'name': 'HUMA FIA'},
    refSource: source,
    refSourceKind: kind,
    changeNote: note,
    approverUid: 'uid-head',
    approverName: name,
    serverTime: marker,
  );

  group('пакет утверждения — ровно контракт L3', () {
    test('документ версии: поле за полем', () {
      final w = build(note: '  первая версия  ');
      expect(w.versionId, 'T1__v1');
      expect(w.version, 1);
      expect(w.versionDoc, <String, dynamic>{
        'clinic_id': 'ibn',
        'analysis_type_id': 'T1',
        'version': 1,
        'snapshot': <String, dynamic>{'name': 'HUMA FIA'},
        'ref_source': 'HUMA FIA, инструкция, лот 2311',
        'ref_source_kind': 'reagent_insert',
        'change_note': 'первая версия',
        'approved_by': 'uid-head',
        'approved_by_name': 'Иванова Анна',
        'approved_at': marker,
      });
      expect(w.versionDoc.keys.toSet(), kVersionDocKeys.toSet());
    });

    test('правка вида: только номер, id версии, кто и когда', () {
      final w = build(current: 2);
      expect(w.typeUpdate, <String, dynamic>{
        'current_version': 3,
        'current_version_id': 'T1__v3',
        'updated_by': 'uid-head',
        'updated_at': marker,
      });
    });

    test('примечание пустое — ключ всё равно есть (набор ключей закрыт)', () {
      expect(build().versionDoc['change_note'], '');
    });

    test('имена ключей совпадают с firestore.rules', () {
      final rules = File('firestore.rules').readAsStringSync();
      final versionKeys = _quoted(
        _between(rules, 'function versionKeys()', '}'),
      );
      expect(
        versionKeys,
        kVersionDocKeys.toSet(),
        reason: 'versionKeys() в правилах и kVersionDocKeys разошлись',
      );
      // Ветка утверждающего у analysis_types: touched().hasOnly([...]).
      final at = rules.indexOf("touched().hasOnly(['current_version'");
      expect(at, greaterThan(0), reason: 'ветка утверждения в правилах');
      final branch = _quoted(rules.substring(at, rules.indexOf(']', at)));
      expect(branch, build().typeUpdate.keys.toSet());
      // Виды источника — ровно kRefSourceKinds.
      final kindsAt = rules.indexOf('d.ref_source_kind in [');
      expect(kindsAt, greaterThan(0));
      final kinds = _quoted(
        rules.substring(kindsAt, rules.indexOf(']', kindsAt)),
      );
      expect(kinds, kRefSourceKinds.keys.toSet());
    });
  });

  group('нумерация версий', () {
    test('версий не было — 1; была N — N+1; id «<вид>__v<N>»', () {
      expect(build().version, 1);
      expect(build(current: 1).version, 2);
      expect(build(current: 7).version, 8);
      expect(build(current: 7).versionId, 'T1__v8');
      expect(versionDocId('abc', 12), 'abc__v12');
    });

    test('мусорный номер у вида — остановка, а не «версия 1» поверх', () {
      expect(() => build(current: 0), throwsA(isA<ApprovalException>()));
      expect(() => build(current: -3), throwsA(isA<ApprovalException>()));
    });
  });

  group('проверки до записи — словами', () {
    test('источник обязателен: 3..300 знаков, обрезается', () {
      expect(() => build(source: '  ab  '), throwsA(isA<ApprovalException>()));
      expect(() => build(source: 'x' * 301), throwsA(isA<ApprovalException>()));
      expect(build(source: '  abc ').versionDoc['ref_source'], 'abc');
      expect(build(source: 'x' * 300).versionDoc['ref_source'], hasLength(300));
    });

    test('вид источника — только из четырёх; бумажного бланка нет', () {
      expect(kRefSourceKinds.keys.toSet(), <String>{
        'reagent_insert',
        'analyzer_manual',
        'guideline',
        'lab_validation',
      });
      for (final label in kRefSourceKinds.values) {
        expect(label.toLowerCase(), isNot(contains('бланк')));
      }
      expect(
        () => build(kind: 'paper_form'),
        throwsA(isA<ApprovalException>()),
      );
      expect(() => build(kind: ''), throwsA(isA<ApprovalException>()));
    });

    test('примечание до 500 знаков', () {
      expect(build(note: 'я' * 500).versionDoc['change_note'], hasLength(500));
      expect(() => build(note: 'я' * 501), throwsA(isA<ApprovalException>()));
    });

    test('без ФИО утверждать нельзя — имя стоит в версии и на бланках', () {
      final e = _error(() => build(name: '   '));
      expect(e, contains('ФИО'));
      expect(() => build(name: 'я' * 121), throwsA(isA<ApprovalException>()));
      expect(
        build(name: '  Петров П. ').versionDoc['approved_by_name'],
        'Петров П.',
      );
    });
  });

  group('предупреждения утверждающему', () {
    test('нет нормы — флага не будет; число склоняется', () {
      final t = _panel([
        _c('A', unit: 'г/л'),
        _c('B', unit: 'г/л'),
        _c('C', unit: 'г/л'),
        _c('D', unit: 'г/л', refs: const [RefRule(low: 1, high: 2)]),
      ]);
      expect(
        approvalWarnings(t),
        contains(
          'У 3 показателей нет нормы — флаг для них ставиться не будет.',
        ),
      );
      expect(
        approvalWarnings(_panel([_c('A', unit: 'г/л')])),
        contains(
          'У 1 показателя нет нормы — флаг для него ставиться не будет.',
        ),
      );
      expect(rowsCountPhrase(21), 'у 21 показателя');
      expect(rowsCountPhrase(11), 'у 11 показателей');
      expect(rowsCountPhrase(5), 'у 5 показателей');
    });

    test('единица пустая (HUMA FIA) — пустая колонка «Ед.»', () {
      final t = _panel([
        _c('DD', refs: const [RefRule(high: 550, highStrict: true)]),
        _c('PCT', refs: const [RefRule(high: 0.5, highStrict: true)]),
      ]);
      expect(
        approvalWarnings(t),
        contains(
          'У 2 показателей не указана единица — в колонке «Ед.» бланка будет '
          'пусто.',
        ),
      );
    });

    test('норма только словами — на бланке есть, флага нет', () {
      final t = _panel([
        _c(
          'KET',
          valueType: kValueSemiQuant,
          options: const ['−', '+', '++', '+++'],
          refs: const [RefRule(refText: 'Отсутствует')],
        ),
      ]);
      final w = approvalWarnings(t);
      expect(
        w,
        contains(
          'У 1 показателя норма только словами — на бланке она будет, а флаг '
          '«выше/ниже нормы» ставиться не будет.',
        ),
      );
      expect(w.where((x) => x.contains('нет нормы')), isEmpty);
    });

    test('норма только по полу — без пола оценка невозможна', () {
      final t = _panel([
        _c(
          'CREA',
          unit: 'мкмоль/л',
          refs: const [
            RefRule(sex: kSexMale, low: 53, high: 97),
            RefRule(sex: kSexFemale, low: 44, high: 80),
          ],
        ),
      ]);
      expect(
        approvalWarnings(t),
        contains(
          'У 1 показателя числовые нормы заданы только по полу — пациенту без '
          'пола в карте оценка будет невозможна.',
        ),
      );
    });

    test('выбор без вариантов — вносить не из чего', () {
      final t = _panel([_c('COL', valueType: kValueChoice)]);
      expect(
        approvalWarnings(t),
        contains(
          'У 1 показателя с выбором ответа нет вариантов — внести такой '
          'результат будет не из чего.',
        ),
      );
    });

    test('всё на месте — предупреждений нет', () {
      final t = _panel([
        _c('A', unit: 'г/л', refs: const [RefRule(low: 63, high: 84)]),
        _c('F', valueType: kValuePosNeg, normalOptions: const ['отрицательно']),
      ]);
      expect(approvalWarnings(t), isEmpty);
    });

    test('ничего не запрещают: блокирует только негодный шаблон и архив', () {
      final noNorms = _panel([_c('A'), _c('B')]);
      expect(approvalWarnings(noNorms), isNotEmpty);
      expect(approvalBlockers(noNorms), isEmpty);
      expect(approvalBlockers(_panel(const [])), isNotEmpty);
      expect(
        approvalBlockers(
          AnalysisType(
            id: 'x',
            name: 'Старый',
            resultType: kResultPanel,
            components: [_c('A')],
            archived: true,
          ),
        ).first,
        contains('архиве'),
      );
    });
  });

  group('статус вида и изменения после версии', () {
    final draft = _panel([
      _c('A', unit: 'г/л', refs: const [RefRule(low: 63, high: 84)]),
      _c('B', unit: 'г/л', paperLabel: '(35-55 г/л)'),
    ], currentVersion: 1);

    AnalysisTypeVersion versionOf(AnalysisType t, {int n = 1}) =>
        AnalysisTypeVersion.fromMap(<String, dynamic>{
          'clinic_id': 'ibn',
          'analysis_type_id': t.id,
          'version': n,
          'snapshot': draftSnapshotMap(t),
          'ref_source': 'Вкладыш, лот 1',
          'ref_source_kind': 'reagent_insert',
          'change_note': '',
          'approved_by': 'u',
          'approved_by_name': 'Иванова Анна',
          'approved_at': Timestamp.fromDate(DateTime.utc(2026, 12, 4, 4, 5)),
        }, id: versionDocId(t.id, n));

    test('нет версии — черновик; совпадает — утверждена', () {
      final noVersion = _panel([_c('A')]);
      expect(typeApprovalStatus(noVersion, null), TypeApprovalKind.draftOnly);
      expect(
        typeStatusLabel(TypeApprovalKind.draftOnly, noVersion),
        'Черновик — нормы не утверждены',
      );
      expect(
        typeApprovalStatus(draft, versionOf(draft)),
        TypeApprovalKind.approved,
      );
      expect(describeDraftChanges(draft, versionOf(draft)), isEmpty);
    });

    test('версия не прочитана — «неизвестно», не «утверждено»', () {
      expect(typeApprovalStatus(draft, null), TypeApprovalKind.versionUnknown);
      expect(
        typeStatusLabel(
          TypeApprovalKind.versionUnknown,
          draft,
          versionFailed: true,
        ),
        'Версия 1 не прочитана — состояние норм неизвестно',
      );
    });

    test('«как на бумаге» в снимок не входит и изменением не считается', () {
      final v = versionOf(draft);
      final comps = v.snapshot['components'] as List;
      for (final c in comps) {
        expect((c as Map).containsKey('paper_label'), isFalse);
      }
      final paperEdited = _panel([
        _c('A', unit: 'г/л', refs: const [RefRule(low: 63, high: 84)]),
        _c('B', unit: 'г/л', paperLabel: 'другое на бумаге'),
      ], currentVersion: 1);
      expect(typeApprovalStatus(paperEdited, v), TypeApprovalKind.approved);
    });

    test('правка нормы и единицы — «изменён после версии» с подробностями', () {
      final v = versionOf(draft);
      final edited = _panel([
        _c('A', unit: 'г/л', refs: const [RefRule(low: 60, high: 84)]),
        _c('B', unit: 'мг/л'),
        _c('C', unit: 'ед'),
      ], currentVersion: 1);
      expect(
        typeApprovalStatus(edited, v),
        TypeApprovalKind.changedAfterApproval,
      );
      expect(
        typeStatusLabel(TypeApprovalKind.changedAfterApproval, edited),
        'Черновик изменён после версии 1 — действует версия 1',
      );
      final changes = describeDraftChanges(edited, v);
      expect(changes, contains('«A»: норма 63–84 → 60–84'));
      expect(changes, contains('«B»: единица г/л → мг/л'));
      expect(changes, contains('Добавлен показатель «C»'));
    });

    test('убранная строка и порядок — названы', () {
      final v = versionOf(draft);
      final edited = _panel([_c('B', unit: 'г/л')], currentVersion: 1);
      expect(describeDraftChanges(edited, v), contains('Убран показатель «A»'));
      final swapped = _panel([
        _c('B', unit: 'г/л'),
        _c('A', unit: 'г/л', refs: const [RefRule(low: 63, high: 84)]),
      ], currentVersion: 1);
      expect(
        describeDraftChanges(swapped, v),
        contains('Изменён порядок строк бланка'),
      );
    });
  });

  group('история версий', () {
    AnalysisTypeVersion v(int n, {Object? at, String name = 'Иванова Анна'}) =>
        AnalysisTypeVersion.fromMap(<String, dynamic>{
          'clinic_id': 'ibn',
          'analysis_type_id': 'T1',
          'version': n,
          'snapshot': <String, dynamic>{
            'name': 'Сахар',
            'result_type': 'quantitative',
          },
          'ref_source': 'Клинические рекомендации МЗ КР, 2024',
          'ref_source_kind': 'guideline',
          'change_note': 'нижняя граница',
          'approved_by': 'u',
          'approved_by_name': name,
          'approved_at': at,
        }, id: 'T1__v$n');

    test('новая сверху', () {
      final sorted = sortVersionsNewestFirst([v(1), v(3), v(2)]);
      expect(sorted.map((x) => x.version), [3, 2, 1]);
    });

    test('строки: кто, когда, источник; время не пришло — словами', () {
      final at = DateTime(2026, 12, 4, 10, 15);
      final line = versionApproverLine(v(2, at: Timestamp.fromDate(at)));
      expect(line, 'Иванова Анна · 04.12.2026 10:15');
      expect(
        versionApproverLine(v(2)),
        'Иванова Анна · время ещё не подтверждено сервером',
      );
      expect(
        versionApproverLine(v(2, name: '')),
        startsWith('имя утвердившего не записано'),
      );
      expect(
        versionSourceLine(v(1)),
        'Клинические рекомендации — Клинические рекомендации МЗ КР, 2024',
      );
    });

    test('снимок разбирается как вид — по нему считают флаг', () {
      final x = v(4);
      expect(x.type.id, 'T1');
      expect(x.type.name, 'Сахар');
      expect(x.type.isQuantitative, isTrue);
    });

    test('повреждённый документ — ошибка, а не «версия без норм»', () {
      expect(
        () => AnalysisTypeVersion.fromMap(<String, dynamic>{
          'analysis_type_id': 'T1',
          'version': 1,
        }, id: 'T1__v1'),
        throwsFormatException,
      );
      expect(
        () => AnalysisTypeVersion.fromMap(<String, dynamic>{
          'analysis_type_id': 'T1',
          'version': 1.5,
          'snapshot': <String, dynamic>{},
        }, id: 'T1__v1'),
        throwsFormatException,
      );
    });
  });

  group('гонка: вид изменился, пока смотрели', () {
    final viewed = _panel([
      _c('A', unit: 'г/л', refs: const [RefRule(low: 63, high: 84)]),
    ], currentVersion: 1);

    test('тот же вид — можно', () {
      expect(approvalConflict(viewed: viewed, fresh: viewed), isNull);
    });

    test('другой утвердил версию 2 — остановка словами', () {
      final fresh = _panel(viewed.components, currentVersion: 2);
      final m = approvalConflict(viewed: viewed, fresh: fresh)!;
      expect(m, contains('утверждена версия 2'));
      expect(m, contains('ничего не записано'));
    });

    test('черновик правили — остановка: в версию легло бы невиденное', () {
      final fresh = _panel([
        _c('A', unit: 'г/л', refs: const [RefRule(low: 1, high: 2)]),
      ], currentVersion: 1);
      expect(
        approvalConflict(viewed: viewed, fresh: fresh),
        contains('черновик этого вида изменили'),
      );
    });
  });
}

AnalysisComponent _c(
  String code, {
  String? unit,
  List<RefRule> refs = const <RefRule>[],
  String valueType = kValueNumber,
  List<String> options = const <String>[],
  List<String> normalOptions = const <String>[],
  String? paperLabel,
}) => AnalysisComponent(
  code: code,
  name: code,
  unit: unit,
  refs: refs,
  valueType: valueType,
  options: options,
  normalOptions: normalOptions,
  paperLabel: paperLabel,
);

AnalysisType _panel(List<AnalysisComponent> comps, {int? currentVersion}) =>
    AnalysisType(
      id: 'T1',
      name: 'Панель',
      resultType: kResultPanel,
      components: comps,
      currentVersion: currentVersion,
      currentVersionId: currentVersion == null ? null : 'T1__v$currentVersion',
    );

String _error(void Function() f) {
  try {
    f();
  } on ApprovalException catch (e) {
    return e.message;
  }
  fail('ожидался отказ');
}

String _between(String s, String start, String end) {
  final a = s.indexOf(start);
  expect(a, greaterThanOrEqualTo(0), reason: 'нет «$start» в правилах');
  return s.substring(a, s.indexOf(end, a));
}

Set<String> _quoted(String s) =>
    RegExp(r"'([a-z_]+)'").allMatches(s).map((m) => m.group(1)!).toSet();
