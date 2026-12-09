import 'dart:io';

import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/auth/ui_only_permissions.dart';
import 'package:flutter_test/flutter_test.dart';

/// Сторож прав: каждый назначаемый код проверяется правилами Firestore —
/// или честно помечен «только интерфейс» с причиной (ТЗ фазы 5, раздел 7,
/// «5а — готово, когда», «Сторож прав»).
///
/// ЗАЧЕМ. До фазы 5 галочка в редакторе «Права» обещала больше, чем делала,
/// и никто этого не видел: `followup.view`, `reports.view` и
/// `finance.export` правила не проверяют НИ РАЗУ. Нашла это проба ТЗ фазы 5,
/// а не тест. Администратор, снимая «Отчёты: просмотр», думал, что закрывает
/// сотруднику выручку, — а закрывал только экран: приёмы и платежи, из
/// которых отчёт считается, база отдавала по-прежнему.
///
/// Обратная беда — опечатка в коде внутри правил
/// (`hasPerm('payments.refnd')`): такого права нет ни у одной роли, его не
/// выдать в редакторе, и правило молча отказывает всем, кроме супер-админа.
/// Эмулятор этого не ловит: фикстуры тестов правил пишутся теми же руками,
/// что и правило. Правильность держалась на памяти — значит, нужен сторож.
///
/// С 5а кнопки клиента считаются по `staff.permissions` (ТЗ 5.1), то есть
/// кнопка = список в профиле. Сторож держит второе звено: список в профиле =
/// то, что проверяет база.
///
/// Чего сторож НЕ проверяет: что код стоит во ВСЕХ нужных правилах. Убрать
/// одну из четырёх проверок `payments.refund` он не заметит — это работа
/// тестов правил на эмуляторе (test/rules). Он отвечает на вопрос «проверяет
/// ли база этот код хоть где-то и нет ли в базе кода, которого не выдать».
///
/// Сторож проверяется тем, что охраняет: разбор — чистая функция
/// [permissionCoverageProblems], и группа «сторож видит поломку» подаёт ей
/// правила без кода, с опечаткой, с проверкой только в комментарии, в
/// незнакомой форме — она обязана назвать каждую поломку.
///
/// Файл правил — `firestore.rules`; переменная `CADMIR_RULES` подставляет
/// копию (как в test/rules/rules.test.js) — так сторож проверяется поломкой
/// руками, не трогая настоящий файл. Копию читает только главная проверка:
/// группа «сторож видит поломку» ломает НАСТОЯЩИЙ файл сама, и на сломанной
/// руками копии её поломки (убрать `hasPerm('payments.refund')`, которого уже
/// нет) краснели бы не по своей причине и прятали главный красный в шуме.
void main() {
  final rulesPath = Platform.environment['CADMIR_RULES'] ?? 'firestore.rules';
  final rules = File(rulesPath).readAsStringSync();
  final realRules = File('firestore.rules').readAsStringSync();

  test('каждый назначаемый код проверяется правилами или помечен '
      '«только интерфейс», и правила не знают кодов вне мастер-списка', () {
    expect(kAssignablePermissions, isNotEmpty);
    final problems = permissionCoverageProblems(
      rules,
      assignable: kAssignablePermissions,
      uiOnly: kUiOnlyPermissions,
      explicitOnly: kExplicitOnlyPermissions,
      rulesOnly: kRulesOnlyPermissions,
    );
    expect(
      problems.map((p) => p.message).toList(),
      isEmpty,
      reason: 'Файл правил: $rulesPath',
    );
  });

  test('«только интерфейс» сегодня — ровно три кода из ТЗ фазы 5', () {
    // Не догма, а точка сверки: ТЗ (1.1, «Коды только интерфейса») назвало
    // эти три по пробе прода. Новый код здесь — осознанное решение «база
    // этого не держит», и его надо увидеть в ревью, а не пропустить.
    expect(kUiOnlyPermissions.keys.toSet(), <String>{
      'followup.view',
      'reports.view',
      'finance.export',
    });
  });

  group('сторож видит поломку', () {
    final real = scanRulesPermissions(realRules);

    test('разбор находит в правилах все семь форм проверки', () {
      // Если форму переименуют (hasPermOpen → hasPermOpen2), коды, которые
      // проверялись только ею, сторож назовёт непроверенными. Но лучше
      // узнать причину прямо: форма пропала из разбора.
      final forms = real.checks.map((c) => c.form).toSet();
      expect(forms, kPermCheckForms.toSet());
      expect(real.stray, isEmpty);
    });

    test('правила без любого одного кода — сторож называет этот код', () {
      final codes = real.checks.map((c) => c.code).toSet();
      expect(codes, isNotEmpty);
      for (final code in codes) {
        // Код «только правил» (kRulesOnlyPermissions) не назначается — его
        // пропажу из правил назначение не заметит; держат его тесты
        // эмулятора (test/rules, блок «Фаза 5в»).
        if (kRulesOnlyPermissions.containsKey(code)) continue;
        final broken = rulesWithoutCode(realRules, code);
        // Поломка настоящая: литерала кода в правилах (вне комментариев)
        // не осталось ни в одной форме.
        expect(
          stripRulesComments(broken).contains("'$code'"),
          isFalse,
          reason: 'rulesWithoutCode не убрал $code целиком',
        );
        final problems = _problems(broken);
        expect(
          problems.any(
            (p) => p.kind == PermProblemKind.notChecked && p.code == code,
          ),
          isTrue,
          reason: 'Правила без $code, а сторож молчит: $problems',
        );
      }
    });

    test('убрать hasPerm(\'payments.refund\') — красный (пример из ТЗ)', () {
      final broken = realRules.replaceAll("hasPerm('payments.refund')", 'true');
      expect(broken, isNot(realRules));
      final problems = _problems(broken);
      expect(problems.map((p) => (p.kind, p.code)), [
        (PermProblemKind.notChecked, 'payments.refund'),
      ]);
      expect(problems.single.message, contains('payments.refund'));
    });

    test('опечатка в коде внутри правил — обратная проверка', () {
      final broken = realRules.replaceFirst(
        "hasPerm('payments.refund')",
        "hasPerm('payments.refnd')",
      );
      final problems = _problems(broken);
      expect(problems.map((p) => (p.kind, p.code)), [
        (PermProblemKind.unknownInRules, 'payments.refnd'),
      ]);
    });

    test('двойные кавычки — та же форма, а не слепое пятно', () {
      // Сторож модулей однажды пропускал проверку в двойных кавычках
      // (references/firestore-rules.md, фаза 2). Здесь такой ошибки нет:
      // код в двойных кавычках засчитывается, опечатка в них — ловится.
      final dq = realRules.replaceAll(
        "hasPerm('payments.refund')",
        'hasPerm("payments.refund")',
      );
      expect(_problems(dq), isEmpty);
      final typo = realRules.replaceFirst(
        "hasPerm('payments.refund')",
        'hasPerm("payments.refnd")',
      );
      expect(_problems(typo).map((p) => (p.kind, p.code)), [
        (PermProblemKind.unknownInRules, 'payments.refnd'),
      ]);
    });

    test('проверка только в комментарии не считается', () {
      final broken =
          '${realRules.replaceAll("hasPerm('payments.refund')", 'true')}\n'
          "// hasPerm('payments.refund')\n"
          "/* && hasPermOpen('payments.refund') */\n";
      expect(_problems(broken).map((p) => (p.kind, p.code)), [
        (PermProblemKind.notChecked, 'payments.refund'),
      ]);
    });

    test('код в незнакомой форме — сторож требует научить его форме', () {
      // Так пришёл `hasFixedPerm('staff.manage')` в 5в: пока сторож формы
      // не знал, он не мог сказать, проверяется ли код, — и говорил это,
      // а не молчал.
      final broken = realRules.replaceAll(
        "hasPerm('payments.refund')",
        "hasNewPerm('payments.refund')",
      );
      final kinds = _problems(broken).map((p) => (p.kind, p.code)).toSet();
      expect(kinds, <(PermProblemKind, String)>{
        (PermProblemKind.unrecognizedForm, 'payments.refund'),
        (PermProblemKind.notChecked, 'payments.refund'),
      });
    });

    test('явный код утверждения — только формой без супер-флага', () {
      // hasPerm пропускает супер-админа флагом. Утверждение результата
      // через hasPerm дало бы администратору клиники — не врачу — подпись
      // «Утвердил» на бланке пациента молча (role_catalog.dart,
      // kExplicitOnlyPermissions).
      final broken = realRules.replaceFirst(
        "hasExplicitPerm('analyses.approve')",
        "hasPerm('analyses.approve')",
      );
      expect(_problems(broken).map((p) => (p.kind, p.code)), [
        (PermProblemKind.explicitViaSuperForm, 'analyses.approve'),
      ]);
      final raw = realRules.replaceFirst(
        "staffData().get('permissions', []).hasAny(['analyses.verify'])",
        "permNow('analyses.verify')",
      );
      expect(raw, isNot(realRules));
      expect(_problems(raw).map((p) => (p.kind, p.code)), [
        (PermProblemKind.explicitViaSuperForm, 'analyses.verify'),
      ]);
      // Фаза 5е: временный явный код — tempNow (без супер-флага); заменить
      // его формой с супер-флагом — тот же красный.
      final temp = realRules.replaceFirst(
        "tempNow('analyses.verify')",
        "permNow('analyses.verify')",
      );
      expect(temp, isNot(realRules));
      expect(_problems(temp).map((p) => (p.kind, p.code)), [
        (PermProblemKind.explicitViaSuperForm, 'analyses.verify'),
      ]);
    });

    test('«только интерфейс», а правила код проверяют — причина устарела', () {
      final broken = realRules.replaceFirst(
        "hasPerm('payments.refund')",
        "hasPerm('payments.refund') && hasPerm('reports.view')",
      );
      expect(_problems(broken).map((p) => (p.kind, p.code)), [
        (PermProblemKind.uiOnlyButChecked, 'reports.view'),
      ]);
    });

    test('новый назначаемый код без проверки и без пометки', () {
      final problems = permissionCoverageProblems(
        realRules,
        assignable: <String>[...kAssignablePermissions, 'reports.print'],
        uiOnly: kUiOnlyPermissions,
        explicitOnly: kExplicitOnlyPermissions,
        rulesOnly: kRulesOnlyPermissions,
      );
      // С 5д новый код обязан попасть и в knownPermissionCodes() правил:
      // иначе роль клиники с ним база не примет.
      expect(problems.map((p) => (p.kind, p.code)), [
        (PermProblemKind.notChecked, 'reports.print'),
        (PermProblemKind.codeListMismatch, 'reports.print'),
      ]);
    });

    test('пометка без причины и пометка неназначаемого кода', () {
      final problems = permissionCoverageProblems(
        realRules,
        assignable: kAssignablePermissions,
        uiOnly: <String, String>{
          ...kUiOnlyPermissions,
          'reports.view': '  ',
          'reports.print':
              'Кнопка печати отчёта: печать — сохранение '
              'уже прочитанного, правила её не видят.',
        },
        explicitOnly: kExplicitOnlyPermissions,
        rulesOnly: kRulesOnlyPermissions,
      );
      expect(problems.map((p) => (p.kind, p.code)).toSet(), {
        (PermProblemKind.uiOnlyNoReason, 'reports.view'),
        (PermProblemKind.uiOnlyNotAssignable, 'reports.print'),
      });
    });

    test(
      'hasFixedPerm — форма проверки: staff.manage и settings.manage (5д)',
      () {
        // Фаза 5в: история входов и фото сотрудника; фаза 5д: управляющий
        // клиникой и настройки — постоянным кодом (PHASE5_TZ 4.0 п. 5, 4.5).
        final checks = real.checks.where((c) => c.form == 'hasFixedPerm');
        expect(checks.map((c) => c.code).toSet(), <String>{
          'staff.manage',
          'settings.manage',
        });
        // Опечатка в коде ловится, как любая другая.
        final typo = realRules.replaceFirst(
          "hasFixedPerm('staff.manage')",
          "hasFixedPerm('staff.manag')",
        );
        expect(_problems(typo).map((p) => (p.kind, p.code)), [
          (PermProblemKind.unknownInRules, 'staff.manag'),
        ]);
      },
    );

    test('код «только правил» стал назначаемым — пометка устарела', () {
      // Так было с staff.manage: в 5в он стоял в kRulesOnlyPermissions, 5д
      // внёс его в мастер-список, и пометку пришлось убрать.
      final problems = permissionCoverageProblems(
        realRules,
        assignable: kAssignablePermissions,
        uiOnly: kUiOnlyPermissions,
        explicitOnly: kExplicitOnlyPermissions,
        rulesOnly: const <String, String>{
          'staff.manage': 'Пометка 5в: код ещё не назначался.',
        },
      );
      expect(problems.map((p) => (p.kind, p.code)), [
        (PermProblemKind.rulesOnlyButAssignable, 'staff.manage'),
      ]);
    });

    test('списки кодов правил (5д) = Dart; убрать код из копии — красный', () {
      // knownPermissionCodes() — мастер-список (роль клиники из чужих кодов
      // не составить), managerForbidden() — kManagerForbiddenPermissions
      // (галочки, которые управляющему не активны). Расхождение — галочка,
      // которой база откажет, или запрет, которого в базе нет.
      expect(real.lists.keys.toSet(), kRulesCodeLists);
      expect(
        real.lists['knownPermissionCodes']!.map((c) => c.code).toSet(),
        kAssignablePermissions.toSet(),
      );
      expect(
        real.lists['managerForbidden']!.map((c) => c.code).toSet(),
        kManagerForbiddenPermissions.toSet(),
      );
      expect(
        real.lists['tempForbidden']!.map((c) => c.code).toSet(),
        kTempForbiddenInRules,
      );
      for (final (fn, code) in <(String, String)>[
        ('knownPermissionCodes', 'kkm.manage'),
        ('knownPermissionCodes', 'settings.manage'),
        ('managerForbidden', 'cash.override'),
        ('managerForbidden', 'analyses.approve'),
        ('tempForbidden', 'staff.manage'),
        ('tempForbidden', 'clinics.manage'),
      ]) {
        final broken = rulesWithoutListCode(realRules, fn, code);
        expect(broken, isNot(realRules), reason: '$fn без $code');
        expect(
          _problems(broken).map((p) => (p.kind, p.code)),
          [(PermProblemKind.codeListMismatch, code)],
          reason: '$fn без $code, а сторож молчит',
        );
      }
      // Лишний (опечатка) — тоже красный.
      final extra = realRules.replaceFirst(
        "return ['staff.manage', 'settings.manage', 'clinics.manage',",
        "return ['staff.manage', 'settings.manage', 'clinics.manage', 'cash.adjst',",
      );
      expect(extra, isNot(realRules));
      expect(
        _problems(extra).map((p) => (p.kind, p.code)).toSet(),
        <(PermProblemKind, String)>{
          (PermProblemKind.codeListMismatch, 'cash.adjst'),
        },
      );
      // Список пропал из правил — красный, а не «нечего сверять».
      final gone = realRules.replaceFirst(
        'function managerForbidden()',
        'function managerForbidden2()',
      );
      expect(
        _problems(gone).any(
          (p) =>
              p.kind == PermProblemKind.codeListMismatch &&
              p.message.contains('managerForbidden'),
        ),
        isTrue,
      );
    });

    test('пустые правила — не «всё хорошо», а «ничего не разобрано»', () {
      final problems = _problems('rules_version = "2";\n');
      expect(
        problems.any((p) => p.kind == PermProblemKind.nothingParsed),
        isTrue,
      );
      expect(
        problems.where((p) => p.kind == PermProblemKind.notChecked).length,
        kAssignablePermissions.length - kUiOnlyPermissions.length,
      );
    });

    test('окончания строк CRLF не меняют результат', () {
      final crlf = realRules.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
      expect(_problems(crlf), isEmpty);
      expect(
        scanRulesPermissions(crlf).checks.map((c) => '${c.code}@${c.line}'),
        real.checks.map((c) => '${c.code}@${c.line}'),
      );
    });

    test('комментарий с кавычкой и // внутри строки не сбивают разбор', () {
      const text = '''
// it's a comment with an apostrophe
allow read: if hasPerm('payments.read') // ещё 'payments.create'
  && request.resource.data.get('url', '') != 'https://x.kg//a'
  && hasPermOpen("analyses.read");
''';
      final scan = scanRulesPermissions(text);
      expect(scan.checks.map((c) => (c.form, c.code, c.line)), [
        ('hasPerm', 'payments.read', 2),
        ('hasPermOpen', 'analyses.read', 4),
      ]);
      expect(scan.stray, isEmpty);
    });
  });
}

