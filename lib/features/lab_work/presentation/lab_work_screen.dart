import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/role_catalog.dart' show hasExplicitPermission;
import '../../../core/theme/app_colors.dart';
import '../../analyses/presentation/approval_worklist.dart';
import '../../analyses/presentation/lab_result_entry.dart';
import '../../analyses/presentation/lab_results_tab.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../lab_docs/presentation/issued_documents_tab.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import 'lab_collection_tab.dart';
import 'lab_search_dialog.dart';

/// Вкладка экрана «Лаборатория» и кому она видна.
class LabWorkTab {
  const LabWorkTab(this.label, this.builder);

  final String label;
  final Widget Function() builder;
}

/// Вкладки «Лаборатории» для сотрудника [user] (контракт P6).
///
/// Вкладка видна только тому, кто может в ней работать: пустая вкладка «нет
/// прав» — та же мёртвая кнопка. «Утверждение» — по ЯВНЫМ правам проверки
/// и утверждения ([hasExplicitPermission]): супер-админ без кода её не
/// видит, как и правила не дают ему утверждать.
List<LabWorkTab> labWorkTabsFor(AuthUser? user) {
  bool can(String p) => user?.can(p) ?? false;
  final results = can('analyses.read') || can('analyses.write');
  return <LabWorkTab>[
    if (can('orders.read'))
      LabWorkTab('Взятие материала', () => const LabCollectionTab()),
    if (results) LabWorkTab('Результаты', () => const LabResultsTab()),
    if (hasExplicitPermission(user, 'analyses.verify') ||
        hasExplicitPermission(user, 'analyses.approve'))
      LabWorkTab('Утверждение', () => const ApprovalWorklist()),
    if (results)
      LabWorkTab('Выданные бланки', () => const IssuedDocumentsTab()),
  ];
}

/// «Лаборатория» (`/lab`) — рабочее место лаборатории клиники с модулем
/// «Лабораторный процесс» (фаза 3 «Ибн Сина»): взятие материала с номером
/// исследования, результаты, утверждение и выданные бланки — одним экраном
/// по ходу исследования.
///
/// Пункт меню и маршрут закрыты, пока модуль неизвестен
/// (`kModulesClosedWhileUnknown`), — у «Цадмир (основная)» экран не
/// появляется. Экран сверяет ворота и сам: прямая ссылка в клинике без
/// модуля говорит словами, а не открывает пустые вкладки.
class LabWorkScreen extends ConsumerWidget {
  const LabWorkScreen({super.key});

  static const String title = 'Лаборатория';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(labWorkflowStateProvider);
    final user = ref.watch(authControllerProvider).user;
    if (state != LabWorkflowState.on) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text(title)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              state == LabWorkflowState.unknown
                  ? 'Настройки клиники загружаются…'
                  : 'Раздел работает только в клинике с модулем «Лабораторный '
                        'процесс». Анализы этой клиники — в разделе «Анализы».',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }
    final tabs = labWorkTabsFor(user);
    if (tabs.isEmpty) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text(title)),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Нет прав на работу лаборатории (назначения или анализы).',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }
    return DefaultTabController(
      length: tabs.length,
      child: Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(
          title: const Text(title),
          actions: [
            if (user?.can('orders.read') ?? false)
              IconButton(
                key: const Key('lab-search'),
                tooltip: 'Найти по номеру исследования или коду пробирки',
                icon: const Icon(Icons.qr_code_scanner, size: 20),
                onPressed: () async {
                  final o = await showLabSearchDialog(context);
                  if (o != null && context.mounted) {
                    openLabResultEntry(context, ref, order: o);
                  }
                },
              ),
          ],
          bottom: TabBar(
            isScrollable: true,
            tabs: [for (final t in tabs) Tab(text: t.label)],
          ),
        ),
        body: TabBarView(children: [for (final t in tabs) t.builder()]),
      ),
    );
  }
}
