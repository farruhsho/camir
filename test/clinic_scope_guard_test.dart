import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож списка провайдеров, сбрасываемых при смене клиники и выходе.
///
/// ЗАЧЕМ ТЕСТ, А НЕ ВНИМАТЕЛЬНОСТЬ. Изоляция арендаторов держалась на списке
/// `kClinicScopedProviders`, который поддерживался руками, — и к моменту
/// написания этого теста в нём не хватало ТРИНАДЦАТИ провайдеров, включая
/// извещения ф.058 (ФИО плюс подтверждённый гепатит) и список должников.
/// Забытый провайдер переживает выход из системы, а Firestore с офлайн-
/// персистентностью отдаёт его из локального кэша, не спрашивая сервер, —
/// правила безопасности в этом месте не работают.
///
/// «Не забывать дописывать» уже не сработало тринадцать раз. Поэтому здесь
/// падающая сборка: тест сам находит в `lib` все keep-alive провайдеры и
/// требует, чтобы каждый был либо в списке сброса, либо в явном исключении
/// с объяснением.
void main() {
  test('каждый keep-alive провайдер сбрасывается при смене клиники', () {
    final declared = _declaredKeepAliveProviders();
    final listed = _providersInResetList();

    final missing =
        declared
            .where((p) => !listed.contains(p) && !_exempt.containsKey(p))
            .toList()
          ..sort();

    expect(
      missing,
      isEmpty,
      reason:
          'Эти провайдеры переживут выход из системы и отдадут данные прежней '
          'клиники следующему вошедшему.\n'
          'Добавьте их в kClinicScopedProviders '
          '(lib/core/auth/clinic_session.dart) либо в _exempt этого теста с '
          'объяснением, почему в них нет данных клиники:\n  '
          '${missing.join('\n  ')}',
    );
  });

  test('в списке сброса нет несуществующих провайдеров', () {
    // Переименовали провайдер, а строку в списке забыли — сброс молча
    // перестал бы его касаться.
    //
    // Сверяем с ЛЮБЫМ объявлением, а не только с keep-alive: autoDispose в
    // списке безвреден (сброс ему просто не нужен), а вот имя, которого в
    // коде уже нет, — это дыра, которую никто не заметит.
    final declared = _declaredProviders();
    final stale = _providersInResetList()
        .where((p) => !declared.contains(p))
        .toList();
    expect(stale, isEmpty, reason: 'В списке сброса упомянуты: $stale');
  });
}

/// Провайдеры, которым сброс не нужен, и почему.
///
/// Любое добавление сюда должно нести объяснение, иначе исключение станет
/// способом заглушить тест вместо того, чтобы починить утечку.
const Map<String, String> _exempt = <String, String>{
  'themeModeProvider':
      'Светлая/тёмная тема — настройка устройства, а не данные клиники.',
  'authControllerProvider':
      'Это сама сессия: выход переводит её в «не вошёл» и вызывает сброс '
      'списка, а не сбрасывается им.',
};

/// Все объявления keep-alive провайдеров (без autoDispose) в `lib`.
///
/// autoDispose сюда не попадают намеренно: они умирают вместе с экраном и
/// чужих данных не переживают.
///
/// Состояние (State/Notifier) проверяется наравне с потоками: передача
/// пациента между экранами — обычный StateProvider, и прежний шаблон
/// «только Stream/Future» его не видел, хотя в нём ФИО и телефон.
Set<String> _declaredKeepAliveProviders() {
  final re = RegExp(
    r'^final\s+(\w+Provider)\s*=\s*'
    r'(?:Stream|Future|State|StateNotifier|Notifier|AsyncNotifier)Provider<',
    multiLine: true,
  );
  final out = <String>{};
  for (final f in _dartFiles(Directory('lib'))) {
    for (final m in re.allMatches(f.readAsStringSync())) {
      out.add(m.group(1)!);
    }
  }
  return out;
}

/// Все объявления провайдеров в `lib`, любого вида.
Set<String> _declaredProviders() {
  final re = RegExp(r'^final\s+(\w+Provider)\s*=', multiLine: true);
  final out = <String>{};
  for (final f in _dartFiles(Directory('lib'))) {
    for (final m in re.allMatches(f.readAsStringSync())) {
      out.add(m.group(1)!);
    }
  }
  return out;
}

Set<String> _providersInResetList() {
  final src = File('lib/core/auth/clinic_session.dart').readAsStringSync();
  final start = src.indexOf('kClinicScopedProviders');
  expect(start, greaterThan(-1), reason: 'Список сброса не найден');
  final end = src.indexOf('];', start);
  final body = src.substring(start, end);
  return RegExp(
    r'^\s*(\w+Provider),',
    multiLine: true,
  ).allMatches(body).map((m) => m.group(1)!).toSet();
}

Iterable<File> _dartFiles(Directory dir) sync* {
  for (final e in dir.listSync(recursive: true)) {
    if (e is File && e.path.endsWith('.dart')) yield e;
  }
}
