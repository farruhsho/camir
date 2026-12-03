/// Проверка шаблона бланка (вида-панели) ДО записи в справочник.
///
/// ЗАЧЕМ В КЛИЕНТЕ, ЕСЛИ ГРАНИЦА — ПРАВИЛА. Правила Firestore отклонят
/// слишком длинный заголовок или неизвестный ключ шапки, но сотрудник увидит
/// только «Недостаточно прав» и не поймёт, какую из двадцати строк мочи
/// исправить. Пределы здесь — те же, что в правилах (контракт L2 фазы 2);
/// проверка называет строку и поле словами.
library;

import 'analysis_component.dart';
import 'analysis_type.dart';
import 'lab_formula.dart';
import 'ref_rule.dart';

/// Код бланка: латиница, цифры, `_` и `-` (по нему же строится id черновика
/// бланка — `<клиника>__<код>`).
final RegExp kTypeCodePattern = RegExp(r'^[A-Za-z0-9_-]+$');

/// Ошибки шаблона словами (пусто — можно сохранять).
///
/// Поля бланка (код, разделы, шапка, вид значения…) редактор показывает
/// только в клинике с модулем «Лабораторный процесс», но проверяются они
/// всегда: запись идёт документом целиком и должна пройти правила.
List<String> validateTemplate(AnalysisType t) {
  final errors = <String>[];
  void add(String e) => errors.add(e);

  if (t.name.trim().isEmpty) add('Название вида не заполнено');

  final code = t.code?.trim() ?? '';
  if (code.isNotEmpty) {
    if (code.length > kTypeCodeMax) {
      add('Код бланка длиннее $kTypeCodeMax знаков');
    } else if (!kTypeCodePattern.hasMatch(code)) {
      add('Код бланка: только латиница, цифры, «_» и «-»');
    }
  }
  if ((t.paperTitle?.length ?? 0) > kPaperTitleMax) {
    add('Заголовок как на бланке длиннее $kPaperTitleMax знаков');
  }
  if ((t.material?.length ?? 0) > kMaterialMax) {
    add('Биоматериал длиннее $kMaterialMax знаков');
  }

  // Разделы: непустые, без повторов, в пределах.
  if (t.sections.length > kSectionsMax) {
    add('Разделов больше $kSectionsMax');
  }
  final seenSections = <String>{};
  for (final s in t.sections) {
    final n = s.trim();
    if (n.isEmpty) add('Есть раздел без названия');
    // Правила проверяют список разделов склейкой через перевод строки
    // (textList в firestore.rules) и отклоняют элемент с ним — без этой
    // строки человек получил бы «Недостаточно прав» вместо причины.
    if (s.contains('\n') || s.contains('\r')) {
      add('Название раздела «${_short(n)}» — в одну строку');
    }
    if (n.length > kSectionNameMax) {
      add('Название раздела «${_short(n)}» длиннее $kSectionNameMax знаков');
    }
    if (!seenSections.add(n.toLowerCase())) add('Раздел «$n» повторяется');
  }

  if (t.headerFields.length > kHeaderFieldsMax) {
    add('Полей шапки больше $kHeaderFieldsMax');
  }
  for (final f in t.headerFields) {
    if (!kLabHeaderFields.contains(f)) add('Неизвестное поле шапки «$f»');
  }

  if (t.signers.length > kSignersMax) add('Подписей больше $kSignersMax');
  for (final s in t.signers) {
    if (s.trim().isEmpty) add('Есть подпись без текста');
    if (s.contains('\n') || s.contains('\r')) {
      add('Подпись «${_short(s)}» — в одну строку');
    }
    if (s.length > kSignerMax) {
      add('Подпись «${_short(s)}» длиннее $kSignerMax знаков');
    }
  }

  if (t.isPanel) {
    if (t.components.isEmpty) {
      add('В панели нет ни одного показателя');
    }
    if (t.components.length > kComponentsMax) {
      add('Показателей больше $kComponentsMax');
    }
    final codes = <String>{};
    for (final c in t.components) {
      if (c.code.trim().isNotEmpty && !codes.add(c.code)) {
        add('Код показателя ${c.code} повторяется');
      }
    }
    final numberCodes = <String>{
      for (final c in t.components)
        if (c.valueType == kValueNumber) c.code,
    };
    for (var i = 0; i < t.components.length; i++) {
      errors.addAll(
        validateComponent(
          t.components[i],
          row: i + 1,
          otherCodes: codes.difference({t.components[i].code}),
          numberCodes: numberCodes.difference({t.components[i].code}),
          sections: t.sections,
        ),
      );
    }
  }
  return errors;
}