List<PermProblem> _problems(String rules) => permissionCoverageProblems(
  rules,
  assignable: kAssignablePermissions,
  uiOnly: kUiOnlyPermissions,
  explicitOnly: kExplicitOnlyPermissions,
  rulesOnly: kRulesOnlyPermissions,
);

/// Коды, которые правила проверяют, но которые ещё НЕ назначаются в
/// редакторе «Права» (нет в kAssignablePermissions), — с причиной.
/// Пометка — осознанное решение, видное на ревью: без неё сторож назвал бы
/// код «неизвестным правилам» (опечаткой).
///
/// Сейчас пусто: `staff.manage` стоял здесь с 5в (история входов и фото) и
/// ушёл в 5д, когда вошёл в мастер-список вместе с `settings.manage`
/// (роль «Управляющий клиникой», PHASE5_TZ 3.5).
const Map<String, String> kRulesOnlyPermissions = <String, String>{};

/// Функции правил, которые возвращают СПИСОК кодов (фаза 5д, PHASE5_TZ 4.5):
/// литералы в них — не проверки права, а данные, и сверяются с Dart целиком.
/// * `knownPermissionCodes()` — ровно [kAssignablePermissions];
/// * `managerForbidden()` — ровно [kManagerForbiddenPermissions].
/// * `tempForbidden()` (5е) — ровно [kTempForbiddenInRules].
const Set<String> kRulesCodeLists = <String>{
  'knownPermissionCodes',
  'managerForbidden',
  'tempForbidden',
};

