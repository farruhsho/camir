import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart'
    show kModDebts, kModPayments, kModReception;
import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../payments/data/invoices_repository.dart';
import '../../payments/domain/invoice.dart';
import '../../payments/domain/payment.dart';
import '../../payments/domain/receipt.dart' show receiptMoment;
import '../../visit_journal/data/visit_journal_repository.dart';
import '../../visit_journal/domain/visit_journal_status.dart';
import '../../visit_journal/domain/visit_lab_status.dart';
import '../../visit_journal/presentation/visit_row_parts.dart';
import '../../visits/domain/visit.dart';

/// Раздел «Посещения» карты пациента: КАЖДОЕ посещение этой клиники,
/// свежие сверху, со строками услуг, статусом и деньгами.
///
/// ЗАЧЕМ. До фазы 1 «Ибн Сина» истории посещений в карте не было вовсе:
/// регистратор, к которому пациент пришёл «как в прошлый раз», не видел ни
/// прошлых услуг, ни того, что вчерашний визит так и не оплачен. Этап 3
/// требований — «история посещений», сценарий 12 — «повторное открытие
/// истории пациента».
///
/// Статус возвращённого визита — «Возвращено», а не «Оплачено»: он
/// выводится из платежа ([deriveVisitStatus]). Список страницами, с честным
/// «показаны последние N — есть ещё».
class PatientVisitsCard extends ConsumerStatefulWidget {
  const PatientVisitsCard({super.key, required this.patientId});

  final String patientId;

  @override
  ConsumerState<PatientVisitsCard> createState() => _PatientVisitsCardState();
}

class _PatientVisitsCardState extends ConsumerState<PatientVisitsCard> {
  final List<Visit> _visits = <Visit>[];
  final Map<String, VisitMoneyFacts> _money = <String, VisitMoneyFacts>{};

  /// Назначения оплаченных посещений — этап «Ожидает результатов» /
  /// «Результаты готовы» (клиника с «Лабораторным процессом»).
  final Map<String, VisitLabFacts> _lab = <String, VisitLabFacts>{};
  DocumentSnapshot<Map<String, dynamic>>? _cursor;
  bool _hasMore = false;
  bool _offline = false;
  bool _loading = false;
  bool _loaded = false;
  bool _started = false;
  Object? _error;

  Future<void> _load({bool more = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final user = ref.read(authControllerProvider).user;
    final repo = ref.read(visitJournalRepositoryProvider);
    final cashOn = ref.read(moduleOnProvider(kModPayments));
    try {
      final page = await repo.patientPage(
        widget.patientId,
        after: more ? _cursor : null,
      );
      final money = await repo.moneyFor(
        page.visits,
        cashModuleOn: cashOn,
        canReadPayments: user?.can('payments.read') ?? false,
      );
      final access = visitLabAccess(ref);
      final lab = await repo.labFor(
        page.visits,
        labOn: access.labOn,
        canReadOrders: access.canReadOrders,
        canReadAnalyses: access.canReadAnalyses,
      );
      if (!mounted) return;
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
        _offline = page.offline;
        _loaded = true;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    // Без модуля Регистратуры посещений нет (коллекция закрыта правилами);
    // без права — раздел не для этой роли. В обоих случаях не запрашиваем.
    if (!ref.watch(moduleOnProvider(kModReception)) ||
        !(user?.can('visits.read') ?? false)) {
      return const SizedBox.shrink();
    }
    final cashOn = ref.watch(moduleOnProvider(kModPayments));
    // Первый запрос — только когда модули клиники известны
    // ([sessionClinicKnown]): иначе «модуль включён» значит «ещё не знаем».
    if (!_started && sessionClinicKnown(ref)) {
      _started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _cardTitle(Icons.event_note_outlined, 'Посещения'),
            const SizedBox(height: 8),
            if (_error != null && _visits.isEmpty)
              _errorLine(_error!, () => _load())
            else if (!_loaded)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_visits.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  _offline
                      ? 'Нет связи с сервером — на этом устройстве посещений '
                            'этого пациента нет. История не проверена.'
                      : 'Посещений в этой клинике не было',
                  style: const TextStyle(color: AppColors.sub),
                ),
              )
            else ...[
              if (_offline)
                _notice(
                  'Нет связи с сервером — показаны только посещения, '
                  'сохранённые на этом устройстве.',
                ),
              for (final v in _visits)
                _visitTile(
                  v,
                  deriveVisitStatus(
                    v,
                    cashModuleOn: cashOn,
                    money: _money[v.id],
                    lab: _lab[v.id],
                  ),
                ),
              if (_error != null) _errorLine(_error!, () => _load(more: true)),
              if (_hasMore)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Показаны последние ${_visits.length} посещений — '
                        'есть более ранние.',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.amber,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _loading ? null : () => _load(more: true),
                      child: Text(_loading ? 'Загрузка…' : 'Показать ещё'),
                    ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _visitTile(Visit v, VisitStatusView s) {
    final money = visitMoneyLine(s);
    final labLine = visitLabLine(s);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.line),
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    visitDayTimeText(v),
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink,
                    ),
                  ),
                ),
                Text(
                  visitPriceText(v),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(width: 8),
                VisitStatusBadge(s),
              ],
            ),
            const SizedBox(height: 4),
            if (v.serviceLines.isEmpty)
              Text(
                visitServicesText(v),
                style: const TextStyle(fontSize: 13, color: AppColors.ink),
              )
            else
              for (final line in v.serviceLines)
                Text(
                  '• $line',
                  style: const TextStyle(fontSize: 13, color: AppColors.ink),
                ),
            if (money != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  money,
                  style: TextStyle(
                    fontSize: 12,
                    color: s.status == JournalStatus.refunded
                        ? AppColors.red
                        : AppColors.amber,
                  ),
                ),
              ),
            if (labLine != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  labLine,
                  key: const Key('patient-visit-lab-line'),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.tealDark,
                  ),
                ),
              ),
            if (v.isCancelled && (v.cancelReason ?? '').isNotEmpty)
              Text(
                'Причина отмены: ${v.cancelReason}',
                style: const TextStyle(fontSize: 12, color: AppColors.sub),
              ),
          ],
        ),
      ),
    );
  }
}

