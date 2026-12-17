import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/reason_dialog.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../lab_refs/data/analysis_type_versions_repository.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../data/analysis_types_repository.dart';
import '../domain/analysis_type.dart';
import '../domain/template_status.dart';
import 'lab_blank_seed_dialog.dart';
import 'panel_template_editor.dart';

/// Подпись пустого справочника в клинике с «Лабораторным процессом».
const String kLabCatalogEmpty = 'Справочник анализов не заполнен';

/// Экран «Виды анализов» — управление справочником лабораторных исследований
/// (коллекция `analysis_types`). Определяет, как модуль «Анализы» вводит и
/// трактует результат: качественный (выбор из вариантов) или количественный
/// (число + единица и референсные границы). Доступ — у кого есть право
/// `catalog.manage` (Ресепшен / супер-админ).
///
/// Фаза 2 «Ибн Сина». Панель («бланк») правится в редакторе шаблона
/// ([openPanelTemplateEditor]): строки, разделы, вид значения, нормы по полу
/// и возрасту. В клинике с модулем «Лабораторный процесс» дополнительно:
///  * у каждого вида — состояние норм («черновик, нормы не утверждены» /
///    «утверждена версия N» / «черновик изменён после версии N»);
///  * кнопка «Заполнить черновики бланков лаборатории» (шесть бумажных
///    бланков без норм) ВМЕСТО «Заполнить из стандартного списка»: нормы
///    стандартного списка взяты из кода (`cbc_panel.dart`) и с бумагой
///    лаборатории расходятся (PLAN §2.5).
/// Без модуля («Цадмир») экран прежний: те же виды, то же окно одиночного
/// вида, та же кнопка стандартного списка.
class AnalysisTypesScreen extends ConsumerWidget {
  const AnalysisTypesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    final canManage = user?.can('catalog.manage') ?? false;
    if (!canManage) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Виды анализов')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав для управления справочником анализов.',
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }

    final types = ref.watch(analysisTypesProvider);
    // Ворота «Лабораторного процесса» закрыты, пока документ клиники
    // неизвестен (labWorkflowEnabled). Но кнопка стандартного списка — это
    // ОБРАТНАЯ сторона тех же ворот: пока не знаем, лабораторная ли это
    // клиника, нельзя предлагать и её — иначе у «Ибн Сина» в первые секунды
    // после входа нормы из кода записались бы в справочник одним нажатием.
    final lab = ref.watch(labWorkflowOnProvider);
    // Простой режим («Бланк без утверждения»): наполнение — бланками
    // лаборатории, как у «Лабораторного процесса», а не гепатологическим
    // списком «Цадмир»; утверждения норм нет.
    final simple = !lab && ref.watch(labBlankSimpleProvider);
    final clinicAsync = ref.watch(currentClinicProvider);
    // Документа нет (`null`) — тоже «неизвестно»: currentClinicProvider
    // отвечает null и офлайн с пустым кэшем, и тогда на новом устройстве
    // «Ибн Сина» получила бы кнопку норм из кода. Кнопка живёт только в
    // пустом справочнике, а у «Цадмир» он не пуст — её экран не меняется.
    final clinicKnown =
        clinicAsync.hasValue &&
        clinicAsync.value != null &&
        clinicAsync.value!.id == ClinicScope.current;
    final clinicMissing = clinicAsync.hasValue && clinicAsync.value == null;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Виды анализов'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => _refresh(ref),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context, ref, null),
        icon: const Icon(Icons.add),
        label: const Text('Вид анализа'),
      ),
      body: SafeArea(
        child: AsyncValueWidget<List<AnalysisType>>(
          value: types,
          onRetry: () => _refresh(ref),
          builder: (items) {
            if (items.isEmpty) {
              if (lab || simple) {
                return _LabEmptyState(
                  simple: simple,
                  onSeed: () => simple
                      ? _seedSimple(context, ref)
                      : _seedLab(context, ref, items),
                );
              }
              if (!clinicKnown) {
                return _ClinicLoadingState(
                  failed:
                      (clinicAsync.hasError && !clinicAsync.isLoading) ||
                      clinicMissing,
                );
              }
              return _EmptyState(onSeed: () => _seed(context, ref));
            }
            // Архивные — отдельно и внизу: в выбор при вводе они не попадают,
            // но остаются в справочнике, потому что по ним старые результаты
            // находят единицу, норму и флаг.
            final live = items.where((t) => !t.archived).toList();
            final archived = items.where((t) => t.archived).toList();
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (lab || simple)
                          _LabBanner(
                            simple: simple,
                            onSeed: () => simple
                                ? _seedSimple(context, ref)
                                : _seedLab(context, ref, items),
                          ),
                        for (final t in live)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _TypeCard(
                              type: t,
                              lab: lab,
                              onTap: () => _edit(context, ref, t),
                              onActive: (v) => _setActive(context, ref, t, v),
                              onArchive: () => _archive(context, ref, t),
                              onRestore: () => _restore(context, ref, t),
                            ),
                          ),
                        if (archived.isNotEmpty) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
                            child: Text(
                              'Архив · ${archived.length}. При вводе не '
                              'предлагаются; старые результаты по ним '
                              'читаются как прежде.',
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: AppColors.sub,
                              ),
                            ),
                          ),
                          for (final t in archived)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: _TypeCard(
                                type: t,
                                lab: lab,
                                onTap: () => _edit(context, ref, t),
                                onActive: (v) => _setActive(context, ref, t, v),
                                onArchive: () => _archive(context, ref, t),
                                onRestore: () => _restore(context, ref, t),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _refresh(WidgetRef ref) {
    ref.invalidate(analysisTypesProvider);
    ref.invalidate(activeAnalysisTypesProvider);
  }

  /// Правка или создание вида.
  ///
  /// Панель открывается в редакторе шаблона бланка: раньше её открывало
  /// окно одиночного вида, показывало единицу и норму, которых у панели нет,
  /// а при сохранении стирало их — показатели же поправить было негде. Новый
  /// вид начинается с окна одиночного вида; выбор «Панель показателей»
  /// ведёт дальше, в редактор, а не создаёт пустую панель, как раньше.
  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    AnalysisType? existing,
  ) async {
    final lab = ref.read(labWorkflowOnProvider);
    // Простой режим («Бланк без утверждения»): поля бланка (шапка, подписи,
    // разделы) в редакторе панели видны — бланк печатается настоящим, — но
    // без утверждения норм.
    final simple = ref.read(labBlankSimpleProvider);
    final all =
        ref.read(analysisTypesProvider).valueOrNull ?? const <AnalysisType>[];
    if (existing != null && existing.isPanel) {
      final saved = await openPanelTemplateEditor(
        context,
        existing: existing,
        lab: lab || simple,
        normsNote: lab,
        allTypes: all,
      );
      if (saved && context.mounted) {
        _refresh(ref);
        _snack(context, 'Изменения сохранены');
      }
      return;
    }
    final result = await showDialog<Object>(
      context: context,
      builder: (_) => _TypeDialog(existing: existing, lab: lab),
    );
    if (!context.mounted) return;
    if (result is _PanelNext) {
      final saved = await openPanelTemplateEditor(
        context,
        initialName: result.name,
        lab: lab || simple,
        normsNote: lab,
        allTypes: all,
      );
      if (saved && context.mounted) {
        _refresh(ref);
        _snack(context, 'Панель добавлена');
      }
      return;
    }
    if (result == true) {
      _refresh(ref);
      _snack(
        context,
        existing == null ? 'Вид анализа добавлен' : 'Изменения сохранены',
      );
    }
  }

  /// «Заполнить черновики бланков лаборатории» — только в клинике с
  /// «Лабораторным процессом». Пишется только то, что отмечено в диалоге.
  /// Простой режим: бланки клиники и анализы прайса — сразу с нормами
  /// бумажных бланков; видам без норм нормы дописываются.
  Future<void> _seedSimple(BuildContext context, WidgetRef ref) async {
    try {
      final r = await ref
          .read(analysisTypesRepositoryProvider)
          .seedLabSimpleCatalog();
      if (!context.mounted) return;
      _refresh(ref);
      final parts = <String>[
        if (r.added.isNotEmpty) 'Заведено видов: ${r.added.length}',
        if (r.normsFilled.isNotEmpty)
          'нормы с бланков дописаны: ${r.normsFilled.join(', ')}',
        if (r.skipped.isNotEmpty)
          'уже есть в справочнике (не заведены): ${r.skipped.join(', ')}',
      ];
      _snack(
        context,
        parts.isEmpty ? 'Справочник уже заполнен' : parts.join('; '),
      );
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  Future<void> _seedLab(
    BuildContext context,
    WidgetRef ref,
    List<AnalysisType> existing,
  ) async {
    final chosen = await showLabBlankSeedDialog(
      context,
      existing: existing,
      clinicId: ClinicScope.current,
    );
    if (chosen == null || chosen.isEmpty || !context.mounted) return;
    try {
      final r = await ref
          .read(analysisTypesRepositoryProvider)
          .seedLabBlankDrafts(chosen);
      if (!context.mounted) return;
      _refresh(ref);
      final parts = <String>[
        if (r.added.isNotEmpty) 'Заведено черновиков: ${r.added.length}',
        if (r.skipped.isNotEmpty)
          'уже были в справочнике: ${r.skipped.join(', ')}',
      ];
      _snack(context, parts.isEmpty ? 'Ничего не заведено' : parts.join('; '));
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  Future<void> _setActive(
    BuildContext context,
    WidgetRef ref,
    AnalysisType t,
    bool active,
  ) async {
    try {
      await ref.read(analysisTypesRepositoryProvider).setActive(t.id, active);
      if (context.mounted) _refresh(ref);
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  /// «В архив» вместо «Удалить» (фаза 0 «Ибн Сина»).
  ///
  /// Раньше вид удалялся, и у его старых результатов пропадали единица,
  /// норма и флаг: результат связан с видом по названию. Удаление теперь
  /// запрещено правилами, а архив требует причину — она уходит в журнал.
  Future<void> _archive(
    BuildContext context,
    WidgetRef ref,
    AnalysisType t,
  ) async {
    final reason = await askReason(
      context,
      title: 'Вид анализа «${t.name}» — в архив',
      message:
          'Вид перестанет предлагаться при вводе результата. Уже сохранённые '
          'результаты этого вида не изменятся и по-прежнему покажут норму и '
          'флаг. Вернуть вид можно в любой момент.',
      hint: 'дубликат, больше не делаем…',
      confirmText: 'В архив',
      minLength: 3,
    );
    if (reason == null) return;
    try {
      await ref
          .read(analysisTypesRepositoryProvider)
          .archive(t.id, name: t.name, reason: reason);
      if (context.mounted) {
        _refresh(ref);
        _snack(context, 'Вид анализа отправлен в архив');
      }
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  Future<void> _restore(
    BuildContext context,
    WidgetRef ref,
    AnalysisType t,
  ) async {
    // Раньше окно подтверждения возврата несло красную кнопку «Удалить» —
    // подпись по умолчанию confirmDialog: сотрудник, возвращающий вид,
    // видел предложение удалить его.
    final ok = await confirmDialog(
      context,
      title: 'Вернуть вид из архива?',
      message: 'Вид «${t.name}» снова будет предлагаться при вводе результата.',
      confirmLabel: 'Вернуть',
      danger: false,
    );
    if (!ok) return;
    try {
      await ref
          .read(analysisTypesRepositoryProvider)
          .restore(t.id, name: t.name);
      if (context.mounted) {
        _refresh(ref);
        _snack(context, 'Вид анализа возвращён из архива');
      }
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  Future<void> _seed(BuildContext context, WidgetRef ref) async {
    try {
      final n = await ref.read(analysisTypesRepositoryProvider).seedDefaults();
      if (context.mounted) {
        _refresh(ref);
        _snack(context, 'Добавлено видов анализов: $n');
      }
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  void _snack(BuildContext context, String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? AppColors.red : null,
      ),
    );
  }
}

/// Пустое состояние справочника: подсказка + кнопка первичного наполнения из
/// стандартного списка видов анализов.
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onSeed});

  final VoidCallback onSeed;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.science_outlined,
              size: 44,
              color: AppColors.muted,
            ),
            const SizedBox(height: 12),
            const Text(
              'Справочник пуст',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Добавьте виды анализов вручную кнопкой «Вид анализа» '
              'или заполните справочник стандартным списком.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.sub),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: 300,
              child: GradientButton(
                label: 'Заполнить из стандартного списка',
                icon: Icons.playlist_add,
                onPressed: onSeed,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Клиника с «Лабораторным процессом» и пустым справочником: стандартного
/// списка с нормами из кода нет — только черновики бумажных бланков.
class _LabEmptyState extends StatelessWidget {
  const _LabEmptyState({required this.onSeed, this.simple = false});

  final VoidCallback onSeed;

  /// Простой режим: нормы без утверждения.
  final bool simple;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.science_outlined,
              size: 44,
              color: AppColors.muted,
            ),
            const SizedBox(height: 12),
            const Text(
              kLabCatalogEmpty,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              simple
                  ? 'Заведите бланки лаборатории (без норм) или добавьте вид '
                        'вручную кнопкой «Вид анализа». Нормы впишите в бланк '
                        '— они печатаются сразу, без утверждения.'
                  : 'Заведите бланки лаборатории черновиками (без норм) или '
                        'добавьте вид вручную кнопкой «Вид анализа». Нормы '
                        'действуют только после утверждения версии '
                        'заведующим лабораторией.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.sub),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: 340,
              child: GradientButton(
                label: simple ? kLabSimpleSeedLabel : kLabBlankSeedLabel,
                icon: Icons.playlist_add,
                onPressed: onSeed,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Документ клиники ещё не загружен: неизвестно, лабораторная ли это
/// клиника, — ни одна кнопка наполнения не предлагается (см. сборку экрана).
class _ClinicLoadingState extends StatelessWidget {
  const _ClinicLoadingState({required this.failed});

  /// Документ клиники не прочитался (а не «ещё грузится»).
  final bool failed;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Text(
          failed
              ? 'Справочник пуст. Настройки клиники не загрузились — какое '
                    'наполнение ей подходит, неизвестно, поэтому кнопки '
                    'наполнения скрыты. Добавьте вид вручную или обновите '
                    'страницу.'
              : 'Справочник пуст. Загружаем настройки клиники, чтобы '
                    'предложить подходящее наполнение…',
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.sub),
        ),
      ),
    );
  }
}

/// Кнопка наполнения в простом режиме.
const String kLabSimpleSeedLabel = 'Заполнить справочник: бланки, прайс, нормы';

/// Полоса над списком в клинике с «Лабораторным процессом».
class _LabBanner extends StatelessWidget {
  const _LabBanner({required this.onSeed, this.simple = false});

  final VoidCallback onSeed;

  /// Простой режим: нормы без утверждения.
  final bool simple;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.amberBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: AppColors.amber.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            simple
                ? 'Нормы и флаг «вне нормы» берутся из справочника — '
                      'утверждения нет («Бланк без утверждения»). Правка вида '
                      'сразу меняет бланк. Кнопка ниже заводит анализы прайса '
                      'и нормы с бумажных бланков.'
                : 'Нормы и флаг «вне нормы» действуют только из версии, '
                      'которую утвердил заведующий лабораторией. Правка вида '
                      'меняет черновик.',
            style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: onSeed,
            icon: const Icon(Icons.playlist_add, size: 18),
            label: Text(simple ? kLabSimpleSeedLabel : kLabBlankSeedLabel),
          ),
        ],
      ),
    );
  }
}

/// Состояние норм вида в клинике с «Лабораторным процессом».
class _VersionStatusLine extends ConsumerWidget {
  const _VersionStatusLine(this.type);

  final AnalysisType type;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final TemplateVersionStatus status;
    if (type.currentVersion == null) {
      status = templateVersionStatus(type);
    } else {
      final v = ref.watch(currentApprovedVersionProvider(type.id));
      final version = v.valueOrNull;
      // Снимок другой версии (новую уже утвердили, а список видов ещё
      // старый) с черновиком не сверяем: это сверка не с той версией.
      final sameVersion = version?.version == type.currentVersion;
      status = templateVersionStatus(
        type,
        snapshot: sameVersion ? version!.snapshot : null,
        loading: v.isLoading && !v.hasValue,
        failed: v.hasError,
      );
    }
    final color = switch (status.state) {
      TemplateVersionState.approved => AppColors.green,
      TemplateVersionState.checking => AppColors.sub,
      _ => AppColors.amber,
    };
    return Text(
      status.text,
      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
    );
  }
}