/// Коды, которые временными не бывают (фаза 5е, PHASE5_TZ 3.1, 4.6):
/// `tempForbidden()` правил. Список зафиксирован ТЗ, а не каталогом ролей:
/// staff.manage и settings.manage правила берут постоянным кодом
/// (hasFixedPerm), clinics.manage клиент выводит из флага владельца.
const Set<String> kTempForbiddenInRules = <String>{
  'staff.manage',
  'settings.manage',
  'clinics.manage',
};

// ── Разбор правил: чистые функции ───────────────────────────────────────────

/// Формы, которыми правила проверяют право кодом. `raw` — «сырая» проверка
/// списка: `….get('permissions', []).hasAny([...])` (так `labApproveOk`
/// требует явный `analyses.verify`). `hasFixedPerm` — постоянный код без
/// временной карты (5в, PHASE5_TZ 4.0 п. 5); супер-админа пропускает
/// флагом, поэтому для явных кодов не годится. `tempNow` (5е) — временный
/// код по карте `temp_until` без супер-флага (так `labApproveOk` пускает
/// временный `analyses.verify`).
const List<String> kPermCheckForms = <String>[
  'hasPerm',
  'hasPermOpen',
  'permNow',
  'hasExplicitPerm',
  'hasFixedPerm',
  'tempNow',
  'raw',
];

