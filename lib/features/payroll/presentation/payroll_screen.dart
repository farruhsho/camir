import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/widgets/app_shell.dart' show allowedDestinations;
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/pay_method_selector.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../payments/application/cash_providers.dart'
    show
        CashAvailability,
        CashStatus,
        CashUnknownReason,
        cashAvailabilityProvider,
        kCashClosedFromCache;
import '../../payments/domain/payment.dart';
import '../../finance/domain/payment_refund.dart' show kOverrideReasonMinLength;
import '../data/payroll_repository.dart';
import '../domain/doctor_payout.dart';

String _som(num v) => formatMoney(v.toString());

/// Почему часть выручки периода никому не зачтена — текст плашки
/// «Выработки».
///
/// Раньше текст всегда говорил «при оплате специалист не был выбран», в
/// том числе про оплаты долгов, где выбора специалиста нет вовсе
/// (исполнитель берётся из строк счёта). Потом период стал знать только
/// сумму без исполнителя, и экран называл обе причины сразу. Теперь период
/// несёт и долю оплат долгов ([PayrollPeriod.unassignedDebtRevenue]), и
/// текст говорит конкретно: «из них Y — оплаты долгов по счетам, где
/// специалист не указан». Разбивка неизвестна (`null`) — по-прежнему обе
/// причины. Отдельной функцией — ради теста: проверяется ровно этот текст.
String payrollUnassignedNote(PayrollPeriod p, {bool nobodyAssigned = false}) =>
    unassignedRevenueNote(
      revenue: p.unassignedRevenue,
      checks: p.unassignedChecks,
      debtRevenue: p.unassignedDebtRevenue,
      debtChecks: p.unassignedDebtChecks,
      nobodyAssigned: nobodyAssigned,
      money: _som,
    );

/// Право раздела. Раньше экран открывался по `dashboard.view` — праву
/// ПРОСМОТРА дашборда, — и директор через «просмотр» проводил выплаты, а
/// главный бухгалтер, который их ведёт, видел пункт меню и «нет доступа»
/// внутри. Правила выплат переведены на `payroll.manage` тогда же.
const String _kPayrollPermission = 'payroll.manage';

/// Выработка специалистов и начисление процента.
///
/// Начисление за период делается ОДИН РАЗ: идентификатор документа собран из
/// клиники, специалиста и периода, поэтому повторно заплатить за тот же месяц
/// нельзя даже при двойном нажатии или параллельной работе двух директоров.
///
/// Выплата — расход кассы ОДНИМ пакетом с отметкой «выплачено» (слой данных,
/// [PayrollRepository]); она проходит только в открытую смену кассы или как
/// исключение `cash.override` с причиной. Состояние кассы экран берёт там
/// же, где касса и регистратура ([cashAvailabilityProvider]).
class PayrollScreen extends ConsumerStatefulWidget {
  const PayrollScreen({super.key});

  @override
  ConsumerState<PayrollScreen> createState() => _PayrollScreenState();
}

class _PayrollScreenState extends ConsumerState<PayrollScreen> {
  // Месяц, а не произвольный период: процент считают помесячно, и свободный
  // диапазон только провоцировал бы начислить за пересекающиеся отрезки.
  late DateRange _range = DateRange.month(DateTime.now());

