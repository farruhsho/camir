// Фаза 3 «Ибн Сина», группа D: снимок лабораторного бланка (контракт P4).
//
// Снимок — единственный источник печати и дубликата: всё, что уходит
// пациенту, лежит в нём словами, как на бумаге. Здесь проверено поле за
// полем: шапка клиники, пациент, номер исследования, даты по Бишкеку,
// разделы и строки в порядке шаблона, единицы, печатные нормы (и никогда
// норма с бумаги), флаги, комментарий, заключение, подписанты из
// РЕЗУЛЬТАТА. Плюс сторож «снято, но не напечатано».

import 'dart:io';

import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab3_docs_fixtures.dart';

Map<String, dynamic> _snapshot({bool withCard = true, bool template = true}) =>
    labBlankSnapshot(
      record: approvedRecord(),
      template: template ? urineVersion().type : null,
      patient: withCard
          ? LabBlankPatient.fromPatient(cardIvanov())
          : LabBlankPatient.fromRecord(approvedRecord()),
      brand: kIbnBrand,
      shortCode: 'IBS',
      studyNumber: 'IBS-26-000123',
    );

List<Map<String, dynamic>> _sections(Map<String, dynamic> s) =>
    (s['sections'] as List).cast<Map<String, dynamic>>();

Map<String, dynamic> _row(Map<String, dynamic> s, String code) {
  for (final sec in _sections(s)) {
    for (final r in (sec['rows'] as List).cast<Map<String, dynamic>>()) {
      if (r['code'] == code) return r;
    }
  }
  throw StateError('нет строки $code');
}

/// Все ключи вложенных карт снимка (рекурсивно).
Set<String> _keys(Object? v) => switch (v) {
  Map() => <String>{
    for (final e in v.entries) ...<String>{'${e.key}', ..._keys(e.value)},
  },
  List() => <String>{for (final x in v) ..._keys(x)},
  _ => const <String>{},
};

