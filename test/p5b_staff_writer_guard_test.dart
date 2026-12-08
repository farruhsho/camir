import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож «нет записей в `staff` мимо писателя» (фаза 5б, ТЗ 5.10, 7).
///
/// ЗАЧЕМ. С 5б правила принимают правку чужого профиля и его создание только
/// одним пакетом с записью журнала (`staffAuditedNew`/`staffAuditedUpd`).
/// Запись `staff`, дописанная завтра мимо писателя (`writeStaffChange`,
/// `createStaffProfile` в lib/features/staff/data/staff_change.dart), прошла
/// бы `flutter analyze` и все Dart-тесты, а у клиники стала бы «Недостаточно
/// прав» на первом нажатии — или, хуже, легла бы в обход журнала, если
/// правила когда-нибудь ослабят.
///
/// Разрешено мимо писателя только своё узкое: «Моя подпись» —
/// `StaffRepository.setOwnSignature` (своя ветка правил без журнала).
///
/// Сторож сам проверен поломкой: в копию исходника вписывается запись в
/// `staff` мимо писателя — он обязан её назвать.

/// Файлы самого писателя: в них запись `staff` — это он и есть.
const Set<String> _writerFiles = <String>{
  'lib/features/staff/data/staff_change.dart',
  'lib/features/audit/data/audit_writer.dart',
};

/// Разрешённые записи мимо писателя: файл → метод, причина.
const Map<String, ({String method, String why})> _allowed =
    <String, ({String method, String why})>{
      'lib/features/staff/data/staff_repository.dart': (
        method: 'setOwnSignature',
        why: 'своя подпись и должность — своя ветка правил, без журнала',
      ),
      // Фаза 5в (ТЗ 4.3): свой последний вход — узкая ветка правил
      // `touched().hasOnly(['last_login_at'])`, временем сервера, без
      // журнала: это не правка профиля, а отметка о входе.
      'lib/features/auth/data/login_events.dart': (
        method: 'writeOwnLastLogin',
        why: 'свой last_login_at — своя узкая ветка правил, без журнала',
      ),
    };

/// Исходник без комментариев (`//…` до конца строки).
String _noComments(String src) => src
    .split('\n')
    .map((l) {
      final i = l.indexOf('//');
      return i < 0 ? l : l.substring(0, i);
    })
    .join('\n');

/// Имя метода, внутри которого стоит позиция [at] (по последнему
/// объявлению выше), или `''`.
String _enclosingMethod(String src, int at) {
  String name = '';
  final decl = RegExp(
    r'\n\s*(?:static\s+)?(?:Future<[^\n(]*>|void|bool|String)\s+(\w+)\(',
  );
  for (final m in decl.allMatches(src)) {
    if (m.start > at) break;
    name = m.group(1)!;
  }
  return name;
}

/// Записи в `staff` в файле [path] мимо писателя: «файл: метод: строка».
List<String> staffWritesOutsideWriter(String path, String rawSrc) {
  if (_writerFiles.contains(path)) return const <String>[];
  final src = _noComments(rawSrc.replaceAll('\r\n', '\n'));
  // Строка 'staff' — в одинарных и двойных кавычках (prefer_single_quotes
  // в analysis_options выключен; ревью 5б).
  const lit = r'''collection\(\s*["']staff["']\s*\)''';
  // Имена, за которыми стоит коллекция staff: `get _staff =>
  // _db.collection('staff')`, `final staffRef = db.collection('staff')…`.
  final names = <String>{
    for (final m in RegExp(r'(\w+)\s*(?:=>|=)\s*[^;]*?' + lit).allMatches(src))
      m.group(1)!,
  };
  // …и выведенные из них до неподвижной точки (ревью 5б): `final ref =
  // _staff.doc(u.uid);` и затем `tx.update(ref, …)` — обычная идиома
  // транзакции; `final r2 = ref;` — тоже. Только чистое присваивание имени
  // или его `.doc(…)`: `final s = await _staff.doc(uid).get();` — снимок,
  // не ссылка, и `data.update` (Map) записью в staff не считается.
  const docCall = r'(?:\.\s*doc\((?:[^()]|\([^()]*\))*\))?';
  for (var grew = true; grew;) {
    grew = false;
    for (final n in names.toList()) {
      final re = RegExp(
        r'(\w+)\s*(?:=>|=)\s*' + RegExp.escape(n) + r'\s*' + docCall + r'\s*;',
      );
      for (final m in re.allMatches(src)) {
        if (names.add(m.group(1)!)) grew = true;
      }
    }
  }
  final hits = <int>[];
  void scan(RegExp re) => hits.addAll(re.allMatches(src).map((m) => m.start));
  const write = r'\.\s*(?:set|update|delete)\(';
  // Прямо: collection('staff').doc(…).set/update/delete(…).
  scan(RegExp(lit + r'\s*' + docCall + r'\s*' + write));
  // В пакете или транзакции: tx.set(collection('staff')…, …).
  scan(RegExp(write + r'[^,;]*' + lit));
  // Через ссылку или геттер.
  for (final n in names) {
    final name = RegExp.escape(n);
    scan(RegExp(r'\b' + name + r'\s*' + docCall + r'\s*' + write));
    scan(RegExp(write + r'\s*' + name + r'\b'));
  }
  // Пакет писателя, собранный руками мимо него.
  scan(RegExp(r'''collection:\s*["']staff["']'''));

  final allowed = _allowed[path];
  final out = <String>[];
  for (final at in hits.toSet()) {
    final method = _enclosingMethod(src, at);
    if (allowed != null && allowed.method == method) continue;
    final line = src.substring(0, at).split('\n').length;
    out.add('$path:$line ($method)');
  }
  out.sort();
  return out;
}

