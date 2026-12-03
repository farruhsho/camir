import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/receipt.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart'
    show cashMoney;
import 'package:cadmir/features/payments/presentation/receipt_pdf.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cadmir/features/visits/domain/visit_payment_lines.dart';
import 'package:flutter_test/flutter_test.dart';

// Фаза 1 «Ибн Сина»: посещение из нескольких услуг (`visits.items`, C2) и
// его оплата одним платежом со строкой на услугу (C3).
//
// Что держим: прежний приём с одной услугой читается и платится ровно как
// раньше (одна строка, service_id приёма); строки посещения читаются только
// честно (нечитаемая строка — «состав неизвестен», а не «0 сом»); итог
// строк — цена посещения; платёж — строка на услугу с количеством; чек
// печатает каждую строку.

/// Документ посещения из пяти анализов, как его пишет репозиторий.
Map<String, dynamic> _multiDoc({num? price, String? name}) {
  final items = <Map<String, dynamic>>[
    <String, dynamic>{
      'service_id': 's-oak',
      'name': 'ОАК',
      'price': 300,
      'qty': 1,
      'referral': 'analyses',
      'referral_name': 'Анализы',
      'analysis_type_ids': <String>['t-oak'],
    },
    <String, dynamic>{
      'service_id': 's-glu',
      'name': 'Глюкоза крови',
      'price': 200,
      'qty': 2,
    },
    <String, dynamic>{
      'service_id': 's-alt',
      'name': 'АЛТ',
      'price': 200,
      'qty': 1,
    },
    <String, dynamic>{
      'service_id': 's-ast',
      'name': 'АСТ',
      'price': 200,
      'qty': 1,
    },
    <String, dynamic>{
      'service_id': 's-crea',
      'name': 'Креатинин',
      'price': 200,
      'qty': 1,
    },
  ];
  return <String, dynamic>{
    'id': 'v1',
    'mrn': '000777',
    'patient_name': 'Асанова Айгуль',
    'birth_year': 1980,
    'status': kVisitAwaitingPayment,
    'day': '2026-12-03',
    'queue_number': 4,
    'service_price': price ?? 1300,
    'service_name': ?name,
    'items': items,
  };
}