  /// Начисление или выплата по специалисту в работе — его кнопки
  /// неактивны. Раньше двойное нажатие «Начислить» отправляло две записи, и
  /// вторая падала «уже начислено» уже после того, как первая прошла.
  final Set<String> _busy = <String>{};

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can(_kPayrollPermission) ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Выработка и процент')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Раздел доступен тем, кто начисляет и выплачивает процент '
              '(право «Выработка: начисление и выплата процента»).',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }

    final data = ref.watch(payrollProvider(_range));
    // Касса — одна на все экраны. Без «Кассы» провайдер ничего не
    // запрашивает и отвечает «не ведётся».
    final paymentsOn = ref.watch(moduleOnProvider(kModPayments));
    final cash = paymentsOn
        ? ref.watch(cashAvailabilityProvider)
        : const CashAvailability.notUsed();
    final modules = ref.watch(currentClinicProvider).valueOrNull?.modules;
    final openCash =
        allowedDestinations(user, modules).any((d) => d.route == '/payments')
        ? () => context.go('/payments')
        : null;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Выработка и процент'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(payrollProvider(_range)),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<PayrollPeriod>(
          value: data,
          onRetry: () => ref.invalidate(payrollProvider(_range)),
          builder: (p) => ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 900),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _monthBar(p),
                      const SizedBox(height: 16),
                      _cashNotice(cash, onOpenCash: openCash),
                      // Неполнота данных — ДО цифр: по этому экрану
                      // необратимо начисляют деньги.
                      if (p.truncated)
                        _note(
                          'Платежей за период больше, чем удалось '
                          'прочитать — выработка ЗАНИЖЕНА. Начисление '
                          'заблокировано: сузьте период и начислите '
                          'по частям.',
                          danger: true,
                        ),
                      _partialRefundNotice(p),
                      if (p.earnings.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: Center(
                            child: Text(
                              // Пустой экран читался как «специалисты ничего
                              // не принесли». На деле исполнитель просто не
                              // указан — это другое, и сумма называется.
                              p.unassignedRevenue > 0
                                  ? _unassignedNote(p, nobodyAssigned: true)
                                  : 'За период нет услуг с указанным '
                                        'исполнителем.',
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: AppColors.sub),
                            ),
                          ),
                        )
                      else
                        for (final e in p.earnings)
                          _row(e, p.runs[e.performerId], p, cash),
                      if (p.unassignedRevenue > 0 && p.earnings.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: _note(_unassignedNote(p)),
                        ),
                      if (p.withoutRate > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: _note(
                            'У ${p.withoutRate} специалистов не задана ставка '
                            'процента — их выработка видна, но начисление не '
                            'считается. Ставка задаётся в разделе '
                            '«Сотрудники». Ноль там означает оклад, '
                            'отсутствие — «не решили».',
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _unassignedNote(PayrollPeriod p, {bool nobodyAssigned = false}) =>
      payrollUnassignedNote(p, nobodyAssigned: nobodyAssigned);

  /// Жёлтая (или красная при [danger]) плашка с пояснением.
  Widget _note(String text, {bool danger = false}) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: danger ? AppColors.redBg : AppColors.amberBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: danger ? FontWeight.w600 : FontWeight.w500,
          color: danger ? AppColors.red : AppColors.amber,
        ),
      ),
    ),
  );

  /// Касса для выплаты — словами и до кнопок.
  ///
  /// Раньше выплата шла расходом в обход смены, и закрытая касса узнавалась
  /// только из отказа правил после подтверждения. Начисление от кассы не
  /// зависит (это документ расчёта, а не деньги) — так и сказано.
  Widget _cashNotice(CashAvailability cash, {VoidCallback? onOpenCash}) {
    final String text;
    var danger = false;
    // «Закрыта» по памяти устройства (связи нет): смену могли уже открыть.
    final offline = cash.fromCache ? '$kCashClosedFromCache ' : '';
    switch (_gateOf(cash)) {
      case _Gate.blocked:
        danger = true;
        text =
            '$offlineКасса закрыта — выплатить процент сейчас нельзя: '
            'выплата — это '
            'расход из кассы, и он проходит только в открытую смену. '
            'Начислить можно и сейчас; выплату проведёте кнопкой «Выплатить» '
            'после открытия смены.';
      case _Gate.needsOverride:
        text =
            '$offlineКасса закрыта. Выплатить процент можно только как '
            'исключение: '
            'с причиной не короче 10 символов — она попадёт в расход, отчёты '
            'и журнал.';
      case _Gate.allowed:
        if (cash.status != CashStatus.unknown ||
            !(cash.unknownReason == CashUnknownReason.offline ||
                cash.unknownReason == CashUnknownReason.error)) {
          return const SizedBox.shrink();
        }
        text =
            '${cash.explanation} Выплату проверит сервер: при закрытой кассе '
            'она не пройдёт.';
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
        decoration: BoxDecoration(
          color: danger ? AppColors.redBg : AppColors.amberBg,
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: danger ? AppColors.red : AppColors.amber,
              ),
            ),
            if (onOpenCash != null && _gateOf(cash) != _Gate.allowed)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: onOpenCash,
                  icon: const Icon(Icons.point_of_sale_outlined, size: 18),
                  label: const Text('Перейти в кассу'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Частичные возвраты — допущение расчёта, и экран обязан его назвать.
  ///
  /// Документ возврата не говорит, за какую строку чека вернули деньги.
  /// Выработка раскладывает возврат по строкам пропорционально их сумме: у
  /// чека с одним исполнителем это точно, у чека с несколькими — допущение.
  /// Выдать его за факт значило бы молча решить за руководителя, кому из
  /// врачей недоплатить.
  Widget _partialRefundNotice(PayrollPeriod p) {
    final affected = p.earnings.where((e) => e.partialRefundChecks > 0);
    if (affected.isEmpty) return const SizedBox.shrink();
    final names = affected
        .map((e) => '${e.performerName} (${e.partialRefundChecks})')
        .join(', ');
    return _note(
      'Есть чеки с ЧАСТИЧНЫМ возвратом: $names. Выработка считается по тому, '
      'что осталось у клиники: возвращённая сумма разложена по строкам чека '
      'пропорционально их стоимости. Если в чеке несколько исполнителей, это '
      'допущение — проверьте такие чеки перед начислением.',
    );
  }

  Widget _monthBar(PayrollPeriod p) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Предыдущий месяц',
              icon: const Icon(Icons.chevron_left),
              onPressed: () => setState(() => _range = _shift(-1)),
            ),
            Expanded(
              child: Text(
                _range.label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Следующий месяц',
              icon: const Icon(Icons.chevron_right),
              onPressed: () => setState(() => _range = _shift(1)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Pill(label: 'Выработка: ${_som(p.totalRevenue)}'),
            Pill(label: 'К начислению: ${_som(p.totalAccrued)}'),
          ],
        ),
      ],
    ),
  );

  DateRange _shift(int months) {
    final base = DateTime(_range.from.year, _range.from.month + months, 1);
    return DateRange.month(base);
  }

  Widget _row(
    PerformerEarnings e,
    PayoutRun? run,
    PayrollPeriod p,
    CashAvailability cash,
  ) {
    final accrued = e.accrued;
    final busy = _busy.contains(e.performerId);
    final gate = _gateOf(cash);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    e.performerName,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Pill(label: 'выработка ${_som(e.revenue)}'),
                      // «Услуг» — по прямым продажам: долг платят частями,
                      // и каждая часть — не новая услуга (см.
                      // PerformerEarnings.itemsCount).
                      if (e.itemsCount > 0 || e.debtPayments == 0)
                        Pill(label: 'услуг ${e.itemsCount}'),
                      if (e.debtPayments > 0)
                        Pill(label: 'оплат долгов ${e.debtPayments}'),
                      if (e.hasRate)
                        Pill(label: 'ставка ${e.percent}%')
                      else
                        const StatusBadge(
                          'ставка не задана',
                          kind: BadgeKind.warning,
                        ),
                      if (e.partialRefundChecks > 0)
                        StatusBadge(
                          'частичный возврат: ${e.partialRefundChecks}',
                          kind: BadgeKind.info,
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  // Прочерк, а не ноль: без ставки начисления НЕ существует,
                  // и ноль читался бы как «посчитали и вышло ничего».
                  accrued == null ? '—' : _som(accrued),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 4),
                if (run != null) ...[
                  StatusBadge(
                    run.isPaid ? 'выплачено' : 'начислено, не выплачено',
                    kind: run.isPaid ? BadgeKind.success : BadgeKind.warning,
                  ),
                  // Без этой кнопки «начислено, не выплачено» было тупиком:
                  // повторить начисление нельзя (идентификатор занят), а
                  // довести выплату было нечем. При закрытой кассе без
                  // исключения кнопка неактивна — причина в плашке сверху.
                  if (!run.isPaid) ...[
                    const SizedBox(height: 6),
                    FilledButton(
                      onPressed: (busy || gate == _Gate.blocked)
                          ? null
                          : () => _payExisting(run, cash),
                      child: Text(
                        gate == _Gate.blocked ? 'Касса закрыта' : 'Выплатить',
                      ),
                    ),
                  ],
                ] else if (e.hasRate && (accrued ?? 0) > 0)
                  FilledButton(
                    // Начисление заблокировано и при неполных данных:
                    // репозиторий откажет, но кнопка не должна обещать.
                    onPressed: (busy || p.truncated)
                        ? null
                        : () => _accrue(e, cash),
                    child: const Text('Начислить'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _payExisting(PayoutRun run, CashAvailability cash) async {
    final choice = await showDialog<_PayoutChoice>(
      context: context,
      builder: (_) => _PayoutDialog(
        title: 'Выплатить ${_som(run.amount)}?',
        message:
            '${run.performerName}, начисление за ${run.periodLabel}. Сумма '
            'уйдёт расходом из кассы. Если расход по этому начислению уже '
            'записан, второй не создастся — поставится только отметка '
            '«выплачено».',
        confirmLabel: 'Выплатить',
        needsReason: _gateOf(cash) == _Gate.needsOverride,
      ),
    );
    if (choice == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final repo = ref.read(payrollRepositoryProvider);
    setState(() => _busy.add(run.performerId));
    try {
      await repo.payExisting(
        run,
        method: choice.method,
        overrideReason: choice.overrideReason,
      );
      messenger.showSnackBar(
        const SnackBar(content: Text('Выплата проведена')),
      );
    } on WriteNotConfirmed catch (e) {
      // Пакет «расход + отметка» уже в очереди и уйдёт сам; повтор правила
      // отклонят целиком, но кассир должен прочесть это до повтора.
      messenger.showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          duration: const Duration(seconds: 8),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _busy.remove(run.performerId));
        ref.invalidate(payrollProvider(_range));
      }
    }
  }

  Future<void> _accrue(PerformerEarnings e, CashAvailability cash) async {
    final amount = e.accrued ?? 0;
    final gate = _gateOf(cash);
    final choice = await showDialog<_PayoutChoice>(
      context: context,
      builder: (_) => _PayoutDialog(
        title: 'Начислить ${_som(amount)}?',
        message:
            '${e.performerName}, ${e.percent}% от выработки '
            '${_som(e.revenue)} за ${_range.label}.\n\n'
            '${gate == _Gate.blocked ? 'Касса закрыта: начисление сохранится, а выплату проведёте кнопкой «Выплатить» после открытия смены.' : 'Сумма уйдёт расходом из кассы.'} '
            'Начисление за этот период делается один раз — переиграть его '
            'будет нельзя.',
        confirmLabel: 'Начислить',
        needsReason: gate == _Gate.needsOverride,
        // Способ выплаты при закрытой кассе не спрашиваем: выплаты сейчас
        // не будет, его выберут при «Выплатить».
        askMethod: gate != _Gate.blocked,
      ),
    );
    if (choice == null || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final repo = ref.read(payrollRepositoryProvider);
    // Признак неполноты передаём явно: репозиторий откажет в начислении, а
    // не предупредит. Выплата необратима — она сразу пишет расход кассы, и
    // доплатить разницу потом никто не вспомнит.
    final truncated =
        ref.read(payrollProvider(_range)).valueOrNull?.truncated ?? false;
    setState(() => _busy.add(e.performerId));
    try {
      await repo.accrueAndPay(
        earnings: e,
        range: _range,
        method: choice.method,
        truncated: truncated,
        overrideReason: choice.overrideReason,
      );
      messenger.showSnackBar(
        SnackBar(content: Text('Начислено и выплачено ${_som(amount)}')),
      );
    } on WriteNotConfirmed catch (err) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(err.toString()),
          duration: const Duration(seconds: 8),
        ),
      );
    } catch (err) {
      // При закрытой кассе это ожидаемый исход: начисление сохранено,
      // выплата — после открытия смены. Текст слоя данных говорит это сам;
      // красным его не красим, чтобы «начислено» не читалось как сбой.
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(err)),
          duration: const Duration(seconds: 8),
          backgroundColor: gate == _Gate.blocked ? null : AppColors.red,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _busy.remove(e.performerId));
        ref.invalidate(payrollProvider(_range));
      }
    }
  }
}

