import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/session_clock.dart'
    show kSessionMaxHoursMax, kSessionMaxHoursMin;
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

  // Фаза 5г (PHASE5_TZ 3.4, 4.4): срок сеанса клиники — целые часы в тех же
  // пределах, что принимает окно «Клиники»; метка сеансов в Storage — той же
  // формулой, что sessOk в firestore.rules (иначе файл по прямой ссылке
  // открывался бы завершённому входу или закрывался бы живому).
  test('срок сеанса: пределы в правилах — kSessionMaxHoursMin/Max; '
      'метка сеансов в Storage — формула sessOk', () {
    final (lo, hi) = _sessionHoursBounds(rules);
    expect(
      lo,
      kSessionMaxHoursMin,
      reason:
          'clinicFieldsOk: нижний предел $lo ч, клиент — $kSessionMaxHoursMin ч',
    );
    expect(
      hi,
      kSessionMaxHoursMax,
      reason:
          'clinicFieldsOk: верхний предел $hi ч, клиент — $kSessionMaxHoursMax ч',
    );
    const sess =
        "request.auth.token.get('auth_time', 0) > s.get('sessions_valid_after', -1)";
    expect(
      rules,
      contains(sess),
      reason: 'firestore.rules: sessOk не той формы',
    );
    expect(
      storage.replaceAll(RegExp(r'\s+'), ' '),
      contains(
        "request.auth.token.get('auth_time', 0) > "
        "staffData().get('sessions_valid_after', -1)",
      ),
      reason: 'storage.rules: activeStaff() без метки сеансов той же формы',
    );
    // Сторож видит то, что охраняет: испорченная копия правил.
    final spoiled = rules.replaceFirst(
      'request.resource.data.session_max_hours <= $hi',
      'request.resource.data.session_max_hours <= 100',
    );
    expect(_sessionHoursBounds(spoiled).$2, isNot(kSessionMaxHoursMax));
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
          // Фаза 4б: касса и платёж возврата — в refundMoneyOk (документ
          // передаётся аргументом ради запаса), модуль — по-прежнему здесь.
          "&& hasPerm('payments.refund') && moduleOn('payments')\n"
              '        && createSameClinic()\n'
              '        && refundMoneyOk(',
          "&& hasPerm('payments.refund')\n"
              '        && createSameClinic()\n'
              '        && refundMoneyOk(',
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
    // 2) Удаление спряталось в `allow write`. (Фаза 5д: за веткой супера —
    // ветка staff.manage, поэтому фрагмент без «;».)
    expect(
      deleteGateProblems(
        spoil(
          '      allow create: if isPlatform()\n'
              '        || (isSuper() && mirrorOfMyStaff(uid))',
          '      allow write: if isPlatform()\n'
              '        || (isSuper() && mirrorOfMyStaff(uid))',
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

  test('«Лабораторный процесс» (lab_workflow) — без requires, только рядом с '
      '«Анализами» и только у самой клиники', () {
    // PLAN 2.1, вариант 2 (фаза 2 «Ибн Сина»). Модуль в каталоге БЕЗ
    // requires: клауза в moduleDepsOk стоила бы выражение на каждом
    // moduleOn, в том числе на оплате приёма (docs/ibn_sina/budget.md).
    // Зависимость от «Анализов» выражена местом проверки — сторож
    // labWorkflowGateProblems. Поэтому сторож зависимостей выше молчит про
    // lab_workflow ПО ЧЕСТНОЙ ПРИЧИНЕ — у модуля нет источников, — а не
    // потому, что не видит его: это проверяется здесь явно.
    final info = moduleInfo(_kLabWorkflow);
    expect(
      info,
      isNotNull,
      reason:
          'В kModuleCatalog нет модуля «$_kLabWorkflow» '
          '(lib/core/auth/clinic_types.dart, контракт L1 фазы 2).',
    );
    expect(info!.requires, isEmpty, reason: 'Вариант 2: без requires.');
    expect(info.requiresAny, isEmpty);
    expect(kModulesAddedInV2, isNot(contains(_kLabWorkflow)));
    expect(
      checkedModules(rules),
      contains(_kLabWorkflow),
      reason:
          'Сторож зависимостей не видит проверку lab_workflow в правилах — '
          'тогда он молчал бы о ней не по той причине.',
    );
    expect(
      rules,
      isNot(contains("m != '$_kLabWorkflow'")),
      reason: 'Клауза lab_workflow в moduleDepsOk — это вариант 1, не 2.',
    );
    final problems = labWorkflowGateProblems(rules);
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('сторож lab_workflow видит то, что охраняет', () {
    // Целые правила — чистые: всё, что ниже краснеет, краснеет от порчи.
    expect(labWorkflowGateProblems(rules), isEmpty);
    String spoil(String from, String to) {
      expect(rules, contains(from), reason: 'Фрагмент для порчи не найден.');
      return rules.replaceFirst(from, to);
    }

    const versionsCreate =
        "        && hasExplicitPerm('lab.refs.approve')\n"
        "        && moduleOn('analyses')\n"
        "        && clinicHasModule(myClinic(), 'lab_workflow')\n"
        '        && createSameClinic()\n'
        '        && versionCreateOk(id, request.resource.data);';
    // 1) Версия норм создаётся без «Анализов»: lab_workflow держит
    //    зависимость только тем, что стоит рядом с moduleOn('analyses').
    expect(
      labWorkflowGateProblems(
        spoil(
          versionsCreate,
          versionsCreate.replaceFirst("        && moduleOn('analyses')\n", ''),
        ),
      ),
      isNotEmpty,
    );
    // 2) Модуль через moduleOn: владелец платформы освобождён, и в «Цадмир»
    //    у него включились бы правила лаборатории.
    expect(
      labWorkflowGateProblems(
        spoil(
          versionsCreate,
          versionsCreate.replaceFirst(
            "clinicHasModule(myClinic(), 'lab_workflow')",
            "moduleOn('lab_workflow')",
          ),
        ),
      ),
      isNotEmpty,
    );
    // 3) Проверка ушла в функцию — сторож не видит, в каком allow она стоит.
    expect(
      labWorkflowGateProblems(
        spoil(
          versionsCreate,
          versionsCreate.replaceFirst(
            "clinicHasModule(myClinic(), 'lab_workflow')",
            'labOn()',
          ),
        ).replaceFirst(
          '    function versionKeys() {',
          '    function labOn() {\n'
              "      return clinicHasModule(myClinic(), 'lab_workflow');\n"
              '    }\n'
              '    function versionKeys() {',
        ),
      ),
      isNotEmpty,
    );
    // 4) Версия норм вообще без модуля.
    expect(
      labWorkflowGateProblems(
        spoil(
          versionsCreate,
          versionsCreate.replaceFirst(
            "        && clinicHasModule(myClinic(), 'lab_workflow')\n",
            '',
          ),
        ),
      ),
      isNotEmpty,
    );
    // 5) Модуль спрашивается не у клиники сотрудника.
    expect(
      labWorkflowGateProblems(
        spoil(
          versionsCreate,
          versionsCreate.replaceFirst(
            'clinicHasModule(myClinic(),',
            'clinicHasModule(request.resource.data.clinic_id,',
          ),
        ),
      ),
      isNotEmpty,
    );
    // 6) Модуль спрятан во «ИЛИ» — он ничего не закрывает.
    expect(
      labWorkflowGateProblems(
        spoil(
          versionsCreate,
          versionsCreate.replaceFirst(
            "        && clinicHasModule(myClinic(), 'lab_workflow')\n"
                '        && createSameClinic()\n',
            "        && (clinicHasModule(myClinic(), 'lab_workflow')\n"
                '            || createSameClinic())\n',
          ),
        ),
      ),
      isNotEmpty,
    );
    // 7) Ветка утверждения в analysis_types без «Анализов».
    expect(
      labWorkflowGateProblems(
        spoil(
          "        && hasExplicitPerm('lab.refs.approve')\n"
              "        && moduleOn('analyses')\n"
              "        && clinicHasModule(myClinic(), 'lab_workflow')\n"
              '        && sameClinic() && createSameClinic()\n'
              '        && typeVersionStep(id);',
          "        && hasExplicitPerm('lab.refs.approve')\n"
              "        && clinicHasModule(myClinic(), 'lab_workflow')\n"
              '        && sameClinic() && createSameClinic()\n'
              '        && typeVersionStep(id);',
        ),
      ),
      isNotEmpty,
    );
    // 8) Сторож зависимостей сверяет lab_workflow с каталогом: клауза
    //    «lab_workflow → Анализы» в правилах при каталоге без requires —
    //    расхождение (вариант 1 без решения), а не «молча пройти».
    expect(
      moduleDepsProblems(
        spoil(
          "'lab_reception'])",
          "'lab_reception', 'lab_workflow'])",
        ).replaceFirst(
          "\n          && (m != 'lab_reception' || rawHave(d, 'reception')));",
          "\n          && (m != 'lab_reception' || rawHave(d, 'reception'))"
              "\n          && (m != 'lab_workflow' || rawHave(d, 'analyses')));",
        ),
      ),
      anyElement(contains('lab_workflow→analyses')),
    );
    // 9) Проверка двойными кавычками через moduleOn в чужом allow — тоже
    //    красное (moduleOn освобождает владельца платформы, «Анализов»
    //    рядом нет).
    expect(
      labWorkflowGateProblems(
        spoil(
          "      allow read: if isActive() && (sameClinic() || isPlatform());\n"
              "      allow create: if hasPerm('catalog.manage') && createSameClinic();",
          "      allow read: if isActive() && (sameClinic() || isPlatform())\n"
              '        && moduleOn("lab_workflow");\n'
              "      allow create: if hasPerm('catalog.manage') && createSameClinic();",
        ),
      ),
      isNotEmpty,
    );
  });

  test('сторож lab_workflow видит маркеры выдачи без модуля (фаза 4а)', () {
    const markersCreate =
        "      allow create: if hasPermOpen('analyses.read') && moduleOn('analyses')\n"
        "        && clinicHasModule(myClinic(), 'lab_workflow')\n"
        '        && createSameClinic()\n'
        '        && labMarkerOk(aid, request.resource.data);';
    expect(
      rules,
      contains(markersCreate),
      reason: 'Фрагмент для порчи не найден.',
    );
    // Маркер без модуля — красное (раньше сторож смотрел только версии норм).
    expect(
      labWorkflowGateProblems(
        rules.replaceFirst(
          markersCreate,
          markersCreate.replaceFirst(
            "        && clinicHasModule(myClinic(), 'lab_workflow')\n",
            '',
          ),
        ),
      ),
      anyElement(contains('lab_issue_markers')),
    );
    // И маркеры — модуль «Анализы» в каждом allow (без него — красное).
    expect(
      moduleGateProblems(
        rules.replaceFirst(
          markersCreate,
          markersCreate.replaceFirst(" && moduleOn('analyses')", ''),
        ),
      ),
      anyElement(contains('lab_issue_markers')),
    );
  });

  test('фаза 3: прежние пути закрыты в клинике с «Лабораторным процессом»', () {
    final problems = labOldPathProblems(rules);
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('сторож прежних путей и ветки фазы 3 видят то, что охраняют', () {
    // Целые правила — чистые: всё, что ниже краснеет, краснеет от порчи.
    expect(labOldPathProblems(rules), isEmpty);
    expect(labWorkflowGateProblems(rules), isEmpty);
    String spoil(String from, String to) {
      expect(rules, contains(from), reason: 'Фрагмент для порчи не найден.');
      return rules.replaceFirst(from, to);
    }

    const closer = '        && !labWorkflowListed(myClinic())\n';
    // Прежняя ветка, где закрытие стоит ПЕРВЫМ условием (дешёвый отказ в
    // лаборатории до hasPerm/moduleOn — предел в 1000 выражений).
    String firstCloser(String op, String next) =>
        '      allow $op: if !labWorkflowListed(myClinic())\n'
        '        && $next';
    String withoutFirst(String op, String next) => '      allow $op: if $next';
    // 1) Результат прежней формы снова создаётся в лаборатории — мимо
    //    проверки и утверждения.
    const analysesOld =
        "      allow create: if !('status' in request.resource.data)\n"
        "        && !request.resource.data.keys().removeAll(['header'])\n"
        '              .hasAny(labResultKeys())\n'
        '$closer'
        "        && hasPerm('analyses.write')";
    expect(
      labOldPathProblems(
        spoil(analysesOld, analysesOld.replaceFirst(closer, '')),
      ),
      anyElement(contains('analyses')),
    );
    // 2) Правка прежней формы дотягивается до записи со статусом процесса.
    expect(
      labOldPathProblems(
        spoil(
          "      allow update: if !('status' in resource.data)\n"
              "        && hasPerm('analyses.write')",
          "      allow update: if hasPerm('analyses.write')",
        ),
      ),
      anyElement(contains('analyses')),
    );
    // 3) «Материал взят» прежним маршрутом — без номера исследования.
    const ordersNext =
        "hasPerm('orders.write') && moduleOn('orders')\n"
        '        && sameClinic()';
    expect(
      labOldPathProblems(
        spoil(
          firstCloser('update', ordersNext),
          withoutFirst('update', ordersNext),
        ),
      ),
      anyElement(contains('orders')),
    );
    // 4) Назначение прежней веткой — к уже оплаченному приёму.
    const ordersCreateNext =
        "hasPerm('orders.write') && moduleOn('orders')\n"
        "        && request.resource.data.status == 'ordered'";
    expect(
      labOldPathProblems(
        spoil(
          firstCloser('create', ordersCreateNext),
          withoutFirst('create', ordersCreateNext),
        ),
      ),
      anyElement(contains('orders')),
    );
    // 5) Бланк с любым номером мимо реестра.
    const issuesNext =
        "(hasPermOpen('analyses.read')\n"
        "            || hasPermOpen('fibroscan.read')\n"
        "            || hasPermOpen('encounters.read'))\n"
        '        && createSameClinic()';
    // Прежняя ветка реестра начинается с запрета вида и id выдачи
    // лаборатории (ревью фазы 3; вид выдачи взамен — фаза 4а) — закрытие
    // модулем идёт третьим условием.
    const issuesHead =
        "      allow create: if !(request.resource.data.get('kind', '') in "
        "['issue', 'reprint', 'replacement'])\n"
        "        && !id.matches('.*__docs-[0-9]{4}__.*')\n";
    const issuesOld = '$issuesHead$closer        && $issuesNext';
    expect(
      labOldPathProblems(spoil(issuesOld, '$issuesHead        && $issuesNext')),
      anyElement(contains('document_issues')),
    );
    // 6) Регистратура снова крутит номера бланков и исследований.
    expect(
      labOldPathProblems(
        spoil(
          "      allow create: if !doc.matches('.*__(docs|lab)-[0-9]{4}')\n"
              "        && doc.split('__')[0] == myClinic()",
          "      allow create: if doc.split('__')[0] == myClinic()",
        ),
      ),
      anyElement(contains('counters')),
    );
    // 7) Шаг счётчика бланков прежней веткой в лаборатории (номер без выдачи).
    const docsCounterOld =
        "        && doc.split('__')[1].matches('docs-[0-9]{4}')\n"
        '$closer'
        "        && (hasPermOpen('analyses.read')";
    expect(
      labOldPathProblems(
        spoil(docsCounterOld, docsCounterOld.replaceFirst(closer, '')),
      ),
      anyElement(contains('counters')),
    );
    // 8) Функция закрытия вызвана положительно — открыла бы прежний путь
    //    только в лаборатории.
    expect(
      labWorkflowGateProblems(
        spoil(
          issuesOld,
          '      allow create: if labWorkflowListed(myClinic())\n'
          '        && $issuesNext',
        ),
      ),
      isNotEmpty,
    );
    // 9) Закрытие спрятано в функцию — сторож не видит, где оно стоит.
    expect(
      labWorkflowGateProblems(
        spoil(
          issuesOld,
          '      allow create: if oldPathOk()\n        && $issuesNext',
        ).replaceFirst(
          '    function issueKeys() {',
          '    function oldPathOk() {\n'
              '      return !labWorkflowListed(myClinic());\n'
              '    }\n'
              '    function issueKeys() {',
        ),
      ),
      isNotEmpty,
    );
    // 10) Счётчик исследований без «Назначений» рядом с lab_workflow.
    const labCounter =
        "        && (hasPerm('orders.write') || hasPerm('analyses.write'))\n"
        "        && moduleOn('orders')\n"
        "        && clinicHasModule(myClinic(), 'lab_workflow')\n"
        '        && counterStart()\n'
        '        && labCounterOrderOk(doc);';
    expect(
      labWorkflowGateProblems(
        spoil(
          labCounter,
          labCounter.replaceFirst("        && moduleOn('orders')\n", ''),
        ),
      ),
      isNotEmpty,
    );
    // 11) Функция закрытия проверяет не тот ключ.
    expect(
      labWorkflowGateProblems(
        spoil(
          ".modules.hasAny(['lab_workflow']);",
          ".modules.hasAny(['lab_reception']);",
        ),
      ),
      isNotEmpty,
    );
  });

  test('списки лаборатории в правилах — ровно списки клиента', () {
    // Ключи шапки бланка и виды источника нормы правила перечисляют
    // литералом, а клиент — константой. Ключ, добавленный только в Dart,
    // даёт отказ на сохранении шаблона или утверждении — у клиники, а не в
    // тестах (эмулятор проверяет только то, о чём его спросили).
    final problems = labListsProblems(rules, _dartSources());
    expect(problems, isEmpty, reason: problems.join('\n'));

    // Сторож видит то, что охраняет.
    String spoil(String from, String to) {
      expect(rules, contains(from), reason: 'Фрагмент для порчи не найден.');
      return rules.replaceFirst(from, to);
    }

    expect(
      labListsProblems(
        spoil("'registered_at', 'material', ", "'registered_at', "),
        _dartSources(),
      ),
      isNotEmpty,
    );
    expect(
      labListsProblems(
        spoil("'guideline', 'lab_validation']", "'guideline']"),
        _dartSources(),
      ),
      isNotEmpty,
    );
    expect(
      labListsProblems(
        spoil("'approved_by_name', 'approved_at'];", "'approved_by_name'];"),
        _dartSources(),
      ),
      isNotEmpty,
    );
    expect(
      labListsProblems(
        spoil(
          'd.approved_by_name.size() <= 120',
          'd.approved_by_name.size() <= 100',
        ),
        _dartSources(),
      ),
      isNotEmpty,
    );
    // Правила строже редактора: 19 разделов при kSectionsMax = 20.
    expect(
      labListsProblems(
        spoil('textList(d.sections, 20,', 'textList(d.sections, 19,'),
        _dartSources(),
      ),
      anyElement(contains('sections (число)')),
    );
    // Название раздела: правила 99 знаков, редактор 100.
    expect(
      labListsProblems(
        spoil(
          "textList(d.sections, 20, '[^\\n]{0,100}",
          "textList(d.sections, 20, '[^\\n]{0,99}",
        ),
        _dartSources(),
      ),
      anyElement(contains('sections (длина)')),
    );
    // Фаза 4а: ключ маркера, ключ выдачи взамен, предел причины.
    expect(
      labListsProblems(
        spoil(
          "'number', 'created_at',\n              'created_by'];",
          "'number', 'created_at'];",
        ),
        _dartSources(),
      ),
      anyElement(contains('маркера выдачи')),
    );
    expect(
      labListsProblems(
        spoil(
          "'issued_at', 'replaces_issue_id',\n              'replaces_number'];",
          "'issued_at', 'replaces_issue_id'];",
        ),
        _dartSources(),
      ),
      anyElement(contains('выдачи взамен')),
    );
    expect(
      labListsProblems(
        spoil(
          'n.correction_reason.trim().size() >= 5',
          'n.correction_reason.trim().size() >= 10',
        ),
        _dartSources(),
      ),
      anyElement(contains('correction_reason: не короче')),
    );
    expect(
      labListsProblems(
        spoil(
          'n.correction_reason.size() <= 500',
          'n.correction_reason.size() <= 400',
        ),
        _dartSources(),
      ),
      anyElement(contains('correction_reason: не длиннее')),
    );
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

  // Фаза 4б «Ибн Сина», K1: держатель payments.refund отменяет назначение
  // возвращённой строки, только если причина отмены — ровно «<префикс>
  // <причина возврата>» (refundCancelsLine). Префикс правила знают
  // литералом, клиент — своей строкой: расхождение в один символ — и
  // кассир получает «Недостаточно прав» на каждой отмене, а назначение
  // остаётся «назначено» по возвращённым деньгам. Эмулятор этого не
  // поймает: он проверяет то, что написали в тесте, а не то, что пишет
  // клиент.
  final libText = _dartSources();
  final clientCancels = libText.contains("'cancel_refund_id'");
  test(
    'отмена назначения возвратом: префикс причины в правилах — тот же, что '
    'пишет клиент',
    () {
      final problems = refundCancelReasonProblems(rules, libText);
      expect(problems, isEmpty, reason: problems.join('\n'));
    },
    skip: clientCancels
        ? false
        : 'клиент ещё не пишет отмену назначения возвратом (cancel_refund_id) '
              '— сверять префикс не с чем',
  );

  test('сторож префикса отмены возвратом видит то, что охраняет', () {
    const client =
        "final reason = 'Возврат оплаты: \$r';\n"
        "batch.update(o, {'cancel_refund_id': rid});";
    expect(refundCancelReasonProblems(rules, client), isEmpty);
    // Клиент пишет другой префикс.
    expect(
      refundCancelReasonProblems(
        rules,
        client.replaceFirst('Возврат оплаты: ', 'Возврат: '),
      ),
      isNotEmpty,
    );
    // Правила сменили префикс, клиент — нет.
    expect(
      refundCancelReasonProblems(
        rules.replaceFirst(
          "'Возврат оплаты: ' + r.reason",
          "'Возврат: ' + r.reason",
        ),
        client,
      ),
      isNotEmpty,
    );
    // Правила перестали сверять причину — сторож обязан сказать, что ему
    // нечего сверять, а не молча пройти.
    expect(
      refundCancelReasonProblems(
        rules.replaceFirst(
          "&& d.get('cancel_reason', '') == 'Возврат оплаты: ' + r.reason",
          '',
        ),
        client,
      ),
      isNotEmpty,
    );
  });

  // ── Фаза 5ж «Ибн Сина» (PHASE5_TZ 4.7, 7): медданные владельцу платформы
  // только по разрешению клиники ─────────────────────────────────────────
  test(
    'медицинская коллекция читается владельцем только через platformMedRead',
    () {
      final problems = medicalReadProblems(rules);
      expect(problems, isEmpty, reason: problems.join('\n'));
    },
  );

  test(
    'модули журнала «владелец видит всегда»: правила = клиент (запрос module in)',
    () {
      // Клиент запрашивает журнал клиники без разрешения
      // where(module, whereIn: kPlatformAuditAlwaysModules); правило
      // доказывает такой список, только если каждый модуль запроса есть в
      // его списке. Разойдутся — «Все клиники» у владельца получат отказ
      // (лишний модуль у клиента) или правила начнут отдавать то, чего клиент
      // не просит. Текстом, без импорта: файл клиента тянет интерфейс.
      final dart = _lf(
        File('lib/core/auth/platform_med_access.dart').readAsStringSync(),
      );
      final m = RegExp(
        r'kPlatformAuditAlwaysModules\s*=\s*<String>\[(.*?)\]',
        dotAll: true,
      ).firstMatch(dart);
      expect(m, isNotNull, reason: 'kPlatformAuditAlwaysModules не найден');
      final client = RegExp(
        r"'([a-z_]+)'",
      ).allMatches(m!.group(1)!).map((e) => e.group(1)!).toSet();
      final rm = RegExp(
        r"isPlatform\(\)\s*&&\s*resource\.data\.get\('module', ''\)\s*in\s*\[([^\]]*)\]",
      ).firstMatch(_stripComments(rules));
      expect(rm, isNotNull, reason: 'В правилах audit нет ветки module in');
      final inRules = RegExp(
        r"'([a-z_]+)'",
      ).allMatches(rm!.group(1)!).map((e) => e.group(1)!).toSet();
      expect(client, equals(inRules));
    },
  );

  test('сторож медданных видит то, что охраняет (испорченные копии правил)', () {
    String spoil(String from, String to) {
      expect(rules, contains(from), reason: 'Фрагмент для порчи не найден.');
      return rules.replaceFirst(from, to);
    }

    const med = 'platformMedRead(resource.data.clinic_id)';
    // 1) Карты снова читаются владельцем без разрешения.
    expect(
      medicalReadProblems(
        spoil(
          "allow read: if hasPerm('patients.read')\n        && (sameClinic() || $med);",
          "allow read: if hasPerm('patients.read')\n        && (sameClinic() || isPlatform());",
        ),
      ),
      isNotEmpty,
    );
    // 2) Отдельный оператор чтения с владельцем мимо разрешения.
    expect(
      medicalReadProblems(
        spoil(
          '    match /fibroscan/{id} {\n',
          '    match /fibroscan/{id} {\n      allow get: if isPlatform();\n',
        ),
      ),
      isNotEmpty,
    );
    // 3) Владелец через помощник, который зовёт isPlatform() (транзитивно).
    expect(
      medicalReadProblems(
        spoil(
          "allow read: if hasPerm('orders.read') && moduleOn('orders')\n        && (sameClinic() || $med);",
          "allow read: if hasPerm('orders.read') && moduleOn('orders')\n        && (sameClinic() || clinicSettingsWriter(resource.data.clinic_id));",
        ),
      ),
      isNotEmpty,
    );
    // 4) Разрешение проверяется по СВОЕЙ клинике владельца, а не документа.
    expect(
      medicalReadProblems(
        spoil(
          "allow read: if hasPerm('encounters.read') && moduleOn('notices')\n        && (sameClinic() || $med);",
          "allow read: if hasPerm('encounters.read') && moduleOn('notices')\n        && (sameClinic() || platformMedRead(myClinic()));",
        ),
      ),
      isNotEmpty,
    );
    // 5) Журнал: в ветку «всегда» попал медицинский модуль.
    expect(
      medicalReadProblems(
        spoil(
          "in ['staff', 'roles', 'clinics', 'clinic_settings']));",
          "in ['staff', 'roles', 'clinics', 'clinic_settings', 'analyses']));",
        ),
      ),
      isNotEmpty,
    );
    // 6) Помощник больше не читает разрешение.
    expect(
      medicalReadProblems(
        spoil(
          "        && request.time < get(/databases/\$(database)/documents/clinic_settings/\$(c)).data\n"
              "                            .get('platform_medical_read_until', request.time)\n",
          '        && true\n',
        ),
      ),
      isNotEmpty,
    );
    // 7) Медицинская коллекция из списка сторожа пропала из правил.
    expect(
      medicalReadProblems(
        spoil(
          '    match /treatment_courses/{id} {',
          '    match /therapy_courses/{id} {',
        ),
      ),
      isNotEmpty,
    );
    // 8) Новая коллекция, которую владелец читает, не отнесена ни к
    // медицинским, ни к «видны владельцу всегда».
    expect(
      medicalReadProblems(
        spoil(
          '    match /clinics/{id} {',
          '    match /lab_notes/{id} {\n'
              '      allow read: if isActive() && (sameClinic() || isPlatform());\n'
              '    }\n'
              '    match /clinics/{id} {',
        ),
      ),
      isNotEmpty,
    );
    // 9) Разрешение владельцу пишет общая ветка настроек (ключ не исключён).
    expect(
      medicalReadProblems(
        spoil(
          "      allow update: if clinicSettingsWriter(cid)\n"
              "        && !touched().hasAny(['clinic_id', 'created_by', 'created_at',\n"
              "                              'platform_medical_read_until'])",
          "      allow update: if clinicSettingsWriter(cid)\n"
              "        && !touched().hasAny(['clinic_id', 'created_by', 'created_at'])",
        ),
      ),
      isNotEmpty,
    );
    expect(
      medicalReadProblems(
        spoil(
          "      allow create: if clinicSettingsWriter(cid)\n"
              "        && !request.resource.data.keys().hasAny(['platform_medical_read_until'])\n",
          "      allow create: if clinicSettingsWriter(cid)\n",
        ),
      ),
      isNotEmpty,
    );
  });
}

/// Расхождение префикса причины «отмены назначения возвратом» между
/// правилами (`'<префикс>' + r.reason` в refundCancelsLine) и клиентом
/// (пусто — совпадают). Клиент — текст lib без комментариев: префикс
/// должен стоять в нём строковым литералом (`'<префикс>…`).
List<String> refundCancelReasonProblems(String rulesText, String libText) {
  final text = _stripComments(_lf(rulesText));
  final m = RegExp(
    r"cancel_reason', ''\) == '([^']+)' \+ r\.reason",
  ).allMatches(text).toList();
  if (m.length != 1) {
    return <String>[
      'В правилах ${m.length} сверок «cancel_reason == \'<префикс>\' + '
          "r.reason» (нужна ровно одна, refundCancelsLine) — сверять нечего",
    ];
  }
  final prefix = m.single.group(1)!;
  if (!libText.contains("'$prefix")) {
    return <String>[
      'Правила ждут причину отмены «$prefix<причина возврата>», а в lib '
          'нет литерала, начинающегося с «$prefix»: отмена назначения '
          'возвратом получит отказ правил',
    ];
  }
  return const <String>[];
}

String _lf(String s) => s.replaceAll('\r\n', '\n');

/// Ключ модуля «Лабораторный процесс» (контракт L1 фазы 2 «Ибн Сина»).
/// Строкой, а не константой clinic_types.dart: сторож обязан собираться и
/// тогда, когда модуль из каталога пропал, — и сказать об этом словами.
const String _kLabWorkflow = 'lab_workflow';

/// Условие, которым прежняя ветка закрыта в клинике с «Лабораторным
/// процессом» (фаза 3 «Ибн Сина», `function labWorkflowListed` в правилах).
const String _kLabClosesOld = '!labWorkflowListed(myClinic())';

/// Нарушения «прежний путь закрыт в лаборатории» (пусто — всё в порядке).
///
/// ЗАЧЕМ. Фаза 3 добавила лаборатории новые ветки (номер исследования при
/// взятии, статусы результата, выдача бланка тем же пакетом, что шаг
/// счётчика) — но несколько операторов allow это ИЛИ: прежняя ветка, не
/// закрытая в лаборатории, пропускала бы ровно то, что новая запрещает.
/// «Материал взят» без номера, «утверждённый» результат без утверждения,
/// бланк с любым номером мимо реестра — и ни один тест эмулятора не
/// покраснел бы, если его не написали. Этот класс дефекта — «забыли
/// дописать условие в прежний оператор»: сторож ищет его сам.
///
/// Для каждой пары (коллекция, операция) из списка: есть ветка с
/// `clinicHasModule(myClinic(), 'lab_workflow')`, а КАЖДЫЙ прочий оператор
/// этой операции несёт одно из «закрывающих» условий на верхнем уровне.
List<String> labOldPathProblems(String rulesText) {
  final text = _stripComments(_lf(rulesText));
  final blocks = _matchBlocks(text);
  const gate = "clinicHasModule(myClinic(), '$_kLabWorkflow')";
  // Счётчики карт и талонов (прежняя ветка регистратуры) не принимают
  // номера бланков и исследований вовсе.
  const notDocsOrLab = "!doc.matches('.*__(docs|lab)-[0-9]{4}')";
  final cases = <(String, String, List<String>)>[
    ('analyses', 'create', [_kLabClosesOld]),
    // Правка и гашение результата прежней формы: запись со статусом
    // процесса — не их; утверждённую гасит только ветка лаборатории.
    (
      'analyses',
      'update',
      [
        "!('status' in resource.data)",
        "resource.data.get('status', '') != 'approved'",
      ],
    ),
    ('orders', 'create', [_kLabClosesOld]),
    ('orders', 'update', [_kLabClosesOld]),
    ('document_issues', 'create', [_kLabClosesOld]),
    ('counters', 'create', [_kLabClosesOld, notDocsOrLab]),
    ('counters', 'update', [_kLabClosesOld, notDocsOrLab]),
  ];
  final problems = <String>[];
  for (final (coll, op, closers) in cases) {
    final body = blocks[coll];
    if (body == null) {
      problems.add('$coll: match-блок не найден');
      continue;
    }
    var gated = 0;
    for (final a in _allows(body)) {
      if (a.condition.trim() == 'false') continue;
      if (!a.ops.contains(op) && !a.ops.contains('write')) continue;
      final top = _topLevelConjuncts(
        a.condition,
      ).map((c) => c.replaceAll(RegExp(r'\s+'), ' ')).toList();
      if (top.contains(gate)) {
        gated++;
        continue;
      }
      if (!top.any(closers.contains)) {
        problems.add(
          '$coll: allow ${a.ops.join(', ')} — прежняя ветка без «'
          '${closers.join('» или «')}» на верхнем уровне: в клинике с '
          '«Лабораторным процессом» она обходила бы его правила',
        );
      }
    }
    if (gated == 0) {
      problems.add('$coll: нет ветки лаборатории для «$op» — сторож устарел?');
    }
  }
  return problems;
}

/// Модули, которые правила ПРОВЕРЯЮТ: `moduleOn('…')` и
/// `clinicHasModule(myClinic(), '…')`.
Set<String> checkedModules(String rulesText) {
  final text = _stripComments(_lf(rulesText));
  return <String>{
    // Кавычки обоих видов: язык правил принимает и "…", и проверка,
    // написанная двойными, не должна выпадать из учёта (проверено поломкой:
    // moduleOn("lab_workflow") в чужом allow сторож сначала не видел).
    for (final m in RegExp(
      r"""moduleOn\(['"]([a-z_]+)['"]\)""",
    ).allMatches(text))
      m.group(1)!,
    for (final m in RegExp(
      r"""clinicHasModule\(myClinic\(\),\s*['"]([a-z_]+)['"]\)""",
    ).allMatches(text))
      m.group(1)!,
  };
}

/// Нарушения разметки модуля «Лабораторный процесс» (пусто — всё в порядке).
///
/// ЗАЧЕМ. PLAN 2.1, вариант 2: `lab_workflow` в каталоге БЕЗ `requires`, и
/// сторож зависимостей ([moduleDepsProblems]) клаузы для него не требует.
/// Зависимость от «Анализов» держится тем, что модуль проверяется ТОЛЬКО
/// внутри `allow`, где уже есть `moduleOn('analyses')`. Без этого сторожа
/// она потерялась бы молча: клиника с выключенными «Анализами» и забытым
/// включённым lab_workflow утверждала бы нормы прямым запросом. И модуль
/// спрашивается только у самой клиники (`clinicHasModule(myClinic(), …)`):
/// `moduleOn` освобождает владельца платформы, и у него в «Цадмир»
/// включились бы правила лаборатории.
List<String> labWorkflowGateProblems(String rulesText) {
  final problems = <String>[];
  final text = _stripComments(_lf(rulesText));
  final gate = RegExp(
    r"clinicHasModule\(myClinic\(\),\s*'" + _kLabWorkflow + r"'\)",
  );
  // Единственное упоминание ключа ВНЕ allow — функция закрытия прежних
  // путей (фаза 3): «модуль ЯВНО в списке клиники». Её разрешено звать
  // только отрицанием на верхнем уровне allow (ниже) — она закрывает, а не
  // открывает, поэтому «Анализы» рядом ей не нужны.
  final helper = RegExp(
    r'function labWorkflowListed\(c\)\s*\{(.*?)\n    \}',
    dotAll: true,
  ).allMatches(text).toList();
  var helperMentions = 0;
  if (helper.length > 1) {
    problems.add('function labWorkflowListed определена ${helper.length} раз');
  } else if (helper.length == 1) {
    final body = helper.single.group(1)!;
    helperMentions = RegExp('[\'"]$_kLabWorkflow[\'"]').allMatches(body).length;
    if (helperMentions != 1 ||
        !body
            .replaceAll(RegExp(r'\s+'), '')
            .contains(".modules.hasAny(['$_kLabWorkflow'])")) {
      problems.add(
        'labWorkflowListed(c) обязана проверять ровно «список modules '
        "клиники содержит '$_kLabWorkflow'» — иначе прежние пути "
        'закрываются не там (или не закрываются)',
      );
    }
  }
  // Упоминания — в кавычках ЛЮБОГО вида: moduleOn("lab_workflow") в
  // другом allow (двойные кавычки, владелец платформы освобождён, без
  // «Анализов») первая версия сторожа не считала и оставалась зелёной.
  final mentioned =
      RegExp('[\'"]$_kLabWorkflow[\'"]').allMatches(text).length -
      helperMentions;
  final gated = gate.allMatches(text).length;
  if (gated == 0) {
    problems.add('lab_workflow правила не проверяют нигде');
  }
  if (mentioned != gated) {
    problems.add(
      "lab_workflow упомянут $mentioned раз, а как «clinicHasModule("
      "myClinic(), 'lab_workflow')» — $gated: модуль проверяют только у "
      'самой клиники (moduleOn освобождает владельца платформы)',
    );
  }
  final blocks = _matchBlocks(text);
  var inAllows = 0;
  var closersInAllows = 0;
  for (final MapEntry(key: name, value: body) in blocks.entries) {
    for (final a in _allows(body)) {
      final top = _topLevelConjuncts(
        a.condition,
      ).map((c) => c.replaceAll(RegExp(r'\s+'), ' ')).toList();
      final closes = top.where((c) => c == _kLabClosesOld).length;
      closersInAllows += closes;
      final n = gate.allMatches(a.condition).length;
      if (n == 0) continue;
      inAllows += n;
      if (closes > 0) {
        problems.add(
          '$name: allow ${a.ops.join(', ')} одновременно открыт '
          'lab_workflow и закрыт для него — ветка не работает нигде',
        );
      }
      // «Назначения» (фаза 3) требуют «Анализов» сами (moduleDepsOk), так
      // что проверка рядом с moduleOn('orders') тоже держит зависимость.
      if (!top.contains("moduleOn('analyses')") &&
          !top.contains("moduleOn('orders')")) {
        problems.add(
          '$name: allow ${a.ops.join(', ')} проверяет lab_workflow без '
          "«&& moduleOn('analyses')» (или moduleOn('orders')) на верхнем "
          'уровне — модуль без «Анализов» (вариант 2 PLAN 2.1)',
        );
      }
    }
  }
  // Каждый вызов labWorkflowListed, кроме определения, — ровно
  // «!labWorkflowListed(myClinic())» на верхнем уровне allow. Положительный
  // вызов открыл бы ветку в лаборатории без «Анализов» и без проверки у
  // клиники сотрудника; вызов в функции или во «ИЛИ» сторож не видит.
  final calls =
      RegExp(r'labWorkflowListed\(').allMatches(text).length - helper.length;
  if (calls != closersInAllows) {
    problems.add(
      'labWorkflowListed вызывается $calls раз, а как «&& '
      '$_kLabClosesOld» на верхнем уровне allow — $closersInAllows: '
      'функция только закрывает прежние пути',
    );
  }
  if (inAllows != gated) {
    problems.add(
      'проверка lab_workflow стоит вне операторов allow (в функции): '
      'сторож не видит, рядом ли с ней moduleOn(\'analyses\') — '
      'пишите её прямо в allow',
    );
  }
  // Коллекции, которые существуют ТОЛЬКО у лаборатории: каждая запись в
  // них — под lab_workflow самой клиники. Версии норм (фаза 2) и маркеры
  // выдачи (фаза 4, Q3): маркер без модуля «занимал» бы номер бланка
  // результата в клинике, где выдачи лаборатории нет вовсе.
  for (final name in _kLabOnlyCollections) {
    final body = blocks[name];
    if (body == null) {
      problems.add('$name: match-блок не найден');
      continue;
    }
    final writes = _allows(body).where(
      (a) => a.condition.trim() != 'false' && a.ops.any(_writeOps.contains),
    );
    if (writes.isEmpty) {
      problems.add('$name: нет пишущего allow');
    }
    for (final a in writes) {
      final top = _topLevelConjuncts(
        a.condition,
      ).map((c) => c.replaceAll(RegExp(r'\s+'), ' '));
      if (!top.contains("clinicHasModule(myClinic(), '$_kLabWorkflow')")) {
        problems.add(
          '$name: allow ${a.ops.join(', ')} без «&& '
          "clinicHasModule(myClinic(), 'lab_workflow')» на верхнем уровне — "
          'записи лаборатории создавались бы в клинике без модуля',
        );
      }
    }
  }
  return problems;
}

/// Коллекции только лаборатории (см. [labWorkflowGateProblems]).
const List<String> _kLabOnlyCollections = <String>[
  'analysis_type_versions',
  'lab_issue_markers',
];

/// Весь Dart-код `lib/` одной строкой (без комментариев `// …`).
String _dartSources() {
  final out = StringBuffer();
  final files =
      Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    out.writeln(_stripComments(_lf(f.readAsStringSync())));
  }
  return out.toString();
}

Set<String> _quoted(String s) =>
    RegExp(r"'([a-z_.]+)'").allMatches(s).map((m) => m.group(1)!).toSet();

/// Расхождения закрытых списков и пределов лаборатории между правилами и
/// клиентом (пусто — совпадают): ключи шапки бланка (`header_fields` ↔
/// `kLabHeaderFields`), виды источника нормы (`ref_source_kind` ↔ ключи
/// `kRefSourceKinds`), ключи документа версии (`versionKeys()` ↔
/// `kVersionDocKeys`), пределы полей версии (↔ `kRefSourceMin/Max`,
/// `kChangeNoteMax`, `kApproverNameMax`) и код права утверждения норм в
/// каталоге прав.
List<String> labListsProblems(String rulesText, String dart) {
  final problems = <String>[];
  final text = _stripComments(_lf(rulesText));

  Set<String>? one(String what, RegExp re, String source) {
    final all = re.allMatches(source).toList();
    if (all.length != 1) {
      problems.add('$what: найдено ${all.length} раз, нужен ровно 1');
      return null;
    }
    return _quoted(all.single.group(1)!);
  }

  void same(String what, Set<String>? rules, Set<String>? client) {
    if (rules == null || client == null) return;
    if (rules.isEmpty ||
        rules.length != client.length ||
        !rules.containsAll(client)) {
      problems.add(
        '$what расходятся.\n'
        '  правила: ${(rules.toList()..sort()).join(', ')}\n'
        '  клиент:  ${(client.toList()..sort()).join(', ')}',
      );
    }
  }

  same(
    'Ключи шапки бланка',
    one(
      'header_fields.hasOnly([…]) в firestore.rules',
      RegExp(r'header_fields\.hasOnly\(\[([^\]]*)\]\)'),
      text,
    ),
    one(
      'kLabHeaderFields = […] в lib/ (контракт L2)',
      RegExp(r'kLabHeaderFields\s*=\s*(?:<String>)?\s*\[([^\]]*)\]'),
      dart,
    ),
  );

  final kinds = RegExp(
    r'kRefSourceKinds\s*=\s*(?:<String,\s*String>)?\s*\{([^}]*)\}',
  ).allMatches(dart).toList();
  Set<String>? clientKinds;
  if (kinds.length != 1) {
    problems.add(
      'kRefSourceKinds = {…} в lib/ (контракт L9): найдено ${kinds.length} '
      'раз, нужен ровно 1',
    );
  } else {
    clientKinds = RegExp(
      r"'([a-z_]+)'\s*:",
    ).allMatches(kinds.single.group(1)!).map((m) => m.group(1)!).toSet();
  }
  same(
    'Виды источника нормы',
    one(
      'ref_source_kind in […] в firestore.rules',
      RegExp(r'ref_source_kind in \[([^\]]*)\]'),
      text,
    ),
    clientKinds,
  );

  // Ключи документа версии: правила держат набор закрытым (hasOnly), и ключ,
  // который клиент начнёт писать без правки правил, — отказ утверждающему.
  same(
    'Ключи документа версии норм',
    one(
      'function versionKeys() в firestore.rules',
      RegExp(r'function versionKeys\(\)\s*\{\s*return\s*\[([^\]]*)\];'),
      text,
    ),
    one(
      'kVersionDocKeys = […] в lib/ (контракт L3)',
      RegExp(r'kVersionDocKeys\s*=\s*(?:<String>)?\s*\[([^\]]*)\]'),
      dart,
    ),
  );

  // Пределы полей версии: клиент проверяет их до записи, чтобы человек
  // видел, что исправить, а не «Недостаточно прав». Разойдутся — клиент
  // пропустит то, что правила отклонят.
  int? num1(String what, RegExp re, String source) {
    final all = re.allMatches(source).toList();
    if (all.length != 1) {
      problems.add('$what: найдено ${all.length} раз, нужен ровно 1');
      return null;
    }
    return int.parse(all.single.group(1)!);
  }

  for (final (what, ruleRe, dartName) in <(String, String, String)>[
    (
      'ref_source: не короче',
      r'd\.ref_source\.trim\(\)\.size\(\) >= (\d+)',
      'kRefSourceMin',
    ),
    (
      'ref_source: не длиннее',
      r'd\.ref_source\.size\(\) <= (\d+)',
      'kRefSourceMax',
    ),
    (
      'change_note: не длиннее',
      r"d\.get\('change_note', ''\)\.size\(\) <= (\d+)",
      'kChangeNoteMax',
    ),
    (
      'approved_by_name: не длиннее',
      r'd\.approved_by_name\.size\(\) <= (\d+)',
      'kApproverNameMax',
    ),
  ]) {
    final r = num1('$what в firestore.rules', RegExp(ruleRe), text);
    final c = num1(
      '$dartName в lib/',
      RegExp('$dartName\\s*=\\s*(\\d+);'),
      dart,
    );
    if (r != null && c != null && r != c) {
      problems.add('$what: правила $r, клиент ($dartName) $c');
    }
  }

  // Пределы полей шаблона бланка: редактор проверяет их до записи и может
  // быть СТРОЖЕ правил (показателей — 60 против 80), но не мягче — иначе
  // сохранение черновика падает целиком с «Недостаточно прав».
  final sectionsRe = RegExp(
    r"textList\(d\.sections, (\d+), '\[\^\\n\]\{0,(\d+)\}",
  ).allMatches(text).toList();
  final signersRe = RegExp(
    r"textList\(d\.signers, (\d+), '\[\^\\n\]\{0,(\d+)\}",
  ).allMatches(text).toList();
  if (sectionsRe.length != 1 || signersRe.length != 1) {
    problems.add(
      'textList(d.sections|d.signers, n, …) в firestore.rules: найдено '
      '${sectionsRe.length}/${signersRe.length}, нужно по одному',
    );
  }
  for (final (what, rule, dartName) in <(String, int?, String)>[
    (
      'code',
      num1(
        'd.code.size() <= N в firestore.rules',
        RegExp(r'd\.code\.size\(\) <= (\d+)'),
        text,
      ),
      'kTypeCodeMax',
    ),
    (
      'paper_title',
      num1(
        'd.paper_title.size() <= N в firestore.rules',
        RegExp(r'd\.paper_title\.size\(\) <= (\d+)'),
        text,
      ),
      'kPaperTitleMax',
    ),
    (
      'material',
      num1(
        'd.material.size() <= N в firestore.rules',
        RegExp(r'd\.material\.size\(\) <= (\d+)'),
        text,
      ),
      'kMaterialMax',
    ),
    (
      'header_fields',
      num1(
        'd.header_fields.size() <= N в firestore.rules',
        RegExp(r'd\.header_fields\.size\(\) <= (\d+)'),
        text,
      ),
      'kHeaderFieldsMax',
    ),
    (
      'components',
      num1(
        'd.components.size() <= N в firestore.rules',
        RegExp(r'd\.components\.size\(\) <= (\d+)'),
        text,
      ),
      'kComponentsMax',
    ),
    (
      'sections (число)',
      sectionsRe.length == 1 ? int.parse(sectionsRe.single.group(1)!) : null,
      'kSectionsMax',
    ),
    (
      'sections (длина)',
      sectionsRe.length == 1 ? int.parse(sectionsRe.single.group(2)!) : null,
      'kSectionNameMax',
    ),
    (
      'signers (число)',
      signersRe.length == 1 ? int.parse(signersRe.single.group(1)!) : null,
      'kSignersMax',
    ),
    (
      'signers (длина)',
      signersRe.length == 1 ? int.parse(signersRe.single.group(2)!) : null,
      'kSignerMax',
    ),
  ]) {
    final c = num1(
      '$dartName в lib/',
      RegExp('$dartName\\s*=\\s*(\\d+);'),
      dart,
    );
    if (rule != null && c != null && c > rule) {
      problems.add(
        '$what: редактор ($dartName) пускает $c, а правила — $rule: '
        'сохранение шаблона упадёт с «Недостаточно прав»',
      );
    }
  }

  // Фаза 4а «Ибн Сина»: ключи маркера выдачи (Q3) и выдачи взамен (Q4)
  // правила держат закрытыми (hasOnly) — ключ, который клиент начнёт писать
  // без правки правил, это отказ КАЖДОЙ выдаче бланка. Список выдачи взамен
  // в Dart собран из списка выдачи (`...kLabIssueDocKeys`) — раскрываем.
  Set<String>? dartList(String name) {
    final got = one(
      '$name = […] в lib/',
      RegExp('$name\\s*=\\s*(?:<String>)?\\s*\\[([^\\]]*)\\]'),
      dart,
    );
    if (got == null) return null;
    final all = RegExp(
      '$name\\s*=\\s*(?:<String>)?\\s*\\[([^\\]]*)\\]',
    ).firstMatch(dart)!.group(1)!;
    final spread = RegExp(r'\.\.\.(k[A-Za-z]+)').allMatches(all);
    return <String>{...got, for (final m in spread) ...?dartList(m.group(1)!)};
  }

  same(
    'Ключи маркера выдачи (lab_issue_markers)',
    one(
      'function labMarkerKeys() в firestore.rules',
      RegExp(r'function labMarkerKeys\(\)\s*\{\s*return\s*\[([^\]]*)\];'),
      text,
    ),
    dartList('kLabIssueMarkerKeys'),
  );
  same(
    'Ключи выдачи взамен',
    one(
      'function replacementKeys() в firestore.rules',
      RegExp(r'function replacementKeys\(\)\s*\{\s*return\s*\[([^\]]*)\];'),
      text,
    ),
    dartList('kLabReplacementDocKeys'),
  );
  // Причина исправления редакции (Q1): клиент обязан сказать «короче 5» или
  // «длиннее 500» словами до записи, а не получить «Недостаточно прав».
  // Имя переменной документа не важно: при интеграции фазы 4а проверка
  // причины переехала с документа редакции (`d`) на правку заменяемого
  // (`n` — редакция после пакета), и сторож, искавший ровно `d.`, молча
  // перестал бы находить границы.
  for (final (what, ruleRe, dartName) in <(String, String, String)>[
    (
      'correction_reason: не короче',
      r'\b\w\.correction_reason\.trim\(\)\.size\(\) >= (\d+)',
      'kCorrectionReasonMin',
    ),
    (
      'correction_reason: не длиннее',
      r'\b\w\.correction_reason\.size\(\) <= (\d+)',
      'kCorrectionReasonMax',
    ),
  ]) {
    final r = num1('$what в firestore.rules', RegExp(ruleRe), text);
    final c = num1(
      '$dartName в lib/',
      RegExp('$dartName\\s*=\\s*(\\d+);'),
      dart,
    );
    if (r != null && c != null && r != c) {
      problems.add('$what: правила $r, клиент ($dartName) $c');
    }
  }

  if (text.contains("'lab.refs.approve'") &&
      !dart.contains("'lab.refs.approve'")) {
    problems.add(
      'Правила проверяют lab.refs.approve, а в lib/ (role_catalog.dart) '
      'такого кода нет — выдать его сотруднику нечем',
    );
  }
  return problems;
}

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
  final checked = checkedModules(text);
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
  // Маркеры «по результату бланк выдан» (фаза 4 «Ибн Сина», Q3): часть
  // выдачи бланка результата — модуль «Анализы» (плюс lab_workflow у самой
  // клиники на записи, см. labWorkflowGateProblems).
  'lab_issue_markers': kModAnalyses,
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
  // Утверждённые версии норм (фаза 2 «Ибн Сина») читаются как сам вид:
  // старый результат показывает норму своей версии и при выключенном
  // модуле. Создание — функция «Анализов» (плюс lab_workflow у самой
  // клиники, см. labWorkflowGateProblems).
  'analysis_type_versions': kModAnalyses,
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
  // Журнал доступа к медданным (фаза 3 «Ибн Сина»): пишется у клиник с
  // «Лабораторным процессом» и не должен пропадать от выключения другого
  // модуля — как client_errors.
  'access_log',
  'client_errors',
  'staff',
  // История входов и фото/факсимиле сотрудника (фаза 5в «Ибн Сина»,
  // PHASE5_TZ 4.3): часть профиля сотрудника, как сам `staff`. Вход
  // записывается у любой клиники, а факсимиле печатает бланк при любом
  // составе модулей.
  'login_events',
  'staff_media',
  // Роли клиники (фаза 5д «Ибн Сина», PHASE5_TZ 3.2, 4.5): часть управления
  // персоналом, как сам `staff`, — модулем не закрываются.
  'roles',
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

/// Пределы `session_max_hours` из `clinicFieldsOk` (фаза 5г): `>= N` и `<= M`.
(int, int) _sessionHoursBounds(String rules) {
  final lo = RegExp(r'session_max_hours >= (\d+)').firstMatch(rules);
  final hi = RegExp(r'session_max_hours <= (\d+)').firstMatch(rules);
  expect(
    lo,
    isNotNull,
    reason: 'В clinicFieldsOk нет нижнего предела срока сеанса.',
  );
  expect(
    hi,
    isNotNull,
    reason: 'В clinicFieldsOk нет верхнего предела срока сеанса.',
  );
  return (int.parse(lo!.group(1)!), int.parse(hi!.group(1)!));
}

// ── Фаза 5ж: медданные владельцу платформы только по разрешению ─────────────

/// Медицинские коллекции (PHASE5_TZ 4.7; решение владельца 6, вопрос 5 —
/// приёмы и счета лаборатории закрыты вместе с медданными). Чужую клинику
/// владелец платформы читает в них ТОЛЬКО через
/// `platformMedRead(resource.data.clinic_id)` — разрешение её
/// супер-админа в `clinic_settings`. Голый `isPlatform()` (или помощник,
/// который его зовёт) в операторе чтения отдал бы их без разрешения.
const Map<String, String> _medical = <String, String>{
  'patients': 'карта пациента',
  'visits': 'приём: ФИО и перечень анализов (вопрос 5)',
  'encounters': 'врачебный приём',
  'attachments': 'вложения к карте',
  'orders': 'назначения',
  'analyses': 'результаты анализов',
  'fibroscan': 'фиброскан',
  'emergency_notices': 'экстренные извещения ф.058/у',
  'treatment_courses': 'курсы лечения',
  'invoices': 'счёт: ФИО и перечень услуг (вопрос 5)',
  'document_issues': 'снимки выданных бланков',
  'access_log': 'журнал доступа к медданным',
  'audit': 'журнал: ФИО и значения анализов (кроме записей о персонале)',
};

/// Коллекции, которые владелец платформы читает во ВСЕХ клиниках без
/// разрешения — решение, а не забывчивость: деньги и склад для сводок по
/// сети (фаза 6), персонал, справочники, реестр клиник. Новая коллекция,
/// которую владелец читает через `isPlatform()`, обязана попасть сюда или в
/// [_medical].
const Set<String> _ownerReadsAlways = <String>{
  'products', 'stock_movements', 'stock_batches', 'suppliers', 'devices',
  'cabinets', 'payments', 'payment_refunds', 'payroll_runs', 'services',
  'service_materials', 'cash_shifts', 'cash_registers', 'cash_adjustments',
  'kkm_shifts', 'kkm_locks', 'cash_withdrawals', 'cash_expenses',
  'specialists',
  // Маркер «бланк по результату выдан»: id результата и номер бланка, без
  // значений и ФИО.
  'lab_issue_markers',
  'client_errors', 'staff', 'login_events', 'staff_media', 'roles',
  'analysis_types', 'analysis_type_versions', 'icd_codes', 'referral_kinds',
  'fibroscan_refs', 'product_categories', 'expense_categories', 'clinics',
  'clinic_settings',
};

/// Модули журнала, записи которых владелец видит всегда (требование 11.6).
const Set<String> _auditAlwaysModules = <String>{
  'staff',
  'roles',
  'clinics',
  'clinic_settings',
};

/// Тела функций правил `function имя(…) { … }`.
Map<String, String> _ruleFunctions(String text) {
  final out = <String, String>{};
  for (final m in RegExp(
    r'function\s+(\w+)\s*\([^)]*\)\s*\{',
  ).allMatches(text)) {
    var depth = 1;
    var i = m.end;
    while (i < text.length && depth > 0) {
      if (text[i] == '{') depth++;
      if (text[i] == '}') depth--;
      i++;
    }
    out[m.group(1)!] = text.substring(m.end, i - 1);
  }
  return out;
}

/// Нарушения «медданные владельцу только по разрешению» (пусто — в порядке).
List<String> medicalReadProblems(String rulesText) {
  final problems = <String>[];
  final text = _stripComments(_lf(rulesText));
  String norm(String s) => s.replaceAll(RegExp(r'\s+'), ' ');
  final fns = _ruleFunctions(text);

  // Помощник разрешения: владелец, и срок из clinic_settings/<клиника
  // документа> ещё не прошёл.
  final helper = fns['platformMedRead'];
  if (helper == null) {
    problems.add('В правилах нет function platformMedRead');
  } else {
    final h = norm(helper);
    for (final need in <String>[
      'isPlatform() &&',
      "request.time < get(/databases/\$(database)/documents/clinic_settings/\$(c)).data "
          ".get('platform_medical_read_until', request.time)",
    ]) {
      if (!h.contains(need)) {
        problems.add(
          'platformMedRead: нет «$need» — разрешение не проверяется',
        );
      }
    }
  }

  // Функции, которые (транзитивно) зовут isPlatform(), — кроме
  // platformMedRead: через них владелец прошёл бы мимо разрешения.
  final platformish = <String>{'isPlatform'};
  for (var changed = true; changed;) {
    changed = false;
    for (final MapEntry(key: name, value: body) in fns.entries) {
      if (name == 'platformMedRead' || platformish.contains(name)) continue;
      if (platformish.any((p) => RegExp('\\b$p\\(').hasMatch(body))) {
        platformish.add(name);
        changed = true;
      }
    }
  }
  final platformCall = RegExp(
    '\\b(${platformish.map(RegExp.escape).join('|')})\\(',
  );

  final blocks = _matchBlocks(text);
  if (blocks.length < 30) {
    problems.add(
      'Разобрано всего ${blocks.length} match-блоков — сломан разбор',
    );
  }
  for (final name in _medical.keys) {
    if (!blocks.containsKey(name)) {
      problems.add('$name: в _medical есть, в правилах match нет');
    }
  }
  for (final name in _ownerReadsAlways) {
    if (!blocks.containsKey(name)) {
      problems.add('$name: в _ownerReadsAlways есть, в правилах match нет');
    }
    if (_medical.containsKey(name)) {
      problems.add('$name: и в _medical, и в _ownerReadsAlways');
    }
  }

  const medCall = 'platformMedRead(resource.data.clinic_id)';
  final auditAlways = RegExp(
    r"\(isPlatform\(\) && resource\.data\.get\('module', ''\) in \[([^\]]*)\]\)",
  );
  for (final MapEntry(key: name, value: body) in blocks.entries) {
    final reads = _allows(body).where(
      (a) =>
          a.condition.trim() != 'false' &&
          a.ops.any((o) => o == 'read' || o == 'get' || o == 'list'),
    );
    if (_medical.containsKey(name)) {
      var withMed = 0;
      for (final a in reads) {
        var cond = norm(a.condition);
        if (name == 'audit') {
          for (final m in auditAlways.allMatches(cond)) {
            final mods = RegExp(
              r"'([a-z_]+)'",
            ).allMatches(m.group(1)!).map((e) => e.group(1)!).toSet();
            if (mods.length != _auditAlwaysModules.length ||
                !mods.containsAll(_auditAlwaysModules)) {
              problems.add(
                'audit: владелец видит без разрешения модули $mods, а можно '
                'только $_auditAlwaysModules',
              );
            }
          }
          cond = cond.replaceAll(auditAlways, 'ALWAYS');
        }
        if (platformCall.hasMatch(cond)) {
          problems.add(
            '$name: allow ${a.ops.join(', ')} пускает владельца платформы '
            '(${platformCall.firstMatch(cond)!.group(1)}()) мимо разрешения '
            'клиники — нужен $medCall',
          );
        }
        final calls = RegExp(r'platformMedRead\(').allMatches(cond).length;
        final exact = medCall.allMatches(cond).length;
        if (calls != exact) {
          problems.add(
            '$name: platformMedRead зовётся не с клиникой документа — нужен '
            '$medCall',
          );
        }
        if (exact > 0) withMed++;
      }
      if (withMed == 0) {
        problems.add(
          '$name: ни один оператор чтения не пускает владельца по разрешению '
          '($medCall)',
        );
      }
      continue;
    }
    // Не медицинская коллекция: владелец читает её всегда — только по
    // решению (_ownerReadsAlways).
    final ownerReads = reads.any(
      (a) => platformCall.hasMatch(norm(a.condition)),
    );
    if (ownerReads && !_ownerReadsAlways.contains(name)) {
      problems.add(
        '$name: владелец платформы читает коллекцию во всех клиниках — '
        'решите, медданные это (_medical, через platformMedRead) или нет '
        '(_ownerReadsAlways), в test/rules_modules_guard_test.dart',
      );
    }
  }

  // Разрешение пишет только ветка супера клиники: общие ветки настроек
  // (супер и владелец — clinicSettingsWriter) ключ не пишут ни правкой, ни
  // созданием.
  final settings = blocks['clinic_settings'];
  if (settings != null) {
    for (final a in _allows(settings)) {
      final cond = norm(a.condition);
      if (!cond.startsWith('clinicSettingsWriter(cid)')) continue;
      final isCreate = a.ops.contains('create');
      final ok = isCreate
          ? cond.contains(
              "!request.resource.data.keys().hasAny(['platform_medical_read_until'])",
            )
          : RegExp(
              r"!touched\(\)\.hasAny\(\[[^\]]*'platform_medical_read_until'",
            ).hasMatch(cond);
      if (!ok) {
        problems.add(
          'clinic_settings: общая ветка allow ${a.ops.join(', ')} '
          '(clinicSettingsWriter) может записать platform_medical_read_until — '
          'владелец выдал бы разрешение сам себе',
        );
      }
    }
  }
  return problems;
}