/// Формы, которые НЕ пропускают супер-админа флагом: только ими можно
/// проверять [kExplicitOnlyPermissions].
const Set<String> kExplicitSafeForms = <String>{
  'hasExplicitPerm',
  'tempNow',
  'raw',
};

/// Одна проверка кода в правилах.
class PermCheck {
  const PermCheck(this.code, this.form, this.line);
  final String code;
  final String form;
  final int line;
}

/// Литерал, похожий на код права, вне известных форм проверки.
class StrayLiteral {
  const StrayLiteral(this.literal, this.line);
  final String literal;
  final int line;
}

class RulesPermissionScan {
  const RulesPermissionScan(
    this.checks,
    this.stray, [
    this.lists = const <String, List<PermCheck>>{},
  ]);
  final List<PermCheck> checks;
  final List<StrayLiteral> stray;

  /// Списки кодов ([kRulesCodeLists]): имя функции → её коды (form 'list').
  final Map<String, List<PermCheck>> lists;
}

enum PermProblemKind {
  /// Код назначается, но правила его не проверяют и он не помечен.
  notChecked,

  /// Правила проверяют код, которого нет в мастер-списке (опечатка или
  /// забытый в каталоге код — его не выдать).
  unknownInRules,

  /// Литерал кода стоит вне известных форм — сторож эту форму не понимает.
  unrecognizedForm,

