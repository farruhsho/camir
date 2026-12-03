import 'dart:io';

import 'package:cadmir/core/auth/clinic_session.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_test/flutter_test.dart';

/// Направления пациента — справочник клиники (волна 8).
///
/// Раньше направления были тремя константами в коде, «Анализы» нельзя было
/// убрать, а неизвестный ключ выводился регистратору английским словом.
/// Здесь — договорённость, на которую опираются Регистратура, карта и экран
/// «Направления и услуги», и сторожа «правила и Dart говорят одно и то же».
void main() {
  group('Стандартный набор', () {
    test('шесть направлений в порядке владельца, без «Анализов»', () {
      expect(kStandardReferralKinds.map((k) => k.key).toList(), <String>[
        'fibroscan',
        'vaccination',
        'test',
        'consultation',
        'medication',
        'custom',
      ]);
      expect(kStandardReferralKinds.map((k) => k.name).toList(), <String>[
        'Фиброскан',
        'Вакцинация',
        'Тест',
        'Консультация',
        'Лекарство',
        'Свои услуги',
      ]);
      expect(
        kStandardReferralKinds.map((k) => k.key),
        isNot(contains(kReferralAnalyses)),
      );
      // id стандартного пункта из кода — сам ключ (ещё не сохранён).
      for (final k in kStandardReferralKinds) {
        expect(k.id, k.key);
        expect(k.isUnsaved, isTrue);
        expect(k.active, isTrue);
        expect(kReferralKeyPattern.hasMatch(k.key), isTrue, reason: k.key);
      }
      // Порядок строгий и без повторов: иначе сортировка решала бы по имени.
      final orders = kStandardReferralKinds.map((k) => k.order).toList();
      expect(orders, <int>[0, 1, 2, 3, 4, 5]);
    });

    test('«Фиброскан» ведёт в раздел фиброскана, остальные — никуда', () {
      final byKey = {for (final k in kStandardReferralKinds) k.key: k};
      expect(byKey['fibroscan']!.targetModule, kModFibroscan);
      for (final key in [
        'vaccination',
        'test',
        'consultation',
        'medication',
        'custom',
      ]) {
        expect(byKey[key]!.targetModule, isNull, reason: key);
      }
    });

    test('ключи прежних версий сохранены — по ним подписана история', () {
      // Старые карты и приёмы несут ровно эти строки.
      expect(kReferralFibroscan, 'fibroscan');
      expect(kReferralAnalyses, 'analyses');
      expect(kReferralConsult, 'consultation');
      expect(kReferralLabels, same(kLegacyReferralLabels));
    });
  });

  group('Подпись направления', () {
    const renamed = ReferralKind(
      id: 'c1__fibroscan',
      key: 'fibroscan',
      name: 'Фиброскан печени',
    );
    const hidden = ReferralKind(
      id: 'c1__kabc',
      key: 'kabc',
      name: 'УЗИ',
      active: false,
    );

    test('справочник клиники — первым, включая скрытые', () {
      expect(referralLabel('fibroscan', const [renamed]), 'Фиброскан печени');
      expect(referralLabel('kabc', const [hidden]), 'УЗИ');
    });

    test('«Анализы» в старых записях подписаны по-русски', () {
      expect(referralLabel('analyses', const []), 'Анализы');
      // Даже когда справочник клиники загружен и «Анализов» в нём нет.
      expect(referralLabel('analyses', kStandardReferralKinds), 'Анализы');
    });

    test('без справочника — стандартное имя', () {
      expect(referralLabel('vaccination', const []), 'Вакцинация');
      expect(referralLabel('custom', const []), 'Свои услуги');
    });

    test('неизвестный ключ — не голый слаг', () {
      expect(referralLabel('kxyz', const []), 'Направление «kxyz»');
    });

    test('нет направления — пустая строка', () {
      expect(referralLabel(null, const []), '');
      expect(referralLabel('', const []), '');
      expect(referralLabel('  ', const []), '');
    });
  });

  group('Документ направления', () {
    test(
      'fromMap/toMap — ключи snake_case, раздел опускается без значения',
      () {
        final k = ReferralKind.fromMap('c1__fibroscan', <String, dynamic>{
          'clinic_id': 'c1',
          'key': 'fibroscan',
          'name': ' Фиброскан ',
          'active': true,
          'order': 2,
          'target_module': 'fibroscan',
        });
        expect(k.id, 'c1__fibroscan');
        expect(k.key, 'fibroscan');
        expect(k.name, 'Фиброскан');
        expect(k.order, 2);
        expect(k.targetModule, kModFibroscan);
        expect(k.isUnsaved, isFalse);
        expect(k.toMap(), <String, dynamic>{
          'key': 'fibroscan',
          'name': 'Фиброскан',
          'active': true,
          'order': 2,
          'target_module': 'fibroscan',
        });
        final noTarget = k.copyWith(clearTargetModule: true);
        expect(noTarget.toMap().containsKey('target_module'), isFalse);
        expect(noTarget.key, 'fibroscan');
      },
    );

    test('документ без active — активен; без order — в конце, не первым', () {
      final k = ReferralKind.fromMap('c1__test', <String, dynamic>{
        'key': 'test',
        'name': 'Тест',
      });
      expect(k.active, isTrue);
      expect(k.order, ReferralKind.kOrderUnknown);
      final sorted = sortReferralKinds([k, kStandardReferralKinds.last]);
      expect(sorted.first.key, 'custom');
    });

    test('битый документ без ключа и имени — ключ из id, имя по ключу', () {
      final k = ReferralKind.fromMap('c1__vaccination', <String, dynamic>{});
      expect(k.key, 'vaccination');
      expect(k.name, 'Вакцинация');
      final unknown = ReferralKind.fromMap('c1__k9', <String, dynamic>{});
      expect(unknown.name, 'Направление «k9»');
    });

    test('сортировка: порядок, затем название', () {
      const a = ReferralKind(id: 'a', key: 'a', name: 'Б', order: 1);
      const b = ReferralKind(id: 'b', key: 'b', name: 'А', order: 1);
      const c = ReferralKind(id: 'c', key: 'c', name: 'В', order: 0);
      expect(sortReferralKinds([a, b, c]).map((k) => k.id), ['c', 'b', 'a']);
    });

    test('название: пустое и длиннее 80 — ошибка', () {
      expect(validateReferralName('  '), isNotNull);
      expect(validateReferralName(null), isNotNull);
      expect(validateReferralName('Я' * 81), isNotNull);
      expect(validateReferralName(' ${'Я' * 80} '), isNull);
    });
  });

  group('Наполнение и порядок', () {
    test('стандартный набор дописывает только недостающее', () {
      expect(referralDocId('c1', 'test'), 'c1__test');
      expect(
        missingStandardKinds('c1', const {}).map((k) => k.key),
        kStandardReferralKinds.map((k) => k.key),
      );
      // Сохранённые (в том числе переименованные или скрытые) не трогаются,
      // документы чужой клиники не считаются.
      final missing = missingStandardKinds('c1', const {
        'c1__fibroscan',
        'c1__custom',
        'c2__test',
      });
      expect(missing.map((k) => k.key), [
        'vaccination',
        'test',
        'consultation',
        'medication',
      ]);
    });

    test(
      'порядок: названные — первыми, остальные следом, без лишних записей',
      () {
        final kinds = [
          for (final k in kStandardReferralKinds)
            k.copyWith(id: 'c1__${k.key}'),
        ];
        // Перенести «Свои услуги» в начало.
        final changes = referralReorder(kinds, ['c1__custom']);
        expect(changes, <String, int>{
          'c1__custom': 0,
          'c1__fibroscan': 1,
          'c1__vaccination': 2,
          'c1__test': 3,
          'c1__consultation': 4,
          'c1__medication': 5,
        });
        // Тот же порядок — ничего не пишется.
        expect(referralReorder(kinds, [for (final k in kinds) k.id]), isEmpty);
        // Неизвестный id и повтор не ломают порядок.
        expect(
          referralReorder(kinds, ['c1__nope', 'c1__test', 'c1__test']),
          <String, int>{
            'c1__test': 0,
            'c1__fibroscan': 1,
            'c1__vaccination': 2,
          },
        );
      },
    );
  });

  group('История: снимок в приёме, подпись в карте', () {
    Visit visit(Map<String, dynamic> extra) => Visit.fromMap(<String, dynamic>{
      'id': 'v1',
      'mrn': '1',
      'patient_name': 'Иванов',
      'birth_year': 1980,
      'status': 'awaiting_payment',
      'day': '2026-12-03',
      ...extra,
    });

    test('приём показывает снимок названия, а не текущее имя', () {
      final v = visit({'referral': 'fibroscan', 'referral_name': 'Фиброскан'});
      expect(v.referralName, 'Фиброскан');
      // Направление переименовали — история не переписалась.
      const renamed = ReferralKind(
        id: 'c1__fibroscan',
        key: 'fibroscan',
        name: 'Эластометрия',
      );
      expect(v.referralLabelIn(const [renamed]), 'Фиброскан');
      expect(v.toMap()['referral_name'], 'Фиброскан');
    });

    test('старый приём без снимка: «Анализы» и справочник', () {
      expect(visit({'referral': 'analyses'}).referralLabel, 'Анализы');
      const custom = ReferralKind(id: 'c1__kq', key: 'kq', name: 'УЗИ');
      expect(visit({'referral': 'kq'}).referralLabelIn(const [custom]), 'УЗИ');
      expect(visit({'referral': 'kq'}).referralLabel, 'Направление «kq»');
      expect(visit({}).referralLabel, isNull);
      expect(visit({}).toMap().containsKey('referral_name'), isFalse);
    });

    test('снимок без ключа не пишется', () {
      final v = visit({'referral_name': 'Фиброскан'});
      expect(v.referralLabel, isNull);
      expect(v.toMap().containsKey('referral_name'), isFalse);
    });

    test('карта со снятым «Анализы» подписана по-русски', () {
      final p = Patient.fromMap(<String, dynamic>{
        'id': 'p1',
        'mrn': '1',
        'last_name': 'Иванов',
        'first_name': 'Иван',
        'referral': 'analyses',
      });
      expect(p.referralLabel, 'Анализы');
      expect(
        Patient.fromMap(<String, dynamic>{
          'id': 'p2',
          'referral': 'vaccination',
        }).referralLabel,
        'Вакцинация',
      );
      expect(
        Patient.fromMap(<String, dynamic>{'id': 'p3'}).referralLabel,
        isNull,
      );
    });
  });

  group('Сторожа: правила, Dart, журнал, сброс сессии', () {
    final rules = File(
      'firestore.rules',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test('разделы, шаблон ключа и предел имени: правила = Dart', () {
      expect(referralRulesProblems(rules), isEmpty);
    });

    // Сторож проверяется тем, что он охраняет: испорченная копия правил
    // обязана дать замечание. Иначе зелёный сторож ничего не значит.
    test('сторож видит расхождение в испорченной копии правил', () {
      String spoil(String from, String to) {
        expect(rules, contains(from), reason: 'фрагмент для порчи: $from');
        return rules.replaceFirst(from, to);
      }

      // Лишний раздел в правилах.
      expect(
        referralRulesProblems(
          spoil(
            "in ['fibroscan', 'analyses']",
            "in ['fibroscan', 'analyses', 'payments']",
          ),
        ),
        isNotEmpty,
      );
      // Раздел пропал из правил.
      expect(
        referralRulesProblems(
          spoil("in ['fibroscan', 'analyses']", "in ['fibroscan']"),
        ),
        isNotEmpty,
      );
      // Шаблон ключа разошёлся.
      expect(referralRulesProblems(spoil(r'{1,40}$', r'{1,60}$')), isNotEmpty);
      // Предел имени разошёлся. Фрагмент — с `d.name.`: голое
      // 'size() <= 80' с фазы 2 встречается в правилах раньше (предел
      // показателей шаблона бланка), и replaceFirst портил не ту строку —
      // сторож справедливо молчал, а тест краснел.
      expect(
        referralRulesProblems(
          spoil('d.name.size() <= 80', 'd.name.size() <= 120'),
        ),
        isNotEmpty,
      );
      // Функцию переименовали — сторож не молчит, а говорит, что не нашёл.
      expect(
        referralRulesProblems(
          spoil('function referralKindOk(d)', 'function kindOk(d)'),
        ),
        isNotEmpty,
      );
    });

    test('удаление направления закрыто', () {
      final block = RegExp(
        r'match /referral_kinds/\{id\} \{([\s\S]*?)\n    \}',
      ).firstMatch(rules);
      expect(block, isNotNull);
      expect(block!.group(1), contains('allow delete: if false;'));
    });

    test('журнал подписывает модуль «Направления»', () {
      expect(kAuditModuleLabels['referrals'], 'Направления');
    });

    test('справочник сбрасывается при смене клиники и выходе', () {
      // Общий сторож (test/clinic_scope_guard_test.dart) требует строку в
      // списке для любого keep-alive провайдера; здесь — что она есть
      // именно у справочника направлений.
      expect(kClinicScopedProviders, isNotEmpty);
      final src = File('lib/core/auth/clinic_session.dart').readAsStringSync();
      expect(src, contains('  allReferralKindsProvider,'));
      expect(src, contains('  activeReferralKindsProvider,'));
    });
  });
}

/// Расхождения проверки направления в правилах с Dart (пусто — всё сходится).
List<String> referralRulesProblems(String rules) {
  final fn = RegExp(
    r'function referralKindOk\(d\) \{([\s\S]*?)\n    \}',
  ).firstMatch(rules);
  if (fn == null) return ['referralKindOk(d) не найдена в правилах'];
  final body = fn.group(1)!;
  final problems = <String>[];
  final list = RegExp(r"d\.target_module in \[([^\]]*)\]").firstMatch(body);
  if (list == null) {
    problems.add('список target_module не найден');
  } else {
    final inRules = RegExp(
      r"'([^']+)'",
    ).allMatches(list.group(1)!).map((m) => m.group(1)!).toSet();
    final inDart = kReferralTargetRoutes.keys.toSet();
    if (inRules.length != inDart.length || !inRules.containsAll(inDart)) {
      problems.add('разделы: в правилах $inRules, в Dart $inDart');
    }
    for (final m in inRules) {
      if (!kAllModules.contains(m)) problems.add('$m — не модуль');
    }
  }
  if (!body.contains("d.key.matches('${kReferralKeyPattern.pattern}')")) {
    problems.add('шаблон ключа в правилах ≠ ${kReferralKeyPattern.pattern}');
  }
  // Предел — по сырой строке (не после trim): см. комментарий в правилах.
  if (!body.contains('d.name.size() <= $kReferralNameMax')) {
    problems.add('предел имени в правилах ≠ $kReferralNameMax');
  }
  return problems;
}
