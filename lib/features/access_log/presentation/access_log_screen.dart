import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/patient_search.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../lab_docs/domain/lab_blank_snapshot.dart' show labDateTimeLabel;
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/staff_member.dart';
import '../data/access_log_repository.dart';
import '../domain/access_log_entry.dart';

/// Честный заголовок журнала: что он есть и чего НЕ даёт (PLAN §2.8).
const String kAccessLogHonestyText =
    'Журнал ведёт приложение: изменённый клиент его не пишет. Это след '
    'обычной работы, а не серверный аудит. Повторное открытие одной карты '
    'в течение минуты пишется один раз. Действия владельца платформы в этой '
    'клинике записываются тоже.';

/// Видит ли [user] журнал доступа: супер-админ клиники, держатель
/// `audit.read`, владелец платформы — ровно те, кому правила дают чтение.
bool canReadAccessLog(AuthUser? user) =>
    user != null && (user.can('audit.read') || user.isPlatformAdmin);

/// ФИО пациента по id — для строк журнала (запись хранит только id).
/// `null` — карта не найдена или не прочитана.
final _patientNameProvider = FutureProvider.autoDispose.family<String?, String>(
  (ref, id) async {
    final p = await ref.read(patientsRepositoryProvider).byId(id);
    final n = p.fullName.trim();
    return n.isEmpty ? null : n;
  },
);

/// Экран «Журнал доступа к медданным» (`/access-log`, модуль
/// «Лабораторный процесс»).
class AccessLogScreen extends ConsumerStatefulWidget {
  const AccessLogScreen({super.key});

  @override
  ConsumerState<AccessLogScreen> createState() => _AccessLogScreenState();
}

class _AccessLogScreenState extends ConsumerState<AccessLogScreen> {
  DateRange _range = DateRange.lastDays(7);
  Patient? _patient;
  String? _action;

  ({DateRange range, String? patientId}) get _key =>
      (range: _range, patientId: _patient?.id);

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final lab = ref.watch(labWorkflowStateProvider);
    Widget body;
    if (!canReadAccessLog(user)) {
      body = _message(
        'Журнал доступа к медданным видят супер-админ клиники и сотрудники с '
        'правом на просмотр журнала.',
      );
    } else if (lab == LabWorkflowState.unknown) {
      body = _message(
        'Настройки клиники загружаются — журнал появится, как только станет '
        'известно, ведётся ли он в этой клинике. Если это затянулось, '
        'обновите страницу.',
      );
    } else if (lab == LabWorkflowState.off) {
      body = _message(
        'Журнал доступа к медданным ведётся только в клинике с модулем '
        '«Лабораторный процесс».',
      );
    } else {
      body = _journal();
    }
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Журнал доступа к медданным'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(accessLogForPeriodProvider(_key)),
          ),
        ],
      ),
      body: SafeArea(child: body),
    );
  }

  Widget _message(String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(color: AppColors.sub),
      ),
    ),
  );

  Widget _journal() {
    final page = ref.watch(accessLogForPeriodProvider(_key));
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _filters(),
            Expanded(
              child: AsyncValueWidget<AccessLogPage>(
                value: page,
                onRetry: () => ref.invalidate(accessLogForPeriodProvider(_key)),
                builder: _list,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filters() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.blueBg,
            borderRadius: BorderRadius.circular(AppColors.rField),
          ),
          child: const Text(
            kAccessLogHonestyText,
            style: TextStyle(fontSize: 12, color: AppColors.ink),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final p in const <({String label, int days})>[
              (label: 'Сегодня', days: 1),
              (label: '7 дней', days: 7),
              (label: '30 дней', days: 30),
            ])
              ChoiceChip(
                label: Text(p.label),
                selected: _range == DateRange.lastDays(p.days),
                onSelected: (_) =>
                    setState(() => _range = DateRange.lastDays(p.days)),
              ),
            ActionChip(
              avatar: const Icon(Icons.date_range, size: 16),
              label: Text(_isPreset() ? 'Период…' : _range.label),
              onPressed: _pickRange,
            ),
            InputChip(
              avatar: const Icon(Icons.person_search_outlined, size: 16),
              label: Text(
                _patient == null ? 'Все пациенты' : _patient!.fullName,
              ),
              onPressed: _pickPatient,
              onDeleted: _patient == null
                  ? null
                  : () => setState(() => _patient = null),
            ),
            DropdownButton<String?>(
              value: _action,
              hint: const Text('Любое действие'),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Любое действие'),
                ),
                for (final a in kAccessActions)
                  DropdownMenuItem<String?>(
                    value: a,
                    child: Text(kAccessActionLabels[a]!),
                  ),
              ],
              onChanged: (v) => setState(() => _action = v),
            ),
          ],
        ),
      ],
    ),
  );

  bool _isPreset() =>
      _range == DateRange.lastDays(1) ||
      _range == DateRange.lastDays(7) ||
      _range == DateRange.lastDays(30);

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _range.from, end: _range.to),
      helpText: 'Период журнала',
      saveText: 'Выбрать',
    );
    if (picked == null || !mounted) return;
    setState(() => _range = DateRange(picked.start, picked.end));
  }

  Future<void> _pickPatient() async {
    final p = await pickPatient(context);
    if (p == null || !mounted) return;
    setState(() => _patient = p);
  }

  Widget _list(AccessLogPage page) {
    final entries = [
      for (final e in page.entries)
        if (_action == null || e.action == _action) e,
    ];
    final who = _patient == null ? '' : ' по пациенту ${_patient!.fullName}';
    if (entries.isEmpty) {
      return _message(
        accessLogEmptyText(
          rangeLabel: _range.label,
          who: who,
          actionLabel: _action == null
              ? null
              : (kAccessActionLabels[_action] ?? _action),
          read: page.entries.length,
          truncated: page.truncated,
        ),
      );
    }
    // Имена сотрудников — из справочника специалистов (его читают супер,
    // директор, ресепшен); нет в нём — «не найден», а не пустая строка.
    final staff = ref.watch(specialistsProvider).valueOrNull;
    final names = <String, String>{
      for (final s in staff ?? const <StaffMember>[]) s.uid: s.fullName,
    };
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (page.truncated)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.amberBg,
              borderRadius: BorderRadius.circular(AppColors.rField),
            ),
            child: Text(
              'Записей ${_range.label}$who больше, чем прочитано — показаны '
              'самые свежие ${page.entries.length}. Если нужной записи нет, '
              'это НЕ значит, что доступа не было: сузьте период.',
              style: const TextStyle(fontSize: 12, color: AppColors.amber),
            ),
          ),
        for (final e in entries) ...[
          _EntryTile(
            entry: e,
            staffName:
                names[e.uid] ??
                (staff == null
                    ? 'сотрудник (список не загружен)'
                    : 'сотрудник не найден в списке (возможно, отключён)'),
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }
}

