import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart' show kModPayments;
import '../../../core/auth/module_access.dart';
import '../../../core/navigation/patient_intents.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/period_presets.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/patient_search.dart';
import '../../../core/widgets/reason_dialog.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../finance/data/finance_load.dart' show canReadStaffNames;
import '../../patients/domain/patient.dart';
import '../../patients/presentation/open_patient_card.dart';
import '../../visits/data/visit_repository.dart';
import '../../visits/domain/visit.dart';
import '../data/visit_journal_repository.dart';
import '../domain/visit_journal.dart';
import '../domain/visit_journal_status.dart';
import '../domain/visit_lab_status.dart';
import 'visit_row_parts.dart';

/// Кто может оплатить посещение из журнала — ТЕ ЖЕ права, что у кнопки
/// «Оплатить» в Регистратуре (`payments.create` и `visits.update`: оплата —
/// это платёж плюс отметка посещения одним пакетом), у клиники с «Кассой»
/// и не в чужой клинике владельца платформы (писать там правила не дают).
bool journalCanPay(AuthUser? user, {required bool cashModuleOn}) =>
    cashModuleOn &&
    !ClinicScope.isForeign &&
    (user?.can('payments.create') ?? false) &&
    (user?.can('visits.update') ?? false);

/// Кто может отменить посещение — как в Регистратуре: `visits.update`.
bool journalCanCancel(AuthUser? user) =>
    !ClinicScope.isForeign && (user?.can('visits.update') ?? false);

/// «Журнал посещений»: все посещения за период, со статусами, итогами и
/// действиями «оплатить» и «отменить» для прошлых дней.
///
/// ЗАЧЕМ. Регистратура видит только сегодня. Вчерашний неоплаченный визит
/// из неё пропадал: оплатить или отменить его было неоткуда, и он навсегда
/// висел в дебиторке «ожидает оплаты» (docs/ibn_sina/PLAN.md, фаза 1).
///
/// Журнал НЕ пишет денег сам. «Оплатить» передаёт посещение Регистратуре
/// ([receptionPayVisitProvider]) — у неё одно окно оплаты с id попытки,
/// офлайн-очередью и чеком; второй путь оплаты разошёлся бы с ним. Отмена —
/// тот же `VisitRepository.close`, что в Регистратуре, с обязательной
/// причиной.
class VisitJournalScreen extends ConsumerStatefulWidget {
  const VisitJournalScreen({super.key});

  @override
  ConsumerState<VisitJournalScreen> createState() => _VisitJournalScreenState();
}

class _VisitJournalScreenState extends ConsumerState<VisitJournalScreen> {
  PeriodPreset _preset = PeriodPreset.today;
  DateRange? _custom;
  JournalStatus? _status;
  Patient? _patient;

  final List<Visit> _visits = <Visit>[];
  final Map<String, VisitMoneyFacts> _money = <String, VisitMoneyFacts>{};

  /// Назначения оплаченных посещений (клиника с «Лабораторным процессом»).
  final Map<String, VisitLabFacts> _lab = <String, VisitLabFacts>{};
  DocumentSnapshot<Map<String, dynamic>>? _cursor;
  bool _hasMore = false;
  bool _offline = false;
  bool _loading = false;
  bool _loaded = false;
  Object? _error;

  /// Номер выборки: ответ на прежний фильтр не должен лечь поверх нового.
  int _gen = 0;

  /// Имена сотрудников по uid; `null` — не читали или прочитать не удалось.
  Map<String, String>? _names;
  bool _namesFailed = false;

  /// Посещения, по которым сейчас идёт запись (отмена).
  final Set<String> _writing = <String>{};

  /// Первая выборка уже запущена (ждёт модулей клиники — см. [build]).
  bool _started = false;

  DateRange get _range => journalRange(_preset, custom: _custom);

