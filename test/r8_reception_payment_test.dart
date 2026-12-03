import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/module_access.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Оплата в Регистратуре» — настройка клиники, которую ведёт владелец
/// платформы (волна 8): «при регистрации» (регистрация платного приёма сразу
/// проводит оплату) или «через кассу» (приём ждёт оплаты — как у всех
/// клиник до настройки).
void main() {
  Clinic clinic(Map<String, dynamic> extra) => Clinic.fromMap(<String, dynamic>{
    'id': 'c1',
    'name': 'Клиника',
    ...extra,
  });

  group('Документ клиники', () {
    test('нет поля — «через кассу» (прежнее поведение всех клиник)', () {
      final c = clinic({});
      expect(c.receptionPayment, kReceptionPayCashier);
      expect(c.payAtRegistration, isFalse);
    });

    test('at_registration — оплата при регистрации', () {
      final c = clinic({'reception_payment': 'at_registration'});
      expect(c.receptionPayment, kReceptionPayAtRegistration);
      expect(c.payAtRegistration, isTrue);
    });

    test('непонятное значение — «через кассу», а не приём денег', () {
      for (final raw in <Object?>[
        'cashier',
        'AT_REGISTRATION',
        'yes',
        true,
        1,
      ]) {
        expect(
          clinic({'reception_payment': raw}).payAtRegistration,
          isFalse,
          reason: '$raw',
        );
      }
    });

    test('подписи режима', () {
      expect(
        receptionPaymentLabel(kReceptionPayAtRegistration),
        'при регистрации',
      );
      expect(receptionPaymentLabel(kReceptionPayCashier), 'через кассу');
    });
  });

  group('payAtRegistrationProvider — закрыто при неизвестности', () {
    setUp(() => ClinicScope.current = 'c1');
    tearDown(ClinicScope.clear);

    Future<bool> read(Stream<Clinic?> doc, {bool waitDoc = true}) async {
      final container = ProviderContainer(
        overrides: [currentClinicProvider.overrideWith((ref) => doc)],
      );
      addTearDown(container.dispose);
      final sub = container.listen(payAtRegistrationProvider, (_, _) {});
      addTearDown(sub.close);
      if (waitDoc) await container.read(currentClinicProvider.future);
      return container.read(payAtRegistrationProvider);
    }

    test('документ клиники сессии говорит at_registration — да', () async {
      expect(
        await read(
          Stream.value(clinic({'reception_payment': 'at_registration'})),
        ),
        isTrue,
      );
    });

    test('«через кассу» или без поля — нет', () async {
      expect(
        await read(Stream.value(clinic({'reception_payment': 'cashier'}))),
        isFalse,
      );
      expect(await read(Stream.value(clinic({}))), isFalse);
    });

    test(
      'документ ещё не загружен — нет (а не «пока не знаем — да»)',
      () async {
        expect(
          await read(const Stream<Clinic?>.empty(), waitDoc: false),
          isFalse,
        );
        expect(await read(Stream<Clinic?>.value(null)), isFalse);
      },
    );

    test('документ ПРЕЖНЕЙ клиники после переключения — нет', () async {
      final other = Clinic.fromMap(<String, dynamic>{
        'id': 'c2',
        'name': 'Другая',
        'reception_payment': 'at_registration',
      });
      expect(await read(Stream.value(other)), isFalse);
    });
  });

  group('Сторож: режим в правилах = Dart', () {
    final rules = File(
      'firestore.rules',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test('правила принимают ровно два значения, умолчание — «через кассу»', () {
      expect(receptionPaymentRulesProblems(rules), isEmpty);
    });

    // Сторож проверяется тем, что он охраняет.
    test('сторож видит расхождение в испорченной копии правил', () {
      String spoil(String from, String to) {
        expect(rules, contains(from), reason: 'фрагмент для порчи: $from');
        return rules.replaceFirst(from, to);
      }

      expect(
        receptionPaymentRulesProblems(
          spoil(
            "in ['at_registration', 'cashier']",
            "in ['at_registration', 'cashier', 'card']",
          ),
        ),
        isNotEmpty,
      );
      expect(
        receptionPaymentRulesProblems(
          spoil(
            "get('reception_payment', 'cashier')",
            "get('reception_payment', 'at_registration')",
          ),
        ),
        isNotEmpty,
      );
      expect(
        receptionPaymentRulesProblems(
          spoil(
            "get('reception_payment', 'cashier')",
            "get('reception_mode', 'cashier')",
          ),
        ),
        isNotEmpty,
      );
    });
  });
}

/// Расхождения проверки `reception_payment` в правилах с Dart.
List<String> receptionPaymentRulesProblems(String rules) {
  final fn = RegExp(
    r'function clinicFieldsOk\(\) \{([\s\S]*?)\n    \}',
  ).firstMatch(rules);
  if (fn == null) return ['clinicFieldsOk() не найдена в правилах'];
  final list = RegExp(
    r"get\('reception_payment', '([a-z_]+)'\)\s*in \[([^\]]*)\]",
  ).firstMatch(fn.group(1)!);
  if (list == null) return ['проверка reception_payment не найдена'];
  final problems = <String>[];
  // Умолчание в правилах — то же, что у клиента: нет поля — «через кассу».
  if (list.group(1) != kReceptionPayCashier) {
    problems.add('умолчание в правилах: ${list.group(1)}');
  }
  final values = RegExp(
    r"'([^']+)'",
  ).allMatches(list.group(2)!).map((m) => m.group(1)!).toSet();
  const dart = {kReceptionPayAtRegistration, kReceptionPayCashier};
  if (values.length != dart.length || !values.containsAll(dart)) {
    problems.add('значения в правилах: $values, в Dart: $dart');
  }
  return problems;
}