/// Раздел «Платежи и долги» карты: платежи пациента (с возвратами) и его
/// счета-долги через существующий `InvoicesRepository.forPatient`.
///
/// Только для тех, кто видит кассу (`payments.read`) у клиники с «Кассой»:
/// иначе правила откажут, и в карте была бы красная ошибка там, где
/// функции нет. Долги — ещё и при модуле «Долги».
class PatientMoneyCard extends ConsumerStatefulWidget {
  const PatientMoneyCard({super.key, required this.patientId});

  final String patientId;

  @override
  ConsumerState<PatientMoneyCard> createState() => _PatientMoneyCardState();
}

class _PatientMoneyCardState extends ConsumerState<PatientMoneyCard> {
  final List<Payment> _payments = <Payment>[];
  int _unreadable = 0;
  DocumentSnapshot<Map<String, dynamic>>? _cursor;
  bool _hasMore = false;
  bool _offline = false;
  bool _loading = false;
  bool _loaded = false;
  Object? _error;

  /// Счета пациента: `null` — не загружались (модуль «Долги» выключен) или
  /// ещё грузятся; ошибка — в [_invoicesError].
  List<InvoiceBalance>? _invoices;
  Object? _invoicesError;
  bool _invoicesLoading = false;

  /// Счета или их платежи пришли из кэша устройства — «долгов нет» тогда
  /// не утверждение о сервере (см. [InvoicesRepository.forPatient]).
  bool _invoicesOffline = false;

  /// Запросы уже запущены — платежи и (при «Долгах») счета.
  bool _started = false;
  bool _invoicesStarted = false;

