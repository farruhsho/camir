import 'package:cadmir/app/router.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/navigation/leave_guard.dart';
import 'package:cadmir/core/search/patient_search_index.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:flutter_test/flutter_test.dart';

/// Правила, на которых держится доработка удобства. Каждое из них ломается
/// тихо: экран продолжает работать, но снова сжимает цифры, теряет набранное,
/// уводит не туда или пишет «ожидается» про сделанный анализ.
void main() {
  group('KpiGrid.columnsFor — плитки читаемы и без «сироты» в ряду', () {
    test('на широком экране все плитки в один ряд', () {
      expect(KpiGrid.columnsFor(4, 1200), 4);
      expect(KpiGrid.columnsFor(5, 1200), 5);
    });

    test('четыре плитки на средней ширине — 2+2, а не 3+1', () {
      // 600 px: в ряд влезает три плитки, но 3+1 оставляет одну сиротой.
      expect(KpiGrid.columnsFor(4, 600), 2);
    });

    test('пять плиток — 3+2, а не 4+1', () {
      expect(KpiGrid.columnsFor(5, 700), 3);
    });

    test('телефон — две колонки, совсем узко — одна', () {
      expect(KpiGrid.columnsFor(5, 360), 2);
      expect(KpiGrid.columnsFor(4, 360), 2);
      expect(KpiGrid.columnsFor(4, 300), 1);
    });

    test('плитка не уже минимальной ширины', () {
      for (final n in [2, 3, 4, 5, 6]) {
        for (var w = 160.0; w <= 1400; w += 37) {
          final c = KpiGrid.columnsFor(n, w);
          final tile = (w - KpiGrid.gap * (c - 1)) / c;
          expect(
            tile >= KpiGrid.minTileWidth || c == 1,
            isTrue,
            reason: 'n=$n, w=$w → $c колонок по ${tile.toStringAsFixed(0)}',
          );
        }
      }
    });
  });

  group('Поиск по кыргызским фамилиям', () {
    // Раньше ө, ү, ң выбрасывались как «не буквы»: «Өмүрбеков» превращался в
    // обрывки «м» и «рбеков», и карту не находил ни один запрос.
    test('кыргызские буквы сводятся к русским, а не выбрасываются', () {
      expect(normalizeForSearch('Өмүрбеков'), 'омурбеков');
      expect(normalizeForSearch('Түгөлбаев Ақжол'), 'туголбаев акжол');
      expect(normalizeForSearch('Жээнбеков-Ңуров'), 'жээнбеков нуров');
    });

    test(
      'карта «Өмүрбеков» находится и с русской раскладки, и с кыргызской',
      () {
        final index = buildPatientSearchPrefixes(fullName: 'Өмүрбеков Нурлан');
        for (final q in ['Өмүрбеков', 'Омурбеков', 'өмүр', 'ому', 'Нурлан']) {
          expect(index, contains(searchNeedle(q)), reason: q);
        }
        expect(
          matchesAllTokens(
            fullName: 'Өмүрбеков Нурлан',
            query: 'омурбеков нур',
          ),
          isTrue,
        );
      },
    );

    test('слово с кыргызской буквой не рвётся на обрывки', () {
      expect(searchTokens('Үсөнова Гүлнара'), ['усонова', 'гулнара']);
    });
  });

  group('mrnCandidates — поиск по номеру карты', () {
    test('номер без нулей находит карту с ведущими нулями', () {
      expect(mrnCandidates('123'), containsAll(<String>['123', '00123']));
    });

    test('«№ 123» и «00123» — тот же номер', () {
      expect(mrnCandidates('№ 123'), contains('00123'));
      expect(mrnCandidates('00123'), containsAll(<String>['00123', '123']));
    });

    test('буквы и полный телефон — не номер карты', () {
      expect(mrnCandidates('Иванов'), isEmpty);
      expect(mrnCandidates('0700123456'), isEmpty);
      expect(mrnCandidates(''), isEmpty);
      expect(mrnCandidates('000'), isEmpty);
    });
  });

  group('homeFor — домашний экран по роли', () {
    AuthUser user(List<String> roles, List<String> perms) => AuthUser(
      id: 'u',
      email: 'u@c.kg',
      fullName: 'Сотрудник',
      roles: roles,
      permissions: perms,
    );

    test('лаборант попадает на «Анализы», а не в Регистратуру', () {
      final lab = user(
        [roleLabTech],
        ['visits.read', 'analyses.read', 'analyses.write', 'orders.read'],
      );
      expect(homeFor(lab), '/analyses');
    });

    test('кладовщик — на склад, а не на «Оборудование»', () {
      final keeper = user([roleStorekeeper], ['inventory.read']);
      expect(homeFor(keeper), '/inventory');
    });

    test('роль с широким доступом рядом — прежнее правило', () {
      // Директор с лабораторной ролью не должен оказаться на «Анализах».
      final mixed = user(
        [roleLabTech, roleDirector],
        ['dashboard.view', 'analyses.read', 'visits.read'],
      );
      expect(homeFor(mixed), '/dashboard');
    });

    test('модуль выключен — домой по прежнему правилу, без петли', () {
      final keeper = user([roleStorekeeper], ['inventory.read']);
      // Склад выключен у клиники: возвращать /inventory нельзя — редирект
      // на запрещённый маршрут закольцевался бы.
      expect(homeFor(keeper, <String>{'reception'}), isNot('/inventory'));
    });
  });

  group('LeaveGuards — уход с несохранённым вводом', () {
    test('без проверок уход разрешён сразу, синхронно', () {
      expect(LeaveGuards.isEmpty, isTrue);
      expect(LeaveGuards.confirmLeave(), isTrue);
    });

    test('«остаться» в любой проверке отменяет уход', () async {
      Future<bool> stay() async => false;
      bool leave() => true;
      LeaveGuards.add(leave);
      LeaveGuards.add(stay);
      try {
        expect(await LeaveGuards.confirmLeave(), isFalse);
      } finally {
        LeaveGuards.remove(stay);
        LeaveGuards.remove(leave);
      }
      expect(LeaveGuards.isEmpty, isTrue);
    });

    test('спрашивает сверху вниз и останавливается на первом отказе', () async {
      final asked = <String>[];
      bool bottom() {
        asked.add('нижний');
        return true;
      }

      bool top() {
        asked.add('верхний');
        return false;
      }

      LeaveGuards.add(bottom);
      LeaveGuards.add(top);
      try {
        expect(await LeaveGuards.confirmLeave(), isFalse);
        expect(asked, <String>['верхний']);
      } finally {
        LeaveGuards.remove(top);
        LeaveGuards.remove(bottom);
      }
    });
  });

  group('AnalysisRecord.panelLine — выполненная панель не «ожидается»', () {
    AnalysisRecord panel(List<AnalysisValue> values) => AnalysisRecord(
      id: 'a',
      fullName: 'Иванов Иван',
      birthYear: 1980,
      analysisType: 'Биохимия',
      results: values,
      date: '2026-11-17',
    );

    test('внесённые показатели перечисляются, отклонение помечено', () {
      final r = panel(const [
        AnalysisValue(
          code: 'ALT',
          name: 'АЛТ',
          value: 84,
          unit: 'Ед/л',
          flag: kFlagHigh,
        ),
        AnalysisValue(code: 'AST', name: 'АСТ', value: 30, unit: 'Ед/л'),
        AnalysisValue(code: 'GGT', name: 'ГГТ'),
      ]);
      expect(r.hasResult, isTrue);
      expect(r.panelLine, 'АЛТ 84 Ед/л (выше нормы); АСТ 30 Ед/л');
    });

    test('ни одного показателя — null, и тогда честно «ожидается»', () {
      final r = panel(const [AnalysisValue(code: 'ALT', name: 'АЛТ')]);
      expect(r.hasResult, isFalse);
      expect(r.panelLine, isNull);
    });
  });
}