/// Что можно с выплатой при данном состоянии кассы.
enum _Gate { allowed, needsOverride, blocked }

/// Касса закрыта без права исключения — выплаты нет; с правом — только
/// исключением с причиной; «неизвестно» не запрещаем по догадке — решат
/// правила.
_Gate _gateOf(CashAvailability cash) {
  if (cash.blocksMoney) return _Gate.blocked;
  if (cash.requiresOverrideReason) return _Gate.needsOverride;
  return _Gate.allowed;
}

/// Причина исключения «без смены»: длина по `trim()`, как в правилах.
String? _validateReason(String? reason) {
  final r = reason?.trim() ?? '';
  if (r.length < kOverrideReasonMinLength) {
    return 'Причина — не короче $kOverrideReasonMinLength символов';
  }
  return null;
}

/// Ответ окна выплаты: способ и причина исключения (если касса закрыта).
class _PayoutChoice {
  const _PayoutChoice({required this.method, this.overrideReason});

  final String method;
  final String? overrideReason;
}

/// Окно подтверждения начисления/выплаты: способ выплаты и — при закрытой
/// кассе у права `cash.override` — обязательная причина исключения.
///
/// Способ спрашивается здесь, потому что раньше выплата всегда уходила
/// «наличными»: процент, переведённый врачу на карту, в кассе числился
/// выданным из ящика, и пересчёт смены не сходился ровно на эту сумму.
class _PayoutDialog extends StatefulWidget {
  const _PayoutDialog({
    required this.title,
    required this.message,
    required this.confirmLabel,
    required this.needsReason,
    this.askMethod = true,
  });

