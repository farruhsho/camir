import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож «ключи записи журнала ⊆ правила» (фаза 5б, ТЗ 4.2, 7).
///
/// ЗАЧЕМ. С 5б правило `audit create` закрывает набор ключей записи
/// (`keys().hasOnly([...])`). `logAudit` отказ глотает (best-effort), так что
/// ключ, дописанный завтра в запись журнала и забытый в правилах, молча
/// уронил бы ВЕСЬ журнал всех модулей — до того дня, когда директору
/// понадобится разобрать недостачу.
///
/// Писатель журнала один: карта [auditDocData]
/// (lib/features/audit/data/audit_writer.dart). Через неё идут и
/// `logAudit`, и пакетный писатель (`commitAuditedChange`,
/// `commitAuditedTransaction`, а значит `writeStaffChange`,
/// `createStaffProfile`, запись документа клиники). Сторож:
/// * ключи карты ⊆ списка `hasOnly` правила `audit create` в firestore.rules;
/// * в `lib` нет других записей в коллекцию `audit` (иначе их ключи прошли
///   бы мимо сверки);
/// * проверен поломкой: ключ вне списка — назван.

String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// Список `hasOnly` правила `audit create` из текста правил или `null`.
List<String>? auditRuleKeys(String rules) {
  final at = rules.indexOf('match /audit/{doc} {');
  if (at < 0) return null;
  final create = rules.indexOf('allow create:', at);
  final read = rules.indexOf('allow read:', at);
  if (create < 0) return null;
  final block = rules.substring(create, read > create ? read : rules.length);
  final m = RegExp(
    r'request\.resource\.data\.keys\(\)\s*\.hasOnly\(\[([^\]]*)\]\)',
  ).firstMatch(block);
  if (m == null) return null;
  return [
    for (final q in RegExp(r"'([a-z_]+)'").allMatches(m.group(1)!)) q.group(1)!,
  ];
}

/// Ключи карты записи журнала в исходнике писателя.
List<String> auditWriterKeys(String writerSrc) {
  final start = writerSrc.indexOf('Map<String, dynamic> auditDocData(');
  expect(start, isNot(-1), reason: 'auditDocData не найдена');
  final open = writerSrc.indexOf('<String, dynamic>{', start + 30);
  final end = writerSrc.indexOf('\n};', open);
  final body = writerSrc.substring(open, end);
  return [
    for (final m in RegExp(r"'([a-z_]+)'\s*:").allMatches(body)) m.group(1)!,
  ];
}

/// Ключи вне правил (пусто — всё сходится).
List<String> keysOutsideRules(List<String> writer, List<String> rules) =>
    writer.where((k) => !rules.contains(k)).toList();

void main() {
  final rules = _read(
    Platform.environment['CADMIR_RULES'] ?? 'firestore.rules',
  );
  final writer = _read('lib/features/audit/data/audit_writer.dart');

  test('правило audit create закрывает набор ключей (hasOnly)', () {
    final keys = auditRuleKeys(rules);
    expect(
      keys,
      isNotNull,
      reason:
          'В firestore.rules у audit create нет keys().hasOnly([...]) — '
          'правила 5б (ТЗ 4.2) не выкачены в этот файл.',
    );
    expect(keys, containsAll(<String>['clinic_id', 'module', 'created_at']));
  });

  test('ключи записи журнала ⊆ списка правил', () {
    final w = auditWriterKeys(writer);
    // Разбор нашёл настоящую карту, а не пустоту.
    expect(
      w,
      containsAll(<String>[
        'clinic_id',
        'module',
        'entity',
        'action',
        'created_by',
        'created_by_name',
        'created_at',
        'session_id',
        'section',
        'user_agent',
        'build_id',
        'reason',
        'changes',
      ]),
    );
    final r = auditRuleKeys(rules) ?? const <String>[];
    expect(
      keysOutsideRules(w, r),
      isEmpty,
      reason:
          'правило audit create откажет записи с этим ключом, а logAudit '
          'отказ глотает — журнал всех модулей пропал бы молча',
    );
  });

  test('logAudit и пакетный писатель идут через auditDocData', () {
    final repo = _read('lib/features/audit/data/audit_repository.dart');
    final logAudit = repo.substring(repo.indexOf('Future<void> logAudit('));
    expect(logAudit, contains('writeAuditEntry('));
    expect(writer, contains('Map<String, dynamic> toData('));
    expect(
      RegExp(r'auditDocData\(').allMatches(writer).length,
      2,
      reason: 'объявление и единственный вызов — из AuditDraft.toData',
    );
    // Одиночная запись и пакеты кладут запись журнала только через toData.
    final stage = writer.substring(writer.indexOf('void stageAuditedChange('));
    expect(stage, contains('change.audit.toData('));
    final single = writer.substring(
      writer.indexOf('Future<void> writeAuditEntry('),
    );
    expect(single, contains('draft.toData('));
  });

  test('в lib нет других записей в коллекцию audit', () {
    final offenders = <String>[];
    for (final e in Directory('lib').listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final path = e.path.replaceAll(r'\', '/');
      final src = e.readAsStringSync();
      for (final m in RegExp(r"collection\(\s*'audit'\s*\)").allMatches(src)) {
        final line = src.substring(m.start, src.indexOf('\n', m.start));
        final ok =
            // Чтение журнала (экран) — геттер коллекции.
            (path.endsWith('audit/data/audit_repository.dart') &&
                src
                    .substring(m.start < 80 ? 0 : m.start - 80, m.start)
                    .contains('get _col')) ||
            // Писатель: id записи пакета и одиночная запись.
            path.endsWith('audit/data/audit_writer.dart');
        if (!ok) offenders.add('$path: ${line.trim()}');
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('проверка поломкой: ключ вне списка в карте журнала — назван', () {
    final broken = writer.replaceFirst(
      "'build_id': buildId,",
      "  'build_id': buildId,\n  'device_id': 'x',",
    );
    expect(broken, isNot(writer), reason: 'якорь build_id не найден');
    final r = auditRuleKeys(rules) ?? const <String>[];
    expect(keysOutsideRules(auditWriterKeys(broken), r), <String>['device_id']);
    // И правила без одного ключа писателя — тоже красный.
    final rulesBroken = rules.replaceFirst("'session_id', ", '');
    if (rulesBroken != rules) {
      expect(
        keysOutsideRules(
          auditWriterKeys(writer),
          auditRuleKeys(rulesBroken) ?? const <String>[],
        ),
        contains('session_id'),
      );
    }
  });
}