  Future<void> _loadNames() async {
    final user = ref.read(authControllerProvider).user;
    if (user == null || !canReadStaffNames(user.can)) return;
    final names = await ref.read(visitJournalRepositoryProvider).staffNames();
    if (!mounted) return;
    setState(() {
      _names = names;
      _namesFailed = names == null;
    });
  }

  Future<void> _load({bool more = false}) async {
    if (more && _loading) return;
    final gen = more ? _gen : ++_gen;
    setState(() {
      _loading = true;
      _error = null;
      if (!more) {
        // Строки прежнего фильтра — долой сразу: при сбое новой выборки
        // экран иначе показывал бы их под новым фильтром как ответ на него.
        _loaded = false;
        _visits.clear();
        _money.clear();
        _lab.clear();
        _hasMore = false;
        _cursor = null;
      }
    });
    final user = ref.read(authControllerProvider).user;
    final repo = ref.read(visitJournalRepositoryProvider);
    final cashOn = ref.read(moduleOnProvider(kModPayments));
    final access = visitLabAccess(ref);
    final range = _range;
    final patient = _patient;
    final status = _status;
    try {
      final JournalPage page;
      if (patient != null) {
        // По пациенту — серверной выборкой по `patient_id`: у одного
        // пациента посещений за период немного, статус отбирается ниже.
        page = await repo.patientPeriodPage(
          patient.id,
          range,
          after: more ? _cursor : null,
        );
      } else {
        page = await repo.periodPage(
          range,
          statuses: status == null ? null : kJournalStoredStatuses[status],
          after: more ? _cursor : null,
        );
      }
      final money = await repo.moneyFor(
        page.visits,
        cashModuleOn: cashOn,
        canReadPayments: user?.can('payments.read') ?? false,
      );
      final lab = await repo.labFor(
        page.visits,
        labOn: access.labOn,
        canReadOrders: access.canReadOrders,
        canReadAnalyses: access.canReadAnalyses,
      );
      if (!mounted || gen != _gen) return;
      setState(() {
        if (!more) {
          _visits.clear();
          _money.clear();
          _lab.clear();
        }
        _visits.addAll(page.visits);
        _money.addAll(money);
        _lab.addAll(lab);
        _cursor = page.cursor;
        _hasMore = page.hasMore;
        // «Нет связи» — липкий на всю выборку: страница из кэша, за которой
        // пришла серверная, остаётся страницей из кэша. Раньше «Загрузить
        // ещё» перезаписывал признак, и строки первой страницы теряли
        // оговорку.
        _offline = more ? (_offline || page.offline) : page.offline;
        _loaded = true;
      });
    } catch (e, st) {
      unawaited(
        reportError(e, module: 'visits', operation: 'journal_load', stack: st),
      );
      if (mounted && gen == _gen) setState(() => _error = e);
    } finally {
      if (mounted && gen == _gen) setState(() => _loading = false);
    }
  }

