import 'dart:io';

import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:flutter_test/flutter_test.dart';

/// Цена услуги прайса — фиксированная и настоящая (волна 8).
///
/// Раньше `ServiceItem.fromMap` подставлял 0, если цены нет или она не
/// читается: услуга приходила в Регистратуру как «0 сом», приём
/// записывался бесплатным и проходил мимо кассы. «Цены нет» — не
/// «бесплатно».
void main() {
  ServiceItem item(Map<String, dynamic> extra) => ServiceItem.fromMap(
    <String, dynamic>{'id': 's1', 'name': 'Прививка', ...extra},
  );

  test('цена > 0 читается как есть', () {
    expect(item({'price': 900}).price, 900);
    expect(item({'price': 1250.5}).price, 1250.5);
    expect(item({'price': 900}).hasPrice, isTrue);
  });

  test('строка-число из консоли принимается', () {
    expect(item({'price': '1500'}).price, 1500);
    expect(item({'price': ' 700 '}).price, 700);
  });

  test('нет цены, не число, 0, минус, бесконечность — null, а не 0', () {
    for (final raw in <Object?>[
      null,
      'abc',
      '',
      0,
      -50,
      '0',
      double.infinity,
      double.nan,
      <int>[1],
    ]) {
      final s = item({'price': raw});
      expect(s.price, isNull, reason: 'price: $raw');
      expect(s.hasPrice, isFalse, reason: 'price: $raw');
    }
    expect(item({}).price, isNull);
  });

  test('направление услуги', () {
    expect(
      item({'price': 900, 'referral': 'vaccination'}).referral,
      'vaccination',
    );
    expect(item({'price': 900}).referral, isNull);
    expect(item({'price': 900, 'referral': '  '}).referral, isNull);
  });

  test('документ без active — активен, категория пустая — null', () {
    final s = item({'price': 900, 'category': ''});
    expect(s.active, isTrue);
    expect(s.category, isNull);
    expect(item({'price': 900, 'active': false}).active, isFalse);
  });

  test('правила проверяют цену прайса так же: число > 0', () {
    final rules = File(
      'firestore.rules',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final fn = RegExp(
      r'function serviceFieldsOk\(d, keys\) \{([\s\S]*?)\n    \}',
    ).firstMatch(rules);
    expect(fn, isNotNull, reason: 'serviceFieldsOk не найдена в правилах');
    expect(fn!.group(1), contains('d.price is number && d.price > 0'));
    // И проверка стоит на create и update услуг.
    final block = RegExp(
      r'match /services/\{id\} \{([\s\S]*?)\n    \}',
    ).firstMatch(rules)!.group(1)!;
    expect('serviceFieldsOk('.allMatches(block).length, 2);
  });
}