/// Ошибки одной строки панели. [row] — номер строки для текста ошибки
/// (`null` — без номера, для диалога строки).
///
/// [numberCodes] — коды других ЧИСЛОВЫХ строк: формула вычисляемой строки
/// может ссылаться только на них (`null` — не проверять).
List<String> validateComponent(
  AnalysisComponent c, {
  int? row,
  required Set<String> otherCodes,
  required List<String> sections,
  Set<String>? numberCodes,
}) {
  final where = row == null
      ? ''
      : 'Строка $row${c.name.trim().isEmpty ? '' : ' «${_short(c.name)}»'}: ';
  final errors = <String>[];
  void add(String e) => errors.add('$where$e');

  if (c.name.trim().isEmpty) add('нет названия');
  final code = c.code.trim();
  if (code.isEmpty) {
    add('нет кода показателя');
  } else if (code.length > kComponentCodeMax) {
    add('код длиннее $kComponentCodeMax знаков');
  } else if (!kLabCodePattern.hasMatch(code)) {
    add('код — латинская буква, затем буквы, цифры или «_»');
  }
  if (c.decimals < 0 || c.decimals > 6) add('знаков после запятой — от 0 до 6');
  if (!kValueTypes.contains(c.valueType)) add('неизвестный вид значения');
  if (c.section != null && !sections.contains(c.section)) {
    add('раздела «${c.section}» нет в бланке');
  }
  if ((c.section?.length ?? 0) > kComponentSectionMax) {
    add('название раздела длиннее $kComponentSectionMax знаков');
  }

  final answers = c.answerOptions.map((o) => o.toLowerCase()).toSet();
  for (final n in c.normalOptions) {
    if (!answers.contains(n.toLowerCase())) {
      add('нормальный ответ «${_short(n)}» не входит в варианты');
    }
  }
  if (c.normalOptions.isNotEmpty && !c.isOptionType) {
    add('нормальные ответы задаются только у выбора, «+/−» и шкалы');
  }

  if (c.isCalculated) {
    final err = validateLabFormula(
      c.formula ?? '',
      codes: otherCodes,
      selfCode: code.isEmpty ? null : code,
      maxLength: kComponentFormulaMax,
    );
    if (err != null) {
      add(err);
    } else if (numberCodes != null) {
      // Формулу считают только по ИЗМЕРЕННЫМ числам (lab_values.dart):
      // ссылка на текст, выбор или другую формулу (вплоть до цикла X = Y + 1,
      // Y = X − 1) никогда не даёт значения — строка вечно «не вычислено».
      // Редактор принимал такую формулу молча.
      final notNumbers = labFormulaCodes(
        c.formula ?? '',
      ).where((x) => !numberCodes.contains(x)).toList();
      if (notNumbers.isNotEmpty) {
        add(
          'формула считается только по числовым строкам: '
          '${notNumbers.join(', ')} — не число (текст, выбор или другая '
          'формула значения для расчёта не дают)',
        );
      }
    }
  } else if ((c.formula ?? '').trim().isNotEmpty) {
    add('формула задаётся только у вычисляемого показателя');
  }

  if ((c.paperLabel?.length ?? 0) > kComponentPaperLabelMax) {
    add('«как на бумаге» длиннее $kComponentPaperLabelMax знаков');
  }
  if ((c.printLabel?.length ?? 0) > kComponentPrintLabelMax) {
    add('текст нормы для печати длиннее $kComponentPrintLabelMax знаков');
  }

  for (var i = 0; i < c.refs.length; i++) {
    for (final e in validateRefRule(c.refs[i])) {
      add('норма ${i + 1}: $e');
    }
  }
  return errors;
}

/// Ошибки одного правила нормы.
List<String> validateRefRule(RefRule r) {
  final errors = <String>[];
  if (r.ageFrom != null && r.ageFrom! < 0) errors.add('возраст «от» меньше 0');
  if (r.ageTo != null && r.ageTo! < 0) errors.add('возраст «до» меньше 0');
  if (r.ageFrom != null && r.ageTo != null && r.ageFrom! > r.ageTo!) {
    errors.add('возраст «от» больше возраста «до»');
  }
  if (r.low != null && r.high != null) {
    final strictAny = r.lowStrict || r.highStrict;
    if (r.low! > r.high! || (strictAny && r.low! == r.high!)) {
      errors.add('нижняя граница не меньше верхней');
    }
  }
  if (r.lowStrict && r.low == null) {
    errors.add('строгая нижняя граница без числа');
  }
  if (r.highStrict && r.high == null) {
    errors.add('строгая верхняя граница без числа');
  }
  if ((r.refText?.length ?? 0) > kRefTextMax) {
    errors.add('норма словами длиннее $kRefTextMax знаков');
  }
  final hasAny =
      r.low != null ||
      r.high != null ||
      r.criticalLow != null ||
      r.criticalHigh != null ||
      (r.refText ?? '').trim().isNotEmpty;
  if (!hasAny) errors.add('пустое правило: нет ни границ, ни нормы словами');
  // Критическая граница без нормы от/до: такое правило ничего не говорит о
  // том, нормально ли значение между границами, а будучи более частным
  // (пол, возраст), оно ЗАСЛОНЯЛО бы общее правило с нормой — и АЛТ 120 у
  // мужчины терял бы флаг «выше нормы». Отказ здесь, а не молчаливая
  // «норма» на бланке.
  if (!r.hasRange && r.hasCritical) {
    errors.add(
      'критическая граница без нормы «от/до»: укажите норму — по одной '
      'критической границе показатель не оценивается',
    );
  }
  return errors;
}

/// Предупреждения строки — НЕ запрещают запись, но говорят, чего не хватает
/// для работы.
///
/// Варианты выбора у цвета, прозрачности, запаха мочи утверждает специалист
/// (PLAN §4.3), и программа придумывать их не вправе — черновик заводится
/// без них. Но ввести такую строку выбором нельзя, и это надо сказать.
List<String> componentWarnings(AnalysisComponent c) => <String>[
  if (c.isOptionType && c.answerOptions.isEmpty)
    'варианты ответа не заданы — выбрать будет не из чего',
  if (c.isNumber && (c.unit ?? '').trim().isEmpty) 'единица не утверждена',
];

String _short(String s) => s.length <= 30 ? s : '${s.substring(0, 30)}…';