  /// Явный код проверяется формой, которая пускает супер-админа флагом.
  explicitViaSuperForm,

  /// Код помечен «только правил», но уже назначается.
  rulesOnlyButAssignable,

  /// Код помечен «только интерфейс», а правила его проверяют.
  uiOnlyButChecked,

  /// Помечен «только интерфейс», но не назначается.
  uiOnlyNotAssignable,

  /// Помечен «только интерфейс» без причины.
  uiOnlyNoReason,

  /// В правилах не нашлось ни одной проверки — разбор сломан или файл не тот.
  nothingParsed,

  /// Список кодов правил ([kRulesCodeLists]) расходится с Dart или пропал.
  codeListMismatch,
}

class PermProblem {
  const PermProblem(this.kind, this.code, this.message);
  final PermProblemKind kind;
  final String code;
  final String message;

  @override
  String toString() => message;
}

/// Похоже ли на код права: `раздел.действие` латиницей.
final RegExp _codeShape = RegExp(r'^[a-z][a-z0-9_]*(\.[a-z0-9_]+)+$');

final RegExp _callForm = RegExp(
  r'''\b(hasPerm|hasPermOpen|permNow|hasExplicitPerm|hasFixedPerm|tempNow)\s*\(\s*(['"])([^'"\n]*)\2\s*\)''',
);

