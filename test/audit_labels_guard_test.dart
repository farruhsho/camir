import 'dart:io';

import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:flutter_test/flutter_test.dart';

/// Сторож подписей журнала изменений.
///
/// ЗАЧЕМ ТЕСТ. Журнал — единственное место, где видно «кто что сделал», и
/// разбирают по нему недостачи и спорные правки. Каждое `logAudit` несёт коды
/// `module` и `action`; если кода нет в карте подписей, на экран выводится
/// латиница — директор читает `contact_opened` и `service_costing` и не
/// понимает половину строк. Так и было: пять действий и двенадцать модулей
/// писались без подписи.
///
/// Руками этот список не держится: новое `logAudit` добавляют в другом файле и
/// про словарь не вспоминают. Поэтому сторож сам находит все коды в `lib` и
/// требует подпись для каждого.
void main() {
  test('у каждого записываемого действия есть русская подпись', () {
    final missing = _codesInCode(
      r"action: '([a-z_]+)'",
    ).where((c) => !kAuditActionLabels.containsKey(c)).toList()..sort();
    expect(
      missing,
      isEmpty,
      reason:
          'Эти действия попадут в журнал латиницей: $missing. '
          'Добавьте подписи в kAuditActionLabels.',
    );
  });

  test('у каждого записываемого модуля есть русская подпись', () {
    final missing = _codesInCode(
      r"module: '([a-z_]+)'",
    ).where((c) => !kAuditModuleLabels.containsKey(c)).toList()..sort();
    expect(
      missing,
      isEmpty,
      reason:
          'Эти модули попадут в журнал латиницей: $missing. '
          'Добавьте подписи в kAuditModuleLabels.',
    );
  });

  test('в словарях нет подписей для кодов, которых больше нет', () {
    // Мёртвая подпись — след удалённой функции. Сама по себе она безвредна,
    // но из неё строится ФИЛЬТР на экране: пункт «Сообщения пациентам»,
    // который ничего не находит, выглядит поломкой.
    final actions = _codesInCode(r"action: '([a-z_]+)'");
    final modules = _codesInCode(r"module: '([a-z_]+)'");
    expect(
      kAuditActionLabels.keys
          .where((k) => !actions.contains(k))
          .where((k) => !kAuditLegacyActionCodes.contains(k))
          .toList(),
      isEmpty,
      reason: 'подписи действий без источника в коде',
    );
    expect(
      kAuditModuleLabels.keys.where((k) => !modules.contains(k)).toList(),
      isEmpty,
      reason: 'подписи модулей без источника в коде',
    );
  });

  test('устаревшие коды: подпись осталась, а код их больше не пишет', () {
    // Ревью 5б: 'disable' убрали из словаря вместе с последним писателем —
    // и все старые строки журнала (отключения и включения до 5б) показали
    // бы латиницу. Подпись устаревшего кода держится, пока журнал хранится.
    final actions = _codesInCode(r"action: '([a-z_]+)'");
    expect(kAuditLegacyActionCodes, contains('disable'));
    for (final c in kAuditLegacyActionCodes) {
      expect(kAuditActionLabels[c], isNotNull, reason: 'нет подписи у $c');
      expect(
        actions,
        isNot(contains(c)),
        reason: '$c снова пишется — уберите его из kAuditLegacyActionCodes',
      );
    }
    expect(auditActionLabel('disable'), isNot('disable'));
  });

  test('тернарный выбор кода в одну строку — тоже источник', () {
    // Проверка поломкой: код, записанный только в выборе, сторож видит.
    const src = "      action: kind == x ? 'block' : 'deactivate',\n";
    expect(
      codesIn(src, r"action: '([a-z_]+)'"),
      containsAll(<String>['block', 'deactivate']),
    );
  });

  test('разбор кода вообще что-то находит', () {
    // Иначе сторож «проходит», ничего не проверив.
    expect(_codesInCode(r"action: '([a-z_]+)'").length, greaterThan(8));
    expect(_codesInCode(r"module: '([a-z_]+)'").length, greaterThan(15));
  });
}

Set<String> _codesInCode(String pattern) {
  final out = <String>{};
  for (final e in Directory('lib').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    // Сам словарь подписей не источник кодов.
    if (e.path.endsWith('audit_entry.dart')) continue;
    out.addAll(codesIn(e.readAsStringSync(), pattern));
  }
  return out;
}

/// Коды в исходнике [src] по [pattern] (`action: '…'`), плюс коды
/// выбора в одну строку (фаза 5б): `action: kind == … ? 'block' :
/// 'deactivate',` — оба литерала. Без этого код из тернарного выбора
/// проходил бы мимо сторожа подписей.
Set<String> codesIn(String src, String pattern) {
  final out = <String>{
    for (final m in RegExp(pattern).allMatches(src)) m.group(1)!,
  };
  final field = pattern.substring(0, pattern.indexOf(':'));
  final line = RegExp(r'\b' + field + r':\s*[^\n]*\?[^\n]*');
  for (final m in line.allMatches(src)) {
    for (final q in RegExp(r"'([a-z_]+)'").allMatches(m.group(0)!)) {
      out.add(q.group(1)!);
    }
  }
  return out;
}
