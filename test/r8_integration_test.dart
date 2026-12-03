import 'dart:io';

import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/reception/domain/reception_referrals.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/referrals/presentation/direction_dialogs.dart';
import 'package:cadmir/features/referrals/presentation/directions_logic.dart';
import 'package:cadmir/features/referrals/presentation/directions_screen.dart';
import 'package:flutter_test/flutter_test.dart';

/// Сводная проверка «направлений и услуг» после трёх групп, писавших
/// справочник, экран управления и Регистратуру параллельно: то, где их
/// договорённости разошлись между собой или с правилами.

/// Тело функции правил [name] (до следующей `function`/`match`).
String _rulesFunction(String rules, String name) {
  final start = rules.indexOf('function $name(');
  if (start < 0) return '';
  final rest = rules.substring(start + 1);
  final next = RegExp(r'\n\s*(function |match )').firstMatch(rest);
  return next == null ? rest : rest.substring(0, next.start);
}

/// Расхождения пределов полей услуги между правилами и Dart.
List<String> serviceCapsProblems(String rules) {
  final body = _rulesFunction(rules, 'serviceFieldsOk');
  if (body.isEmpty) return ['serviceFieldsOk не найдена'];
  // Числа — целиком, а не подстрокой: `d.price < 10000000000` содержит
  // `d.price < 1000000000`, и проверка через contains() этого не видела
  // (поймано испорченной копией ниже).
  int? limit(String pattern) =>
      int.tryParse(RegExp(pattern).firstMatch(body)?.group(1) ?? '');
  final name = limit(r'd\.name\.size\(\) <= (\d+)');
  final price = limit(r'd\.price < (\d+)');
  return <String>[
    if (name != kServiceNameMax)
      'предел названия: в правилах $name, в Dart $kServiceNameMax',
    if (price != kServicePriceLimit)
      'предел цены: в правилах $price, в Dart $kServicePriceLimit',
  ];
}

/// Закреплены ли направление и его снимок при смене статуса приёма.
List<String> visitReferralPinProblems(String rules) {
  final body = _rulesFunction(rules, 'visitStatusOk');
  if (body.isEmpty) return ['visitStatusOk не найдена'];
  final pinned = RegExp(
    r'!keys\.hasAny\(\[([^\]]*)\]\)',
  ).firstMatch(body)?.group(1);
  if (pinned == null) return ['список закреплённых полей не найден'];
  return [
    for (final f in const ['referral', 'referral_name'])
      if (!pinned.contains("'$f'")) '$f не закреплено в visitStatusOk',
  ];
}

void main() {
  final rules = File('firestore.rules').readAsStringSync();
  String spoil(String from, String to) {
    expect(rules.contains(from), isTrue, reason: from);
    return rules.replaceFirst(from, to);
  }

  group('услуга: пределы формы = пределы правил', () {
    test('название ≤ $kServiceNameMax, цена < $kServicePriceLimit', () {
      expect(serviceCapsProblems(rules), isEmpty);
      // Сторож видит расхождение (иначе зелёный сторож ничего не стоит).
      expect(
        serviceCapsProblems(
          spoil('d.name.size() <= 200', 'd.name.size() <= 300'),
        ),
        isNotEmpty,
      );
      expect(
        serviceCapsProblems(
          spoil('d.price < 1000000000', 'd.price < 10000000000'),
        ),
        isNotEmpty,
      );
    });

    test('валидаторы диалога: предел и зеркало', () {
      expect(validateServiceName('Я' * kServiceNameMax), isNull);
      expect(validateServiceName('Я' * (kServiceNameMax + 1)), isNotNull);
      expect(validateServiceName('   '), isNotNull);
      expect(validateServicePrice('999999999'), isNull);
      expect(validateServicePrice('1000000000'), isNotNull);
      expect(validateServicePrice('0'), isNotNull);
      expect(validateServicePrice('12,5'), isNull);
      expect(validateServicePrice('абв'), isNotNull);
    });
  });

  group('приём: направление и снимок закреплены', () {
    test('visitStatusOk не даёт переписать referral и referral_name', () {
      expect(visitReferralPinProblems(rules), isEmpty);
      // Порча — без закрывающей скобки списка: в фазе 1 за 'referral_name'
      // встал ключ 'items', и прежняя строка «…'referral_name']» в правилах
      // больше не встречалась (сторож при этом был цел, падала порча).
      expect(
        visitReferralPinProblems(
          spoil(
            "'patient_name', 'referral', 'referral_name',",
            "'patient_name',",
          ),
        ),
        hasLength(2),
      );
    });
  });

  group('«цена не задана» — одна подпись', () {
    test('экраны берут общую константу, а не свою строку', () {
      expect(kNoPriceLabel, kServiceNoPriceLabel);
      expect(kServiceNoPrice, kServiceNoPriceLabel);
      final copies = <String>[
        for (final f in Directory('lib').listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.dart') &&
              !f.path
                  .replaceAll(r'\', '/')
                  .endsWith('payments/domain/service_item.dart') &&
              f.readAsStringSync().contains("'цена не задана'"))
            f.path,
      ];
      expect(copies, isEmpty);
    });
  });

  group('стандартные услуги: прежнее название — не дубль', () {
    test('«Консультация гематолога» без направления получает направление, '
        'вторая консультация не заводится', () {
      const old = ServiceItem(
        id: 'old',
        name: 'Консультация гематолога',
        price: 700,
      );
      final plan = planStandardServices(
        existing: const [old],
        activeDirections: {for (final k in kStandardReferralKinds) k.key},
        moduleOn: (_) => true,
      );
      expect(plan.toAssign.map((e) => (e.$1.id, e.$2.referral)), [
        ('old', 'consultation'),
      ]);
      expect(
        plan.toAdd.map((s) => s.name),
        isNot(contains('Консультация гепатолога')),
      );
      // Зеркало: без прежней услуги консультация добавляется.
      final fresh = planStandardServices(
        existing: const [],
        activeDirections: {for (final k in kStandardReferralKinds) k.key},
        moduleOn: (_) => true,
      );
      expect(
        fresh.toAdd.map((s) => s.name),
        contains('Консультация гепатолога'),
      );
    });
  });

  group('список направлений без связи', () {
    test('догадка — только стандартный список из кэша', () {
      final std = sortReferralKinds(kStandardReferralKinds);
      expect(
        referralsUnverified(
          ReferralKindsLoad(
            kinds: std,
            standardFallback: true,
            fromCache: true,
          ),
        ),
        isTrue,
      );
      // С сервера «нет списка» — правда: клиника стартует со стандартного.
      expect(
        referralsUnverified(
          ReferralKindsLoad(kinds: std, standardFallback: true),
        ),
        isFalse,
      );
      // Свой список клиники из кэша — её список, просто не свежий.
      expect(
        referralsUnverified(
          ReferralKindsLoad(
            kinds: std,
            standardFallback: false,
            fromCache: true,
          ),
        ),
        isFalse,
      );
      expect(referralsUnverified(null), isFalse);
    });
  });
}
