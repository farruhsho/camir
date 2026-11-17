import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/error_reporter.dart';
import '../../auth/application/auth_controller.dart';
import '../data/patients_repository.dart';

/// Самовосстановление поискового индекса картотеки.
///
/// ЗАЧЕМ. Карта без индекса серверным поиском не находится вовсе. Раньше
/// переиндексация была кнопкой на плашке в «Пациентах» — её не нажимали, и
/// четыре старые карты месяцами не находились ни в Регистратуре, ни в Кассе,
/// а регистратор заводил на тех же людей дубли. Теперь индекс достраивается
/// сам: один раз за сессию, как только в программу входит сотрудник с правом
/// править карты (patients.update) — без него правила запись не пропустят.
///
/// То же нужно после смены версии индекса (`kSearchIndexVersion`): карты
/// со старой версией переиндексируются здесь же, без ручного шага.
///
/// Значение — сколько карт обновлено; `null` — проверка не выполнялась (нет
/// права или сбой; сбой уходит в журнал ошибок, а окно поиска продолжает
/// честно говорить о неполноте).
final searchIndexHealerProvider = FutureProvider<int?>((ref) async {
  final user = ref.watch(authControllerProvider.select((s) => s.user));
  if (user == null || !user.can('patients.update')) return null;
  final repo = ref.read(patientsRepositoryProvider);
  try {
    final missing = await repo.unindexedCount();
    // Не удалось посчитать — это «проверка не выполнена», а не «всё в
    // индексе»: null, а не 0.
    if (missing == null) return null;
    if (missing <= 0) return 0;
    final done = await repo.reindexAll();
    ref.invalidate(unindexedCountProvider);
    return done;
  } catch (e, st) {
    await reportError(
      e,
      module: 'patients',
      operation: 'auto_reindex',
      stack: st,
    );
    return null;
  }
});