void main() {
  group('VisitItem — строка посещения', () {
    test('читается целиком, с видами анализов и направлением', () {
      final it = VisitItem.tryParse(<String, dynamic>{
        'service_id': 's1',
        'name': ' ОАК ',
        'price': 300,
        'qty': 2,
        'referral': 'analyses',
        'referral_name': 'Анализы',
        'analysis_type_ids': <String>['a', ' ', 'b'],
      });
      expect(it, isNotNull);
      expect(it!.name, 'ОАК');
      expect(it.subtotal, 600);
      expect(it.analysisTypeIds, <String>['a', 'b']);
      expect(it.referral, 'analyses');
      expect(it.label, 'ОАК × 2 · ${formatMoney('600')}');
      expect(it.toMap(), <String, dynamic>{
        'service_id': 's1',
        'name': 'ОАК',
        'price': 300,
        'qty': 2,
        'referral': 'analyses',
        'referral_name': 'Анализы',
        'analysis_type_ids': <String>['a', 'b'],
      });
    });

    test('нечитаемая строка — null, а не «0 сом» или «1 шт.»', () {
      Map<String, dynamic> ok() => <String, dynamic>{
        'service_id': 's1',
        'name': 'ОАК',
        'price': 300,
        'qty': 1,
      };
      expect(VisitItem.tryParse(ok()), isNotNull);
      for (final (key, value) in <(String, Object?)>[
        ('service_id', null),
        ('service_id', ''),
        ('name', '  '),
        ('price', '300'),
        ('price', null),
        ('price', -1),
        ('price', double.nan),
        ('price', 1000000000),
        ('qty', 0),
        ('qty', 100),
        ('qty', 1.5),
        ('qty', '1'),
      ]) {
        final m = ok()..[key] = value;
        expect(VisitItem.tryParse(m), isNull, reason: '$key=$value');
      }
      // Бесплатная строка — честный ноль (цена 0 прайсом не продаётся, но
      // ноль в документе — не «нет цены»).
      expect(VisitItem.tryParse(ok()..['price'] = 0), isNotNull);
    });
  });

  group('Visit — прежний приём с одной услугой не меняется', () {
    final legacy = Visit.fromMap(<String, dynamic>{
      'id': 'v0',
      'mrn': '1',
      'patient_name': 'Иванов',
      'birth_year': 1970,
      'status': kVisitAwaitingPayment,
      'day': '2026-12-03',
      'service_id': 's-old',
      'service_name': 'Консультация гепатолога',
      'service_price': 800,
    });

    test('без items: строк нет, услуга — как была', () {
      expect(legacy.items, isNull);
      expect(legacy.hasItems, isFalse);
      expect(legacy.itemsTotal, isNull);
      expect(legacy.serviceLines, isEmpty);
      expect(legacy.serviceLabel, 'Консультация гепатолога');
      expect(legacy.toMap().containsKey('items'), isFalse);
      expect(visitLinesProblem(legacy), isNull);
    });

    test('платёж — ОДНА строка с service_id приёма, ровно как раньше', () {
      final lines = visitPaymentItems(
        legacy,
        performerId: 'doc1',
        performerName: 'Доктор',
      );
      expect(lines, hasLength(1));
      final l = lines.single;
      expect(l.serviceId, 's-old');
      expect(l.service, 'Консультация гепатолога');
      expect(l.price, 800);
      expect(l.qty, 1);
      expect(l.discount, 0);
      expect(l.performerId, 'doc1');
      expect(l.performerName, 'Доктор');
      // Приём без названия услуги — «Приём», как и раньше.
      final noName = Visit.fromMap(<String, dynamic>{
        'id': 'v',
        'service_price': 500,
      });
      expect(visitPaymentItems(noName).single.service, 'Приём');
      expect(visitPaymentItems(noName).single.serviceId, isNull);
    });
  });

  group('Visit — посещение из нескольких услуг', () {
    test('строки, итог, сводка, детали', () {
      final v = Visit.fromMap(_multiDoc(name: 'ОАК, Глюкоза крови +3'));
      expect(v.hasItems, isTrue);
      expect(v.items, hasLength(5));
      expect(v.itemsUnreadable, 0);
      expect(v.itemsTotal, 1300);
      expect(v.serviceId, isNull);
      expect(v.serviceLabel, 'ОАК, Глюкоза крови +3');
      expect(v.serviceLines, hasLength(5));
      expect(v.serviceLines[1], 'Глюкоза крови × 2 · ${formatMoney('400')}');
      expect(v.items!.first.analysisTypeIds, <String>['t-oak']);
      // Туда и обратно — строки те же.
      final again = Visit.fromMap(<String, dynamic>{...v.toMap(), 'id': v.id});
      expect(again.items!.map((e) => e.toMap()).toList(), <Object>[
        for (final it in v.items!) it.toMap(),
      ]);
    });

    test('без записанной сводки — сводка из строк, а не пустое место', () {
      final v = Visit.fromMap(_multiDoc());
      expect(v.serviceName, isNull);
      expect(v.serviceLabel, 'ОАК, Глюкоза крови +3');
    });

    test('нечитаемая строка — состав неизвестен: итога нет, оплаты нет', () {
      final doc = _multiDoc();
      (doc['items'] as List).add(<String, dynamic>{'name': 'без услуги'});
      final v = Visit.fromMap(doc);
      expect(v.items, hasLength(5));
      expect(v.itemsUnreadable, 1);
      expect(v.itemsTotal, isNull);
      expect(v.serviceLines.last, contains('Строк не читается: 1'));
      expect(visitLinesProblem(v), contains('не читается'));
      expect(
        () => visitPaymentItems(v),
        throwsA(
          isA<VisitLinesException>().having(
            (e) => e.toString(),
            'text',
            contains('не читается'),
          ),
        ),
      );
    });

    test('items не список — весь состав нечитаем', () {
      final v = Visit.fromMap(<String, dynamic>{
        'id': 'v',
        'items': 'мусор',
        'service_price': 100,
      });
      expect(v.hasItems, isTrue);
      expect(v.items, isEmpty);
      expect(v.itemsUnreadable, 1);
      expect(v.serviceLabel, isNull);
      expect(visitLinesProblem(v), isNotNull);
    });

    test('платёж — строка на каждую услугу с количеством, итог = цена '
        'посещения (C3)', () {
      final v = Visit.fromMap(_multiDoc());
      final lines = visitPaymentItems(
        v,
        performerId: 'lab1',
        performerName: 'Лаборант',
      );
      expect(lines, hasLength(5));
      expect(lines.map((l) => l.serviceId), <String>[
        's-oak',
        's-glu',
        's-alt',
        's-ast',
        's-crea',
      ]);
      final glu = lines[1];
      expect(glu.service, 'Глюкоза крови');
      expect(glu.price, 200);
      expect(glu.qty, 2);
      for (final l in lines) {
        expect(l.discount, 0);
        expect(l.performerId, 'lab1');
        expect(l.performerName, 'Лаборант');
      }
      final gross = lines.fold<num>(0, (s, l) => s + l.gross);
      expect(gross, v.servicePrice);
    });

    test('итог строк не равен цене — оплата строками не проводится', () {
      final v = Visit.fromMap(_multiDoc(price: 1000));
      final problem = visitLinesProblem(v);
      expect(problem, contains('не совпадает'));
      expect(problem, contains(formatMoney('1300')));
      expect(problem, contains(formatMoney('1000')));
      expect(() => visitPaymentItems(v), throwsA(isA<VisitLinesException>()));
      // Без цены посещения — тоже: «цена не указана», а не ноль.
      final noPrice = Visit.fromMap(_multiDoc()..remove('service_price'));
      expect(visitLinesProblem(noPrice), contains('не указана'));
    });
  });

  group('сводка и пределы строк', () {
    VisitItem it(String name, {num price = 100, int qty = 1}) =>
        VisitItem(serviceId: 'id-$name', name: name, price: price, qty: qty);

    test('сводка: одна, две, пять услуг', () {
      expect(visitItemsSummary(const <VisitItem>[]), isNull);
      expect(visitItemsSummary(<VisitItem>[it('ОАК')]), 'ОАК');
      expect(visitItemsSummary(<VisitItem>[it('ОАК'), it('АЛТ')]), 'ОАК, АЛТ');
      expect(
        visitItemsSummary(<VisitItem>[
          it('ОАК'),
          it('Глюкоза крови'),
          it('АЛТ'),
          it('АСТ'),
          it('ТТГ'),
        ]),
        'ОАК, Глюкоза крови +3',
      );
    });

    test('длинные названия — не длиннее 200, и «+N» остаётся', () {
      final long = 'Б' * 190;
      final s = visitItemsSummary(<VisitItem>[it(long), it(long), it('АЛТ')])!;
      expect(s.length, lessThanOrEqualTo(kVisitItemNameMax));
      expect(s, endsWith('… +1'));
    });

    test('итог — сумма «цена × количество»', () {
      expect(
        visitItemsTotal(<VisitItem>[
          it('a', price: 300),
          it('b', price: 200, qty: 3),
        ]),
        900,
      );
    });

    test('пределы — те же, что в правилах (C2)', () {
      expect(visitItemsProblem(const <VisitItem>[]), isNotNull);
      expect(visitItemsProblem(<VisitItem>[it('ОАК')]), isNull);
      expect(
        visitItemsProblem(<VisitItem>[for (var i = 0; i < 41; i++) it('$i')]),
        contains('40'),
      );
      expect(
        visitItemsProblem(<VisitItem>[for (var i = 0; i < 40; i++) it('$i')]),
        isNull,
      );
      expect(visitItemsProblem(<VisitItem>[it('a', qty: 0)]), isNotNull);
      expect(visitItemsProblem(<VisitItem>[it('a', qty: 100)]), isNotNull);
      expect(visitItemsProblem(<VisitItem>[it('a', qty: 99)]), isNull);
      expect(
        visitItemsProblem(<VisitItem>[it('a', price: 1000000000)]),
        isNotNull,
      );
      expect(visitItemsProblem(<VisitItem>[it('Б' * 201)]), isNotNull);
      expect(
        visitItemsProblem(const <VisitItem>[
          VisitItem(serviceId: ' ', name: 'Своя', price: 1),
        ]),
        contains('не из прайса'),
      );
      expect(
        visitItemsProblem(<VisitItem>[
          VisitItem(
            serviceId: 's',
            name: 'Комплекс',
            price: 1,
            analysisTypeIds: <String>[for (var i = 0; i < 21; i++) 't$i'],
          ),
        ]),
        isNotNull,
      );
    });
  });

  test('items закреплён на любой правке приёма (зеркало visitStatusOk)', () {
    // Сверку с текстом правил держит test/cash_data_rules_keys_test.dart;
    // здесь — что Dart-зеркало знает про строки посещения.
    expect(kVisitPinnedKeys, contains('items'));
    expect(kVisitPinnedKeys, contains('service_price'));
  });

  group('чек посещения — каждая строка с количеством и ценой', () {
    test('пять строк, «2 × 200 сом», итог — цена посещения', () {
      final v = Visit.fromMap(_multiDoc());
      final items = visitPaymentItems(v);
      final p = Payment(
        id: 'p1',
        patientName: v.patientName,
        mrn: v.mrn,
        visitId: v.id,
        items: items,
        total: items.fold<num>(0, (s, i) => s + i.subtotal),
        method: kPayCash,
        status: kPayPaid,
        day: '2026-12-03',
        createdBy: 'u1',
        createdAt: DateTime.utc(2026, 12, 3, 4),
      );
      final doc = receiptOfPayment(p, kkmOn: false, cashier: 'Кассир');
      expect(doc.lines, hasLength(5));
      expect(doc.lines[1].name, 'Глюкоза крови');
      expect(doc.lines[1].qty, 2);
      expect(doc.lines[1].price, 200);
      expect(doc.total, 1300);
      final text = receiptText(doc, PdfBrand.fallback);
      expect(text.items, hasLength(5));
      expect(text.items[1].qtyPrice, '2 × ${cashMoney(200)}');
      expect(text.items[1].sum, cashMoney(400));
    });
  });
}
