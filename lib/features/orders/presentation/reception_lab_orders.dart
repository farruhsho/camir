/// Назначения в лабораторию из Регистратуры (фаза 3 «Ибн Сина», P1) —
/// проводка решения [decideReceptionLabOrders] к провайдерам экрана.
///
/// Отдельным файлом, а не в `reception_screen.dart`: экран Регистратуры
/// работает у живой клиники каждый день, и всё новое для лаборатории здесь
/// сведено к одному вызову, который у клиники без «Лабораторного процесса»
/// ничего не читает и ничего не меняет.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart' show kModOrders;
import '../../../core/auth/module_access.dart';
import '../../analysis_types/data/analysis_types_repository.dart';
import '../../auth/application/auth_controller.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../data/orders_repository.dart';
import '../domain/lab_order.dart';
import '../domain/visit_lab_orders.dart';

/// Решение о назначениях для строк [sources] посещения, которое сейчас
/// записывает Регистратура.
///
/// Справочник видов анализов читается, только если он нужен (модуль
/// включён, связи есть, назначать можно). Если связанного вида в
/// справочнике не нашлось — справочник перечитывается один раз: вид могли
/// завести после того, как экран его загрузил.
Future<ReceptionLabDecision> receptionLabOrdersFor(
  WidgetRef ref,
  List<LabOrderSource> sources,
) async {
  final state = ref.read(labWorkflowStateProvider);
  final ordersOn = ref.read(moduleOnProvider(kModOrders));
  final canWrite =
      ref.read(authControllerProvider).user?.can('orders.write') ?? false;
  Map<String, String>? names;
  if (receptionLabNeedsTypes(
    state: state,
    sources: sources,
    ordersModuleOn: ordersOn,
    canWriteOrders: canWrite,
  )) {
    names = await _typeNames(ref);
    final wanted = {for (final s in sources) ...s.analysisTypeIds};
    if (names != null && !wanted.every(names.containsKey)) {
      ref.invalidate(analysisTypesProvider);
      names = await _typeNames(ref);
    }
  }
  return decideReceptionLabOrders(
    state: state,
    sources: sources,
    ordersModuleOn: ordersOn,
    canWriteOrders: canWrite,
    typeNames: names,
  );
}

Future<Map<String, String>?> _typeNames(WidgetRef ref) async {
  // Прежний сбой не держим: справочник, однажды не прочитавшийся, иначе
  // отказывал бы в каждой регистрации до перезагрузки страницы.
  if (ref.read(analysisTypesProvider).hasError) {
    ref.invalidate(analysisTypesProvider);
  }
  try {
    final types = await ref.read(analysisTypesProvider.future);
    return <String, String>{for (final t in types) t.id: t.name};
  } catch (_) {
    return null;
  }
}

/// Назначения сегодняшнего дня по посещениям — для строки «назначено
/// анализов» на плитках Регистратуры (только клиника с «Лабораторным
/// процессом» и право читать назначения; иначе провайдер не слушают).
///
/// autoDispose: живёт, пока открыт экран, и чужой клинике не достаётся.
final todayLabOrdersByVisitProvider =
    StreamProvider.autoDispose<Map<String, List<LabOrder>>>((ref) {
      return ref
          .watch(ordersRepositoryProvider)
          .watchForDay(OrdersRepository.todayIso())
          .map((list) {
            final out = <String, List<LabOrder>>{};
            for (final o in list) {
              final v = o.visitId;
              if (v == null) continue;
              (out[v] ??= <LabOrder>[]).add(o);
            }
            return out;
          });
    });

/// Слушать ли назначения дня на плитках Регистратуры.
bool receptionShowsLabOrders({
  required bool labOn,
  required bool ordersModuleOn,
  required bool canReadOrders,
}) => labOn && ordersModuleOn && canReadOrders;

/// Строка для плитки посещения [visitId] по состоянию [byVisit]; `null` —
/// строки нет (клиника без модуля).
String? receptionLabOrdersLine(
  AsyncValue<Map<String, List<LabOrder>>>? byVisit,
  String visitId,
) {
  if (byVisit == null) return null;
  final map = byVisit.valueOrNull;
  if (map != null) {
    return visitLabOrdersLine(map[visitId] ?? const <LabOrder>[]);
  }
  if (byVisit.hasError) return 'Назначения в лабораторию не прочитаны';
  return 'Назначения в лабораторию: загрузка…';
}
