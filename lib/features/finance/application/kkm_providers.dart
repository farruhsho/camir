import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../auth/application/auth_controller.dart';
import '../data/kkm_repository.dart';

/// Фискальные смены основной кассы текущей клиники, свежие сверху.
///
/// Модуль «ККМ» выключен (или «Касса», без которой «ККМ» не работает) или
/// нет права — [KkmException] с объяснением: коллекцию выключенного модуля
/// не запрашиваем вовсе (правила отказали бы, и человек увидел бы «ошибку»
/// вместо «этого у вас нет»).
///
/// После открытия/закрытия смены экран делает `ref.invalidate` этого
/// провайдера (и [kkmCheckProvider]).
final kkmShiftsProvider = FutureProvider.autoDispose<KkmShiftList>((ref) {
  if (!ref.watch(moduleOnProvider(kModPayments))) {
    throw const KkmException(
      'Модуль «Касса» выключен — фискальных смен в системе нет.',
    );
  }
  // Раньше ККМ шла вместе с «Кассой»; теперь это отдельный модуль, и
  // коллекции ККМ правила открывают только при нём (moduleOn('kkm')).
  if (!ref.watch(kkmEnabledProvider)) {
    throw const KkmException(
      'Модуль «ККМ» у клиники не подключён — кассового аппарата в системе '
      'нет. Подключает владелец платформы в разделе «Клиники».',
    );
  }
  final user = ref.watch(authControllerProvider).user;
  if (!(user?.can('kkm.manage') ?? false) &&
      !(user?.can('payments.read') ?? false)) {
    throw const KkmException('Нет права на просмотр фискальных смен ККМ.');
  }
  return ref.watch(kkmRepositoryProvider).list();
});

/// Сверка фискальной смены [shiftId] с операциями системы за её окно.
///
/// Смена ищется в списке [kkmShiftsProvider], а если её там нет (старше
/// лимита списка) — читается по id. Сбой любой выборки — ошибка провайдера:
/// сверка по части операций была бы правдоподобной и неверной.
final kkmCheckProvider = FutureProvider.autoDispose.family<KkmCheck, String>((
  ref,
  shiftId,
) async {
  final repo = ref.watch(kkmRepositoryProvider);
  final list = await ref.watch(kkmShiftsProvider.future);
  var shift = list.items.where((s) => s.id == shiftId).firstOrNull;
  shift ??= await repo.byId(shiftId);
  if (shift == null) {
    throw const KkmException('Фискальная смена не найдена.');
  }
  return repo.check(shift);
});
