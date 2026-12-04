/// Префикс пробирки и номер исследования на этикетке — по клинике сессии
/// (фаза 3 «Ибн Сина», PLAN §2.6).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../clinic_settings/data/clinic_settings_repository.dart';
import '../../clinic_settings/domain/clinic_settings.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../domain/specimen_code.dart';
import 'specimen_label_pdf.dart';

/// Стиль этикеток клиники: без «Лабораторного процесса» — прежний
/// (`CDM-`, без номера исследования); с ним — префикс из короткого кода
/// настроек клиники и номер исследования.
///
/// `null` — печатать нельзя, потому что неизвестно как: модуль ещё не
/// определён или настройки клиники-лаборатории не прочитаны. Этикетка с
/// префиксом `LAB-` вместо `IBS-` (настройки ещё грузились) потом не
/// нашлась бы сканером по коду клиники.
SpecimenLabelStyle? specimenStyleFor({
  required LabWorkflowState state,
  required AsyncValue<ClinicSettings?> settings,
  required String? sessionClinicId,
}) {
  switch (state) {
    case LabWorkflowState.off:
      return const SpecimenLabelStyle();
    case LabWorkflowState.unknown:
      return null;
    case LabWorkflowState.on:
      if (!settings.hasValue) return null;
      final s = settings.valueOrNull;
      // Настройки ДРУГОЙ клиники (владелец платформы только что
      // переключился) — то же, что «не прочитаны».
      if (s != null && s.clinicId != sessionClinicId) return null;
      final code = s?.shortCode;
      return SpecimenLabelStyle(
        prefix: specimenPrefixFor(labWorkflow: true, shortCode: code),
        studyNumbers: true,
        shortCode: code,
      );
  }
}

/// Отказ печатать этикетки, пока стиль неизвестен.
const String kSpecimenStyleUnknownText =
    'Настройки клиники ещё не загрузились — неизвестен код клиники для '
    'этикетки. Ничего не напечатано: подождите несколько секунд или обновите '
    'страницу.';

/// Префиксы, по которым сканер узнаёт пробирку этой клиники: текущий и —
/// у лаборатории — запасной `LAB-` (этикетки, напечатанные до того, как
/// клинике задали короткий код).
List<String> specimenScanPrefixes(SpecimenLabelStyle style) => <String>[
  style.prefix,
  if (style.studyNumbers && style.prefix != kLabSpecimenFallbackPrefix)
    kLabSpecimenFallbackPrefix,
];

/// id назначения из отсканированного [raw] по префиксам [prefixes] или
/// `null` — это не пробирка этой клиники.
String? parseClinicSpecimen(String raw, List<String> prefixes) {
  for (final p in prefixes) {
    final id = parseSpecimenCodeWith(raw, p);
    if (id != null) return id;
  }
  return null;
}

/// Стиль этикеток клиники сессии (см. [specimenStyleFor]).
///
/// autoDispose: живёт с экраном, который печатает или сканирует, — в
/// список сброса сессии ему не нужно.
///
/// Настройки клиники слушаются только у клиники с модулем: у «Цадмир»
/// стиль прежний без них, и экран «Назначения» не должен добавлять ей ни
/// одного чтения.
final specimenStyleProvider = Provider.autoDispose<SpecimenLabelStyle?>((ref) {
  final state = ref.watch(labWorkflowStateProvider);
  return specimenStyleFor(
    state: state,
    settings: state == LabWorkflowState.on
        ? ref.watch(clinicSettingsProvider)
        : const AsyncValue<ClinicSettings?>.data(null),
    sessionClinicId: ClinicScope.current,
  );
});
