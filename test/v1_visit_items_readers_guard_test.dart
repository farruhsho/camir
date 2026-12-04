import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож читателей услуги приёма.
///
/// ЗАЧЕМ. Посещение из нескольких услуг (`visits.items`, фаза 1 «Ибн Сина»)
/// хранит в `service_name` только сводку («ОАК, Глюкоза крови +3»), а
/// `service_id` у него нет вовсе. Экран, который берёт `visit.serviceName`
/// как название ЕДИНСТВЕННОЙ услуги или `visit.serviceId` как ссылку на
/// прайс, у такого посещения покажет сводку под видом одной услуги или
/// «услуга не из прайса» — а платёж, собранный по `serviceId`, схлопнет пять
/// анализов в одну строку. При первом написании функции все читатели были
/// пройдены руками (см. отчёт фазы 1); следующий новый экран забыл бы.
///
/// Поэтому правило: файл `lib`, который импортирует модель приёма и читает
/// `.serviceName`/`.serviceId`, обязан явно решать про строки — через
/// `hasItems`, `serviceLabel`, `serviceLines` или `visitPaymentItems` /
/// `visitLinesProblem` — либо стоять в [_exempt] с объяснением, почему его
/// `.serviceName`/`.serviceId` — не приёма.
void main() {
  test('каждый читатель услуги приёма решает про посещение со строками', () {
    final missing = visitServiceReadersWithoutItems(Directory('lib'));
    expect(
      missing,
      isEmpty,
      reason:
          'Эти файлы читают serviceName/serviceId приёма, но не решают, что '
          'показать у посещения из нескольких услуг. Используйте '
          'Visit.serviceLabel / serviceLines / hasItems (или '
          'visitPaymentItems для платежа), либо внесите файл в _exempt с '
          'объяснением:\n  ${missing.join('\n  ')}',
    );
  });

  test('сторож видит читателей — а не молчит, ничего не разобрав', () {
    // Без этой проверки сломанный разбор (переименовали файл модели, иначе
    // пишут импорт) прошёл бы «зелёным», не проверив ни одного экрана.
    expect(
      visitServiceReaders(Directory('lib')).length,
      greaterThanOrEqualTo(4),
    );
  });

  test('сторож ловит новый экран, забывший про строки', () {
    final dir = Directory.systemTemp.createTempSync('v1_readers');
    addTearDown(() => dir.deleteSync(recursive: true));
    final lib = Directory('${dir.path}/lib/features/x')
      ..createSync(recursive: true);
    File('${lib.path}/bad.dart').writeAsStringSync(
      "import '../visits/domain/visit.dart';\n"
      'String f(Visit v) => v.serviceName ?? "";\n',
    );
    File('${lib.path}/good.dart').writeAsStringSync(
      "import '../visits/domain/visit.dart';\n"
      'String f(Visit v) => v.hasItems ? v.serviceLabel! : v.serviceName!;\n',
    );
    final found = visitServiceReadersWithoutItems(Directory('${dir.path}/lib'));
    expect(found, hasLength(1));
    expect(found.single, endsWith('bad.dart'));
  });
}

/// Файлы, чьи `.serviceName`/`.serviceId` — НЕ приёма, и почему.
const Map<String, String> _exempt = <String, String>{
  'lib/features/finance/domain/finance_ledger.dart':
      'serviceId — у строк ПЛАТЕЖА (выручка по исполнителям и услугам); '
      'у приёма читается только servicePrice — это итог и у посещения со '
      'строками.',
  'lib/features/reports/domain/period_report.dart':
      'serviceId — у строк ПЛАТЕЖА (выручка по услугам); приёмы — только '
      'статусы.',
  'lib/features/reports/presentation/reports_screen.dart':
      'serviceName — у норм расхода материалов (маржа услуг), не у приёма.',
  'lib/features/orders/domain/visit_lab_orders.dart':
      'serviceName/serviceId — у LabOrderSource (строка посещения VisitItem '
      'или услуга прайса), а не у приёма: назначения строятся по строкам '
      'посещения, у одиночного приёма — по выбранной услуге (фаза 3).',
};

/// Строки импортов файла.
final RegExp _import = RegExp(r'''^import\s+'([^']+)'.*;''', multiLine: true);

/// Импортирует ли файл [file] (лежит в [lib]) модель приёма.
///
/// Путь импорта РАЗРЕШАЕТСЯ, а не сравнивается с подстрокой: первая версия
/// сторожа искала «visits/domain/visit.dart» и не видела
/// `import '../domain/visit.dart'` в самой плитке приёма — проверка поломкой
/// (убрали у плитки строки — сторож зелёный) это и показала.
bool _importsVisit(File file, String src, Directory lib) {
  final libRoot = lib.absolute.uri.normalizePath();
  final target = libRoot.resolve('features/visits/domain/visit.dart');
  for (final m in _import.allMatches(src)) {
    final spec = m.group(1)!;
    final Uri resolved;
    if (spec.startsWith('package:cadmir/')) {
      resolved = libRoot.resolve(spec.substring('package:cadmir/'.length));
    } else if (spec.startsWith('package:') || spec.startsWith('dart:')) {
      continue;
    } else {
      resolved = file.absolute.uri.resolve(spec);
    }
    if (resolved.normalizePath() == target) return true;
  }
  return false;
}

final RegExp _readsService = RegExp(r'\.(serviceName|serviceId)\b');
final RegExp _handlesItems = RegExp(
  r'\b(hasItems|serviceLabel|serviceLines|visitPaymentItems|visitLinesProblem)\b',
);

/// Файлы [lib], которые импортируют модель приёма и читают
/// `.serviceName`/`.serviceId` (кроме самой модели).
List<String> visitServiceReaders(Directory lib) {
  final out = <String>[];
  for (final e in lib.listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final path = e.path.replaceAll(r'\', '/');
    if (path.endsWith('visits/domain/visit.dart')) continue;
    final src = e.readAsStringSync();
    if (!_readsService.hasMatch(src) || !_importsVisit(e, src, lib)) continue;
    out.add(path);
  }
  out.sort();
  return out;
}

/// Читатели без решения про строки и не в [_exempt].
List<String> visitServiceReadersWithoutItems(Directory lib) => <String>[
  for (final path in visitServiceReaders(lib))
    if (!_handlesItems.hasMatch(File(path).readAsStringSync()) &&
        !_exempt.keys.any(path.endsWith))
      path,
];
