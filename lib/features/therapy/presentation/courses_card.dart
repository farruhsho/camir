import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart' show kModTherapy;
import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/courses_repository.dart';
import '../domain/treatment_course.dart';

/// Секция «Курсы терапии» в карте пациента.
///
/// Главное здесь — контрольные точки, и особенно SVR12: пациент допивает
/// таблетки, чувствует себя хорошо и перестаёт ходить, а без ПЦР через 12
/// недель после окончания врач не имеет права назвать его излеченным.
class CoursesCard extends ConsumerWidget {
  const CoursesCard({
    super.key,
    required this.patientId,
    required this.patientName,
    this.mrn,
  });

  final String patientId;
  final String patientName;
  final String? mrn;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Модуль «Противовирусная терапия» не подключён клинике — карточки нет и
    // курсы не запрашиваются: коллекцию тогда закрывают правила, и вместо
    // «функции нет в тарифе» врач увидел бы ошибку доступа.
    if (!ref.watch(moduleOnProvider(kModTherapy))) {
      return const SizedBox.shrink();
    }
    final user = ref.watch(authControllerProvider).user;
    // Диагноз, генотип и схема лечения — медицинская часть карты, и закрыта
    // она тем же правом, что врачебные приёмы. Под `patients.read` её видели
    // кассир, регистратор, медсестра и лаборант.
    if (!(user?.can('encounters.read') ?? false)) {
      return const SizedBox.shrink();
    }
    final canWrite = user?.can('encounters.write') ?? false;
    final async = ref.watch(patientCoursesProvider(patientId));

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.medication_outlined,
                  size: 18,
                  color: AppColors.accent,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Курсы терапии',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                ),
                if (canWrite)
                  TextButton.icon(
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Назначить'),
                    onPressed: () => _add(context, ref),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            async.when(
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
              error: (e, _) => Text(
                friendlyError(e),
                style: const TextStyle(fontSize: 12, color: AppColors.red),
              ),
              data: (items) => items.isEmpty
                  ? const Text(
                      'курсов нет',
                      style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final c in items)
                          _course(context, ref, c, canWrite),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _course(
    BuildContext context,
    WidgetRef ref,
    TreatmentCourse c,
    bool canWrite,
  ) {
    final points = coursePoints(c);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.line2,
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    c.regimen,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                ),
                StatusBadge(c.statusLabel, kind: _kindOf(c)),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                Pill(label: '${c.weeks} нед.'),
                Pill(label: 'с ${_dmy(c.startIso)}'),
                // Сдвиг плана виден на карточке: по разнице между плановым
                // и фактическим окончанием врач понимает, почему контроль
                // SVR12 назначен позже, чем он ожидал.
                Pill(
                  label: c.endShifted
                      ? 'факт. по ${_dmy(c.endIso)}'
                      : 'по ${_dmy(c.endIso)}',
                ),
                if (c.genotype != null) Pill(label: 'генотип ${c.genotype}'),
              ],
            ),
            if (c.isStopped) ...[
              const SizedBox(height: 6),
              Text(
                'Прерван: ${c.stopReason ?? '—'}. Контрольные точки не '
                'применяются — терапия не доведена до конца.',
                style: const TextStyle(fontSize: 11.5, color: AppColors.amber),
              ),
            ],
            if (points.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final p in points)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        p.kind == kPointSvr12
                            ? Icons.verified_outlined
                            : Icons.circle_outlined,
                        size: 14,
                        color: p.kind == kPointSvr12
                            ? AppColors.green
                            : AppColors.sub,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${p.label} · ${_dmy(p.dueIso)}\n${p.why}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.sub,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              // Пока курс не завершён, SVR12 не показывается вовсе — его дата
              // отсчитывается от ФАКТИЧЕСКОГО окончания терапии.
              if (!c.isCompleted)
                const Text(
                  'SVR12 появится после отметки «Завершён».',
                  style: TextStyle(fontSize: 11, color: AppColors.muted),
                ),
            ],
            if (canWrite && !c.isCompleted && !c.isStopped) ...[
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => _stop(context, ref, c),
                    style: TextButton.styleFrom(foregroundColor: AppColors.red),
                    child: const Text('Прервать'),
                  ),
                  const SizedBox(width: 8),
                  if (c.status == kCourseePlanned)
                    FilledButton(
                      onPressed: () => _move(context, ref, c, kCourseActive),
                      child: const Text('Начат'),
                    )
                  else
                    FilledButton(
                      onPressed: () => _move(context, ref, c, kCourseCompleted),
                      child: const Text('Завершён'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  BadgeKind _kindOf(TreatmentCourse c) => switch (c.status) {
    kCourseActive => BadgeKind.info,
    kCourseCompleted => BadgeKind.success,
    kCourseStopped => BadgeKind.danger,
    _ => BadgeKind.warning,
  };

  /// Спрашивает дату последнего приёма препарата.
  ///
  /// По умолчанию — сегодня, но не раньше старта курса и не в будущем: дата
  /// окончания после сегодняшней означала бы, что курс ещё идёт, а до старта
  /// — что его не было.
  Future<String?> _askEndDate(BuildContext context, TreatmentCourse c) async {
    final now = DateTime.now();
    final start = DateTime.tryParse(c.startIso) ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: now.isBefore(start) ? start : now,
      firstDate: start,
      lastDate: now,
      helpText: 'Последний день приёма препарата',
      confirmText: 'Готово',
      cancelText: 'Отмена',
    );
    if (picked == null) return null;
    return '${picked.year.toString().padLeft(4, '0')}-'
        '${picked.month.toString().padLeft(2, '0')}-'
        '${picked.day.toString().padLeft(2, '0')}';
  }

  static String _addDaysIso(String iso, int days) {
    final d = DateTime.parse(iso).add(Duration(days: days));
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  Future<void> _move(
    BuildContext context,
    WidgetRef ref,
    TreatmentCourse c,
    String next,
  ) async {
    final messenger = ScaffoldMessenger.of(context);

    // При завершении спрашиваем ФАКТИЧЕСКУЮ дату последнего приёма препарата.
    // Раньше записывался день нажатия кнопки: курс, закрытый задним числом
    // (врач отметил через неделю), получал неверную дату окончания, и SVR12 —
    // контрольный ПЦР через 12 недель после окончания — съезжал вместе с ней.
    // Исправить эту дату потом было нечем.
    String? endIso;
    if (next == kCourseCompleted) {
      endIso = await _askEndDate(context, c);
      if (endIso == null || !context.mounted) return;
    }

    try {
      await ref
          .read(coursesRepositoryProvider)
          .setStatus(c, next, actualEndIso: endIso);
      ref.invalidate(patientCoursesProvider(patientId));
      // Дата SVR12 считается по ТОЙ дате окончания, что записана, а не по
      // старому объекту курса: раньше сообщение называло плановую дату, а в
      // базу уходила фактическая — врач запоминал не ту.
      final svr12 = endIso == null ? null : _addDaysIso(endIso, 12 * 7);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            next == kCourseCompleted
                ? 'Курс завершён ${_dmy(endIso!)} — контроль SVR12 '
                      '${_dmy(svr12!)}'
                : 'Курс начат',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  Future<void> _stop(
    BuildContext context,
    WidgetRef ref,
    TreatmentCourse c,
  ) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Прервать курс?'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Причина обязательна: прерывание меняет тактику лечения. '
                'Контрольные точки, включая SVR12, для прерванного курса не '
                'применяются.',
                style: TextStyle(fontSize: 13, color: AppColors.sub),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                maxLength: 160,
                decoration: const InputDecoration(
                  labelText: 'Причина',
                  hintText: 'непереносимость, отказ пациента…',
                  isDense: true,
                  counterText: '',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Прервать'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null || reason.isEmpty || !context.mounted) return;
    // Прерывание — тоже окончание терапии, и контроль считают от него.
    final endIso = await _askEndDate(context, c);
    if (endIso == null || !context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(coursesRepositoryProvider)
          .setStatus(
            c,
            kCourseStopped,
            stopReason: reason,
            actualEndIso: endIso,
          );
      ref.invalidate(patientCoursesProvider(patientId));
      messenger.showSnackBar(const SnackBar(content: Text('Курс прерван')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final result =
        await showDialog<({String regimen, int weeks, String start})>(
          context: context,
          builder: (_) => const _NewCourseDialog(),
        );
    if (result == null || !context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final me = ref.read(authControllerProvider).user;
    try {
      await ref
          .read(coursesRepositoryProvider)
          .create(
            patientId: patientId,
            patientName: patientName,
            mrn: mrn,
            regimen: result.regimen,
            weeks: result.weeks,
            startIso: result.start,
            doctorName: me?.fullName,
          );
      ref.invalidate(patientCoursesProvider(patientId));
      messenger.showSnackBar(const SnackBar(content: Text('Курс назначен')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  static String _dmy(String iso) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
    return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
  }
}

class _NewCourseDialog extends StatefulWidget {
  const _NewCourseDialog();

  @override
  State<_NewCourseDialog> createState() => _NewCourseDialogState();
}

class _NewCourseDialogState extends State<_NewCourseDialog> {
  final _regimen = TextEditingController();
  int _weeks = 12;
  DateTime _start = DateTime.now();

  @override
  void dispose() {
    _regimen.dispose();
    super.dispose();
  }

  String get _startIso =>
      '${_start.year.toString().padLeft(4, '0')}-'
      '${_start.month.toString().padLeft(2, '0')}-'
      '${_start.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final error = validateCourse(
      regimen: _regimen.text,
      weeks: _weeks,
      startIso: _startIso,
    );
    return AlertDialog(
      title: const Text('Курс терапии'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _regimen,
              autofocus: true,
              minLines: 2,
              maxLines: 3,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Схема терапии',
                hintText: 'Софосбувир 400 мг + даклатасвир 60 мг, 1 р/сут',
              ),
            ),
            const SizedBox(height: 12),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Длительность',
                style: TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                for (final w in kCommonCourseWeeks)
                  ChoiceChip(
                    label: Text('$w нед.'),
                    selected: _weeks == w,
                    onSelected: (_) => setState(() => _weeks = w),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.calendar_today, size: 16),
              label: Text('Начало: ${CoursesCard._dmy(_startIso)}'),
              onPressed: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: _start,
                  firstDate: DateTime(2020),
                  lastDate: DateTime.now().add(const Duration(days: 365)),
                );
                if (picked != null) setState(() => _start = picked);
              },
            ),
            if (error != null) ...[
              const SizedBox(height: 10),
              Text(
                error,
                style: const TextStyle(fontSize: 12, color: AppColors.red),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: error != null
              ? null
              : () => Navigator.pop(context, (
                  regimen: _regimen.text.trim(),
                  weeks: _weeks,
                  start: _startIso,
                )),
          child: const Text('Назначить'),
        ),
      ],
    );
  }
}
