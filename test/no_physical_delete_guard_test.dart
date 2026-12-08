import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож «клиент не удаляет документы физически» (фаза 0 «Ибн Сина»).
///
/// ЗАЧЕМ. Правила Firestore закрыли удаление у сотрудников, справочников и
/// склада (`allow delete: if false`, сторож правил —
/// `rules_modules_guard_test.dart`). Но правила ловят только запрос: кнопка
/// «Удалить», дописанная в новом экране, пройдёт `flutter analyze`, все
/// Dart-тесты и эмулятор (его о ней никто не спросит) — и у клиники
/// превратится в «Недостаточно прав» на первом же нажатии. Так было бы с
/// видами анализов и нормами расхода, если бы клиент не перевели на архив в
/// той же выкатке, что и правила.
///
/// Сторож считает вызовы `.delete(` в `lib` (без комментариев и без
/// `FieldValue.delete()` — это очистка поля, а не удаление документа) и
/// сверяет с перечнем ниже. Новый вызов — красный тест: либо это архив
/// правкой, либо осознанная строка в перечне с причиной.
const Map<String, ({int count, String why})>
_allowed = <String, ({int count, String why})>{
  // Пороги стадии фиброза: удаление ещё оставлено правилами (PLAN.md,
  // «Проверка плана», п. 23) — отдельная задача с тестом расчёта стадии.
  'lib/features/fibroscan_refs/data/fibroscan_refs_repository.dart': (
    count: 2,
    why: 'пороги фиброза: удаление и «стандартные» пакетом (п. 23)',
  ),
  'lib/features/fibroscan_refs/presentation/fibroscan_refs_screen.dart': (
    count: 1,
    why: 'вызов FibroscanRefsRepository.delete (п. 23)',
  ),
  // Не Firestore.
  'lib/features/clinics/data/clinics_repository.dart': (
    count: 2,
    why: 'откат Auth-аккаунта и вторичного FirebaseApp',
  ),
  // Фаза 5в: приглашение письмом заводит учётную запись тем же вторичным
  // приложением — ещё один откат Auth-аккаунта и ещё одно удаление
  // вторичного FirebaseApp (заведение паролем: 2, приглашением: 2).
  'lib/features/staff/data/staff_repository.dart': (
    count: 4,
    why: 'откат Auth-аккаунта и вторичного FirebaseApp (пароль и приглашение)',
  ),
  'lib/core/update/update_platform_web.dart': (
    count: 1,
    why: 'Cache Storage браузера при обновлении',
  ),
  'lib/core/export/xlsx_export.dart': (count: 1, why: 'пустой лист книги xlsx'),
  'lib/features/finance/reports/report_export.dart': (
    count: 1,
    why: 'пустой лист книги xlsx',
  ),
};

/// Сколько вызовов `.delete(` в тексте Dart-файла — без комментариев `//`
/// (в том числе `///`) и без `FieldValue.delete(`.
int deleteCalls(String source) {
  var n = 0;
  for (final raw in source.split('\n')) {
    final i = raw.indexOf('//');
    final line = (i < 0 ? raw : raw.substring(0, i)).replaceAll(
      RegExp(r'FieldValue\s*\.\s*delete\('),
      '',
    );
    // Цепочка, перенесённая на новую строку («          .delete(»), сюда
    // тоже попадает: точка стоит в начале строки.
    n += RegExp(r'\.\s*delete\(').allMatches(line).length;
  }
  return n;
}

Map<String, int> _scanLib() {
  final out = <String, int>{};
  for (final e in Directory('lib').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final path = e.path.replaceAll(r'\', '/');
    final n = deleteCalls(e.readAsStringSync());
    if (n > 0) out[path] = n;
  }
  return out;
}

void main() {
  test('в lib нет физического удаления документов, кроме перечисленного', () {
    final found = _scanLib();
    final problems = <String>[];
    for (final MapEntry(key: path, value: n) in found.entries) {
      final ok = _allowed[path];
      if (ok == null) {
        problems.add(
          '$path: $n вызов(а) .delete( — документы не удаляют, их '
          'архивируют правкой (archived/active + причина). Если это не '
          'Firestore — внесите файл в _allowed с причиной.',
        );
      } else if (n > ok.count) {
        problems.add(
          '$path: .delete( — $n, разрешено ${ok.count} (${ok.why}). Новый '
          'вызов — архив правкой, а не удаление.',
        );
      }
    }
    for (final MapEntry(key: path, value: ok) in _allowed.entries) {
      final n = found[path] ?? 0;
      if (n < ok.count) {
        problems.add(
          '$path: в перечне ${ok.count}, а вызовов $n — сократите перечень '
          '(«${ok.why}»), иначе он прикроет следующий новый вызов.',
        );
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('сторож видит то, что охраняет', () {
    // Удаление документа — найдено.
    expect(deleteCalls('    await _col.doc(id).delete();'), 1);
    expect(deleteCalls('      batch.delete(d.reference);'), 1);
    expect(deleteCalls('          .delete(\n            b.id,'), 1);
    // Очистка поля и комментарий — нет.
    expect(deleteCalls("    'unit': FieldValue.delete(),"), 0);
    expect(deleteCalls('/// await repo.delete(id);'), 0);
    expect(deleteCalls('    x = 1; // _col.doc(id).delete()'), 0);
    // Разбор lib что-то находит — иначе сторож «проходит», ничего не
    // проверив.
    expect(_scanLib().length, greaterThanOrEqualTo(5));
  });
}
