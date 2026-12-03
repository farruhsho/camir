import 'package:cadmir/features/analyses/domain/analysis_result_view.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/service_costing/domain/auto_writeoff.dart';
import 'package:cadmir/features/service_costing/domain/service_material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Архив справочников вместо удаления (фаза 0 «Ибн Сина»).
///
/// Правила Firestore больше не дают удалять виды анализов и нормы расхода.
/// Архив должен вести себя как удаление там, где удаление было правильным
/// (выбор при вводе, себестоимость, автосписание), и НЕ как удаление там,
/// где оно ломало историю (старые результаты находят свой вид).
void main() {
  AnalysisType type(
    String id,
    String name, {
    bool active = true,
    bool archived = false,
    num? refHigh,
  }) => AnalysisType(
    id: id,
    name: name,
    resultType: kResultQuantitative,
    refHigh: refHigh,
    active: active,
    archived: archived,
  );

  group('Вид анализа в архиве', () {
    test('читается из документа: архив — только явное true', () {
      final old = AnalysisType.fromMap(<String, dynamic>{
        'id': 'a',
        'name': 'АЛТ',
        'active': true,
      });
      expect(old.archived, isFalse, reason: 'у старых документов поля нет');
      expect(old.archiveReason, isNull);
      final arch = AnalysisType.fromMap(<String, dynamic>{
        'id': 'b',
        'name': 'АЛТ',
        'active': false,
        'archived': true,
        'archive_reason': 'Дубликат',
      });
      expect(arch.archived, isTrue);
      expect(arch.archiveReason, 'Дубликат');
      expect(arch.pickable, isFalse);
      // Строка 'true' — не архив: поле пишет только наш клиент булевым.
      expect(
        AnalysisType.fromMap(<String, dynamic>{
          'id': 'c',
          'name': 'X',
          'archived': 'true',
        }).archived,
        isFalse,
      );
    });

    test('при вводе не предлагается ни архивный, ни отключённый', () {
      final list = pickableAnalysisTypes(<AnalysisType>[
        type('1', 'АЛТ'),
        type('2', 'АСТ', archived: true),
        type('3', 'ГГТ', active: false),
        // Архив важнее тумблера: вкладка старой сборки могла снова
        // включить вид, не зная про архив.
        type('4', 'ЩФ', archived: true, active: true),
      ]);
      expect(list.map((t) => t.id), <String>['1']);
    });

    test(
      'старый результат находит архивный вид — норма и флаг не пропадают',
      () {
        // Раньше вид удаляли: findAnalysisType возвращал null, и у всех
        // результатов вида пропадал флаг «выше нормы».
        final types = <AnalysisType>[
          type('1', 'АЛТ', archived: true, refHigh: 40),
        ];
        final found = findAnalysisType(types, ' алт ');
        expect(found?.id, '1');
        expect(resultFlag('55', found), 'выше нормы');
      },
    );

    test('при одинаковых названиях берётся действующий вид', () {
      // Ровно то, что нашлось бы, когда старый вид удаляли.
      final types = <AnalysisType>[
        type('old', 'АЛТ', archived: true, refHigh: 35),
        type('new', 'АЛТ', refHigh: 40),
      ];
      expect(findAnalysisType(types, 'АЛТ')?.id, 'new');
      expect(findAnalysisType(types.reversed.toList(), 'АЛТ')?.id, 'new');
    });

    test('правка записи: архивного вида в выборе нет, название не двоится', () {
      // Найдено проверкой фазы 0: «Изменить запись» строила выпадашку из
      // ВСЕХ видов. После «старый АЛТ в архив, завёл новый АЛТ» значение
      // «АЛТ» шло в список дважды (DropdownButtonFormField падает на
      // повторе), а архивный вид снова предлагался к выбору.
      final types = <AnalysisType>[
        type('old', 'АЛТ', archived: true),
        type('new', 'АЛТ'),
        type('ast', 'АСТ', archived: true),
        type('ggt', 'ГГТ', active: false),
      ];
      expect(editableAnalysisTypeNames(types, 'АЛТ'), <String>['АЛТ', 'ГГТ']);
      // Запись по архивному виду: её значение остаётся выбранным.
      expect(editableAnalysisTypeNames(types, 'АСТ'), <String>[
        'АЛТ',
        'ГГТ',
        'АСТ',
      ]);
      // Пустой справочник — список по умолчанию, как раньше, без повторов.
      expect(
        editableAnalysisTypeNames(
          const <AnalysisType>[],
          'X',
          fallback: ['X', 'Y'],
        ),
        <String>['X', 'Y'],
      );
      expect(editableAnalysisTypeNames(types, null), <String>['АЛТ', 'ГГТ']);
    });

    test('в документ архив пишется только у архивного вида', () {
      expect(type('1', 'АЛТ').toMap().containsKey('archived'), isFalse);
      expect(
        AnalysisType.fromMap(<String, dynamic>{
          'id': 'x',
          'name': 'АЛТ',
          'archived': true,
          'archive_reason': 'Дубликат',
        }).toMap(),
        containsPair('archive_reason', 'Дубликат'),
      );
    });
  });

  group('Норма расхода в архиве', () {
    ServiceMaterial norm(
      String id,
      String product,
      num qty, {
      bool archived = false,
    }) => ServiceMaterial(
      id: id,
      serviceId: 'svc',
      productId: product,
      productName: product,
      qtyPerService: qty,
      archived: archived,
    );

    test('читается из документа: архив — только явное true', () {
      final old = ServiceMaterial.fromMap('n1', <String, dynamic>{
        'service_id': 'svc',
        'product_id': 'p',
        'product_name': 'Пробирка',
        'qty_per_service': 1,
      });
      expect(old.archived, isFalse);
      final arch = ServiceMaterial.fromMap('n2', <String, dynamic>{
        'service_id': 'svc',
        'product_id': 'p',
        'qty_per_service': 1,
        'archived': true,
      });
      expect(arch.archived, isTrue);
      expect(arch.productName, 'товар', reason: 'нет названия — так и пишем');
    });

    test('архивная норма выбывает из себестоимости, как удалённая раньше', () {
      final materials = <ServiceMaterial>[
        norm('a', 'p1', 2),
        norm('b', 'p2', 1, archived: true),
      ];
      final cost = costOfService(
        serviceId: 'svc',
        materials: materials,
        unitCostOf: (id) => id == 'p1' ? 10 : 1000,
      );
      expect(cost.knownCost, 20);
      expect(cost.totalLines, 1);
      expect(liveMaterials(materials).map((m) => m.id), <String>['a']);
    });

    test('услуга, у которой все нормы в архиве, — «норм нет», а не ноль', () {
      final cost = costOfService(
        serviceId: 'svc',
        materials: <ServiceMaterial>[norm('a', 'p1', 2, archived: true)],
        unitCostOf: (_) => 10,
      );
      expect(cost.hasNoNorms, isTrue);
      expect(cost.cost, isNull);
    });

    test('архивную норму не списываем со склада', () {
      final plan = planWriteOff(
        serviceId: 'svc',
        materials: <ServiceMaterial>[
          norm('a', 'p1', 2),
          norm('b', 'p2', 1, archived: true),
        ],
        times: 3,
      );
      expect(plan.lines.map((l) => (l.productId, l.qty)), <(String, num)>[
        ('p1', 6),
      ]);
    });
  });
}
