import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/module_access.dart';
import 'package:cadmir/core/utils/error_messages.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Модули клиник и доступ по оплате. Проверяем настоящую логику приложения:
/// шаблоны профилей ([clinicTypeFor]), приведение документа к схеме
/// ([Clinic.fromMap]), зависимости ([effectiveModules]), фильтр меню
/// ([allowedDestinations]), route-гард ([routeEnabledForModules]), режим
/// доступа ([ClinicAccess.of]) и то, что из него видит сотрудник (полоса,
/// [friendlyError]).
void main() {
  // Супер-админ клиники: право есть на всё — значит, видимость пунктов
  // определяется ТОЛЬКО модулями клиники (чистая проверка модульного фильтра).
  const super_ = AuthUser(
    id: 'u1',
    email: 's@c.kg',
    fullName: 'Супер',
    isSuperuser: true,
  );

  /// Гепатологические модули, кроме самого фиброскана.
  const hepatologyOnly = <String>{
    kModFibrosisIndices,
    kModTherapy,
    kModFollowup,
    kModNotices,
  };

  group('шаблоны профилей (версия 2)', () {
    test('офтальмология — без фиброскана и всей гепатологии', () {
      final t = clinicTypeFor('ophthalmology');
      expect(t.subtitle, 'Офтальмологический центр');
      expect(t.modules, isNot(contains(kModFibroscan)));
      expect(t.modules.intersection(hepatologyOnly), isEmpty);
      // Универсальные модули на месте, включая добавленные в версии 2.
      for (final m in <String>[
        kModReception,
        kModAnalyses,
        kModPayments,
        kModEncounters,
        kModOrders,
        kModDebts,
        kModReports,
      ]) {
        expect(t.modules, contains(m), reason: m);
      }
    });

    test('гепатология — со всеми гепатологическими модулями', () {
      final hep = clinicTypeFor('hepatology').modules;
      expect(hep, containsAll(<String>[kModFibroscan, ...hepatologyOnly]));
    });

    test('индексы фиброза, ПВТ, наблюдение, ф.058 — только у гепатологии', () {
      for (final t in kClinicTypes) {
        if (t.key == 'hepatology') continue;
        expect(t.modules.intersection(hepatologyOnly), isEmpty, reason: t.key);
      }
    });

    test('фиброскан: гепатология, а также гематология и общий профиль', () {
      // Решение каталога (clinic_types.dart): гематологии и «Общему профилю»
      // фиброскан оставлен, как было до версии 2. Тест закрепляет его, чтобы
      // смена была осознанной, а не случайной.
      final withFibroscan = {
        for (final t in kClinicTypes)
          if (t.modules.contains(kModFibroscan)) t.key,
      };
      expect(withFibroscan, <String>{'hepatology', 'hematology', 'general'});
    });

    test('каждый шаблон самосогласован: ключи из каталога, зависимости на '
        'месте, картотека есть', () {
      for (final t in kClinicTypes) {
        expect(kAllModules, containsAll(t.modules), reason: t.key);
        expect(t.modules, containsAll(kCoreModules), reason: t.key);
        // Шаблон, который effectiveModules урезает, включал бы модуль,
        // который не работает, — владелец видел бы его «включённым».
        expect(effectiveModules(t.modules), t.modules, reason: t.key);
      }
    });

    test(
      'профиль «Гепатология» существует и подписан своей специальностью',
      () {
        final hep = clinicTypeFor('hepatology');
        expect(hep.key, 'hepatology');
        expect(hep.label, 'Гепатология');
        expect(hep.subtitle, contains('епатолог'));
      },
    );

    test('неизвестный/старый тип -> гепатология (back-compat)', () {
      expect(clinicTypeFor(null).key, 'hepatology');
      expect(clinicTypeFor('???').key, 'hepatology');
      expect(clinicTypeFor(null).modules, contains(kModFibroscan));
    });

    test('каталог = старые ключи + добавленные в версии 2 + после неё, без '
        '«catalog»', () {
      const v1 = <String>{
        kModDashboard,
        kModReception,
        kModPatients,
        kModAnalyses,
        kModFibroscan,
        kModInventory,
        kModPayments,
        kModAudit,
      };
      expect(kAllModules.toSet(), <String>{
        ...v1,
        ...kModulesAddedInV2,
        ..._modulesAfterV2,
      });
      expect(kAllModules, isNot(contains(kModCatalog)));
      expect(kAllModules.length, kAllModules.toSet().length);
    });

    test('модули после версии 2 — в шаблонах профилей, кроме «ККМ»', () {
      // Новая клиника получает «Финансы» сразу; у действующих их включает
      // владелец. «ККМ» — ни в одном шаблоне: кассовый аппарат есть не у
      // каждой клиники, и модуль включают той, у которой он есть.
      for (final t in kClinicTypes) {
        expect(
          t.modules,
          containsAll(_modulesAfterV2.difference(_modulesOffByDefault)),
          reason: t.key,
        );
        expect(
          t.modules.intersection(_modulesOffByDefault),
          isEmpty,
          reason: t.key,
        );
      }
    });
  });

  group('«ККМ» (модуль после версии 2, по умолчанию выключен)', () {
    // Все ключи каталога, кроме «ККМ», — так выглядит «Цадмир» в проде:
    // modules_v 2 и список без 'kkm'.
    final withoutKkm = <String>[
      for (final k in kAllModules)
        if (k != kModKkm) k,
    ];

    test('в каталоге: «Регистратура и деньги», рядом с «Кассой», требует '
        '«Кассу»', () {
      final info = moduleInfo(kModKkm);
      expect(info, isNotNull);
      expect(kModKkm, 'kkm');
      expect(info!.label, 'ККМ');
      expect(info.group, kGroupFront);
      expect(info.requires, <String>{kModPayments});
      expect(info.requiresAny, isEmpty);
      expect(info.isCore, isFalse);
      expect(kModuleLabels[kModKkm], 'ККМ');
      expect(
        kAllModules.indexOf(kModKkm),
        kAllModules.indexOf(kModPayments) + 1,
      );
      // «Касса» о ККМ больше не говорит — это теперь отдельная галочка.
      expect(moduleInfo(kModPayments)!.hint, isNot(contains('ККМ')));
    });

    test('НЕ входит в модули версии 2 — у действующих клиник выключен', () {
      expect(kModulesAddedInV2, isNot(contains(kModKkm)));
      expect(kModulesSchemaVersion, 2);
    });

    test('modules_v 2 без ключа — выключен (прод: миграция не нужна)', () {
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'default',
        'type': 'hepatology',
        'modules': withoutKkm,
        'modules_v': 2,
      });
      expect(c.has(kModPayments), isTrue);
      expect(c.has(kModKkm), isFalse);
      expect(c.storedModules, isNot(contains(kModKkm)));
    });

    test('старый список без modules_v — выключен', () {
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'old',
        'modules': <String>[kModReception, kModPatients, kModPayments],
      });
      expect(c.has(kModPayments), isTrue);
      expect(c.has(kModKkm), isFalse);
      // Владелец включил «ККМ» в старом списке — работает.
      final on = Clinic.fromMap(<String, dynamic>{
        'id': 'old',
        'modules': <String>[kModReception, kModPayments, kModKkm],
      });
      expect(on.has(kModKkm), isTrue);
    });

    test('включает владелец: с ключом и «Кассой» — включён', () {
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'c1',
        'modules': <String>[...withoutKkm, kModKkm],
        'modules_v': 2,
      });
      expect(c.has(kModKkm), isTrue);
    });

    test('без «Кассы» не работает, но выбор владельца сохранён', () {
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'c1',
        'modules': <String>[kModReception, kModKkm],
        'modules_v': 2,
      });
      expect(c.storedModules, contains(kModKkm));
      expect(c.has(kModKkm), isFalse);
      expect(effectiveModules({kModKkm}), {kModPatients});
      expect(effectiveModules({kModPayments, kModKkm}), {
        kModPatients,
        kModPayments,
        kModKkm,
      });
    });

    test('документ без списка модулей — шаблон профиля, «ККМ» выключена', () {
      // Правила у такого документа пропускают «все модули» (modules ==
      // null); клиент строже — расхождение в безопасную сторону, оно
      // исчезает с первым сохранением состава модулей (см. kModKkm).
      final legacy = Clinic.fromMap(<String, dynamic>{'id': 'default'});
      expect(legacy.has(kModKkm), isFalse);
      expect(legacy.has(kModFinance), isTrue);
    });

    test('kkmEnabledProvider — модуль «ККМ» клиники сессии', () async {
      ClinicScope.current = 'c1';
      addTearDown(ClinicScope.clear);
      Future<bool> kkmFor(Clinic clinic) async {
        final container = ProviderContainer(
          overrides: [
            currentClinicProvider.overrideWith((ref) => Stream.value(clinic)),
          ],
        );
        addTearDown(container.dispose);
        final sub = container.listen(kkmEnabledProvider, (_, _) {});
        addTearDown(sub.close);
        await container.read(currentClinicProvider.future);
        return container.read(kkmEnabledProvider);
      }

      Clinic clinicWith(Set<String> modules) => Clinic(
        id: 'c1',
        name: 'Клиника',
        type: 'hepatology',
        subtitle: '',
        modules: effectiveModules(modules),
      );
      expect(
        await kkmFor(clinicWith(kAllModules.toSet().difference({kModKkm}))),
        isFalse,
      );
      expect(await kkmFor(clinicWith(kAllModules.toSet())), isTrue);
      // «ККМ» без «Кассы» — выключена.
      expect(
        await kkmFor(clinicWith(<String>{kModReception, kModKkm})),
        isFalse,
      );
    });
  });

  group('«Финансы и аналитика» (модуль после версии 2)', () {
    test('в каталоге: «Управление», подпись, требует «Кассу»', () {
      final info = moduleInfo(kModFinance);
      expect(info, isNotNull);
      expect(kModFinance, 'finance');
      expect(info!.label, 'Финансы и аналитика');
      expect(info.group, kGroupManagement);
      expect(info.requires, <String>{kModPayments});
      expect(info.requiresAny, isEmpty);
      expect(info.isCore, isFalse);
      expect(kModuleLabels[kModFinance], 'Финансы и аналитика');
    });

    test('НЕ входит в модули версии 2 — у действующих клиник выключен', () {
      expect(kModulesAddedInV2, isNot(contains(kModFinance)));
      // Отдельная версия схемы не нужна: модуль, выключенный у старых
      // документов, ничего «доприбавлять» не требует.
      expect(kModulesSchemaVersion, 2);
    });

    test('старый список без modules_v — выключен', () {
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'default',
        'type': 'hepatology',
        'modules': <String>[
          kModDashboard,
          kModReception,
          kModPatients,
          kModAnalyses,
          kModFibroscan,
          kModInventory,
          kModPayments,
          kModAudit,
        ],
      });
      expect(c.has(kModPayments), isTrue);
      expect(c.storedModules, isNot(contains(kModFinance)));
      expect(c.has(kModFinance), isFalse);
    });

    test('modules_v 2 без ключа — выключен, с ключом и кассой — включён', () {
      final all = <String>[
        for (final k in kAllModules)
          if (k != kModFinance) k,
      ];
      final off = Clinic.fromMap(<String, dynamic>{
        'id': 'c1',
        'modules': all,
        'modules_v': 2,
      });
      expect(off.has(kModFinance), isFalse);

      final on = Clinic.fromMap(<String, dynamic>{
        'id': 'c1',
        'modules': <String>[...all, kModFinance],
        'modules_v': 2,
      });
      expect(on.has(kModFinance), isTrue);
    });

    test('без «Кассы» не работает, но выбор владельца сохранён', () {
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'c1',
        'modules': <String>[kModReception, kModFinance],
        'modules_v': 2,
      });
      expect(c.storedModules, contains(kModFinance));
      expect(c.has(kModFinance), isFalse);
      expect(effectiveModules({kModFinance}), {kModPatients});
      expect(effectiveModules({kModPayments, kModFinance}), {
        kModPatients,
        kModPayments,
        kModFinance,
      });
    });

    test('документ без списка модулей — шаблон профиля, «Финансы» '
        'включены', () {
      // Прежнее правило «нет списка — всё»: правила считают так же
      // (`modules == null` — любой модуль включён). Скрипт миграции прода
      // называет такие клиники в отчёте.
      final legacy = Clinic.fromMap(<String, dynamic>{'id': 'default'});
      expect(legacy.has(kModFinance), isTrue);
    });
  });

  group('Clinic.fromMap — приведение к схеме модулей', () {
    test('modules_v 2 — список как есть', () {
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'c1',
        'modules': <String>[kModPatients, kModReception, kModPayments],
        'modules_v': 2,
      });
      expect(c.modulesVersion, 2);
      expect(c.storedModules, {kModPatients, kModReception, kModPayments});
      expect(c.modules, {kModPatients, kModReception, kModPayments});
      expect(c.has(kModEncounters), isFalse);
    });

    test('старый список (без modules_v) — плюс все модули версии 2', () {
      // Действующая глазная клиника: явный список из старых ключей, без
      // фиброскана. После выкатки у неё не должно пропасть ничего, чем она
      // пользовалась: приёмы врача, назначения, долги…
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'eye',
        'type': 'ophthalmology',
        'modules': <String>[
          kModDashboard,
          kModReception,
          kModPatients,
          kModAnalyses,
          kModInventory,
          kModPayments,
          kModAudit,
          kModCatalog,
        ],
      });
      expect(c.modulesVersion, 1);
      expect(c.modules, containsAll(kModulesAddedInV2));
      expect(c.modules, isNot(contains(kModFibroscan)));
      // Устаревший ключ сохраняется (редактор не теряет чужое), но ни на что
      // не влияет.
      expect(c.storedModules, contains(kModCatalog));
    });

    test('нет списка — шаблон профиля', () {
      final eye = Clinic.fromMap(<String, dynamic>{
        'id': 'eye',
        'type': 'ophthalmology',
      });
      expect(eye.modules, clinicTypeFor('ophthalmology').modules);
      final legacy = Clinic.fromMap(<String, dynamic>{'id': 'default'});
      expect(legacy.type, 'hepatology');
      expect(legacy.modules, clinicTypeFor('hepatology').modules);
    });

    test('работающие модули — без выключенных зависимостей', () {
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'c1',
        'modules': <String>[kModDebts, kModOrders],
        'modules_v': 2,
      });
      // Выбор владельца сохранён как есть — для редактора.
      expect(c.storedModules, {kModDebts, kModOrders});
      // А работают только картотека: долги без кассы и назначения без
      // лаборатории — кнопки в никуда.
      expect(c.modules, {kModPatients});
    });

    test('active и paid_until', () {
      final paid = DateTime.utc(2026, 12, 1);
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'c1',
        'active': false,
        'paid_until': Timestamp.fromDate(paid),
      });
      expect(c.active, isFalse);
      expect(c.paidUntil!.isAtSameMomentAs(paid), isTrue);

      final plain = Clinic.fromMap(<String, dynamic>{'id': 'c2'});
      // Нет поля — активна и без срока (не «просрочена»).
      expect(plain.active, isTrue);
      expect(plain.paidUntil, isNull);
      expect(plain.paidUntilUnreadable, isFalse);
      expect(plain.access().level, ClinicAccessLevel.full);

      // Явный null — тоже «без ограничения»: так его читают и правила.
      final explicitNull = Clinic.fromMap(<String, dynamic>{
        'id': 'c3',
        'paid_until': null,
      });
      expect(explicitNull.paidUntilUnreadable, isFalse);
      expect(explicitNull.access().level, ClinicAccessLevel.full);
    });

    test(
      'paid_until не того типа — «не распознан», а не «без ограничения»',
      () {
        // Вписано руками в консоли строкой или числом. Правила на нём
        // отклоняют любую запись клиники; раньше клиент разбирал его в null и
        // показывал «Без ограничения» — отсутствие данных за «оплачено».
        for (final raw in <Object>['2026-12-01', 1764547200]) {
          final c = Clinic.fromMap(<String, dynamic>{
            'id': 'c1',
            'paid_until': raw,
          });
          expect(c.paidUntil, isNull, reason: '$raw');
          expect(c.paidUntilUnreadable, isTrue, reason: '$raw');
          final a = c.access();
          expect(a.level, ClinicAccessLevel.readOnly, reason: '$raw');
          expect(a.paidUntilUnreadable, isTrue, reason: '$raw');
          expect(a.canWrite, isFalse, reason: '$raw');
          // Таймер пересчёта не нужен: само по себе это не изменится.
          expect(c.accessRecheckIn(), isNull, reason: '$raw');
        }
      },
    );
  });

  group('effectiveModules — зависимости', () {
    test('картотека добавляется всегда', () {
      expect(effectiveModules(<String>{}), kCoreModules);
    });

    test('requires: зависимый модуль снимается без источника', () {
      expect(effectiveModules({kModDebts, kModPayroll, kModCabinets}), {
        kModPatients,
      });
      expect(effectiveModules({kModPayments, kModDebts, kModPayroll}), {
        kModPatients,
        kModPayments,
        kModDebts,
        kModPayroll,
      });
      expect(effectiveModules({kModFibrosisIndices}), {kModPatients});
      expect(effectiveModules({kModNotices}), {kModPatients});
      expect(effectiveModules({kModEncounters, kModNotices}), {
        kModPatients,
        kModEncounters,
        kModNotices,
      });
    });

    test('requiresAny: наблюдению хватает одного источника', () {
      expect(effectiveModules({kModFollowup}), {kModPatients});
      for (final source in <String>[kModAnalyses, kModFibroscan, kModTherapy]) {
        expect(
          effectiveModules({kModFollowup, source}),
          contains(kModFollowup),
          reason: source,
        );
      }
    });
  });

  group('ClinicAccess.of — оплата и приостановка', () {
    // Оплачено по 30.11 включительно: граница — начало 01.12 ПО БИШКЕКУ
    // (30.11 18:00 UTC). Все моменты задаём в UTC через bishkek(): так ни
    // пояс, ни летнее время машины, где идут тесты, не сдвигают часы.
    final paidUntil = paidBoundaryFor(DateTime(2026, 11, 30));
    ClinicAccess at(DateTime now) =>
        ClinicAccess.of(active: true, paidUntil: paidUntil, now: now);

    test('граница — полночь по Бишкеку', () {
      expect(paidUntil, _bishkek(2026, 12, 1));
      expect(paidUntil, DateTime.utc(2026, 11, 30, 18));
    });

    test('срок не задан — полный доступ', () {
      final a = ClinicAccess.of(
        active: true,
        paidUntil: null,
        now: DateTime.utc(2030),
      );
      expect(a.level, ClinicAccessLevel.full);
      expect(a.days, isNull);
      expect(a.canWrite, isTrue);
      expect(a.paidUntilUnreadable, isFalse);
    });

    test('больше 7 дней — без предупреждения', () {
      expect(at(_bishkek(2026, 11, 23, 12)).level, ClinicAccessLevel.full);
      // За миг до «ровно 7 дней» — ещё 8 дней, предупреждения нет.
      final before = at(
        _bishkek(2026, 11, 24).subtract(const Duration(microseconds: 1)),
      );
      expect(before.level, ClinicAccessLevel.full);
      expect(before.days, 8);
    });

    test('ровно 7 дней — предупреждение', () {
      final a = at(_bishkek(2026, 11, 24));
      expect(a.level, ClinicAccessLevel.expiringSoon);
      expect(a.days, 7);
      expect(a.lastPaidDay, DateTime.utc(2026, 11, 30));
      expect(a.canWrite, isTrue);
    });

    test('последний оплаченный день — «через 1 дн.», а не 0', () {
      for (final h in <int>[0, 18, 23]) {
        final a = at(_bishkek(2026, 11, 30, h));
        expect(a.level, ClinicAccessLevel.expiringSoon, reason: '$h ч');
        expect(a.days, 1, reason: '$h ч');
      }
      // За минуту до полуночи — всё ещё «последний день», а не два дня.
      final lastMinute = at(
        _bishkek(2026, 12, 1).subtract(const Duration(minutes: 1)),
      );
      expect(lastMinute.days, 1);
    });

    test('льготные 3 дня: запись ещё открыта', () {
      final first = at(_bishkek(2026, 12, 1));
      expect(first.level, ClinicAccessLevel.grace);
      expect(first.days, 3);
      expect(first.canWrite, isTrue);
      final last = at(_bishkek(2026, 12, 3, 23));
      expect(last.level, ClinicAccessLevel.grace);
      expect(last.days, 1);
    });

    test('после льготы — только просмотр', () {
      final a = at(_bishkek(2026, 12, 4));
      expect(a.level, ClinicAccessLevel.readOnly);
      expect(a.canWrite, isFalse);
      expect(a.lastPaidDay, DateTime.utc(2026, 11, 30));
      // За миг до конца льготы запись ещё открыта — как в правилах
      // (`request.time < paid_until + 3 дня`).
      expect(
        at(
          _bishkek(2026, 12, 4).subtract(const Duration(microseconds: 1)),
        ).level,
        ClinicAccessLevel.grace,
      );
    });

    test('нераспознанный срок — только просмотр с причиной, не «оплачено»', () {
      // Правила на таком значении не могут сравнить срок и закрывают запись;
      // «без ограничения» на экране было бы неправдой.
      final a = ClinicAccess.of(
        active: true,
        paidUntil: null,
        paidUntilUnreadable: true,
        now: DateTime.utc(2026, 11, 17),
      );
      expect(a.level, ClinicAccessLevel.readOnly);
      expect(a.paidUntilUnreadable, isTrue);
      expect(a.canWrite, isFalse);
      // Ни даты, ни числа дней — выдумывать их не из чего.
      expect(a.lastPaidDay, isNull);
      expect(a.days, isNull);
      // Приостановка по-прежнему важнее.
      expect(
        ClinicAccess.of(
          active: false,
          paidUntil: null,
          paidUntilUnreadable: true,
          now: DateTime.utc(2026, 11, 17),
        ).level,
        ClinicAccessLevel.suspended,
      );
    });

    test('приостановка важнее оплаты', () {
      final a = ClinicAccess.of(
        active: false,
        paidUntil: DateTime.utc(2030),
        now: DateTime.utc(2026, 11, 17),
      );
      expect(a.level, ClinicAccessLevel.suspended);
      expect(a.canWrite, isFalse);
    });
  });

  group('дата оплаты — по Бишкеку, а не по поясу устройства', () {
    test('граница — начало следующего дня по Бишкеку, в UTC', () {
      // Берутся только год/месяц/день: местная дата, UTC-дата и дата из
      // календаря дают одну и ту же границу на любом устройстве.
      for (final d in <DateTime>[
        DateTime(2026, 11, 30),
        DateTime.utc(2026, 11, 30),
        DateTime(2026, 11, 30, 23, 59),
      ]) {
        final b = paidBoundaryFor(d);
        expect(b.isUtc, isTrue);
        expect(b, DateTime.utc(2026, 11, 30, 18), reason: '$d');
      }
      // Конец месяца и года переходят без сюрпризов.
      expect(paidBoundaryFor(DateTime(2026, 12, 31)), _bishkek(2027, 1, 1));
      expect(paidBoundaryFor(DateTime(2028, 2, 28)), _bishkek(2028, 2, 29));
    });

    test('последний оплаченный день — обратная функция границы', () {
      for (final d in <DateTime>[
        DateTime.utc(2026, 11, 30),
        DateTime.utc(2026, 12, 31),
        DateTime.utc(2027, 1, 1),
        DateTime.utc(2028, 2, 29),
        DateTime.utc(2026, 3, 31),
      ]) {
        expect(lastPaidDayOf(paidBoundaryFor(d)), d, reason: '$d');
      }
    });

    test('граница не в полночь (вписана руками) — дата округляется вниз', () {
      // 01.12 00:00 UTC = 01.12 06:00 по Бишкеку: клиника работает и часть
      // 01.12, но обещаем не больше оплаченного — «по 30.11».
      expect(
        lastPaidDayOf(DateTime.utc(2026, 12, 1)),
        DateTime.utc(2026, 11, 30),
      );
      // 30.11 17:00 UTC = 30.11 23:00 по Бишкеку — оплачен только 29.11.
      expect(
        lastPaidDayOf(DateTime.utc(2026, 11, 30, 17)),
        DateTime.utc(2026, 11, 29),
      );
    });

    test('«сегодня» по Бишкеку', () {
      // 18:00 UTC — уже полночь следующего дня в Бишкеке.
      expect(
        clinicToday(DateTime.utc(2026, 11, 30, 18)),
        DateTime.utc(2026, 12, 1),
      );
      expect(
        clinicToday(DateTime.utc(2026, 11, 30, 17, 59)),
        DateTime.utc(2026, 11, 30),
      );
    });
  });

  group('пересчёт режима на границе оплаты', () {
    final paidUntil = paidBoundaryFor(DateTime(2026, 11, 30));
    DateTime? next(DateTime now) =>
        ClinicAccess.nextChange(active: true, paidUntil: paidUntil, now: now);
    Duration? recheck(DateTime now) =>
        ClinicAccess.recheckIn(active: true, paidUntil: paidUntil, now: now);

    test('ближайшая граница: начало предупреждения, сутки, конец льготы', () {
      expect(next(_bishkek(2026, 10, 1)), _bishkek(2026, 11, 24));
      expect(next(_bishkek(2026, 11, 24)), _bishkek(2026, 11, 25));
      expect(next(_bishkek(2026, 11, 30, 12)), _bishkek(2026, 12, 1));
      expect(next(_bishkek(2026, 12, 3, 12)), _bishkek(2026, 12, 4));
      // После льготы сам по себе режим уже не сменится.
      expect(next(_bishkek(2026, 12, 4)), isNull);
    });

    test('нечего пересчитывать: без срока, приостановка, мусор в сроке', () {
      final now = _bishkek(2026, 11, 30);
      expect(
        ClinicAccess.recheckIn(active: true, paidUntil: null, now: now),
        isNull,
      );
      expect(
        ClinicAccess.recheckIn(active: false, paidUntil: paidUntil, now: now),
        isNull,
      );
      expect(
        ClinicAccess.recheckIn(
          active: true,
          paidUntil: null,
          paidUntilUnreadable: true,
          now: now,
        ),
        isNull,
      );
    });

    test('задержка — сразу за границей, но не дольше суток', () {
      // За 10 минут до конца льготы — пересчёт через 10 мин и секунду.
      expect(
        recheck(_bishkek(2026, 12, 4).subtract(const Duration(minutes: 10))),
        const Duration(minutes: 10, seconds: 1),
      );
      // Оплата на два месяца вперёд: до границы ~53 дня. В вебе Timer — это
      // setTimeout, и задержку больше ~24,8 суток браузер выполняет СРАЗУ —
      // без ограничения вкладка ушла бы в бесконечный пересчёт.
      final far = recheck(_bishkek(2026, 10, 1))!;
      expect(far, kAccessRecheckMax);
      expect(
        far.inMilliseconds,
        lessThan(0x7fffffff),
        reason: 'предел setTimeout',
      );
      // Ровно на границе — не ноль: следующий пересчёт через сутки, а не
      // мгновенно по кругу.
      expect(recheck(_bishkek(2026, 12, 1)), kAccessRecheckMax);
    });

    test('между пересчётами режим и счётчик дней не меняются', () {
      // Сторож [nextChange]: пропусти он какую-то границу — режим на экране
      // отставал бы от правил до следующего снимка документа.
      var now = _bishkek(2026, 11, 10, 3, 17);
      final end = _bishkek(2026, 12, 6);
      var checked = 0;
      while (now.isBefore(end)) {
        final n = next(now);
        if (n != null) {
          final a = ClinicAccess.of(
            active: true,
            paidUntil: paidUntil,
            now: now,
          );
          final b = ClinicAccess.of(
            active: true,
            paidUntil: paidUntil,
            now: n.subtract(const Duration(microseconds: 1)),
          );
          expect(b.level, a.level, reason: 'до $n с $now');
          // Счётчик дней виден только в предупреждении и льготе (полоса,
          // плашка владельца); при полном доступе его никто не показывает,
          // и пересчёт раз в сутки (kAccessRecheckMax) его всё равно
          // освежает.
          if (a.level == ClinicAccessLevel.expiringSoon ||
              a.level == ClinicAccessLevel.grace) {
            expect(b.days, a.days, reason: 'до $n с $now');
          }
          checked++;
        }
        now = now.add(const Duration(hours: 5, minutes: 7));
      }
      expect(checked, greaterThan(50), reason: 'проверка вообще шла');
    });

    test(
      'clinicAccessProvider сам переходит в «истекает» без нового снимка',
      () async {
        ClinicScope.current = 'c1';
        addTearDown(ClinicScope.clear);
        // Предупреждение начнётся через секунду: до границы 7 дней и 1 с.
        final paid = DateTime.now().add(const Duration(days: 7, seconds: 1));
        final container = ProviderContainer(
          overrides: [
            currentClinicProvider.overrideWith(
              (ref) => Stream.value(_clinic(paidUntil: paid)),
            ),
          ],
        );
        addTearDown(container.dispose);
        final sub = container.listen(clinicAccessProvider, (_, _) {});
        addTearDown(sub.close);
        await container.read(currentClinicProvider.future);
        expect(
          container.read(clinicAccessProvider)!.level,
          ClinicAccessLevel.full,
        );
        // Документ клиники больше не меняется — пересчёт только по таймеру.
        await Future<void>.delayed(const Duration(milliseconds: 2500));
        final after = container.read(clinicAccessProvider)!;
        expect(after.level, ClinicAccessLevel.expiringSoon);
        expect(after.days, 7);
      },
    );
  });

  group('журнал управления клиникой — в журнал ЭТОЙ клиники', () {
    // Сторож: logAudit без clinicId пишет в клинику ТЕКУЩЕЙ сессии владельца.
    // Сидя в клинике C и продлевая оплату клинике B, он оставлял сроки
    // оплаты, приостановку и ФИО с email администратора B в журнале C — его
    // читает директор C, а в журнале B следа не было.
    test('каждый logAudit в ClinicsRepository передаёт clinicId', () {
      final src = File(
        'lib/features/clinics/data/clinics_repository.dart',
      ).readAsStringSync();
      // С 5б правка документа клиники пишет журнал одним пакетом
      // (_writeClinicAudited) — его вызовы проверяются так же. Заведение
      // администратора пишет журнал пакетом профиля (createStaffProfile,
      // журнал клиники профиля).
      final calls = <String>[
        ..._logAuditCalls(src),
        ..._logAuditCalls(src, name: '_writeClinicAudited'),
      ];
      // Создание, правка, модули, шаблон, оплата, приостановка, касса,
      // регистратура, автооплата.
      expect(calls.length, greaterThanOrEqualTo(8), reason: 'разбор нашёл');
      // В сообщении — вызов одной строкой: «logAudit(» ничего не говорит о
      // том, какое действие осталось без клиники.
      final missing = [
        for (final c in calls)
          if (!RegExp(r'\bclinicId:').hasMatch(c))
            c.replaceAll(RegExp(r'\s+'), ' '),
      ];
      expect(missing, isEmpty, reason: 'logAudit без clinicId: $missing');
    });

    test('сторож видит пропущенный clinicId', () {
      // Сторожа проверяем тем, что он охраняет: вызов без clinicId должен
      // попасть в «пропущенные».
      const broken = '''
    await logAudit(
      module: 'clinics',
      entity: 'clinic',
      action: 'update',
    );
    await logAudit(module: 'clinics', clinicId: id, action: 'update');
''';
      final calls = _logAuditCalls(broken);
      expect(calls.length, 2);
      expect(RegExp(r'\bclinicId:').hasMatch(calls[0]), isFalse);
      expect(RegExp(r'\bclinicId:').hasMatch(calls[1]), isTrue);
    });
  });

  group('полоса о доступе клиники', () {
    final last = DateTime(2026, 11, 30);

    test('полный доступ или нет данных — полосы нет', () {
      expect(clinicAccessNotice(null), isNull);
      expect(
        clinicAccessNotice(const ClinicAccess(ClinicAccessLevel.full)),
        isNull,
      );
    });

    test('сотруднику: янтарное предупреждение и красные запреты', () {
      final soon = clinicAccessNotice(
        ClinicAccess(
          ClinicAccessLevel.expiringSoon,
          lastPaidDay: last,
          days: 3,
        ),
      )!;
      expect(soon.kind, BadgeKind.warning);
      expect(soon.text, 'Оплата платформы заканчивается 30.11 (через 3 дн.).');

      final grace = clinicAccessNotice(
        ClinicAccess(ClinicAccessLevel.grace, lastPaidDay: last, days: 2),
      )!;
      expect(grace.kind, BadgeKind.danger);
      expect(
        grace.text,
        'Оплата истекла 30.11. Через 2 дн. внесение записей будет закрыто.',
      );

      final ro = clinicAccessNotice(
        ClinicAccess(ClinicAccessLevel.readOnly, lastPaidDay: last),
      )!;
      expect(ro.kind, BadgeKind.danger);
      expect(ro.text, contains('только просмотра'));
      expect(ro.text, contains('владельцу платформы'));
    });

    test('нет даты и числа дней — фраза без них, не выдуманные', () {
      final n = clinicAccessNotice(
        const ClinicAccess(ClinicAccessLevel.expiringSoon),
      )!;
      expect(n.text, 'Оплата платформы заканчивается.');
    });

    test('владельцу платформы — сведения, а не запрет', () {
      for (final level in <ClinicAccessLevel>[
        ClinicAccessLevel.expiringSoon,
        ClinicAccessLevel.grace,
        ClinicAccessLevel.readOnly,
        ClinicAccessLevel.suspended,
      ]) {
        final n = clinicAccessNotice(
          ClinicAccess(level, lastPaidDay: last, days: 2),
          platformAdmin: true,
        )!;
        expect(n.kind, BadgeKind.info, reason: level.name);
      }
    });
  });

  group('friendlyError — отказ правил в закрытой клинике', () {
    tearDown(ClinicScope.clear);

    final denied = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'permission-denied',
    );
    // На вебе ошибка иногда приходит строкой, без типа.
    final deniedText = Exception(
      '[cloud_firestore/permission-denied] Missing or insufficient permissions.',
    );

    test('режим неизвестен или запись открыта — «нет прав», как раньше', () {
      expect(friendlyError(denied), 'Недостаточно прав для этого действия.');
      ClinicScope.accessLevel = ClinicAccessLevel.grace;
      expect(friendlyError(denied), 'Недостаточно прав для этого действия.');
    });

    test('только просмотр — причина в оплате', () {
      ClinicScope.accessLevel = ClinicAccessLevel.readOnly;
      expect(friendlyError(denied), contains('только просмотра'));
      expect(friendlyError(deniedText), contains('только просмотра'));
    });

    test('приостановка — причина в приостановке', () {
      ClinicScope.accessLevel = ClinicAccessLevel.suspended;
      expect(friendlyError(denied), contains('приостановлен'));
      expect(friendlyError(deniedText), contains('приостановлен'));
    });

    test('владелец платформы — правила его не ограничивают, причина иная', () {
      ClinicScope.accessLevel = ClinicAccessLevel.readOnly;
      ClinicScope.isPlatformAdmin = true;
      expect(friendlyError(denied), 'Недостаточно прав для этого действия.');
    });

    test('выход сбрасывает режим', () {
      ClinicScope.accessLevel = ClinicAccessLevel.readOnly;
      ClinicScope.clear();
      expect(ClinicScope.accessLevel, isNull);
    });
  });

  group('навигация подстраивается под клинику', () {
    test('глазная клиника: гепатологические разделы исчезают из меню и '
        'route-гарда', () {
      final eye = effectiveModules(clinicTypeFor('ophthalmology').modules);

      final routes = allowedDestinations(
        super_,
        eye,
      ).map((d) => d.route).toList();
      for (final r in <String>[
        '/fibroscan',
        '/fibroscan-refs',
        '/followup',
        '/notices',
      ]) {
        expect(routes, isNot(contains(r)), reason: r);
        // Route-гард (роутер): прямой заход запрещён.
        expect(routeEnabledForModules(r, eye), isFalse, reason: r);
      }
      expect(routes, containsAll(<String>['/reception', '/analyses']));
      expect(routes, containsAll(<String>['/payments', '/debts', '/orders']));
      // Справочники следуют за своим модулем: МКБ — за картотекой.
      expect(routes, contains('/icd'));
      expect(routes, contains('/analysis-types'));
      // Структурные разделы модулями не гейтятся.
      expect(routeEnabledForModules('/staff', eye), isTrue);
      expect(routeEnabledForModules('/clinics', eye), isTrue);
      expect(routeEnabledForModules('/my-signature', eye), isTrue);
    });

    test('гематология: /fibroscan на месте, наблюдения нет', () {
      final hema = effectiveModules(clinicTypeFor('hematology').modules);
      final routes = allowedDestinations(
        super_,
        hema,
      ).map((d) => d.route).toList();
      expect(routes, contains('/fibroscan'));
      expect(routes, contains('/fibroscan-refs'));
      expect(routes, isNot(contains('/followup')));
      expect(routeEnabledForModules('/fibroscan', hema), isTrue);
    });

    test('справочник анализов выключается вместе с лабораторией', () {
      final noLab = effectiveModules(
        clinicTypeFor('ophthalmology').modules.difference({kModAnalyses}),
      );
      expect(routeEnabledForModules('/analysis-types', noLab), isFalse);
      expect(routeEnabledForModules('/analyses', noLab), isFalse);
      // Назначения без лаборатории не работают — и в меню их нет.
      expect(routeEnabledForModules('/orders', noLab), isFalse);
    });

    test('клиника не загружена (null) — модульный фильтр не применяется', () {
      // Так же считает moduleOnProvider: без мигания меню на время загрузки.
      // Граница от этого не слабеет — коллекции выключенного модуля закрыты
      // в firestore.rules.
      expect(routeEnabledForModules('/fibroscan', null), isTrue);
    });
  });
  group('оболочка: полоса о доступе клиники', () {
    // Сотрудник без права править карты: достройка поискового индекса при
    // этом Firebase не трогает.
    const staff = AuthUser(
      id: 'r1',
      email: 'r@c.kg',
      fullName: 'Регистратор',
      permissions: <String>['patients.read'],
    );

    Clinic clinicPaid(DateTime? paidUntil) => _clinic(paidUntil: paidUntil);

    setUp(() => ClinicScope.current = 'c1');
    tearDown(ClinicScope.clear);

    testWidgets('полоса появляется и уходит, а экран раздела не '
        'пересоздаётся', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final holder = StateProvider<Clinic?>((ref) => clinicPaid(null));
      _Probe.created = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith(() => _FakeAuth(staff)),
            currentClinicProvider.overrideWith(
              (ref) => Stream.value(ref.watch(holder)),
            ),
          ],
          child: const MaterialApp(
            home: AppShell(location: '/patients', child: _Probe()),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('экран раздела'), findsOneWidget);
      expect(find.textContaining('Оплата'), findsNothing);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(AppShell)),
      );
      // Срок кончился десять дней назад — льгота позади, только просмотр.
      container.read(holder.notifier).state = clinicPaid(
        DateTime.now().subtract(const Duration(days: 10)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('режим только просмотра'), findsOneWidget);
      expect(find.text('экран раздела'), findsOneWidget);

      container.read(holder.notifier).state = clinicPaid(null);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Оплата'), findsNothing);
      // Экран раздела создан один раз: появление и уход полосы не сносят
      // его состояние (а с ним — недописанную форму).
      expect(_Probe.created, 1);
    });
  });
}