final RegExp _rawForm = RegExp(
  r'''(?:\.get\(\s*(['"])permissions\1\s*,\s*\[\s*\]\s*\)|\.permissions)'''
  r'''\s*\.\s*(?:hasAny|hasAll)\s*\(\s*\[([^\]]*)\]\s*\)''',
);

final RegExp _literal = RegExp(r'''(['"])([^'"\\\n]*)\1''');

/// `function knownPermissionCodes() { return [ … ]; }` — список кодов (5д).
final RegExp _listForm = RegExp(
  r'function\s+(knownPermissionCodes|managerForbidden|tempForbidden)\s*\(\s*\)\s*\{\s*'
  r'return\s*\[([^\]]*)\]\s*;\s*\}',
);

/// Текст правил без комментариев (`//…` и `/*…*/`), с сохранением строк:
/// номера строк в сообщениях — номера в настоящем файле. Строковые литералы
/// не трогаются: `'https://…'` комментарием не считается, а апостроф в
/// комментарии не открывает строку.
String stripRulesComments(String source) {
  final s = source.replaceAll('\r\n', '\n');
  final out = StringBuffer();
  String? quote;
  var i = 0;
  while (i < s.length) {
    final ch = s[i];
    if (quote != null) {
      out.write(ch);
      if (ch == r'\' && i + 1 < s.length) {
        out.write(s[i + 1]);
        i += 2;
        continue;
      }
      if (ch == quote || ch == '\n') quote = null;
      i++;
      continue;
    }
    if (ch == "'" || ch == '"') {
      quote = ch;
      out.write(ch);
      i++;
      continue;
    }
    if (s.startsWith('//', i)) {
      while (i < s.length && s[i] != '\n') {
        i++;
      }
      continue;
    }
    if (s.startsWith('/*', i)) {
      final end = s.indexOf('*/', i + 2);
      final stop = end < 0 ? s.length : end + 2;
      out.write(s.substring(i, stop).replaceAll(RegExp(r'[^\n]'), ' '));
      i = stop;
      continue;
    }
    out.write(ch);
    i++;
  }
  return out.toString();
}