/// Карточка вида анализа в списке: название, вид результата, единица/референс или
/// варианты, переключатель активности и меню (изменить, в архив / из архива).
class _TypeCard extends StatelessWidget {
  const _TypeCard({
    required this.type,
    required this.lab,
    required this.onTap,
    required this.onActive,
    required this.onArchive,
    required this.onRestore,
  });

  final AnalysisType type;

  /// Клиника с «Лабораторным процессом»: показывать состояние норм.
  final bool lab;
  final VoidCallback onTap;
  final ValueChanged<bool> onActive;
  final VoidCallback onArchive;
  final VoidCallback onRestore;

  /// Вторая строка карточки: вид результата + детали (референс/единица/варианты).
  String get _subtitle {
    final parts = <String>[type.resultTypeLabel];
    if (type.isQuantitative) {
      if (type.unit != null) parts.add('ед.: ${type.unit}');
      if (type.refLow != null || type.refHigh != null) {
        final low = type.refLow == null ? '—' : _num(type.refLow!);
        final high = type.refHigh == null ? '—' : _num(type.refHigh!);
        parts.add('норма: $low…$high');
      }
    } else if (type.isPanel) {
      parts.add(
        type.components.isEmpty
            ? 'показателей нет'
            : 'показателей: ${type.components.length}',
      );
    } else if (type.options.isNotEmpty) {
      parts.add(type.options.join(' / '));
    }
    return parts.join('  ·  ');
  }

