import 'dart:async';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Модуль «Лабораторный процесс» (`lab_workflow`, фаза 2 «Ибн Сина»).
///
/// Что держит этот файл:
///  * вариант 2 гейта (PLAN §2.1): в каталоге БЕЗ `requires`, без
///    «Лаборатории» клиент его снимает (`kClientOnlyRequires`);
///  * «Цадмир (основная)» его не получает ни выкаткой, ни шаблоном;
///  * ворота закрыты, пока клиника неизвестна или документ чужой, — в
///    отличие от `moduleOnProvider`, который в это время отвечает «да».
void main() {
  Clinic clinic(Set<String> stored, {String id = 'c1'}) => Clinic(
    id: id,
    name: 'Клиника',
    type: 'general',
    subtitle: '',
    modules: effectiveModules(stored),
  );

  group('каталог: вариант 2 (PLAN §2.1)', () {
    test('ключ, подпись, группа «Медицина», рядом с «Лабораторией»', () {
      expect(kModLabWorkflow, 'lab_workflow');
      final info = moduleInfo(kModLabWorkflow)!;
      expect(info.label, 'Лабораторный процесс');
      expect(info.group, kGroupMedical);
      expect(info.hint, contains('нормы'));
      expect(info.hint, contains('конструктор бланков'));
      expect(info.hint, contains('утверждение результатов'));
      // Зависимость названа словами: редактор модулей пишет «Нужен модуль …»
      // только по requires, которого здесь нет.
      expect(info.hint, contains('«Лабораторией»'));
      final keys = kAllModules;
      expect(keys.indexOf(kModLabWorkflow), keys.indexOf(kModAnalyses) + 1);
    });

    test('в каталоге БЕЗ requires — зависимость держит клиент', () {
      // С requires сторож правил потребовал бы клаузу в moduleDepsOk, а
      // каждый её ключ стоит выражение на каждом moduleOn — в том числе на
      // оплате приёма.
      final info = moduleInfo(kModLabWorkflow)!;
      expect(info.requires, isEmpty);
      expect(info.requiresAny, isEmpty);
      expect(kClientOnlyRequires, <String, Set<String>>{
        kModLabWorkflow: <String>{kModAnalyses},
        // «Бланк без утверждения» — тоже только клиентский (как «Финансы»).
        kModLabBlank: <String>{kModAnalyses},
      });
    });

    test('без «Назначений» модуль остаётся включённым, но помечен '
        'неработающим (фаза 3)', () {
      // Правила в такой клинике закрыли прежнее создание результата, а
      // результат процесса — только по назначению со взятым материалом.
      // Снимать модуль нельзя (клиент ушёл бы на закрытые пути), молчать —
      // тоже: владелец видел бы его работающим.
      expect(kClientOnlyWorksWith, <String, Set<String>>{
        kModLabWorkflow: <String>{kModOrders},
      });
      final working = effectiveModules({kModAnalyses, kModLabWorkflow});
      expect(working, contains(kModLabWorkflow));
      expect(moduleWorksWithMissing(kModLabWorkflow, working), [kModOrders]);
      expect(
        moduleWorksWithMissing(
          kModLabWorkflow,
          effectiveModules({kModAnalyses, kModOrders, kModLabWorkflow}),
        ),
        isEmpty,
      );
      expect(moduleWorksWithMissing(kModAnalyses, working), isEmpty);
    });

    test('НЕ в модулях версии 2 и НЕ в шаблонах профилей', () {
      expect(kModulesAddedInV2, isNot(contains(kModLabWorkflow)));
      for (final t in kClinicTypes) {
        expect(t.modules, isNot(contains(kModLabWorkflow)), reason: t.key);
      }
    });

    test('закрыт, пока клиника неизвестна; остальные разделы — как раньше', () {
      expect(kModulesClosedWhileUnknown, <String>{kModLabWorkflow});
      expect(kRouteModule['/lab-refs'], kModLabWorkflow);
      expect(routeEnabledForModules('/lab-refs', null), isFalse);
      // Прежнее правило «не загружена — без фильтра» для всех остальных.
      expect(routeEnabledForModules('/analyses', null), isTrue);
      expect(routeEnabledForModules('/analysis-types', null), isTrue);
    });
  });

  group('effectiveModules: без «Лаборатории» модуля нет', () {
    test('с «Лабораторией» — работает', () {
      final on = effectiveModules({kModAnalyses, kModLabWorkflow});
      expect(on, contains(kModLabWorkflow));
    });

    test('без «Лаборатории» — снят, выбор владельца в документе цел', () {
      final stored = <String>{kModReception, kModLabWorkflow};
      expect(effectiveModules(stored), isNot(contains(kModLabWorkflow)));
      // Сохранённый набор не трогается — включат «Лабораторию», и модуль
      // заработает без повторного выбора.
      expect(stored, contains(kModLabWorkflow));
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'c1',
        'name': 'Клиника',
        'modules_v': 2,
        'modules': <String>['patients', 'reception', 'lab_workflow'],
      });
      expect(c.has(kModLabWorkflow), isFalse);
    });

    test('«Цадмир» в проде: modules_v 2 без ключа — выключен', () {
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'default',
        'name': 'Цадмир (основная)',
        'modules_v': 2,
        'modules': <String>[
          for (final k in kAllModules)
            if (k != kModLabWorkflow && k != kModLabReception && k != kModKkm)
              k,
        ],
      });
      expect(c.has(kModAnalyses), isTrue);
      expect(c.has(kModLabWorkflow), isFalse);
    });

    test('старый список без modules_v — выключен (модули v2 его не дают)', () {
      final c = Clinic.fromMap(<String, dynamic>{
        'id': 'default',
        'name': 'Цадмир',
        'modules': <String>['patients', 'analyses', 'reception'],
      });
      expect(c.has(kModAnalyses), isTrue);
      expect(c.has(kModLabWorkflow), isFalse);
    });

    test('документ без списка — шаблон профиля, модуля нет', () {
      final c = Clinic.fromMap(<String, dynamic>{'id': 'x', 'name': 'X'});
      expect(c.has(kModLabWorkflow), isFalse);
    });
  });

  group('labWorkflowEnabled — закрыто при неизвестности', () {
    final on = clinic({kModAnalyses, kModLabWorkflow});

    test('модуль включён у клиники сессии — открыто', () {
      expect(labWorkflowEnabled(clinic: on, sessionClinicId: 'c1'), isTrue);
    });

    test('документ клиники не загружен — закрыто', () {
      expect(labWorkflowEnabled(clinic: null, sessionClinicId: 'c1'), isFalse);
    });

    test('документ ЧУЖОЙ клиники (только что переключились) — закрыто', () {
      expect(labWorkflowEnabled(clinic: on, sessionClinicId: 'c2'), isFalse);
    });

    test('клиника сессии не назначена — закрыто', () {
      expect(labWorkflowEnabled(clinic: on, sessionClinicId: null), isFalse);
    });

    test('модуль выключен — закрыто', () {
      expect(
        labWorkflowEnabled(
          clinic: clinic({kModAnalyses}),
          sessionClinicId: 'c1',
        ),
        isFalse,
      );
    });

    test('модуль выбран, но «Лаборатории» нет — закрыто', () {
      expect(
        labWorkflowEnabled(
          clinic: clinic({kModReception, kModLabWorkflow}),
          sessionClinicId: 'c1',
        ),
        isFalse,
      );
    });

    test('moduleOn=false закрывает, true ничего не открывает', () {
      expect(
        labWorkflowEnabled(clinic: on, sessionClinicId: 'c1', moduleOn: false),
        isFalse,
      );
      expect(
        labWorkflowEnabled(
          clinic: clinic({kModAnalyses}),
          sessionClinicId: 'c1',
          moduleOn: true,
        ),
        isFalse,
      );
    });
  });

  group('labWorkflowOnProvider — клиника сессии', () {
    setUp(() => ClinicScope.current = 'c1');
    tearDown(ClinicScope.clear);

    Future<bool> read(Stream<Clinic?> Function() stream) async {
      final container = ProviderContainer(
        overrides: [currentClinicProvider.overrideWith((ref) => stream())],
      );
      addTearDown(container.dispose);
      final sub = container.listen(labWorkflowOnProvider, (_, _) {});
      addTearDown(sub.close);
      try {
        await container
            .read(currentClinicProvider.future)
            .timeout(const Duration(milliseconds: 50));
      } catch (_) {
        // Поток без значения — документ «ещё грузится».
      }
      return container.read(labWorkflowOnProvider);
    }

    test('включён у своей клиники — да', () async {
      expect(
        await read(() => Stream.value(clinic({kModAnalyses, kModLabWorkflow}))),
        isTrue,
      );
    });

    test(
      'документ ещё грузится — нет (moduleOnProvider сказал бы «да»)',
      () async {
        expect(await read(() => const Stream<Clinic?>.empty()), isFalse);
        expect(
          await read(
            () => Stream<Clinic?>.fromFuture(Completer<Clinic?>().future),
          ),
          isFalse,
        );
      },
    );

    test('загружен документ другой клиники — нет', () async {
      expect(
        await read(
          () => Stream.value(
            clinic({kModAnalyses, kModLabWorkflow}, id: 'other'),
          ),
        ),
        isFalse,
      );
    });

    test('модуль выключен — нет', () async {
      expect(await read(() => Stream.value(clinic({kModAnalyses}))), isFalse);
    });
  });
}