class _EntryTile extends ConsumerWidget {
  const _EntryTile({required this.entry, required this.staffName});

  final AccessLogEntry entry;
  final String staffName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Пустой пациент — только у выгрузки записей без карты (правила).
    final patientText = entry.patientId.isEmpty
        ? 'без карты пациента'
        : ref
              .watch(_patientNameProvider(entry.patientId))
              .when(
                data: (n) => n ?? 'карта не найдена',
                loading: () => '…',
                error: (_, _) => 'ФИО не прочитано',
              );
    return AppCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  entry.actionLabel,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                labDateTimeLabel(entry.at) ?? 'время ещё не подтверждено',
                style: const TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text('Сотрудник: $staffName', style: const TextStyle(fontSize: 13)),
          Text('Пациент: $patientText', style: const TextStyle(fontSize: 13)),
          if (entry.objectId != null)
            Text(
              'Объект: ${entry.objectId}',
              style: const TextStyle(fontSize: 12, color: AppColors.sub),
            ),
        ],
      ),
    );
  }
}

/// Что сказать, когда после фильтров журнал пуст.
///
/// [actionLabel] — выбранное действие (фильтр на клиенте по прочитанным
/// [read] записям). Прежде пустой список при выбранном действии читался
/// «Записей за период нет», хотя записи с другими действиями были
/// (интеграция фазы 3).
String accessLogEmptyText({
  required String rangeLabel,
  required String who,
  String? actionLabel,
  required int read,
  required bool truncated,
}) {
  final what = actionLabel == null ? '' : ' с действием «$actionLabel»';
  if (truncated) {
    return 'Среди $read самых свежих записей $rangeLabel$who совпадений$what '
        'нет. Но записей больше, чем прочитано, — это НЕ значит, что доступа '
        'не было: сузьте период.';
  }
  if (actionLabel != null && read > 0) {
    return 'Записей $rangeLabel$who$what нет. С другими действиями — $read: '
        'снимите фильтр действия, чтобы их увидеть.';
  }
  return 'Записей $rangeLabel$who$what нет.';
}