/// Модули, появившиеся после версии 2 схемы: у действующих клиник выключены
/// (в [kModulesAddedInV2] их нет), новые клиники получают их из шаблона —
/// кроме [_modulesOffByDefault].
const Set<String> _modulesAfterV2 = <String>{
  kModFinance,
  kModKkm,
  kModLabReception,
  kModLabWorkflow,
  kModLabBlank,
};

/// Модули, которых нет ни в одном шаблоне профиля: включает только
/// владелец платформы. «ККМ» — кассового аппарата нет у каждой клиники.
/// «Несколько услуг в посещении» — другая форма Регистратуры: у живой
/// очереди «Цадмир (основная)» её появление сменило бы нажатия.
/// «Лабораторный процесс» — флаг и норма только из утверждённой версии: новая
/// клиника с ним не получила бы ни одного флага до утверждения норм.
/// «Бланк без утверждения» — простой режим одной клиники (решение владельца
/// 16.12.2026): у остальных печать бланка не должна меняться.
const Set<String> _modulesOffByDefault = <String>{
  kModKkm,
  kModLabReception,
  kModLabWorkflow,
  kModLabBlank,
};

/// Момент «г.м.д ч:мин по Бишкеку» — в UTC, чтобы пояс машины, где идут
/// тесты, ни на что не влиял.
DateTime _bishkek(int y, int m, int d, [int h = 0, int min = 0]) =>
    DateTime.utc(y, m, d, h, min).subtract(kClinicUtcOffset);