  static String _num(num v) {
    final s = v.toString();
    return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
  }

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(14),
      onTap: onTap,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        type.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                    ),
                    if (type.archived) ...[
                      const SizedBox(width: 8),
                      const StatusBadge('В архиве', kind: BadgeKind.neutral),
                    ] else if (!type.active) ...[
                      const SizedBox(width: 8),
                      const StatusBadge('Отключён', kind: BadgeKind.neutral),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  _subtitle,
                  style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
                if (lab) ...[
                  const SizedBox(height: 3),
                  _VersionStatusLine(type),
                ],
                if (type.archived) ...[
                  const SizedBox(height: 3),
                  Text(
                    type.archiveReason == null
                        ? 'Причина архивации не записана'
                        : 'Причина: ${type.archiveReason}',
                    style: const TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          // У архивного вида переключатель неактивен: вернуть его в выбор —
          // это «Вернуть из архива», а не тумблер, иначе архив снимался бы
          // одним касанием без следа причины.
          Switch(
            value: type.active,
            onChanged: type.archived ? null : onActive,
          ),
          PopupMenuButton<String>(
            tooltip: 'Действия',
            icon: const Icon(Icons.more_vert, size: 18, color: AppColors.sub),
            padding: EdgeInsets.zero,
            onSelected: (v) {
              if (v == 'edit') onTap();
              if (v == 'archive') onArchive();
              if (v == 'restore') onRestore();
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'edit',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.edit_outlined),
                  title: Text('Изменить'),
                ),
              ),
              if (type.archived)
                const PopupMenuItem(
                  value: 'restore',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.unarchive_outlined),
                    title: Text('Вернуть из архива'),
                  ),
                )
              else
                const PopupMenuItem(
                  value: 'archive',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.archive_outlined),
                    title: Text('В архив'),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Диалог добавления/правки вида анализа. Возвращает `true`, если сохранено.