  final String title;
  final String message;
  final String confirmLabel;
  final bool needsReason;
  final bool askMethod;

  @override
  State<_PayoutDialog> createState() => _PayoutDialogState();
}

class _PayoutDialogState extends State<_PayoutDialog> {
  final _reason = TextEditingController();
  String _method = kPayCash;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reasonError = widget.needsReason
        ? _validateReason(_reason.text)
        : null;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.message,
                style: const TextStyle(fontSize: 13, color: AppColors.sub),
              ),
              if (widget.askMethod) ...[
                const SizedBox(height: 14),
                const Text(
                  'Как выплачиваем',
                  style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
                const SizedBox(height: 6),
                PayMethodSelector(
                  value: _method,
                  onChanged: (m) => setState(() => _method = m),
                ),
              ],
              if (widget.needsReason) ...[
                const SizedBox(height: 14),
                const Text(
                  'Касса закрыта — выплата пройдёт как исключение «без '
                  'смены». Причина попадёт в расход, отчёты и журнал.',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.amber,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _reason,
                  autofocus: true,
                  maxLength: 160,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'Причина выплаты без смены',
                    isDense: true,
                    errorText: _reason.text.isEmpty ? null : reasonError,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: reasonError != null
              ? null
              : () => Navigator.pop(
                  context,
                  _PayoutChoice(
                    method: _method,
                    overrideReason: widget.needsReason
                        ? _reason.text.trim()
                        : null,
                  ),
                ),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
