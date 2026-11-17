import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/error_reporter.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../data/patients_repository.dart';

/// Может ли [user] переписать поисковый индекс карт АКТИВНОЙ клиники.
///
/// Повторяет правило `patients` update: право `patients.update` И запись
/// только в ДОМАШНЕЙ клинике сотрудника (`sameClinic()` сверяет со
/// `staff/{uid}.clinic_id`, а не с выбранной клиникой). РАНЬШЕ проверялось
/// одно право: у платформенного владельца, переключившегося в чужую клинику,
/// оно есть всегда, и каждое переключение давало подсчёт, до 200 чтений,
/// отклонённый правилами batch и запись `auto_reindex` в журнале ошибок, —
/// а картотека той клиники так и оставалась непроиндексированной.
bool canHealSearchIndex(AuthUser? user) {
  if (user == null || !user.can('patients.update')) return false;
  final home = user.clinicId;
  return home != null && home == ClinicScope.current;
}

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
  // `ClinicScope.current` не реактивен, но провайдер сбрасывается при смене
  // клиники (kClinicScopedProviders): вернувшись в свою, владелец запустит
  // лечение заново.
  if (!canHealSearchIndex(user)) return null;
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