/// Клиника со всеми модулями и заданным сроком оплаты.
Clinic _clinic({DateTime? paidUntil}) => Clinic(
  id: 'c1',
  name: 'Клиника',
  type: 'hepatology',
  subtitle: 'Гепатологический центр',
  modules: kAllModules.toSet(),
  paidUntil: paidUntil,
);

/// Тексты вызовов `logAudit(…)` в исходнике [src] — от имени до парной
/// закрывающей скобки.
List<String> _logAuditCalls(String src, {String name = 'logAudit'}) {
  final out = <String>[];
  for (final m in RegExp(r'\b' + name + r'\(').allMatches(src)) {
    // Объявление (`Future<void> _writeClinicAudited({`) — не вызов.
    if (m.start >= 2 && src.substring(m.start - 2, m.start) == '> ') continue;
    var depth = 0;
    for (var i = m.end - 1; i < src.length; i++) {
      final ch = src[i];
      if (ch == '(') depth++;
      if (ch == ')' && --depth == 0) {
        out.add(src.substring(m.start, i + 1));
        break;
      }
    }
  }
  return out;
}

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

/// Экран раздела, который считает, сколько раз его создавали.
class _Probe extends StatefulWidget {
  const _Probe();

  static int created = 0;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  void initState() {
    super.initState();
    _Probe.created++;
  }

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Text('экран раздела'));
}