  Future<void> _load({bool more = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await ref
          .read(visitJournalRepositoryProvider)
          .patientPayments(widget.patientId, after: more ? _cursor : null);
      if (!mounted) return;
      setState(() {
        if (!more) {
          _payments.clear();
          _unreadable = 0;
        }
        _payments.addAll(page.payments);
        _unreadable += page.unreadable;
        _cursor = page.cursor;
        _hasMore = page.hasMore;
        _offline = page.offline;
        _loaded = true;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadInvoices() async {
    setState(() {
      _invoicesLoading = true;
      _invoicesError = null;
    });
    var offline = false;
    try {
      final list = await ref
          .read(invoicesRepositoryProvider)
          .forPatient(widget.patientId, onFromCache: () => offline = true);
      if (mounted) {
        setState(() {
          _invoices = list;
          _invoicesOffline = offline;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _invoicesError = e);
    } finally {
      if (mounted) setState(() => _invoicesLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!ref.watch(moduleOnProvider(kModPayments)) ||
        !(user?.can('payments.read') ?? false)) {
      return const SizedBox.shrink();
    }
    final debtsOn = ref.watch(moduleOnProvider(kModDebts));
    // Запросы — только когда модули клиники известны ([sessionClinicKnown]):
    // до загрузки клиники «Долги включены» значит «ещё не знаем», и у
    // клиники без «Долгов» правила отказали бы в счетах.
    final known = sessionClinicKnown(ref);
    if (known && !_started) {
      _started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
    if (known && debtsOn && !_invoicesStarted) {
      _invoicesStarted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadInvoices();
      });
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _cardTitle(
              Icons.account_balance_wallet_outlined,
              'Платежи и долги',
            ),
            const SizedBox(height: 8),
            if (debtsOn) ..._debtsBlock(),
            const Text(
              'Платежи',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 4),
            if (_error != null && _payments.isEmpty)
              _errorLine(_error!, () => _load())
            else if (!_loaded)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              if (_offline)
                _notice(
                  'Нет связи с сервером — показаны только платежи, '
                  'сохранённые на этом устройстве.',
                ),
              if (_unreadable > 0)
                _notice(
                  'Не прочитано платежей: $_unreadable — список неполный.',
                ),
              if (_payments.isEmpty && _unreadable == 0)
                Text(
                  _offline
                      ? 'На этом устройстве платежей нет — касса не проверена.'
                      : 'Платежей не было',
                  style: const TextStyle(color: AppColors.sub),
                ),
              for (final p in _payments) _paymentTile(p),
              if (_error != null) _errorLine(_error!, () => _load(more: true)),
              if (_hasMore)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Показаны последние ${_payments.length} платежей — '
                        'есть более ранние.',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.amber,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _loading ? null : () => _load(more: true),
                      child: Text(_loading ? 'Загрузка…' : 'Показать ещё'),
                    ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _debtsBlock() {
    if (_invoicesError != null) {
      return <Widget>[
        _errorLine(
          _invoicesError!,
          _loadInvoices,
          what: 'Долги не загрузились',
        ),
        const SizedBox(height: 8),
      ];
    }
    final list = _invoices;
    if (list == null) {
      return <Widget>[
        if (_invoicesLoading)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: LinearProgressIndicator(),
          ),
      ];
    }
    final open = list
        .where((b) => !b.invoice.isCancelled && b.due > 0.005)
        .toList();
    final closed = list.length - open.length;
    final dueTotal = open.fold<num>(0, (s, b) => s + b.due);
    return <Widget>[
      if (_invoicesOffline)
        _notice(
          'Нет связи с сервером — долги по данным этого устройства: оплаты '
          'и возвраты с других компьютеров могут быть не видны.',
        ),
      if (open.isEmpty)
        Text(
          _invoicesOffline
              ? 'На этом устройстве открытых долгов нет — сервер не проверен.'
              : list.isEmpty
              ? 'Долгов нет'
              : 'Открытых долгов нет',
          style: const TextStyle(color: AppColors.sub),
        )
      else ...[
        Text(
          'Долг: ${formatMoney(dueTotal.toString())}',
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            color: AppColors.red,
          ),
        ),
        for (final b in open)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '• ${_dmyIso(b.invoice.day)} · '
              '${b.invoice.itemsSummary.isEmpty ? 'услуги не указаны' : b.invoice.itemsSummary} · '
              'осталось ${formatMoney(b.due.toString())} из '
              '${formatMoney(b.invoice.total.toString())}'
              '${b.reopenedByRefund ? ' (снова открыт после возврата)' : ''}',
              style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
            ),
          ),
      ],
      if (closed > 0)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            'Закрытых и аннулированных счетов: $closed',
            style: const TextStyle(fontSize: 12, color: AppColors.sub),
          ),
        ),
      const SizedBox(height: 12),
    ];
  }

  Widget _paymentTile(Payment p) {
    final String status;
    final Color color;
    if (p.isFullyRefunded) {
      status = 'Возвращён полностью';
      color = AppColors.red;
    } else if (p.isPartiallyRefunded) {
      status =
          'Возвращено ${formatMoney(p.refundedTotal.toString())} из '
          '${formatMoney(p.total.toString())}';
      color = AppColors.red;
    } else {
      status = 'Оплачен';
      color = AppColors.green;
    }
    final what = <String>[
      if (p.isDebtPayment) 'оплата долга',
      if (p.visitId != null) 'за посещение',
      if (p.isOverride) 'без смены (исключение)',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${receiptMoment(p.createdAt, p.day)} · ${p.methodLabel}',
                  style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
              ),
              Text(
                formatMoney(p.total.toString()),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
          Text(
            p.itemsSummary.isEmpty ? 'услуги не указаны' : p.itemsSummary,
            style: const TextStyle(fontSize: 13, color: AppColors.ink),
          ),
          Text(
            [status, ...what].join(' · '),
            style: TextStyle(fontSize: 12, color: color),
          ),
        ],
      ),
    );
  }
}

Widget _cardTitle(IconData icon, String title) => Row(
  children: [
    Icon(icon, size: 20, color: AppColors.accent),
    const SizedBox(width: 8),
    Expanded(
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: AppColors.ink,
        ),
      ),
    ),
  ],
);

Widget _notice(String text) => Container(
  margin: const EdgeInsets.only(bottom: 8),
  padding: const EdgeInsets.all(8),
  decoration: BoxDecoration(
    color: AppColors.amberBg,
    borderRadius: BorderRadius.circular(AppColors.rField),
  ),
  child: Text(
    text,
    style: const TextStyle(fontSize: 12, color: AppColors.amber),
  ),
);

Widget _errorLine(Object error, VoidCallback retry, {String? what}) => Row(
  children: [
    Expanded(
      child: Text(
        '${what ?? 'Не загрузилось'}: ${friendlyError(error)} — это не «пусто».',
        style: const TextStyle(fontSize: 12, color: AppColors.red),
      ),
    ),
    TextButton(onPressed: retry, child: const Text('Повторить')),
  ],
);

String _dmyIso(String iso) {
  final p = iso.split('-');
  return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : 'дата не записана';
}