///
/// Поля зависят от выбранного вида результата: для качественного — редактируемый
/// список вариантов; для количественного — единица + референс (нижняя/верхняя
/// граница нормы).
class _TypeDialog extends ConsumerStatefulWidget {
  const _TypeDialog({this.existing, this.lab = false});

  final AnalysisType? existing;

  /// Клиника с «Лабораторным процессом»: нормы — черновые, это сказано.
  final bool lab;

  @override
  ConsumerState<_TypeDialog> createState() => _TypeDialogState();
}

class _TypeDialogState extends ConsumerState<_TypeDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _unit;
  late final TextEditingController _refLow;
  late final TextEditingController _refHigh;
  late List<TextEditingController> _options;
  late String _resultType;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: e?.name ?? '');
    _unit = TextEditingController(text: e?.unit ?? '');
    _refLow = TextEditingController(
      text: e?.refLow == null ? '' : _num(e!.refLow!),
    );
    _refHigh = TextEditingController(
      text: e?.refHigh == null ? '' : _num(e!.refHigh!),
    );
    _resultType = e?.resultType ?? kResultQuantitative;
    // Для качественного типа — существующие варианты, иначе значения по умолчанию.
    final opts = (e != null && e.isQualitative && e.options.isNotEmpty)
        ? e.options
        : kDefaultQualitativeOptions;
    _options = [for (final o in opts) TextEditingController(text: o)];
  }

  static String _num(num v) {
    final s = v.toString();
    return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
  }

  @override
  void dispose() {
    _name.dispose();
    _unit.dispose();
    _refLow.dispose();
    _refHigh.dispose();
    for (final c in _options) {
      c.dispose();
    }
    super.dispose();
  }

  void _addOption() => setState(() => _options.add(TextEditingController()));

  void _removeOption(int i) {
    if (_options.length <= 1) return;
    setState(() => _options.removeAt(i).dispose());
  }

  static num? _parseNum(String raw) {
    final t = raw.trim().replaceAll(',', '.');
    return t.isEmpty ? null : num.tryParse(t);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    final name = _name.text.trim();
    // Новая панель собирается в редакторе шаблона: раньше здесь сразу
    // писалась ПУСТАЯ панель — без единого показателя, ввести в неё было
    // нечего.
    if (_resultType == kResultPanel) {
      Navigator.of(context).pop(_PanelNext(name));
      return;
    }
    List<String> options = const <String>[];
    String? unit;
    num? refLow;
    num? refHigh;

    if (_resultType == kResultQualitative) {
      options = _options
          .map((c) => c.text.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (options.isEmpty) {
        setState(() => _error = 'Добавьте хотя бы один вариант ответа');
        return;
      }
    } else {
      unit = _unit.text.trim().isEmpty ? null : _unit.text.trim();
      refLow = _parseNum(_refLow.text);
      refHigh = _parseNum(_refHigh.text);
      if (refLow != null && refHigh != null && refLow > refHigh) {
        setState(() => _error = 'Нижняя граница не может быть больше верхней');
        return;
      }
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(analysisTypesRepositoryProvider);
    try {
      if (widget.existing == null) {
        await repo.add(
          name: name,
          resultType: _resultType,
          options: options,
          unit: unit,
          refLow: refLow,
          refHigh: refHigh,
        );
      } else {
        await repo.update(
          widget.existing!.id,
          name: name,
          resultType: _resultType,
          options: options,
          unit: unit,
          refLow: refLow,
          refHigh: refHigh,
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.existing == null ? 'Новый вид анализа' : 'Правка вида анализа',
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _name,
                  textCapitalization: TextCapitalization.sentences,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Название',
                    isDense: true,
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty)
                      ? 'Обязательное поле'
                      : null,
                ),
                if (renameChangesLegacyLookup(widget.existing, _name.text)) ...[
                  const SizedBox(height: 6),
                  const Text(
                    kRenameWarning,
                    style: TextStyle(fontSize: 11.5, color: AppColors.amber),
                  ),
                ],
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _resultType,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Вид результата',
                    isDense: true,
                  ),
                  // Существующий одиночный вид в панель не превращается: у
                  // него уже могут быть результаты, а панель без показателей
                  // была бы пустой. Новую панель заводят новым видом.
                  items: [
                    for (final entry in kResultTypeLabels.entries)
                      if (widget.existing == null || entry.key != kResultPanel)
                        DropdownMenuItem(
                          value: entry.key,
                          child: Text(entry.value),
                        ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _resultType = v);
                  },
                ),
                const SizedBox(height: 12),
                if (_resultType == kResultQualitative)
                  _optionsEditor()
                else if (_resultType == kResultPanel)
                  const Text(
                    'Показатели панели, их единицы и нормы задаются на '
                    'следующем шаге — в редакторе бланка.',
                    style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                  )
                else
                  _quantEditor(),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  _resultType == kResultPanel
                      ? 'Далее: показатели'
                      : 'Сохранить',
                ),
        ),
      ],
    );
  }

  /// Редактор вариантов качественного результата (добавление/удаление строк).
  Widget _optionsEditor() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Align(
          alignment: Alignment.centerLeft,
          child: Text(
            'Варианты ответа',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AppColors.sub,
            ),
          ),
        ),
        const SizedBox(height: 6),
        for (int i = 0; i < _options.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _options[i],
                    decoration: InputDecoration(
                      labelText: 'Вариант ${i + 1}',
                      isDense: true,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Убрать',
                  icon: const Icon(Icons.remove_circle_outline, size: 20),
                  color: AppColors.red,
                  onPressed: _options.length <= 1
                      ? null
                      : () => _removeOption(i),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _addOption,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Добавить вариант'),
          ),
        ),
      ],
    );
  }

  /// Поля количественного результата: единица + референсные границы.
  Widget _quantEditor() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextFormField(
          controller: _unit,
          decoration: const InputDecoration(
            labelText: 'Единица измерения',
            hintText: 'например Ед/л, ммоль/л (необязательно)',
            isDense: true,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextFormField(
                controller: _refLow,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                ],
                decoration: const InputDecoration(
                  labelText: 'Норма от',
                  hintText: 'необязательно',
                  isDense: true,
                ),
                validator: _refValidator,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextFormField(
                controller: _refHigh,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                ],
                decoration: const InputDecoration(
                  labelText: 'Норма до',
                  hintText: 'необязательно',
                  isDense: true,
                ),
                validator: _refValidator,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          'Границы нормы задаются по протоколу лаборатории. Оставьте пустыми, '
          'если референс не применяется.',
          style: TextStyle(fontSize: 11.5, color: AppColors.muted),
        ),
        if (widget.lab) ...[
          const SizedBox(height: 4),
          const Text(
            'Это черновая норма: флаг «вне нормы» ставится только по версии, '
            'которую утвердил заведующий лабораторией.',
            style: TextStyle(fontSize: 11.5, color: AppColors.amber),
          ),
        ],
      ],
    );
  }

  /// Валидатор референсной границы: пусто допустимо, иначе — корректное число.
  String? _refValidator(String? v) {
    final t = (v ?? '').trim();
    if (t.isEmpty) return null;
    return _parseNum(t) == null ? 'Число' : null;
  }
}

/// Ответ окна нового вида «дальше — в редактор панели» с введённым
/// названием.
class _PanelNext {
  const _PanelNext(this.name);

  final String name;
}