  Future<void> _pickCustom() async {
    final r = _range;
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime(DateTime.now().year + 1, 12, 31),
      initialDateRange: DateTimeRange(start: r.from, end: r.to),
      helpText: 'Период журнала посещений',
      saveText: 'Выбрать',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _preset = PeriodPreset.custom;
      _custom = DateRange(picked.start, picked.end);
    });
    _load();
  }

  Future<void> _pickPatient() async {
    final p = await pickPatient(context);
    if (p == null || !mounted) return;
    setState(() => _patient = p);
    _load();
  }

  /// Оплатить в Регистратуре: она открывает своё окно оплаты для этого
  /// посещения (см. [receptionPayVisitProvider]).
  void _pay(Visit v) {
    ref.read(receptionPayVisitProvider.notifier).state = v;
    context.go('/reception');
  }

  Future<void> _cancel(Visit v) async {
    final reason = await askReason(
      context,
      title: 'Отменить посещение',
      message:
          '${visitDayText(v)} · ${v.patientName} · ${visitServicesText(v)}. '
          'Посещение останется в журнале отменённым; причина попадёт в '
          'журнал действий.',
      label: 'Причина отмены',
      hint: 'пациент передумал, ошибка регистрации…',
      confirmText: 'Отменить посещение',
    );
    if (reason == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    void show(String text, {bool error = false}) {
      if (!messenger.mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: error ? AppColors.red : null,
        ),
      );
    }

    setState(() => _writing.add(v.id));
    try {
      await awaitWriteConfirmed(
        ref
            .read(visitRepositoryProvider)
            .close(v, status: kVisitCancelled, reason: reason),
        'отмену',
        kServerAckTimeout,
        (e) {
          unawaited(
            reportError(e, module: 'visits', operation: 'journal_cancel'),
          );
          show('Сервер не принял отмену: ${friendlyError(e)}', error: true);
        },
      );
      show('Посещение отменено');
    } on WriteNotConfirmed {
      show(
        'Отмена: сервер пока не подтвердил — похоже, пропала связь. Запись '
        'уже в очереди и уйдёт сама; повторять не нужно.',
      );
    } catch (e) {
      show(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _writing.remove(v.id));
    }
    if (mounted) _load();
  }

  String _author(Visit v, AuthUser? me) {
    final uid = v.createdBy;
    if (uid == null || uid.isEmpty) return 'не записано';
    if (me != null && uid == me.id) return 'вы';
    final names = _names;
    if (names == null) return '—';
    return names[uid] ?? 'сотрудник не найден';
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final cashOn = ref.watch(moduleOnProvider(kModPayments));
    // Первая выборка — когда модули клиники известны: до загрузки клиники
    // «Касса включена» значит «ещё не знаем», и платежи спрашивались бы у
    // клиники без кассы ([sessionClinicKnown]).
    if (!_started && sessionClinicKnown(ref)) {
      _started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _load();
        _loadNames();
      });
    }
    final canPay = journalCanPay(user, cashModuleOn: cashOn);
    final canCancel = journalCanCancel(user);
    final canOpenCard = user?.can('patients.read') ?? false;
    final all = <JournalRow>[
      for (final v in _visits)
        JournalRow(
          visit: v,
          status: deriveVisitStatus(
            v,
            cashModuleOn: cashOn,
            money: _money[v.id],
            lab: _lab[v.id],
          ),
        ),
    ];
    final rows = all.where((r) => journalRowMatches(r, _status)).toList();
    // Считается ДО отбора: строки, выпавшие из «Возвращено» из-за
    // непрочитанного платежа, в [rows] уже не видны (см.
    // [journalUncheckedHidden]).
    final uncheckedHidden = journalUncheckedHidden(all, _status);
    final totals = journalTotals(rows);
    final caveat = journalTotalsCaveat(
      hasMore: _hasMore,
      offline: _offline,
      loaded: _visits.length,
      moneyUnknown: totals.moneyUnknown,
      uncheckedHidden: uncheckedHidden,
    );
    final wide = MediaQuery.sizeOf(context).width >= 900;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Журнал посещений'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : () => _load(),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _filters(canOpenCard),
            if (_loaded) _totalsBar(totals, caveat),
            Expanded(
              child: _body(
                rows,
                user,
                canPay,
                canCancel,
                canOpenCard,
                wide,
                uncheckedHidden: uncheckedHidden,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filters(bool canPickPatient) {
    final r = _range;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final p in kJournalPresets)
            ChoiceChip(
              label: Text(
                p == PeriodPreset.custom && _preset == PeriodPreset.custom
                    ? '${DateRange.dmy(r.from)} – ${DateRange.dmy(r.to)}'
                    : journalPresetLabel(p),
              ),
              selected: _preset == p,
              onSelected: (_) {
                if (p == PeriodPreset.custom) {
                  _pickCustom();
                  return;
                }
                setState(() => _preset = p);
                _load();
              },
            ),
          DropdownButton<JournalStatus?>(
            value: _status,
            hint: const Text('Все статусы'),
            onChanged: (s) {
              setState(() => _status = s);
              _load();
            },
            items: <DropdownMenuItem<JournalStatus?>>[
              const DropdownMenuItem<JournalStatus?>(
                value: null,
                child: Text('Все статусы'),
              ),
              for (final s in JournalStatus.values)
                DropdownMenuItem<JournalStatus?>(
                  value: s,
                  child: Text(kJournalStatusLabels[s]!),
                ),
            ],
          ),
          if (_patient != null)
            InputChip(
              label: Text('Пациент: ${_patient!.fullName}'),
              onDeleted: () {
                setState(() => _patient = null);
                _load();
              },
            )
          else if (canPickPatient)
            OutlinedButton.icon(
              onPressed: _pickPatient,
              icon: const Icon(Icons.person_search_outlined, size: 18),
              label: const Text('Найти пациента'),
            ),
          Text(
            r.label,
            style: const TextStyle(fontSize: 12, color: AppColors.sub),
          ),
        ],
      ),
    );
  }

  Widget _totalsBar(JournalTotals t, String? caveat) {
    String m(num v) => formatMoney(v.toString());
    final parts = <String>[
      'Посещений: ${t.count}',
      'записано на ${m(t.registeredSum)}',
      if (t.awaitingCount > 0)
        'ждут оплаты: ${t.awaitingCount} на ${m(t.awaitingSum)}',
      if (t.paidSum > 0) 'принято ${m(t.paidSum)}',
      if (t.refundedSum > 0) 'возвращено ${m(t.refundedSum)}',
      if (t.cancelled > 0) 'отменено: ${t.cancelled}',
      if (t.noShow > 0) 'не явились: ${t.noShow}',
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            parts.join(' · '),
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          if (caveat != null)
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.amberBg,
                borderRadius: BorderRadius.circular(AppColors.rField),
              ),
              child: Text(
                caveat,
                style: const TextStyle(fontSize: 12, color: AppColors.amber),
              ),
            ),
          if (_namesFailed)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'Имена сотрудников не загрузились — в колонке «Кто записал» '
                'прочерк значит «неизвестно», а не «никто».',
                style: TextStyle(fontSize: 12, color: AppColors.amber),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body(
    List<JournalRow> rows,
    AuthUser? me,
    bool canPay,
    bool canCancel,
    bool canOpenCard,
    bool wide, {
    int uncheckedHidden = 0,
  }) {
    if (_error != null && _visits.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Журнал не загрузился: ${friendlyError(_error)}. Это не '
                '«посещений нет».',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.red),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () => _load(),
                child: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    if (rows.isEmpty && !_hasMore) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            journalEmptyText(
              hasMore: _hasMore,
              offline: _offline,
              filter: _status,
              patientPicked: _patient != null,
              uncheckedHidden: uncheckedHidden,
            ),
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.sub),
          ),
        ),
      );
    }
    final namesHidden = _names == null && !_namesFailed;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        if (wide) _headerRow(),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              journalEmptyText(
                hasMore: _hasMore,
                offline: _offline,
                filter: _status,
                patientPicked: _patient != null,
                uncheckedHidden: uncheckedHidden,
              ),
              style: const TextStyle(color: AppColors.sub),
            ),
          ),
        for (final r in rows)
          _row(
            r,
            me,
            canPay: canPay,
            canCancel: canCancel,
            canOpenCard: canOpenCard,
            wide: wide,
          ),
        if (namesHidden && rows.isNotEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              '«Кто записал»: имена коллег видны ролям с кассой или отчётами; '
              'прочерк — имя скрыто от вашей роли.',
              style: TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Следующая страница не загрузилась: ${friendlyError(_error)}',
              style: const TextStyle(fontSize: 12, color: AppColors.red),
            ),
          ),
        if (_hasMore)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Загружено ${_visits.length} посещений — за период их '
                    'больше.',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.amber,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _loading ? null : () => _load(more: true),
                  child: Text(_loading ? 'Загрузка…' : 'Загрузить ещё'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  static const TextStyle _head = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w700,
    color: AppColors.sub,
  );

  Widget _headerRow() => const Padding(
    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Row(
      children: [
        Expanded(flex: 2, child: Text('Время', style: _head)),
        Expanded(flex: 3, child: Text('Пациент', style: _head)),
        Expanded(flex: 4, child: Text('Услуги', style: _head)),
        Expanded(flex: 2, child: Text('Сумма', style: _head)),
        Expanded(flex: 3, child: Text('Статус', style: _head)),
        Expanded(flex: 2, child: Text('Кто записал', style: _head)),
        SizedBox(width: 200),
      ],
    ),
  );

  Widget _row(
    JournalRow r,
    AuthUser? me, {
    required bool canPay,
    required bool canCancel,
    required bool canOpenCard,
    required bool wide,
  }) {
    final v = r.visit;
    final s = r.status;
    final busy = _writing.contains(v.id);
    final money = visitMoneyLine(s);
    final labLine = visitLabLine(s);
    final actions = <Widget>[
      if (canPay && s.status == JournalStatus.awaitingPayment)
        FilledButton.tonal(
          onPressed: busy ? null : () => _pay(v),
          child: const Text('Оплатить'),
        ),
      if (canCancel && v.canCancel)
        TextButton(
          onPressed: busy ? null : () => _cancel(v),
          child: Text(busy ? 'Отмена…' : 'Отменить'),
        ),
      if (canOpenCard && (v.patientId ?? '').isNotEmpty)
        IconButton(
          tooltip: 'Открыть карту',
          icon: const Icon(Icons.badge_outlined, size: 20),
          onPressed: () => openPatientCard(context, ref, v.patientId),
        ),
    ];
    final time = Text(
      '${visitDayText(v)}\n${journalTimeOf(v) ?? 'время не записано'}',
      style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
    );
    final patient = Text(
      '${v.patientName.isEmpty ? 'ФИО не записано' : v.patientName}\n'
      '№ ${v.mrn.isEmpty ? '—' : v.mrn}',
      style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
    );
    final services = Text(
      visitServicesText(v),
      style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
    );
    final amount = Text(
      visitPriceText(v),
      style: const TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
        color: AppColors.ink,
      ),
    );
    final status = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        VisitStatusBadge(s),
        if (money != null)
          Text(
            money,
            style: TextStyle(
              fontSize: 11.5,
              color: s.status == JournalStatus.refunded
                  ? AppColors.red
                  : AppColors.amber,
            ),
          ),
        if (labLine != null)
          Text(
            labLine,
            key: const Key('journal-lab-line'),
            style: const TextStyle(fontSize: 11.5, color: AppColors.tealDark),
          ),
        if (v.isCancelled && (v.cancelReason ?? '').isNotEmpty)
          Text(
            v.cancelReason!,
            style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
          ),
      ],
    );
    final author = Text(
      _author(v, me),
      style: const TextStyle(fontSize: 12, color: AppColors.sub),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: AppCard(
        padding: const EdgeInsets.all(12),
        child: wide
            ? Row(
                children: [
                  Expanded(flex: 2, child: time),
                  Expanded(flex: 3, child: patient),
                  Expanded(flex: 4, child: services),
                  Expanded(flex: 2, child: amount),
                  Expanded(flex: 3, child: status),
                  Expanded(flex: 2, child: author),
                  SizedBox(
                    width: 200,
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 4,
                      children: actions,
                    ),
                  ),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: patient),
                      amount,
                    ],
                  ),
                  const SizedBox(height: 4),
                  services,
                  const SizedBox(height: 4),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: status),
                      time,
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Записал: ${_author(v, me)}',
                    style: const TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                  if (actions.isNotEmpty) Wrap(spacing: 4, children: actions),
                ],
              ),
      ),
    );
  }
}