/// Все проверки кода в правилах и литералы-коды вне известных форм.
RulesPermissionScan scanRulesPermissions(String rulesText) {
  final text = stripRulesComments(rulesText);
  final newlines = <int>[for (final m in '\n'.allMatches(text)) m.start];
  int lineAt(int offset) {
    // Сколько переводов строки до offset — двоичным поиском: разбор зовут
    // по разу на каждый код в проверке поломкой, а правила — 200 КБ.
    var lo = 0;
    var hi = newlines.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (newlines[mid] < offset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo + 1;
  }

  final checks = <PermCheck>[];
  final covered = <(int, int)>[];
  for (final m in _callForm.allMatches(text)) {
    checks.add(PermCheck(m.group(3)!, m.group(1)!, lineAt(m.start)));
    covered.add((m.start, m.end));
  }
  for (final m in _rawForm.allMatches(text)) {
    final list = m.group(2)!;
    final listStart = m.start + m.group(0)!.lastIndexOf(list);
    for (final l in _literal.allMatches(list)) {
      checks.add(PermCheck(l.group(2)!, 'raw', lineAt(listStart + l.start)));
    }
    covered.add((m.start, m.end));
  }
  final lists = <String, List<PermCheck>>{};
  for (final m in _listForm.allMatches(text)) {
    final name = m.group(1)!;
    final list = m.group(2)!;
    final listStart = m.start + m.group(0)!.lastIndexOf(list);
    lists[name] = <PermCheck>[
      for (final l in _literal.allMatches(list))
        PermCheck(l.group(2)!, 'list', lineAt(listStart + l.start)),
    ];
    covered.add((m.start, m.end));
  }
  checks.sort((a, b) => a.line.compareTo(b.line));
  final stray = <StrayLiteral>[];
  for (final l in _literal.allMatches(text)) {
    final v = l.group(2)!;
    if (!_codeShape.hasMatch(v)) continue;
    if (covered.any((c) => l.start >= c.$1 && l.end <= c.$2)) continue;
    stray.add(StrayLiteral(v, lineAt(l.start)));
  }
  return RulesPermissionScan(checks, stray, lists);
}

/// Все расхождения между мастер-списком прав, пометками «только интерфейс»
/// и тем, что проверяют правила. Пусто — сторож доволен.
List<PermProblem> permissionCoverageProblems(
  String rulesText, {
  required List<String> assignable,
  required Map<String, String> uiOnly,
  required Set<String> explicitOnly,
  Map<String, String> rulesOnly = const <String, String>{},
  List<String> managerForbidden = kManagerForbiddenPermissions,
  Set<String> tempForbidden = kTempForbiddenInRules,
}) {
  final scan = scanRulesPermissions(rulesText);
  final byCode = <String, List<PermCheck>>{};
  for (final c in scan.checks) {
    (byCode[c.code] ??= <PermCheck>[]).add(c);
  }
  final out = <PermProblem>[];
  if (scan.checks.isEmpty) {
    out.add(
      const PermProblem(
        PermProblemKind.nothingParsed,
        '',
        'В правилах не найдено ни одной проверки права (hasPerm, '
            'hasPermOpen, permNow, hasExplicitPerm, hasFixedPerm, сырой '
            'permissions … '
            'hasAny): разбор сломан или подан не тот файл. Молча «пройти» '
            'сторож не может — иначе он ничего не проверяет.',
      ),
    );
  }
  for (final code in assignable) {
    if (byCode.containsKey(code) || uiOnly.containsKey(code)) continue;
    out.add(
      PermProblem(
        PermProblemKind.notChecked,
        code,
        'Код «$code» назначается в редакторе «Права» (kAssignablePermissions), '
        'но firestore.rules его нигде не проверяет. Либо правило потеряло '
        "проверку (верните hasPerm('$code') туда, где она была), либо код "
        'только интерфейсный — тогда внесите его в kUiOnlyPermissions '
        '(lib/core/auth/ui_only_permissions.dart) с причиной: администратор '
        'должен знать, что галочка закрывает экран, а не данные.',
      ),
    );
  }
  for (final entry in byCode.entries) {
    final code = entry.key;
    final lines = entry.value.map((c) => c.line).join(', ');
    if (!assignable.contains(code) && !rulesOnly.containsKey(code)) {
      out.add(
        PermProblem(
          PermProblemKind.unknownInRules,
          code,
          'Правила проверяют код «$code» (строки $lines), которого нет в '
          'kAssignablePermissions: его не выдать в редакторе, и правило '
          'молча отказывает всем, кроме супер-админа. Опечатка в правилах — '
          'или код забыли внести в каталог ролей.',
        ),
      );
    }
    if (explicitOnly.contains(code)) {
      for (final c in entry.value) {
        if (kExplicitSafeForms.contains(c.form)) continue;
        out.add(
          PermProblem(
            PermProblemKind.explicitViaSuperForm,
            code,
            'Явный код «$code» проверяется формой ${c.form} (строка '
            '${c.line}), а она пропускает супер-админа флагом. Явные коды '
            '(kExplicitOnlyPermissions) — только hasExplicitPerm или сырой '
            "permissions … hasAny: иначе администратор клиники подписывает "
            'медицинское утверждение своим именем молча.',
          ),
        );
      }
    }
  }
  // Списки кодов (5д): только если правила вообще разобраны — у пустых
  // правил хватает nothingParsed.
  if (scan.checks.isNotEmpty) {
    final expected = <String, Set<String>>{
      'knownPermissionCodes': assignable.toSet(),
      'managerForbidden': managerForbidden.toSet(),
      'tempForbidden': tempForbidden,
    };
    for (final e in expected.entries) {
      final got = scan.lists[e.key];
      if (got == null) {
        out.add(
          PermProblem(
            PermProblemKind.codeListMismatch,
            '',
            'В firestore.rules нет function ${e.key}() { return [ … ]; } '
                '(фаза 5д): сторож не может сверить список кодов с Dart.',
          ),
        );
        continue;
      }
      final codes = got.map((c) => c.code).toSet();
      for (final c in e.value.difference(codes)) {
        out.add(
          PermProblem(
            PermProblemKind.codeListMismatch,
            c,
            'В ${e.key}() правил нет кода «$c», а в Dart он есть: '
            'интерфейс и база разошлись.',
          ),
        );
      }
      for (final c in codes.difference(e.value)) {
        out.add(
          PermProblem(
            PermProblemKind.codeListMismatch,
            c,
            'В ${e.key}() правил есть код «$c», которого нет в Dart '
            '(опечатка или забытый в каталоге код).',
          ),
        );
      }
    }
  }
  for (final s in scan.stray) {
    out.add(
      PermProblem(
        PermProblemKind.unrecognizedForm,
        s.literal,
        'Строка ${s.line}: литерал «${s.literal}» похож на код права, но '
        'стоит вне известных форм проверки ($kPermCheckForms). Если это '
        'новая форма — научите ей сторожа '
        '(_callForm в test/permission_rules_coverage_test.dart), иначе он её '
        'не видит и не может сказать, проверяется ли код.',
      ),
    );
  }
  for (final code in rulesOnly.keys) {
    if (assignable.contains(code)) {
      out.add(
        PermProblem(
          PermProblemKind.rulesOnlyButAssignable,
          code,
          'Код «$code» помечен «только правил» (kRulesOnlyPermissions), но '
          'уже назначается (kAssignablePermissions) — уберите пометку.',
        ),
      );
    }
  }
  for (final entry in uiOnly.entries) {
    final code = entry.key;
    if (byCode.containsKey(code)) {
      out.add(
        PermProblem(
          PermProblemKind.uiOnlyButChecked,
          code,
          'Код «$code» помечен «только интерфейс» (kUiOnlyPermissions), но '
          'правила его проверяют (строки '
          '${byCode[code]!.map((c) => c.line).join(', ')}). Причина в '
          'пометке теперь ложь — уберите код из kUiOnlyPermissions.',
        ),
      );
    }
    if (!assignable.contains(code)) {
      out.add(
        PermProblem(
          PermProblemKind.uiOnlyNotAssignable,
          code,
          'Код «$code» помечен «только интерфейс», но его нет в '
          'kAssignablePermissions — лишняя пометка.',
        ),
      );
    }
    if (entry.value.trim().length < 20) {
      out.add(
        PermProblem(
          PermProblemKind.uiOnlyNoReason,
          code,
          'У кода «$code» в kUiOnlyPermissions нет причины: напишите, ЧТО '
          'закрывает галочка и почему база этого не держит.',
        ),
      );
    }
  }
  return out;
}

/// Правила без ЛЮБОЙ проверки [code]: вызов формы → `true`, элемент сырого
/// списка — убран. Только для проверки сторожа поломкой.
String rulesWithoutCode(String rules, String code) {
  final q = RegExp.escape(code);
  final calls = RegExp(
    '\\b(hasPerm|hasPermOpen|permNow|hasExplicitPerm|hasFixedPerm|tempNow)\\s*\\(\\s*([\'"])$q\\2\\s*\\)',
  );
  final raw = RegExp(r'(hasAny|hasAll)\(\s*\[([^\]]*)\]\s*\)');
  var out = rules
      .replaceAll(calls, 'true')
      .replaceAllMapped(
        raw,
        (m) => m[0]!.replaceAll("'$code'", '').replaceAll('"$code"', ''),
      );
  // Списки кодов (5д) — данные, а не проверки, но литерал кода в них тоже
  // убирается: «правила без кода» значат «без кода нигде».
  for (final fn in kRulesCodeLists) {
    out = rulesWithoutListCode(out, fn, code);
  }
  return out;
}

/// Правила, где из списка [fn] ([kRulesCodeLists]) убран [code] (с запятой).
String rulesWithoutListCode(String rules, String fn, String code) {
  final q = RegExp.escape(code);
  final list = RegExp(
    'function\\s+$fn\\s*\\(\\s*\\)\\s*\\{\\s*return\\s*\\[([^\\]]*)\\]',
  );
  return rules.replaceAllMapped(
    list,
    (m) => m[0]!
        .replaceAll(RegExp("['\"]$q['\"]\\s*,\\s*"), '')
        .replaceAll(RegExp(",\\s*['\"]$q['\"]"), '')
        .replaceAll(RegExp("['\"]$q['\"]"), ''),
  );
}