void main() {
  group('Снимок бланка — поле за полем', () {
    final s = _snapshot();

    test('шапка клиники — на момент выдачи, словами', () {
      expect(s['clinic'], <String, dynamic>{
        'title': 'Клиника Тест',
        'subtitle': 'Лабораторная клиника',
        'legal_name': 'ОсОО «Клиника Тест»',
        'inn': '01234567890123',
        'address': 'Бишкек, ул. Тестовая, 1',
        'phone': '+996 555 000 000',
        'email': 'lab@ibn.kg',
        'license_no': 'ЛЦ-000123',
        'lab_name': 'Клинико-диагностическая лаборатория',
        'short_code': 'IBS',
      });
      // Картинок в снимке нет: реестр не должен качать мегабайты логотипов.
      expect(_keys(s), isNot(contains('logo_png')));
      expect(_keys(s), isNot(contains('stamp_png')));
      expect(s.toString(), isNot(contains('not-a-real-logo')));
    });

    test('пациент — из карты: ФИО, дата рождения, возраст на взятие, пол, '
        '№ карты', () {
      expect(s['patient'], <String, dynamic>{
        'patient_id': 'p1',
        'full_name': 'Иванов Иван Петрович',
        'birth_date': '1980-03-15',
        'birth_year': 1980,
        'age': 46,
        'sex': 'm',
        'mrn': '00042',
      });
    });

    test('без карты — только то, что есть в записи; пол и карта не '
        'выдуманы', () {
      final p = _snapshot(withCard: false)['patient'] as Map;
      expect(p, <String, dynamic>{
        'patient_id': 'p1',
        'full_name': 'Иванов Иван',
        'birth_year': 1980,
      });
    });

    test('номер исследования, вид, версия норм', () {
      expect(s['study'], <String, dynamic>{
        'number': 'IBS-26-000123',
        'seq': 123,
        'year': 2026,
      });
      expect(s['analysis'], <String, dynamic>{
        'id': 'an1',
        'type_id': 'urine',
        // Имя вида, а не заголовок с бумаги (там опечатки бланка).
        'title': 'Анализ мочи',
        'code': 'URINE',
        'material': 'моча',
        'template_version': 3,
        'date': '2026-12-04',
      });
      expect(s['status'], 'approved');
    });

    test('даты взятия, выполнения, утверждения — по Бишкеку', () {
      expect(s['dates'], <String, dynamic>{
        'collected': '04.12.2026 09:15',
        'performed': '04.12.2026 11:00',
        'approved': '04.12.2026 14:30',
      });
    });

    test('разделы — в порядке шаблона; строки без раздела — первыми', () {
      expect(
        [for (final sec in _sections(s)) sec['name']],
        [null, 'Физические свойства', 'Микроскопия'],
      );
      expect(
        [
          for (final sec in _sections(s))
            [for (final r in sec['rows'] as List) (r as Map)['code']],
        ],
        [
          ['GLU'],
          ['COLOR', 'PH', 'SG'],
          ['PROT', 'LEU', 'ERY', 'BACT', 'CAST'],
        ],
      );
    });

    test('строки: результат с квалификатором и запятой, единица, норма '
        'печати, флаг, причина без оценки', () {
      expect(_row(s, 'PH'), <String, dynamic>{
        'code': 'PH',
        'name': 'pH',
        'result': '8',
        'norm': '5,0–7,0',
        'flag': 'high',
      });
      expect(_row(s, 'SG'), <String, dynamic>{
        'code': 'SG',
        'name': 'Удельный вес',
        'result': '1,015',
        'unit': 'г/мл',
        'norm': '1,010–1,025',
        'flag': 'normal',
      });
      // «<0,1» — предел прибора, а не 0,1: знак сохраняется.
      expect(_row(s, 'PROT')['result'], '<0,1');
      expect(_row(s, 'LEU'), <String, dynamic>{
        'code': 'LEU',
        'name': 'Лейкоциты',
        'result': '7',
        'unit': 'в п/з',
        'norm': 'М до 3 / Ж до 5',
        'flag': 'high',
      });
      // Нормы нет в утверждённой версии — сказано словами.
      expect(_row(s, 'ERY'), <String, dynamic>{
        'code': 'ERY',
        'name': 'Эритроциты',
        'result': '2',
        'unit': 'в п/з',
        'note': 'не оценивается: в утверждённой версии нет числовой нормы',
      });
      expect(_row(s, 'BACT')['flag'], 'abnormal');
      expect(_row(s, 'BACT')['norm'], 'отрицательно');
      expect(_row(s, 'GLU')['flag'], 'critical_high');
      // Не внесено — «не определялось», а не пропало с бланка.
      expect(_row(s, 'CAST'), <String, dynamic>{
        'code': 'CAST',
        'name': 'Цилиндры',
        'unit': 'в п/з',
        'not_measured': true,
      });
    });

    test('комментарий лаборатории и заключение', () {
      expect(s['lab_comment'], 'Моча мутная');
      expect(s['conclusion'], 'Признаки инфекции мочевых путей');
    });

    test('подписанты — из результата (исполнитель и утвердивший)', () {
      expect(s['signers'], <Map<String, dynamic>>[
        <String, dynamic>{
          'role': 'performer',
          'label': 'Исполнитель',
          'uid': 'u_tech',
          'name': 'Лаборантова Л. Л.',
        },
        <String, dynamic>{
          'role': 'approver',
          'label': 'Утвердил',
          'uid': 'u_head',
          'name': 'Заведующая З. З.',
          'position': 'заведующая лабораторией',
        },
      ]);
    });

    test('норма с бумаги не попадает в снимок ни при какой подаче', () {
      // Снимок версии уже без paper_label; здесь подаём и сам ЧЕРНОВИК с
      // бумажными нормами — утечки быть не должно и тогда.
      final fromDraft = labBlankSnapshot(
        record: approvedRecord(),
        template: urineDraft(),
        patient: LabBlankPatient.fromPatient(cardIvanov()),
        brand: kIbnBrand,
      );
      for (final snap in [s, fromDraft]) {
        expect(snap.toString(), isNot(contains(kPaperSentinel)));
        expect(_keys(snap), isNot(contains('paper_label')));
      }
    });

    test('значения в снимке — только типы Firestore (строки, числа, '
        'списки, карты)', () {
      void check(Object? v, String path) {
        switch (v) {
          case null || String() || num() || bool():
            return;
          case Map():
            for (final e in v.entries) {
              expect(e.key, isA<String>(), reason: path);
              check(e.value, '$path.${e.key}');
            }
          case List():
            for (var i = 0; i < v.length; i++) {
              check(v[i], '$path[$i]');
            }
          default:
            fail('$path: ${v.runtimeType} — не годится для снимка');
        }
      }

      check(s, 'snapshot');
    });
  });

  group('Без утверждённой версии (предварительный)', () {
    test('строки в порядке записи, одной группой, без разделов', () {
      final s = _snapshot(template: false);
      final secs = _sections(s);
      expect(secs, hasLength(1));
      expect(secs.single.containsKey('name'), isFalse);
      // Невнесённая строка у записи без шаблона не выдумывается.
      expect(
        [for (final r in secs.single['rows'] as List) (r as Map)['code']],
        ['COLOR', 'PH', 'SG', 'PROT', 'LEU', 'ERY', 'BACT', 'GLU'],
      );
    });
  });

  test('строка, которой нет в шаблоне, не теряется — «Прочие показатели»', () {
    final doc = approvedAnalysisDoc();
    (doc['results'] as List).add(<String, dynamic>{
      'code': 'OLD',
      'name': 'Убранная строка',
      'value': 5,
    });
    final s = labBlankSnapshot(
      record: approvedRecord(doc: doc),
      template: urineVersion().type,
      patient: LabBlankPatient.fromPatient(cardIvanov()),
      brand: kIbnBrand,
    );
    final last = _sections(s).last;
    expect(last['name'], kLabBlankOtherSection);
    expect((last['rows'] as List).single, containsPair('code', 'OLD'));
  });

  // ── Сторож: снято, но не напечатано ─────────────────────────────────────
  //
  // Класс дефекта «забыли дописать в список»: поле добавили в снимок (оно
  // хранится в реестре), а вёрстка его не читает — бланк молча выходит без
  // него, и «дубликат» потом тоже. Каждый ключ снимка обязан читаться
  // вёрсткой (`lab_blank_pdf.dart`) или стоять в исключениях с причиной.
  test('каждый ключ снимка читается вёрсткой бланка (или исключён с '
      'причиной)', () {
    const exempt = <String, String>{
      'patient_id': 'связь с картой для реестра; на бланке — ФИО и № карты',
      'id': 'id результата — для реестра, не для бумаги',
      'type_id': 'id вида — для реестра',
      'date': 'день записи; на бланке — даты взятия/выполнения/утверждения',
      'status': 'у выдачи всегда approved; режим печати задаёт вызывающий',
      'seq': 'номер исследования печатается целиком (number)',
      'year': 'то же',
    };
    final printer = File(
      'lib/features/lab_docs/presentation/lab_blank_pdf.dart',
    ).readAsStringSync();
    final keys = _keys(_snapshot());
    // Разбор не пуст: иначе сторож ничего не проверяет.
    expect(keys.length, greaterThan(30));
    final missing = [
      for (final k in keys)
        if (!exempt.containsKey(k) && !printer.contains("'$k'")) k,
    ];
    expect(
      missing,
      isEmpty,
      reason:
          'Эти поля снимка вёрстка не читает — на бланке и в дубликате их '
          'не будет. Напечатайте их в labBlankContent или добавьте в '
          'исключения с причиной.',
    );
    // Исключение, которое ничего не покрывает (ключа нет в снимке или
    // вёрстка его уже читает), — заготовленная дыра.
    expect([
      for (final k in exempt.keys)
        if (!keys.contains(k) || printer.contains("'$k'")) k,
    ], isEmpty);
  });
}
