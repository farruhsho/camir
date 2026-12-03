import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:flutter_test/flutter_test.dart';

/// Сторож модулей, оплаты и приостановки клиники в правилах Firestore/Storage.
///
/// ЗАЧЕМ. Модуль клиники — единица продажи: выключенный скрыт в интерфейсе И
/// закрыт в firestore.rules условием `moduleOn('<ключ>')`. Правильность здесь
/// держится на том, что человек не забудет:
///  * дописать `moduleOn` в КАЖДЫЙ оператор allow коллекции модуля — несколько
///    `allow update` это ИЛИ, и один пропущенный оператор открывает коллекцию
///    целиком;
///  * решить про новую коллекцию, модуль она или ядро;
///  * держать список `modulesV2()` в правилах равным [kModulesAddedInV2] и
///    льготное окно оплаты равным [kPaymentGraceDays];
///  * держать граф зависимостей `moduleDepsOk()` в правилах равным
///    `requires`/`requiresAny` из [kModuleCatalog].
/// Забывание ничем не наказывается до прода: эмулятор зелёный, а клиника
/// получает либо доступ к не купленному, либо — при расхождении списков —
/// пропажу приёмов врача у всех действующих клиник в момент выкатки.
///
/// Сторож проверяется тем, что он охраняет: тест «сторож видит то, что
/// охраняет» портит копию правил и требует, чтобы сторож это увидел.
void main() {
  // Окончания строк приводятся к LF. В репозитории core.autocrlf=true, и в
  // основном checkout правила лежат в CRLF: многострочный фрагмент для
  // порчи («…\n        && moduleOn('payroll')») в таком тексте не
  // находился, и `flutter test` краснел при верных правилах. .gitattributes
  // (`*.rules text eol=lf`) держит LF и в рабочей копии, но сторож не должен
  // зависеть от того, как файл выписан.
  final rules = _lf(File('firestore.rules').readAsStringSync());
  final storage = _lf(File('storage.rules').readAsStringSync());

  test('modulesV2() в правилах — ровно kModulesAddedInV2', () {
    final m = RegExp(
      r'function modulesV2\(\)\s*\{\s*return\s*\[(.*?)\];',
      dotAll: true,
    ).firstMatch(rules);
    expect(m, isNotNull, reason: 'В firestore.rules нет function modulesV2().');
    final keys = RegExp(
      r"'([a-z_]+)'",
    ).allMatches(m!.group(1)!).map((e) => e.group(1)!).toList();
    expect(
      keys.toSet(),
      kModulesAddedInV2,
      reason:
          'Клиент (Clinic.fromMap) и правила по-разному понимают старый '
          'список модулей: клиника увидит раздел, а правила его закроют, '
          'или наоборот.',
    );
    expect(keys.length, keys.toSet().length, reason: 'Повтор ключа в списке.');
  });

  test('льготное окно оплаты в правилах — kPaymentGraceDays', () {
    final re = RegExp(
      r"paid_until', null\)\s*\+\s*duration\.value\((\d+),\s*'d'\)",
    );
    for (final (name, text) in [
      ('firestore.rules', rules),
      ('storage.rules', storage),
    ]) {
      final days = re
          .allMatches(text)
          .map((e) => int.parse(e.group(1)!))
          .toList();
      expect(
        days,
        isNotEmpty,
        reason: '$name: не найдено окно paid_until + duration.value(N, "d").',
      );
      for (final d in days) {
        expect(
          d,
          kPaymentGraceDays,
          reason:
              '$name: окно $d дн., а клиент считает $kPaymentGraceDays — '
              'баннер «льготный период» и правила разойдутся.',
        );
      }
    }
  });

  test('Storage проверяет модуль «Вложения» тем же ключом', () {
    expect(storage, contains("hasAny(['$kModAttachments'])"));
    // storage.rules считает документ без modules_v: 2 «вложения включены» —
    // это верно, только пока вложения — модуль версии 2.
    expect(kModulesAddedInV2, contains(kModAttachments));
    // Графа зависимостей в storage.rules нет: он верен, только пока у
    // «Вложений» нет модулей-источников.
    final info = moduleInfo(kModAttachments)!;
    expect(
      info.requires.isEmpty && info.requiresAny.isEmpty,
      isTrue,
      reason:
          '«Вложения» получили зависимость — допишите её в storage.rules, '
          'иначе файлы останутся открыты там, где клиент модуль снимает.',
    );
  });

  test('каждая коллекция модуля закрыта moduleOn в каждом операторе allow', () {
    final problems = moduleGateProblems(rules);
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('зависимости модулей в правилах — ровно kModuleCatalog', () {
    final problems = moduleDepsProblems(rules);
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('состав модулей пишется с признаком, которого ждут правила', () {
    // Правило clinics пропускает смену modules/modules_v только с
    // modules_at == request.time (иначе вкладка прежней сборки молча
    // выключала модули версии 2). Клиент, который этот признак не пишет,
    // получит отказ на каждом переключателе модулей, — а эмулятор этого не
    // покажет: тесты правил пишут признак сами.
    final requires = RegExp(
      r"get\('modules_at', null\)\s*==\s*request\.time",
    ).hasMatch(_stripComments(rules));
    if (!requires) return;
    final repo = _lf(
      File(
        'lib/features/clinics/data/clinics_repository.dart',
      ).readAsStringSync(),
    );
    final fields = RegExp(
      r'Map<String, dynamic> _modulesFields\((.*?)\n  \}',
      dotAll: true,
    ).firstMatch(repo);
    expect(
      fields,
      isNotNull,
      reason: 'В clinics_repository.dart не найден _modulesFields.',
    );
    expect(
      fields!.group(1),
      matches(RegExp(r"'modules_at':\s*FieldValue\.serverTimestamp\(\)")),
      reason:
          '_modulesFields не пишет modules_at: FieldValue.serverTimestamp(), '
          'а firestore.rules без него не дадут сменить состав модулей.',
    );
  });

  test('сторож одинаково читает правила в LF и в CRLF', () {
    final crlf = rules.replaceAll('\n', '\r\n');
    expect(moduleGateProblems(crlf), isEmpty);
    expect(moduleDepsProblems(crlf), isEmpty);
  });

  test('сторож видит то, что охраняет (испорченные копии правил)', () {
    // Тот, кто правит правила, не обязан помнить про этот тест — но если
    // фрагмент, который портится ниже, исчез, проверку надо обновить, а не
    // молча «пройти».
    String spoil(String from, String to) {
      expect(rules, contains(from), reason: 'Фрагмент для порчи не найден.');
      return rules.replaceFirst(from, to);
    }

    // 1) Пропущен moduleOn в одном операторе.
    expect(
      moduleGateProblems(
        spoil(
          "allow read: if hasPerm('fibroscan.read') && moduleOn('fibroscan')",
          "allow read: if hasPerm('fibroscan.read')",
        ),
      ),
      isNotEmpty,
    );
    // 2) moduleOn стоит, но через ИЛИ — то есть ничего не закрывает.
    expect(
      moduleGateProblems(
        spoil(
          "allow read: if hasPerm('orders.read') && moduleOn('orders')",
          "allow read: if hasPerm('orders.read') || moduleOn('orders')",
        ),
      ),
      isNotEmpty,
    );
    // 3) Опечатка в ключе модуля.
    expect(
      moduleGateProblems(
        spoil(
          "allow create: if hasPerm('encounters.write') && moduleOn('therapy')",
          "allow create: if hasPerm('encounters.write') && moduleOn('therapi')",
        ),
      ),
      isNotEmpty,
    );
    // 4) Новая коллекция без решения «модуль или ядро».
    expect(
      moduleGateProblems(
        spoil(
          '    match /clinics/{id} {',
          '    match /new_things/{id} {\n'
              '      allow read: if isActive();\n'
              '    }\n'
              '    match /clinics/{id} {',
        ),
      ),
      isNotEmpty,
    );
    // 5) Вызов в кабинет без модуля «Кабинеты».
    expect(
      moduleGateProblems(
        spoil(
          "&& moduleOn('reception') && moduleOn('cabinets')",
          "&& moduleOn('reception')",
        ),
      ),
      isNotEmpty,
    );
    // 6) Выплата процента без модуля «Выработка».
    expect(
      moduleGateProblems(
        spoil(
          "&& hasPerm('payroll.manage')\n        && moduleOn('payroll')",
          "&& hasPerm('payroll.manage')",
        ),
      ),
      isNotEmpty,
    );
    // 6а) Новая денежная коллекция без модуля «Касса» в одном операторе:
    //     возврат проходил бы у клиники, не купившей кассу.
    expect(
      moduleGateProblems(
        spoil(
          "&& hasPerm('payments.refund') && moduleOn('payments')\n"
              '        && createSameClinic()\n'
              '        && cashOpenOk(request.resource.data)\n'
              '        && refundFitsPayment(',
          "&& hasPerm('payments.refund')\n"
              '        && createSameClinic()\n'
              '        && cashOpenOk(request.resource.data)\n'
              '        && refundFitsPayment(',
        ),
      ),
      isNotEmpty,
    );
    // 6б) Замок кассы закрыт модулем «Касса» и при правке.
    expect(
      moduleGateProblems(
        spoil(
          "allow update: if (registerOpens(rid) || registerReleases())\n"
              "        && hasPerm('payments.create') && moduleOn('payments')",
          "allow update: if (registerOpens(rid) || registerReleases())\n"
              "        && hasPerm('payments.create')",
        ),
      ),
      isNotEmpty,
    );
    // 7) Забыта зависимость: «Долги» снова работают без «Кассы».
    expect(
      moduleDepsProblems(
        spoil("\n          && (m != 'debts' || rawHave(d, 'payments'))", ''),
      ),
      isNotEmpty,
    );
    // 8) Зависимость не та: извещения ф.058 «зависят» от лаборатории.
    expect(
      moduleDepsProblems(
        spoil(
          "(m != 'notices' || rawHave(d, 'encounters'))",
          "(m != 'notices' || rawHave(d, 'analyses'))",
        ),
      ),
      isNotEmpty,
    );
    // 9) «Хотя бы один из» потерял вариант.
    expect(
      moduleDepsProblems(
        spoil(
          "\n              || rawHave(d, 'fibroscan') || rawHave(d, 'therapy'))",
          "\n              || rawHave(d, 'fibroscan'))",
        ),
      ),
      isNotEmpty,
    );
    // 10) Граф есть, но не подключён: moduleOn его не спрашивает.
    expect(
      moduleDepsProblems(
        spoil('|| (rawHave(d, m) && moduleDepsOk(d, m));', '|| rawHave(d, m);'),
      ),
      isNotEmpty,
    );
    // 11) Клауза, которую сторож не умеет прочитать, — не «пропустить молча».
    expect(
      moduleDepsProblems(
        spoil(
          "(m != 'cabinets' || rawHave(d, 'reception'))",
          "(m != 'cabinets' || 'reception' in d.modules)",
        ),
      ),
      isNotEmpty,
    );
    // 12) Клауза есть, но модуля нет в быстром списке «m in [...]»: правило
    //     пропустило бы её не глядя — «Долги» без «Кассы» снова открыты.
    expect(
      moduleDepsProblems(
        spoil(
          "!(m in ['cabinets', 'debts', 'payroll'",
          "!(m in ['cabinets', 'payroll'",
        ),
      ),
      isNotEmpty,
    );
    // 13) Фискальная смена снова под «Кассой»: ККМ получила бы клиника без
    //     кассового аппарата.
    expect(
      moduleGateProblems(
        spoil(
          "&& kkmRegisterOk(request.resource.data.register_id,\n"
              "                         request.resource.data.clinic_id)\n"
              "        && hasPerm('kkm.manage') && moduleOn('kkm')",
          "&& kkmRegisterOk(request.resource.data.register_id,\n"
              "                         request.resource.data.clinic_id)\n"
              "        && hasPerm('kkm.manage') && moduleOn('payments')",
        ),
      ),
      isNotEmpty,
    );
    // 14) Привязка чека ККМ к платежу без модуля «ККМ».
    expect(
      moduleGateProblems(
        spoil(
          "|| hasPerm('kkm.manage'))\n        && moduleOn('kkm')\n",
          "|| hasPerm('kkm.manage'))\n",
        ),
      ),
      isNotEmpty,
    );
    // 15) Привязка чека ККМ к возврату без модуля «ККМ».
    expect(
      moduleGateProblems(
        spoil(
          "&& moduleOn('payments') && moduleOn('kkm')\n        && sameClinic();",
          "&& moduleOn('payments')\n        && sameClinic();",
        ),
      ),
      isNotEmpty,
    );
    // 16) «ККМ» работает без «Кассы»: клауза зависимости потеряна.
    expect(
      moduleDepsProblems(
        spoil("\n          && (m != 'kkm' || rawHave(d, 'payments'))", ''),
      ),
      isNotEmpty,
    );
    // 17) Модуль без клаузы («Финансы») правила начали проверять — клауза
    //     «Финансы → Касса» теперь обязательна.
    expect(
      moduleDepsProblems(
        spoil(
          "allow read: if hasPerm('payments.read') && moduleOn('debts')",
          "allow read: if hasPerm('payments.read') && moduleOn('debts')\n"
              "        && moduleOn('finance')",
        ),
      ),
      isNotEmpty,
    );
    // 18) «Несколько услуг в посещении» работает без «Регистратуры»:
    //     клауза зависимости потеряна.
    expect(
      moduleDepsProblems(
        spoil(
          "\n          && (m != 'lab_reception' || rawHave(d, 'reception'))",
          '',
        ),
      ),
      isNotEmpty,
    );
    // 19) Посещение из строк снова записывается в клинике без модуля
    //     (у «Цадмир (основная)» его нет).
    expect(
      labReceptionGateProblems(
        spoil(
          "            || clinicHasModule(myClinic(), 'lab_reception'));",
          "            || true);",
        ),
      ),
      isNotEmpty,
    );
    // 20) Проверка модуля ушла внутрь «ИЛИ» с прежней записью — она ничего
    //     не закрывает.
    expect(
      labReceptionGateProblems(
        spoil(
          "        && visitCashOk(request.resource.data)\n"
              "        && (request.resource.data.get('items', null) == null",
          "        && (visitCashOk(request.resource.data)\n"
              "        || (request.resource.data.get('items', null) == null",
        ).replaceFirst(
          "            || clinicHasModule(myClinic(), 'lab_reception'));",
          "            || clinicHasModule(myClinic(), 'lab_reception')));",
        ),
      ),
      isNotEmpty,
    );
  });

  test('физическое удаление закрыто везде, кроме решённых исключений', () {
    final problems = deleteGateProblems(rules);
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('сторож удаления видит то, что охраняет', () {
    String spoil(String from, String to) {
      expect(rules, contains(from), reason: 'Фрагмент для порчи не найден.');
      return rules.replaceFirst(from, to);
    }

    // 1) Сотрудника снова можно удалить.
    expect(
      deleteGateProblems(
        spoil(
          '      // (ветки update выше), и вход закрывается так же надёжно.\n'
              '      allow delete: if false;',
          '      allow delete: if isSuper();',
        ),
      ),
      isNotEmpty,
    );
    // 2) Удаление спряталось в `allow write`.
    expect(
      deleteGateProblems(
        spoil(
          '      allow create: if isPlatform()\n'
              '        || (isSuper() && mirrorOfMyStaff(uid));',
          '      allow write: if isPlatform()\n'
              '        || (isSuper() && mirrorOfMyStaff(uid));',
        ),
      ),
      isNotEmpty,
    );
    // 3) Новая коллекция с удалением.
    expect(
      deleteGateProblems(
        spoil(
          '    match /clinics/{id} {',
          '    match /new_things/{id} {\n'
              '      allow read, delete: if isActive();\n'
              '    }\n'
              '    match /clinics/{id} {',
        ),
      ),
      isNotEmpty,
    );
    // 4) Безусловное `allow delete;` — без `: if`, то есть всем.
    expect(
      deleteGateProblems(
        spoil(
          '      // (ветки update выше), и вход закрывается так же надёжно.\n'
              '      allow delete: if false;',
          '      allow delete;',
        ),
      ),
      isNotEmpty,
    );
    // 5) Исключение закрыли — список сторожа устарел, его надо сократить.
    expect(
      deleteGateProblems(
        spoil(
          "      allow delete: if hasPerm('catalog.manage') && moduleOn('fibroscan')\n"
              '        && sameClinic();',
          '      allow delete: if false;',
        ),
      ),
      isNotEmpty,
    );
  });

  test('«Несколько услуг в посещении» требует «Регистратуру» и закрывает '
      'строки посещения', () {
    // Модуль (фаза 1 «Ибн Сина») своих коллекций не имеет: он открывает
    // форму из нескольких услуг в Регистратуре и запись посещения со
    // строками (visits.items). Скрытая форма не защита, поэтому правило
    // записи посещения спрашивает модуль у САМОЙ клиники — у «Цадмир
    // (основная)» его нет, и посещение со строками там не записать даже
    // прямым запросом. Граф зависимостей сверяет сторож выше; здесь — что
    // каталог говорит то, что решено, и что проверка модуля стоит в правиле.
    expect(moduleInfo(kModLabReception)?.requires, <String>{kModReception});
    expect(kModulesAddedInV2, isNot(contains(kModLabReception)));
    expect(
      rules,
      contains("(m != 'lab_reception' || rawHave(d, 'reception'))"),
    );
    final problems = labReceptionGateProblems(rules);
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('«ККМ» — модуль своих коллекций и требует «Кассу»', () {
    // Сторож выше сверяет правила с каталогом; здесь — что каталог и
    // список сторожа говорят про ККМ то, что решено (docs/finance/PLAN.md,
    // раздел ККМ): коллекции ККМ — модуль «ККМ», и он без «Кассы» не живёт.
    expect(_gatedAll['kkm_shifts'], kModKkm);
    expect(_gatedAll['kkm_locks'], kModKkm);
    expect(moduleInfo(kModKkm)?.requires, <String>{kModPayments});
    expect(rules, contains("(m != 'kkm' || rawHave(d, 'payments'))"));
  });
}

String _lf(String s) => s.replaceAll('\r\n', '\n');

/// Нарушения «посещение из строк — только с модулем lab_reception» (пусто —
/// всё в порядке).
///
/// ЗАЧЕМ. Посещение со строками (`items`) записывает только форма модуля
/// «Несколько услуг в посещении», а у живой клиники модуль выключен. Если
/// проверку модуля из `allow create` посещения потерять (или спрятать во
/// «ИЛИ»), эмулятор останется зелёным на всех тестах, где модуль включён, —
/// а прямой запрос в клинике без модуля пройдёт.
List<String> labReceptionGateProblems(String rulesText) {
  final text = _stripComments(_lf(rulesText));
  final visits = _matchBlocks(text)['visits'];
  if (visits == null) return <String>['visits: match-блок не найден'];
  final creates = _allows(
    visits,
  ).where((a) => a.ops.contains('create') || a.ops.contains('write')).toList();
  if (creates.isEmpty) return <String>['visits: нет allow create'];
  final want = RegExp(
    r"^\(request\.resource\.data\.get\('items', null\) == null "
    r"\|\| clinicHasModule\(myClinic\(\), 'lab_reception'\)\)$",
  );
  final problems = <String>[];
  for (final a in creates) {
    final top = _topLevelConjuncts(
      a.condition,
    ).map((c) => c.replaceAll(RegExp(r'\s+'), ' ')).toList();
    if (!top.any(want.hasMatch)) {
      problems.add(
        'visits: allow ${a.ops.join(', ')} без «&& (… items … == null || '
        "clinicHasModule(myClinic(), 'lab_reception'))» на верхнем уровне",
      );
    }
  }
  return problems;
}

/// Расхождения графа зависимостей в правилах (`moduleDepsOk`) с
/// [kModuleCatalog] (пусто — совпадают).
///
/// ЗАЧЕМ. Клиент снимает зависимый модуль без источника ([effectiveModules]),
/// а правила раньше смотрели только на переключатель самого модуля: экран
/// владельца писал «Не работают: Долги (нет «Касса»)», а прямой запрос
/// кассира выставлял счета. Новая зависимость в каталоге, не дописанная в
/// правила, повторила бы это молча.
///
/// Ожидание строится так же, как считает клиент: `requires` — транзитивно
/// (снятый источник снимает и зависимого от зависимого), без модулей ядра
/// ([kCoreModules] клиент добавляет всегда, а в старом документе их может
/// не быть — правила отказали бы там, где клиент пускает).
List<String> moduleDepsProblems(String rulesText) {
  final problems = <String>[];
  final text = _stripComments(_lf(rulesText));
  final known = kAllModules.toSet();

  // Подключение: moduleOn → … → modulesHave → moduleDepsOk.
  String? body(String signature) => RegExp(
    '${RegExp.escape(signature)}\\s*\\{(.*?)\\n    \\}',
    dotAll: true,
  ).firstMatch(text)?.group(1);
  final have = body('function modulesHave(d, m)');
  if (have == null) {
    problems.add('function modulesHave(d, m) не найдена');
  } else if (!have
      .replaceAll(RegExp(r'\s+'), ' ')
      .contains('|| (rawHave(d, m) && moduleDepsOk(d, m))')) {
    problems.add(
      'modulesHave(d, m) обязан требовать «rawHave(d, m) && '
      'moduleDepsOk(d, m)» — иначе граф зависимостей ничего не закрывает',
    );
  }

  // Граф в правилах. Клауза — «(m != 'ключ' || rawHave(d, 'источник'))»:
  // один источник — «все из» (несколько обязательных — несколько клауз),
  // цепочка через || — «хотя бы один из».
  final deps = body('function moduleDepsOk(d, m)');
  final ruleAll = <String, Set<String>>{};
  final ruleAny = <String, Set<String>>{};
  if (deps == null) {
    problems.add('function moduleDepsOk(d, m) не найдена');
  } else {
    final clause = RegExp(
      r"\(m != '([a-z_]+)'\s*\|\|\s*"
      r"(rawHave\(d, '[a-z_]+'\)(?:\s*\|\|\s*rawHave\(d, '[a-z_]+'\))*)\)",
    );
    final parsed = clause.allMatches(deps).toList();
    final total = "m != '".allMatches(deps).length;
    if (parsed.length != total || total == 0) {
      problems.add(
        'moduleDepsOk: разобрано ${parsed.length} клауз из $total — пишите '
        "каждую как «(m != 'ключ' || rawHave(d, 'источник'))»",
      );
    }
    for (final c in parsed) {
      final m = c.group(1)!;
      final keys = RegExp(
        r"'([a-z_]+)'",
      ).allMatches(c.group(2)!).map((e) => e.group(1)!).toList();
      for (final k in {m, ...keys}) {
        if (!known.contains(k)) {
          problems.add('moduleDepsOk: ключа «$k» нет в kAllModules');
        }
      }
      if (keys.length == 1) {
        (ruleAll[m] ??= <String>{}).add(keys.single);
      } else {
        // Две группы «хотя бы один из» у одного модуля сторож не различает —
        // их пока нет; появятся — расширьте сторож, а не склейте группы.
        if (ruleAny.containsKey(m)) {
          problems.add('moduleDepsOk: две группы «хотя бы один из» у «$m»');
        }
        ruleAny[m] = keys.toSet();
      }
    }
    // Быстрый путь «модуль без источников»: !(m in [...]) — список обязан
    // быть ровно ключами клауз. Забытый в нём ключ правило пропустило бы, не
    // разбирая клауз.
    final fast = RegExp(
      r'^\s*return\s*!\(m in \[([^\]]*)\]\)\s*\|\|',
    ).firstMatch(deps);
    if (fast == null) {
      problems.add(
        'moduleDepsOk: нет быстрого пути «return !(m in [...]) || (…)» в '
        'начале — сторож не знает, как правило решает, что граф не нужен',
      );
    } else {
      final listed = RegExp(
        r"'([a-z_]+)'",
      ).allMatches(fast.group(1)!).map((e) => e.group(1)!).toSet();
      final withClauses = {...ruleAll.keys, ...ruleAny.keys};
      if (listed.length != withClauses.length ||
          !listed.containsAll(withClauses)) {
        problems.add(
          'moduleDepsOk: список «m in [...]» '
          '(${(listed.toList()..sort()).join(', ')}) не равен ключам клауз '
          '(${(withClauses.toList()..sort()).join(', ')})',
        );
      }
    }
  }

  // Ожидание из каталога.
  final wantAll = <String, Set<String>>{};
  final wantAny = <String, Set<String>>{};
  for (final info in kModuleCatalog) {
    final closure = <String>{};
    final stack = <String>[...info.requires];
    while (stack.isNotEmpty) {
      final r = stack.removeLast();
      if (closure.add(r)) stack.addAll(moduleInfo(r)?.requires ?? const {});
    }
    closure.removeAll(kCoreModules);
    if (closure.isNotEmpty) wantAll[info.key] = closure;
    // «Хотя бы один из» — только прямой и только из модулей без своих
    // зависимостей: иначе «источник включён» ещё не значит «работает», и
    // одной клаузой hasAny правило этого не выразит.
    final anyGroups = <Set<String>>[
      if (info.requiresAny.isNotEmpty) info.requiresAny,
      for (final r in closure)
        if ((moduleInfo(r)?.requiresAny ?? const {}).isNotEmpty)
          moduleInfo(r)!.requiresAny,
    ];
    if (anyGroups.length > 1) {
      problems.add('${info.key}: несколько групп «хотя бы один из»');
    }
    for (final g in anyGroups) {
      if (g.any(kCoreModules.contains)) continue; // клиент: всегда выполнено
      for (final a in g) {
        final ai = moduleInfo(a);
        if (ai != null &&
            (ai.requires.isNotEmpty || ai.requiresAny.isNotEmpty)) {
          problems.add(
            '${info.key}: «хотя бы один из» содержит «$a» со своими '
            'зависимостями — moduleDepsOk этого не выражает',
          );
        }
      }
      wantAny[info.key] = g;
    }
  }

  // Клауза обязательна у каждого модуля, который правила ПРОВЕРЯЮТ
  // (moduleOn / clinicHasModule), и у каждого, у кого она уже есть (тогда —
  // ровно по каталогу). Модуль, которого правила не проверяют нигде
  // («Финансы» — экран без своих коллекций), клаузы может не иметь: она бы
  // не вычислялась никогда, а ключ в быстром списке стоит выражение на
  // каждом пути с moduleOn, в том числе на оплате приёма. Первый, кто
  // закроет модулем «Финансов» коллекцию, сделает его проверяемым — и
  // сторож потребует клаузу.
  final checked = <String>{
    for (final m in RegExp(r"moduleOn\('([a-z_]+)'\)").allMatches(text))
      m.group(1)!,
    for (final m in RegExp(
      r"clinicHasModule\(myClinic\(\),\s*'([a-z_]+)'\)",
    ).allMatches(text))
      m.group(1)!,
  };
  if (!checked.contains(kModPayments) || checked.length < 10) {
    problems.add(
      'Разобрано всего ${checked.length} проверяемых модулей — сломан разбор '
      'moduleOn/clinicHasModule',
    );
  }
  final relevant = <String>{...checked, ...ruleAll.keys, ...ruleAny.keys};
  wantAll.removeWhere((k, _) => !relevant.contains(k));
  wantAny.removeWhere((k, _) => !relevant.contains(k));

  String show(Map<String, Set<String>> m) => (m.keys.toList()..sort())
      .map((k) => '$k→${(m[k]!.toList()..sort()).join('+')}')
      .join(', ');
  bool same(Map<String, Set<String>> a, Map<String, Set<String>> b) =>
      a.length == b.length &&
      a.entries.every(
        (e) =>
            b[e.key] != null &&
            b[e.key]!.length == e.value.length &&
            b[e.key]!.containsAll(e.value),
      );
  if (!same(ruleAll, wantAll)) {
    problems.add(
      'Зависимости «все из» расходятся.\n'
      '  правила:  ${show(ruleAll)}\n'
      '  каталог:  ${show(wantAll)}',
    );
  }
  if (!same(ruleAny, wantAny)) {
    problems.add(
      'Зависимости «хотя бы один из» расходятся.\n'
      '  правила:  ${show(ruleAny)}\n'
      '  каталог:  ${show(wantAny)}',
    );
  }
  return problems;
}

/// Коллекция → модуль, закрывающий ВСЕ её операторы allow (кроме `if false`).
///
/// Модуль коллекции — тот, кому она принадлежит, откуда бы ни шла запись:
/// оплата в регистратуре и погашение долга пишут `payments`, и без «Кассы»
/// их нет.
const Map<String, String> _gatedAll = <String, String>{
  'visits': kModReception,
  'cabinets': kModCabinets,
  'payments': kModPayments,
  'cash_shifts': kModPayments,
  'cash_withdrawals': kModPayments,
  'cash_expenses': kModPayments,
  // Касса и финансы (docs/finance/PLAN.md §2): замок смены, возвраты,
  // внесения и корректировки — всё это операции «Кассы». Модуль «Финансы и
  // аналитика» (kModFinance) своих коллекций не имеет: это экран поверх
  // этих данных, и закрывать их им значило бы отнять кассу у клиники,
  // купившей кассу без аналитики.
  'cash_registers': kModPayments,
  'payment_refunds': kModPayments,
  'cash_adjustments': kModPayments,
  // Фискальные смены и их замок — модуль «ККМ», а не «Касса»: кассового
  // аппарата нет у каждой клиники. Раньше они стояли под «Кассой», и ККМ
  // получала любая клиника с кассой. «Кассу» «ККМ» требует сама
  // (moduleDepsOk), второй moduleOn для этого не нужен.
  'kkm_shifts': kModKkm,
  'kkm_locks': kModKkm,
  'invoices': kModDebts,
  'payroll_runs': kModPayroll,
  'encounters': kModEncounters,
  'analyses': kModAnalyses,
  'orders': kModOrders,
  'attachments': kModAttachments,
  'products': kModInventory,
  'stock_movements': kModInventory,
  'stock_batches': kModInventory,
  'suppliers': kModInventory,
  'service_materials': kModCosting,
  'devices': kModDevices,
  'fibroscan': kModFibroscan,
  'treatment_courses': kModTherapy,
  'emergency_notices': kModNotices,
};

/// Справочники: читать нужно всем (название вида анализа, прайс у
/// регистратуры), а ЗАПИСЬ — функция модуля, который их ведёт.
const Map<String, String> _gatedWrite = <String, String>{
  'services': kModPayments,
  'expense_categories': kModPayments,
  'analysis_types': kModAnalyses,
  'fibroscan_refs': kModFibroscan,
  'product_categories': kModInventory,
};

/// Модулем закрыто только ЧТЕНИЕ: журнал аудита пишется всегда, иначе
/// выключенный модуль тихо прекратил бы запись (logAudit глотает ошибки).
const Map<String, String> _gatedRead = <String, String>{'audit': kModAudit};

/// Ядро: модулем не закрывается — это решение, а не забывчивость.
const Set<String> _core = <String>{
  'patients',
  // Реквизиты и логотип для чека и бланка (фаза 1 «Ибн Сина»): печатает их
  // любая клиника, с кассой или без, — модулем не закрываются.
  'clinic_settings',
  'icd_codes',
  // Направления пациента — поле карты («Картотека» — ядро), как МКБ. Клиника
  // без «Кассы» направления всё равно ведёт и выбирает при регистрации.
  'referral_kinds',
  'counters',
  'specialists',
  'document_issues',
  'client_errors',
  'staff',
  'clinics',
};

/// Дополнительные модули, которые обязаны стоять хотя бы в одном операторе
/// коллекции (функция другого модуля внутри чужой коллекции).
const Map<String, String> _alsoSomewhere = <String, String>{
  // Вызов в кабинет — правка приёма под модулем «Кабинеты».
  'visits': kModCabinets,
};

/// Модуль, который обязан стоять на верхнем уровне КАЖДОГО `allow update`
/// коллекции (функция другого модуля — единственная правка документа).
///
/// Возврат неизменен, его единственная правка — привязка номера чека ККМ
/// возврата: без модуля «ККМ» её быть не должно. Привязка чека к ПЛАТЕЖУ
/// живёт в общем allow update платежа вместе с возвратом — её модуль
/// проверяется внутри fiscalAttachUpdate() (см. [moduleGateProblems]).
const Map<String, String> _gatedUpdateToo = <String, String>{
  'payment_refunds': kModKkm,
};

const Set<String> _readOps = <String>{'read', 'get', 'list'};
const Set<String> _writeOps = <String>{'write', 'create', 'update', 'delete'};

/// Все нарушения модульной разметки в тексте правил (пусто — всё в порядке).
List<String> moduleGateProblems(String rulesText) {
  final problems = <String>[];
  final text = _stripComments(_lf(rulesText));
  final known = kAllModules.toSet();

  // Ключи во всех moduleOn('…') — только из kAllModules: опечатка в правилах
  // означала бы модуль, который нельзя включить.
  for (final m in RegExp(r"moduleOn\('([^']*)'\)").allMatches(text)) {
    if (!known.contains(m.group(1))) {
      problems.add(
        'moduleOn(\'${m.group(1)}\'): такого ключа нет в kAllModules',
      );
    }
  }

  final blocks = _matchBlocks(text);
  // Разбор сломался — сторож ничего не проверил бы. Молча «пройти» в этом
  // случае — худшее из возможных поведений.
  if (blocks.length < 30) {
    problems.add(
      'Разобрано всего ${blocks.length} match-блоков — сломан разбор',
    );
  }

  final classified = <String>{
    ..._gatedAll.keys,
    ..._gatedWrite.keys,
    ..._gatedRead.keys,
    ..._core,
  };
  for (final name in classified) {
    if (!blocks.containsKey(name)) {
      problems.add('$name: в списках сторожа есть, в правилах match нет');
    }
  }

  var allowCount = 0;
  for (final MapEntry(key: name, value: body) in blocks.entries) {
    if (!classified.contains(name)) {
      problems.add(
        '$name: коллекция не отнесена ни к модулю, ни к ядру — решите и '
        'допишите в test/rules_modules_guard_test.dart',
      );
      continue;
    }
    final allows = _allows(body);
    allowCount += allows.length;
    for (final a in allows) {
      if (a.condition.trim() == 'false') continue;
      final String? need;
      if (_gatedAll.containsKey(name)) {
        need = _gatedAll[name];
      } else if (_gatedWrite.containsKey(name) &&
          a.ops.any(_writeOps.contains)) {
        need = _gatedWrite[name];
      } else if (_gatedRead.containsKey(name) && a.ops.any(_readOps.contains)) {
        need = _gatedRead[name];
      } else {
        need = null;
      }
      if (need == null) continue;
      if (!known.contains(need)) {
        problems.add('$name: ключ «$need» сторожа не из kAllModules');
      }
      if (!_topLevelConjuncts(a.condition).contains("moduleOn('$need')")) {
        problems.add(
          '$name: allow ${a.ops.join(', ')} без «&& moduleOn(\'$need\')» '
          'на верхнем уровне условия',
        );
      }
    }
    final extra = _alsoSomewhere[name];
    if (extra != null &&
        !allows.any(
          (a) => _topLevelConjuncts(a.condition).contains("moduleOn('$extra')"),
        )) {
      problems.add('$name: ни один allow не требует moduleOn(\'$extra\')');
    }
    final onUpdate = _gatedUpdateToo[name];
    if (onUpdate != null) {
      final updates = allows.where(
        (a) =>
            a.condition.trim() != 'false' &&
            a.ops.any((o) => o == 'update' || o == 'write'),
      );
      if (updates.isEmpty) {
        problems.add('$name: нет allow update, а сторож ждёт его');
      }
      for (final a in updates) {
        if (!_topLevelConjuncts(
          a.condition,
        ).contains("moduleOn('$onUpdate')")) {
          problems.add(
            '$name: allow update без «&& moduleOn(\'$onUpdate\')» на '
            'верхнем уровне условия',
          );
        }
      }
    }
  }
  if (allowCount < 80) {
    problems.add(
      'Разобрано всего $allowCount операторов allow — сломан разбор',
    );
  }

  // Выплата процента (ветка в cash_withdrawals/cash_expenses) — функция
  // модуля «Выработка»: проверяется внутри payrollPayout().
  final payout = RegExp(
    r'function payrollPayout\(\)\s*\{(.*?)\n    \}',
    dotAll: true,
  ).firstMatch(text);
  if (payout == null) {
    problems.add('function payrollPayout() не найдена');
  } else {
    final ret = RegExp(
      r'return(.*?);',
      dotAll: true,
    ).firstMatch(payout.group(1)!)?.group(1);
    if (ret == null ||
        !_topLevelConjuncts(ret).contains("moduleOn('$kModPayroll')")) {
      problems.add('payrollPayout(): нет «&& moduleOn(\'$kModPayroll\')»');
    }
  }

  // Привязка номера чека ККМ к платежу (ветка allow update платежа) —
  // функция модуля «ККМ»: проверяется внутри fiscalAttachUpdate(), а не в
  // общем операторе, где рядом идёт возврат (refundUpdate) — один из самых
  // тяжёлых путей правил по пределу в 1000 выражений.
  final fiscal = RegExp(
    r'function fiscalAttachUpdate\(\)\s*\{(.*?)\n    \}',
    dotAll: true,
  ).firstMatch(text);
  if (fiscal == null) {
    problems.add('function fiscalAttachUpdate() не найдена');
  } else {
    final ret = RegExp(
      r'return(.*?);',
      dotAll: true,
    ).firstMatch(fiscal.group(1)!)?.group(1);
    if (ret == null ||
        !_topLevelConjuncts(ret).contains("moduleOn('$kModKkm')")) {
      problems.add('fiscalAttachUpdate(): нет «&& moduleOn(\'$kModKkm\')»');
    }
  }
  final payments = blocks['payments'];
  if (payments != null &&
      !_allows(
        payments,
      ).any((a) => a.condition.contains('fiscalAttachUpdate()'))) {
    problems.add(
      'payments: привязка чека ККМ ушла из fiscalAttachUpdate() — проверьте, '
      'что новая ветка закрыта moduleOn(\'$kModKkm\'), и обновите сторож',
    );
  }
  return problems;
}

/// Коллекции, где физическое удаление ПОКА оставлено, — с причиной.
///
/// ЗАЧЕМ СТОРОЖ. Медицинские, денежные записи и справочники не удаляют —
/// архивируют (п. 3 принципов проекта). Фаза 0 «Ибн Сина» закрыла удаление у
/// сотрудников, зеркала исполнителей, склада и справочников: раньше супер-
/// админ стирал вид анализа, и у старых результатов молча пропадали норма и
/// флаг, а удалённый профиль сотрудника делал безымянными его платежи и
/// записи журнала. Новая коллекция с `allow delete` (или с `allow write`,
/// который включает удаление) повторила бы это без единого красного теста:
/// эмулятор проверяет только то, о чём тест спросили.
const Map<String, String> _deleteAllowed = <String, String>{
  // Пороги стадии фиброза: поля active нет, «Восстановить стандартные»
  // удаляет их пакетом, а архив, не выбывающий из расчёта стадии, дал бы
  // неверную стадию. Отдельная задача (docs/ibn_sina/PLAN.md, «Проверка
  // плана», п. 23).
  'fibroscan_refs': 'пороги стадии фиброза — отдельная задача',
};

/// Нарушения правила «удаления нет» (пусто — всё в порядке).
List<String> deleteGateProblems(String rulesText) {
  final problems = <String>[];
  final text = _stripComments(_lf(rulesText));
  final blocks = _matchBlocks(text);
  if (blocks.length < 30) {
    problems.add(
      'Разобрано всего ${blocks.length} match-блоков — сломан разбор',
    );
  }
  for (final MapEntry(key: name, value: body) in blocks.entries) {
    // Безусловный `allow delete;` (без `: if`) язык правил тоже принимает —
    // и разрешает удаление всем. Разбор `_allows` ищет только `: if`, поэтому
    // такие операторы собираются отдельно: найдено проверкой фазы 0 — сторож
    // молчал на `allow delete;`, хотя правила с ним компилировались и
    // удаление проходило.
    final deleting =
        <({List<String> ops, String condition})>[
          ..._allows(body),
          ..._bareAllows(body),
        ].where(
          (a) =>
              a.condition.trim() != 'false' &&
              a.ops.any((o) => o == 'delete' || o == 'write'),
        );
    if (_deleteAllowed.containsKey(name)) {
      if (deleting.isEmpty) {
        problems.add(
          '$name: удаление уже закрыто — уберите коллекцию из _deleteAllowed '
          '(test/rules_modules_guard_test.dart)',
        );
      }
      continue;
    }
    for (final a in deleting) {
      problems.add(
        '$name: allow ${a.ops.join(', ')} открывает физическое удаление — '
        'нужен `allow delete: if false` и архив правкой (или решение в '
        '_deleteAllowed с причиной)',
      );
    }
  }
  for (final name in _deleteAllowed.keys) {
    if (!blocks.containsKey(name)) {
      problems.add('$name: в _deleteAllowed есть, в правилах match нет');
    }
  }
  return problems;
}

/// Убирает комментарии `// …` (в правилах `//` вне комментариев не бывает:
/// пути пишутся с одиночной косой).
String _stripComments(String s) => s
    .split('\n')
    .map((l) {
      final i = l.indexOf('//');
      return i < 0 ? l : l.substring(0, i);
    })
    .join('\n');

/// `match /коллекция/{id} { … }` → тело блока. Блок `{document=**}`
/// (deny-by-default) сюда не попадает: его путь начинается не с имени.
Map<String, String> _matchBlocks(String text) {
  final out = <String, String>{};
  for (final m in RegExp(r'match\s+/(\w+)/\{[^}]*\}\s*\{').allMatches(text)) {
    var depth = 1;
    var i = m.end;
    while (i < text.length && depth > 0) {
      final ch = text[i];
      if (ch == '{') depth++;
      if (ch == '}') depth--;
      i++;
    }
    out[m.group(1)!] = text.substring(m.end, i - 1);
  }
  return out;
}

/// Операторы `allow <операции>: if <условие>;` блока.
List<({List<String> ops, String condition})> _allows(String body) => [
  for (final m in RegExp(
    r'allow\s+([a-z,\s]+?)\s*:\s*if\s+(.*?);',
    dotAll: true,
  ).allMatches(body))
    (
      ops: m.group(1)!.split(',').map((e) => e.trim()).toList(),
      condition: m.group(2)!,
    ),
];

/// Безусловные операторы `allow <ops>;` — без `: if`, то есть «всем».
List<({List<String> ops, String condition})> _bareAllows(String body) => [
  for (final m in RegExp(r'allow\s+([a-z,\s]+?)\s*;').allMatches(body))
    (
      ops: m.group(1)!.split(',').map((e) => e.trim()).toList(),
      condition: 'true',
    ),
];

/// Части условия, соединённые `&&` на ВЕРХНЕМ уровне (вне скобок и строк).
/// `moduleOn` внутри `(… || moduleOn(…))` ничего не закрывает — поэтому
/// важен именно верхний уровень.
List<String> _topLevelConjuncts(String cond) {
  final parts = <String>[];
  final buf = StringBuffer();
  var depth = 0;
  var inStr = false;
  for (var i = 0; i < cond.length; i++) {
    final ch = cond[i];
    if (inStr) {
      buf.write(ch);
      if (ch == "'") inStr = false;
      continue;
    }
    if (ch == "'") {
      inStr = true;
    } else if ('([{'.contains(ch)) {
      depth++;
    } else if (')]}'.contains(ch)) {
      depth--;
    } else if (depth == 0 && cond.startsWith('&&', i)) {
      parts.add(buf.toString().trim());
      buf.clear();
      i++;
      continue;
    }
    buf.write(ch);
  }
  parts.add(buf.toString().trim());
  return parts;
}