Map<String, String> _libSources() => <String, String>{
  for (final e in Directory('lib').listSync(recursive: true))
    if (e is File && e.path.endsWith('.dart'))
      e.path.replaceAll(r'\', '/'): e.readAsStringSync(),
};

void main() {
  test('в lib нет записей в staff мимо писателя и своей узкой ветки', () {
    final problems = <String>[
      for (final e in _libSources().entries)
        ...staffWritesOutsideWriter(e.key, e.value),
    ];
    expect(
      problems,
      isEmpty,
      reason:
          'Запись в staff мимо writeStaffChange/createStaffProfile: правила '
          '5б откажут ей без записи журнала в том же пакете.\n'
          '${problems.join('\n')}',
    );
  });

  test('разрешённая узкая ветка действительно на месте', () {
    // Иначе исключение прикрывало бы пустоту, а сторож «проходил».
    final src = File(
      'lib/features/staff/data/staff_repository.dart',
    ).readAsStringSync();
    expect(src, contains('Future<void> setOwnSignature('));
    expect(src, contains('_staff.doc(uid).update(<String, dynamic>{'));
    final login = File(
      'lib/features/auth/data/login_events.dart',
    ).readAsStringSync();
    expect(login, contains('Future<void> writeOwnLastLogin('));
    // Единственный ключ — last_login_at (узкая ветка правил).
    expect(
      login,
      contains(
        "update(<String, dynamic>{'last_login_at': "
        'FieldValue.serverTimestamp()})',
      ),
    );
  });

  group('проверка поломкой', () {
    const path = 'lib/features/staff/data/staff_repository.dart';
    final real = File(path).readAsStringSync().replaceAll('\r\n', '\n');

    test('запись в копию StaffRepository мимо писателя — названа', () {
      final broken = real.replaceFirst(
        '  /// Сохраняет факсимиле подписи и должность СОБСТВЕННОГО профиля.',
        '''  Future<void> sneaky(String uid) async {
    await _staff.doc(uid).update(<String, dynamic>{'disabled': true});
  }

  /// Сохраняет факсимиле подписи и должность СОБСТВЕННОГО профиля.''',
      );
      expect(broken, isNot(real), reason: 'якорь вставки не найден');
      final found = staffWritesOutsideWriter(path, broken);
      expect(found, hasLength(1));
      expect(found.single, contains('(sneaky)'));
      // Нетронутая копия — чиста.
      expect(staffWritesOutsideWriter(path, real), isEmpty);
    });

    test('прямая запись, транзакция и ссылка — все видны', () {
      const src = '''
class X {
  CollectionReference<Map<String, dynamic>> get _staff =>
      _db.collection('staff');

  Future<void> a() async {
    await _db.collection('staff').doc(uid).set(<String, dynamic>{});
  }

  Future<void> b() async {
    final staffRef = _db.collection('staff').doc(uid);
    await _db.runTransaction((tx) async {
      tx.update(staffRef, <String, dynamic>{});
    });
  }

  Future<void> c() async {
    batch.set(_db.collection('staff').doc(uid), <String, dynamic>{});
  }

  Future<void> d() async {
    final w = PlannedWrite(collection: 'staff', id: uid, data: {});
  }

  // Ревью 5б: ссылка, выведенная из геттера, — и двойные кавычки.
  Future<void> e() async {
    final ref = _staff.doc(u.uid);
    await _db.runTransaction((tx) async {
      tx.update(ref, <String, dynamic>{});
    });
  }

  Future<void> f() async {
    await _db.collection("staff").doc(id).update(<String, dynamic>{});
  }

  Future<void> g() async {
    final r1 = _staff.doc(_idOf(u));
    final r2 = r1;
    batch.delete(r2);
  }

  Future<void> h() async {
    final w = PlannedWrite(collection: "staff", id: uid, data: {});
  }

  Future<void> readsOnly() async {
    final snap = await _staff.doc(uid).get();
    final data = snap.data() ?? <String, dynamic>{};
    data.update('x', (v) => v);
    final s = await _db.collection('staff').doc(uid).get();
    // _db.collection('staff').doc(uid).update({}) — в комментарии
  }
}
''';
      final found = staffWritesOutsideWriter('lib/x.dart', src);
      expect(found.map((f) => f.split(' ').last).toSet(), <String>{
        '(a)',
        '(b)',
        '(c)',
        '(d)',
        '(e)',
        '(f)',
        '(g)',
        '(h)',
      });
    });

    test('исключение — только свой метод, не весь файл', () {
      final broken = real.replaceFirst(
        "      'updated_by': uid,\n      'updated_at': FieldValue.serverTimestamp(),\n    });\n    await logAudit(",
        "      'updated_by': uid,\n      'updated_at': FieldValue.serverTimestamp(),\n    });\n    await _staff.doc(uid).update(<String, dynamic>{'role': 'x'});\n    await logAudit(",
      );
      // Вписано внутрь setOwnSignature — это та же разрешённая ветка;
      // а в соседний метод — уже нет.
      final elsewhere = real.replaceFirst(
        '  Future<void> unblock(String uid, {required String reason}) async {',
        '  Future<void> unblock(String uid, {required String reason}) async {\n'
            "    await _staff.doc(uid).update(<String, dynamic>{'x': 1});",
      );
      expect(elsewhere, isNot(real));
      expect(broken, isNot(real), reason: 'якорь в setOwnSignature не найден');
      expect(staffWritesOutsideWriter(path, elsewhere), hasLength(1));
      expect(staffWritesOutsideWriter(path, broken), isEmpty);
    });
  });
}
