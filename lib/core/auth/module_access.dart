import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/clinics/data/clinics_repository.dart';
import '../../features/clinics/domain/clinic.dart';
import 'clinic_scope.dart';
import 'clinic_types.dart';

/// Работает ли модуль [key] у активной клиники.
///
/// Для встроенных функций: кнопка «Оформить извещение» в приёме, курсы
/// терапии в карте, индексы фиброза в анализах и т.п. Меню и роутер
/// фильтруются отдельно (allowedDestinations / routeEnabledForModules).
///
/// Пока документ клиники не загружен — `true`, как и у меню: без фильтра и
/// без мигания. Защита от этого не слабеет: выключенный модуль закрыт в
/// firestore.rules, и запись всё равно будет отклонена.
///
/// Использовать: `ref.watch(moduleOnProvider(kModNotices))`.
final moduleOnProvider = Provider.family<bool, String>((ref, key) {
  final clinic = _sessionClinic(ref);
  return clinic == null || clinic.has(key);
});

/// Режим доступа активной клиники: предупреждение об оплате, льготный
/// период, только просмотр, приостановка. `null` — документ клиники ещё не
/// загружен (или клиника не назначена).
///
/// ПЕРЕСЧИТЫВАЕТСЯ САМ на границе оплаты. Раньше режим считался по часам в
/// момент последнего снимка документа и обновлялся только при новом снимке
/// или в местную полночь устройства (DayRolloverGuard). Льгота кончалась,
/// правила уже отклоняли запись, а клиент до своей полуночи держал «льготный
/// период»: полоса обещала ещё день работы, ClinicScope.accessLevel оставался
/// grace, и сотрудник читал «Недостаточно прав» вместо причины. Теперь
/// таймер срабатывает сразу за ближайшей границей (см.
/// [ClinicAccess.recheckIn] — там же, почему задержка ограничена сутками).
final clinicAccessProvider = Provider<ClinicAccess?>((ref) {
  final clinic = _sessionClinic(ref);
  if (clinic == null) return null;
  final now = DateTime.now();
  final wait = clinic.accessRecheckIn(now);
  if (wait != null) {
    final timer = Timer(wait, ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }
  return clinic.access(now);
});

/// Документ клиники, но только если это клиника ТЕКУЩЕЙ сессии.
///
/// Сразу после переключения клиники владельцем платформы провайдер ещё
/// держит прежний документ, пока грузится новый, — и кнопки показывались бы
/// по модулям ЧУЖОЙ клиники. Пока не загрузилась нужная, — «неизвестно».
Clinic? _sessionClinic(Ref ref) {
  final clinic = ref.watch(currentClinicProvider).valueOrNull;
  return (clinic != null && clinic.id == ClinicScope.current) ? clinic : null;
}
