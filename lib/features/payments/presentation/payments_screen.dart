import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/export/xlsx_export.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/detail_sheet.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/patient_search.dart';
import '../../../core/widgets/pay_method_selector.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart' show currentClinicProvider;
import '../../finance/domain/finance_ledger.dart';
import '../../finance/domain/ledger_operation.dart';
import '../../finance/domain/shift_report.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../../reception/domain/reception_lines.dart' show labReceptionEnabled;
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/staff_member.dart';
import '../application/cash_providers.dart';
import '../data/pending_payment_attempts.dart';
import '../data/cash_adjustments_repository.dart';
import '../data/cash_register_repository.dart';
import '../data/cash_repository.dart'
    show cashRepositoryProvider, todayWithdrawalsProvider;
import '../data/expenses_repository.dart';
import '../data/invoices_repository.dart';
import '../data/payments_repository.dart';
import '../data/refunds_repository.dart';
import '../domain/cash_shift.dart';
import '../domain/expense_category.dart';
import '../domain/fiscal.dart';
import '../domain/payment.dart';
import '../domain/service_item.dart';
import 'cash_dialogs.dart';
import 'cash_operation_tile.dart';
import 'cash_refund_action.dart';
import 'cash_report_pdf.dart';
import 'cash_shift_line_card.dart';
import 'cash_shift_screen.dart';
import 'cash_ui_logic.dart';
import 'awaiting_payment_tab.dart';
import 'payment_receipt_dialog.dart';
import 'receipt_print.dart';
import '../../../core/auth/temp_rights.dart' show tempRightButtonSuffix;
import 'receipt_settings_dialog.dart';
import 'service_picker.dart';

String _som(num v) => formatMoney(v.toString());

/// Дата+время для детального просмотра, локальное время `dd.MM.yyyy HH:mm`.
String _fmtDateTime(DateTime? d) {
  if (d == null) return '';
  final l = d.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(l.day)}.${two(l.month)}.${l.year} ${two(l.hour)}:${two(l.minute)}';
}

/// `2026-11-16` → `16.11.2026`.
String _dmy(String iso) {
  final p = iso.split('-');
  return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : iso;
}

/// SnackBar-хелпер экрана кассы.
void _snack(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(msg), backgroundColor: error ? AppColors.red : null),
  );
}

/// Долгая подготовка (чтение с сервера) с окном «подождите»: кассир видит,
/// что нажатие принято, и не жмёт второй раз. Ошибка — словами.
Future<T?> _withProgress<T>(
  BuildContext context,
  String text,
  Future<T> Function() run,
) async {
  final nav = Navigator.of(context, rootNavigator: true);
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 16),
              Expanded(child: Text(text)),
            ],
          ),
        ),
      ),
    ),
  );
  try {
    final r = await run();
    nav.pop();
    return r;
  } catch (e) {
    nav.pop();
    if (context.mounted) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Не получилось'),
          content: Text(friendlyError(e)),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Понятно'),
            ),
          ],
        ),
      );
    }
    return null;
  }
}

/// Касса: состояние смены, сводка текущей смены (одна формула —
/// `CashSummary` с документами возврата и корректировками), платежи и
/// операции кассы, открытие и закрытие смены с полным отчётом, возвраты,
/// внесения, изъятия, расходы, корректировки, сторно. Валюта — KGS «сом».
///
/// ЧТО ИЗМЕНИЛОСЬ И ЗАЧЕМ. Раньше экран считал сводку по выборкам «за
/// сегодня» без документов возврата и корректировок: частичные возвраты,
/// внесения и вчерашние операции смены, идущей через полночь, на нём не
/// были видны, а закрытие смены писало число, посчитанное экраном. Теперь
/// смену определяет замок кассы, сводку — `currentCashSummaryProvider`,
/// а закрытие пересчитывает отчёт с сервера и сохраняет снимок.
class PaymentsScreen extends ConsumerWidget {
  const PaymentsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('payments.read') ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Касса')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав для доступа к кассе.',
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }

    final canCreate = user?.can('payments.create') ?? false;
    final canManageServices = user?.can('services.manage') ?? false;
    // Модуль «ККМ»: у клиники без кассового аппарата о ККМ на экране нет ни
    // слова — ни кнопки фискальных смен, ни пометок «без чека ККМ», ни
    // привязки номера. Раньше их видела каждая клиника с Кассой.
    final kkmOn = ref.watch(kkmEnabledProvider);
    final canKkm =
        kkmOn &&
        (user?.can('kkm.manage') ?? false) &&
        ref.watch(moduleOnProvider(kModPayments));
    final availability = ref.watch(cashAvailabilityProvider);
    final viewAsync = ref.watch(currentCashSummaryProvider);
    final stale =
        ref.watch(staleOpenShiftsProvider).valueOrNull ?? const <CashShift>[];
    final names = cashStaffNames(ref, user);
    // Где у вошедшего действует исключение «без смены»: шапка обещает его
    // только там, где у человека есть кнопка (cash.override без
    // payments.create — это не «вам доступно исключение» в кассе).
    final reach = cashOverrideReach(
      hasOverride: availability.canOverride,
      can: (p) => user?.can(p) ?? false,
      payrollOn: ref.watch(moduleOnProvider(kModPayroll)),
    );

    // Новая оплата: при открытой смене — обычная; при закрытой кассе — только
    // как исключение у того, у кого есть cash.override И payments.create; без
    // права — кнопки нет (шапка объясняет почему). «Неизвестно» — пусть
    // решают правила.
    Widget? fab;
    if (canCreate) {
      if (availability.requiresOverrideReason && reach.money) {
        fab = FloatingActionButton.extended(
          backgroundColor: AppColors.amber,
          onPressed: () => _newPayment(context, ref, overrideMode: true),
          icon: const Icon(Icons.lock_clock_outlined),
          label: Text(
            'Провести без смены${tempRightButtonSuffix(user, 'cash.override')}',
          ),
        );
      } else if (availability.isOpen ||
          availability.status == CashStatus.unknown) {
        fab = FloatingActionButton.extended(
          onPressed: () => _newPayment(context, ref),
          icon: const Icon(Icons.add_card),
          // Временное право — срок на кнопке (5е, ТЗ 5.9).
          label: Text(
            'Новый платёж${tempRightButtonSuffix(user, 'payments.create')}',
          ),
        );
      }
    }

    final actions = <Widget>[
      // Прайс живёт на экране «Направления и услуги» ('/directions'):
      // услуга принадлежит направлению, и править цену в отрыве от него
      // значило бы снова завести прайс, которого Регистратура не видит.
      if (canManageServices)
        IconButton(
          tooltip: 'Прайс-лист',
          icon: const Icon(Icons.sell_outlined, size: 20),
          onPressed: () => context.push('/directions'),
        ),
      if (canKkm)
        IconButton(
          tooltip: 'ККМ: фискальные смены и Z-отчёты',
          icon: const Icon(Icons.receipt_long_outlined, size: 20),
          onPressed: () => context.push('/kkm'),
        ),
      IconButton(
        tooltip: 'Печать чеков: бумага, копии, автопечать',
        icon: const Icon(Icons.print_outlined, size: 20),
        onPressed: () => showReceiptSettings(context),
      ),
      IconButton(
        tooltip: 'История кассы и смен',
        icon: const Icon(Icons.history, size: 20),
        onPressed: () => context.push('/cash-history'),
      ),
      IconButton(
        tooltip: 'Отчёт кассы (печать / Excel)',
        icon: const Icon(Icons.summarize_outlined, size: 20),
        onPressed: () => _exportReport(context, ref, names),
      ),
      IconButton(
        tooltip: 'Обновить',
        icon: const Icon(Icons.refresh, size: 20),
        onPressed: () => _refreshAll(ref),
      ),
    ];
    // Тело НЕ заворачивается целиком в загрузку: состояние кассы и
    // управление сменой видны всегда, а сбой сводки показывается на месте
    // сводки (раньше сбой одного запроса прятал и кнопки смены).
    final cashBody = SafeArea(
      child: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= 1100;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: wide ? 1200 : 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Незакрытые смены вне замка — ПЕРВЫМИ: пока они
                      // висят, их деньги не сверены, а новую смену поверх
                      // них система не откроет.
                      for (final st in stale)
                        _StaleShiftCard(
                          shift: st,
                          canManage: canCreate,
                          onClose: () =>
                              _closeShift(context, ref, st, stale: true),
                        ),
                      _CashHeader(
                        availability: availability,
                        cashierName: availability.shift == null
                            ? null
                            : cashStaffName(
                                availability.shift!.openedBy,
                                names,
                              ),
                        canCreate: canCreate,
                        reach: reach,
                        canAdjust: user?.can('cash.adjust') ?? false,
                        blockedBy: stale.isEmpty ? null : stale.first,
                        onRetry: () => _refreshAll(ref),
                        onOpen: () => _openShift(context, ref),
                        onClose: () =>
                            _closeShift(context, ref, availability.shift!),
                        onDeposit: () => _deposit(context, ref),
                        onWithdraw: () => _withdraw(context, ref, availability),
                        onExpense: () => _expense(context, ref, availability),
                        onCorrection: () => _correction(context, ref),
                        onShiftCard: availability.shift == null
                            ? null
                            : () => openShiftCard(
                                context,
                                availability.shift!.id,
                              ),
                      ),
                      const SizedBox(height: 16),
                      viewAsync.when(
                        skipLoadingOnReload: true,
                        loading: () => const Padding(
                          padding: EdgeInsets.symmetric(vertical: 32),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                        error: (e, _) => _InlineError(
                          text:
                              'Сводка кассы не загрузилась: '
                              '${friendlyError(e)}. Суммы неизвестны — это '
                              'НЕ ноль.',
                          onRetry: () => _refreshAll(ref),
                        ),
                        data: (view) => _CashBody(
                          view: view,
                          availability: availability,
                          names: names,
                          wide: wide,
                          canRefund: user?.can('payments.refund') ?? false,
                          kkmOn: kkmOn,
                          canFiscalize:
                              kkmOn &&
                              ((user?.can('payments.create') ?? false) ||
                                  (user?.can('kkm.manage') ?? false)),
                          canAdjust: user?.can('cash.adjust') ?? false,
                          onRefund: (p, access) =>
                              startCashRefund(context, ref, p, access),
                          onAttachFiscal: (p) => _attachFiscal(context, ref, p),
                          onVoid: (op) => _void(context, ref, view, op),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );

    // «К оплате» (K4, фаза 4б) — только у клиники СЕССИИ с модулем
    // `lab_reception`: закрыто, пока документ клиники неизвестен или чужой
    // (`labReceptionEnabled`). У «Цадмир (основная)» «Касса» — прежняя, без
    // вкладок: ни одной новой кнопки у живой кассы.
    final awaitingTab = labReceptionEnabled(
      clinic: ref.watch(currentClinicProvider).valueOrNull,
      sessionClinicId: ClinicScope.current,
      moduleOn: ref.watch(moduleOnProvider(kModLabReception)),
    );
    if (!awaitingTab) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Касса'), actions: actions),
        floatingActionButton: fab,
        body: cashBody,
      );
    }
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(
          title: const Text('Касса'),
          actions: actions,
          bottom: const TabBar(
            tabs: [
              Tab(key: Key('cash-tab-cash'), text: 'Касса'),
              Tab(key: Key('cash-tab-awaiting'), text: 'К оплате'),
            ],
          ),
        ),
        floatingActionButton: fab,
        body: TabBarView(
          children: [
            cashBody,
            const SafeArea(child: AwaitingPaymentTab()),
          ],
        ),
      ),
    );
  }
}

/// Переподписка на все источники кассы (кнопка «Обновить» и «Повторить»).
void _refreshAll(WidgetRef ref) {
  ref.invalidate(cashRegisterProvider);
  ref.invalidate(currentShiftProvider);
  ref.invalidate(staleOpenShiftsProvider);
  ref.invalidate(todayPaymentsProvider);
  ref.invalidate(todayRefundsProvider);
  ref.invalidate(todayRefundDocsProvider);
  ref.invalidate(todayExpensesProvider);
  ref.invalidate(todayWithdrawalsProvider);
  ref.invalidate(todayAdjustmentsProvider);
  ref.invalidate(todayInvoicesProvider);
  ref.invalidate(expenseCategoriesProvider);
}

// ─────────────────────────────────────────────────────────────────────────────
// Действия
// ─────────────────────────────────────────────────────────────────────────────

Future<void> _newPayment(
  BuildContext context,
  WidgetRef ref, {
  bool overrideMode = false,
}) async {
  final created = await showDialog<Payment>(
    context: context,
    builder: (_) => _NewPaymentDialog(overrideMode: overrideMode),
  );
  if (created != null && context.mounted) {
    await showPaymentReceipt(context, created, afterPayment: true);
  }
}

/// Открыть смену: остаток на начало предзаполнен пересчётом прошлой смены,
/// при расхождении — причина.
Future<void> _openShift(BuildContext context, WidgetRef ref) async {
  final stale =
      ref.read(staleOpenShiftsProvider).valueOrNull ?? const <CashShift>[];
  if (stale.isNotEmpty) {
    // Кнопка в этом состоянии и так недоступна, но защищаемся: смену поверх
    // незакрытой открывать нельзя — сверка обеих развалится.
    await _closeShift(context, ref, stale.first, stale: true);
    return;
  }
  final register =
      ref.read(cashAvailabilityProvider).register ??
      ref.read(cashRegisterProvider).valueOrNull?.register;
  final repo = ref.read(cashRegisterRepositoryProvider);
  final shift = await showDialog<CashShift>(
    context: context,
    builder: (_) => CashOpenShiftDialog(
      register: register,
      onOpen: (opening, reason) =>
          repo.openShift(opening: opening, reason: reason),
    ),
  );
  if (shift != null && context.mounted) {
    _snack(
      context,
      'Смена открыта · на начало ${cashMoney(shift.openingAmount)}',
    );
  }
}

/// Закрыть смену: отчёт с сервера → окно с полным отчётом и пересчётом →
/// снимок → печать.
Future<void> _closeShift(
  BuildContext context,
  WidgetRef ref,
  CashShift shift, {
  bool stale = false,
}) async {
  final repo = ref.read(cashRegisterRepositoryProvider);
  final prepared = await _withProgress(
    context,
    'Собираем отчёт смены с сервера…',
    () => repo.prepareClose(shift.id),
  );
  if (prepared == null || !context.mounted) return;
  final result = await showDialog<ShiftCloseResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => CashCloseShiftDialog(
      shift: prepared.shift,
      report: prepared.report,
      title: stale ? 'Закрыть смену за ${_dmy(shift.day)}' : 'Закрыть смену',
      notes: <String>[
        if (stale)
          'Эта смена осталась открытой с ${_dmy(shift.day)}. Пересчитайте '
              'деньги в ящике — ночью они никуда не делись — и введите факт.',
      ],
      onReload: () async => (await repo.prepareClose(shift.id)).report,
      onClose: (counted, reason, seen) => repo.closeShift(
        shiftId: shift.id,
        counted: counted,
        differenceReason: reason,
        expectedSeen: seen,
      ),
    ),
  );
  if (result == null || !context.mounted) return;
  final names = cashStaffNames(ref, ref.read(authControllerProvider).user);
  await showDialog<void>(
    context: context,
    builder: (_) => CashShiftClosedDialog(
      result: result,
      onPrint: () => _printClosedShift(context, ref, shift.id, names),
    ),
  );
}

/// Печать только что закрытой смены — из СНИМКА, перечитанного с сервера
/// (с серверным временем закрытия и объяснением расхождения).
Future<void> _printClosedShift(
  BuildContext context,
  WidgetRef ref,
  String shiftId,
  Map<String, String> names,
) async {
  ref.invalidate(shiftDetailsProvider(shiftId));
  final d = await _withProgress(
    context,
    'Готовим отчёт смены к печати…',
    () => ref.read(shiftDetailsProvider(shiftId).future),
  );
  if (d == null || !context.mounted) return;
  try {
    await printCashReport(
      report: d.printable,
      meta: shiftReportMeta(d, names),
      brand: ref.read(pdfBrandProvider),
    );
  } catch (e) {
    if (context.mounted) _snack(context, friendlyError(e), error: true);
  }
}

Future<void> _deposit(BuildContext context, WidgetRef ref) async {
  final done = await showDialog<Object?>(
    context: context,
    builder: (_) => CashDepositDialog(
      onSubmit: (amount, reason) => ref
          .read(cashAdjustmentsRepositoryProvider)
          .deposit(amount: amount, reason: reason),
    ),
  );
  if (done != null && context.mounted) _snack(context, 'Внесение проведено');
}

Future<void> _correction(BuildContext context, WidgetRef ref) async {
  final done = await showDialog<Object?>(
    context: context,
    builder: (_) => CashCorrectionDialog(
      onSubmit: (type, amount, method, reason) => ref
          .read(cashAdjustmentsRepositoryProvider)
          .correction(
            type: type,
            amount: amount,
            method: method,
            reason: reason,
          ),
    ),
  );
  if (done != null && context.mounted) {
    _snack(context, 'Корректировка проведена');
  }
}

Future<void> _withdraw(
  BuildContext context,
  WidgetRef ref,
  CashAvailability a,
) async {
  final done = await showDialog<Object?>(
    context: context,
    builder: (_) => CashWithdrawDialog(
      needsOverride: a.requiresOverrideReason,
      onSubmit: (amount, reason, override) => ref
          .read(cashRepositoryProvider)
          .withdraw(amount, reason, overrideReason: override),
    ),
  );
  if (done != null && context.mounted) _snack(context, 'Изъятие оформлено');
}

Future<void> _expense(
  BuildContext context,
  WidgetRef ref,
  CashAvailability a,
) async {
  final done = await showDialog<Object?>(
    context: context,
    builder: (_) => CashExpenseDialog(
      needsOverride: a.requiresOverrideReason,
      onSubmit: (input) async {
        final repo = ref.read(expensesRepositoryProvider);
        // Новая статья — в справочник (сравнение без учёта регистра).
        final stored =
            ref.read(expenseCategoriesProvider).valueOrNull ??
            const <ExpenseCategory>[];
        final known = <String>{
          for (final n in kDefaultExpenseCategories) n.toLowerCase(),
          for (final c in stored) c.name.toLowerCase(),
        };
        if (!known.contains(input.category.toLowerCase())) {
          await repo.addCategory(input.category);
          ref.invalidate(expenseCategoriesProvider);
        }
        await repo.addExpense(
          amount: input.amount,
          category: input.category,
          description: input.description,
          method: input.method,
          overrideReason: input.overrideReason,
        );
      },
    ),
  );
  if (done != null && context.mounted) _snack(context, 'Расход проведён');
}

/// Сторно расхода или изъятия (право `cash.adjust`).
Future<void> _void(
  BuildContext context,
  WidgetRef ref,
  CashSummaryView view,
  LedgerOperation op,
) async {
  final repo = ref.read(cashAdjustmentsRepositoryProvider);
  Future<void> Function(String reason)? action;
  String description = '';
  if (op.collection == 'cash_expenses') {
    final e = view.docs.expenses.where((x) => x.id == op.docId).firstOrNull;
    if (e != null) {
      description = 'Расход ${cashMoney(e.amount)} · ${e.category}';
      action = (r) => repo.voidExpense(e, reason: r);
    }
  } else if (op.collection == 'cash_withdrawals') {
    final w = view.docs.withdrawals.where((x) => x.id == op.docId).firstOrNull;
    if (w != null) {
      description =
          'Изъятие ${cashMoney(w.amount)}${w.reason == null ? '' : ' · ${w.reason}'}';
      action = (r) => repo.voidWithdrawal(w, reason: r);
    }
  }
  if (action == null) return;
  final done = await showDialog<Object?>(
    context: context,
    builder: (_) => CashVoidDialog(
      title: op.collection == 'cash_expenses'
          ? 'Сторно расхода'
          : 'Сторно изъятия',
      description: description,
      onSubmit: action!,
    ),
  );
  if (done != null && context.mounted) {
    _snack(context, 'Сторно проведено — запись перечёркнута и выбыла из сумм');
  }
}

/// Привязать номер чека ККМ к уже проведённому платежу (один раз).
///
/// Отдельным действием, а не полем в форме оплаты: ККМ ломается, и требовать
/// номер В МОМЕНТ платежа значит останавливать кассу вместе с аппаратом.
Future<void> _attachFiscal(
  BuildContext context,
  WidgetRef ref,
  Payment p,
) async {
  final number = await showDialog<String>(
    context: context,
    builder: (_) => _FiscalNumberDialog(payment: p),
  );
  if (number == null || number.isEmpty) return;
  try {
    await ref.read(paymentsRepositoryProvider).attachFiscalNumber(p.id, number);
    if (context.mounted) _snack(context, 'Чек № $number привязан');
  } on WriteNotConfirmed {
    // Номер в очереди и уйдёт сам: «не проводите повторно» из общего текста
    // про платёж здесь сбивало бы с толку, а повторный ввод упёрся бы в «уже
    // есть чек».
    if (context.mounted) _snack(context, kFiscalQueuedMessage);
  } catch (e) {
    // Окно ввода уже закрыто: «нажмите «Позже»» здесь было бы не о чем —
    // говорим, где номер привязать потом.
    if (context.mounted) {
      _snack(
        context,
        fiscalAttachErrorText(friendlyError(e), FiscalAttachPlace.cashList),
        error: true,
      );
    }
  }
}

/// Отчёт кассы: у открытой смены — промежуточный отчёт смены, без смены —
/// движение за сегодня. Числа — из той же сводки, что на экране.
Future<void> _exportReport(
  BuildContext context,
  WidgetRef ref,
  Map<String, String> names,
) async {
  final view = ref.read(currentCashSummaryProvider).valueOrNull;
  if (view == null) {
    _snack(
      context,
      'Сводка кассы ещё не загрузилась — отчёт строить не из чего.',
      error: true,
    );
    return;
  }
  final shift = view.shift;
  final today = PaymentsRepository.todayIso();
  final warnings = <String>[
    ...completenessProblems(view.completeness),
    if (view.fromCache) 'часть данных — из памяти устройства, без связи',
  ];
  final meta = shift == null
      ? CashReportMeta(
          title: 'Движение кассы за день',
          periodLine: 'За ${_dmy(today)} · смена не открыта',
          fileName: 'Касса_$today',
          hasShift: false,
          source: 'Операции за день без смены — это не остаток в ящике',
          warnings: warnings,
        )
      : CashReportMeta(
          title: 'Отчёт смены кассы (промежуточный)',
          periodLine:
              'Смена ${_dmy(shift.day)} · открыта ${_fmtDateTime(shift.openedAt)}'
              ' · на ${_fmtDateTime(DateTime.now())}',
          fileName: 'Смена_кассы_${shift.day}_промежуточный',
          source: 'Смена открыта — числа на момент печати',
          cashier: cashStaffName(shift.openedBy, names),
          openingReason: shift.openingReason,
          warnings: warnings,
        );
  final format = await pickExportFormat(context);
  if (format == null || !context.mounted) return;
  try {
    if (format == ExportFormat.printPdf) {
      await printCashReport(
        report: view.report,
        meta: meta,
        brand: ref.read(pdfBrandProvider),
      );
    } else {
      await exportCashReportXlsx(report: view.report, meta: meta);
    }
  } catch (e) {
    if (context.mounted) _snack(context, friendlyError(e), error: true);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Шапка кассы
// ─────────────────────────────────────────────────────────────────────────────

/// Состояние кассы словами и управление сменой.
///
/// Действия видны только тому, у кого есть право: открыть/закрыть смену,
/// внести, изъять, провести расход — `payments.create`; корректировка —
/// `cash.adjust`. При закрытой кассе денежные кнопки не показываются вовсе,
/// а шапка говорит, что сейчас нельзя и что работает.
class _CashHeader extends StatelessWidget {
  const _CashHeader({
    required this.availability,
    required this.cashierName,
    required this.canCreate,
    required this.reach,
    required this.canAdjust,
    required this.blockedBy,
    required this.onRetry,
    required this.onOpen,
    required this.onClose,
    required this.onDeposit,
    required this.onWithdraw,
    required this.onExpense,
    required this.onCorrection,
    required this.onShiftCard,
  });

  final CashAvailability availability;
  final String? cashierName;
  final bool canCreate;

  /// Где у вошедшего действует исключение «без смены».
  final CashOverrideReach reach;
  final bool canAdjust;
  final CashShift? blockedBy;
  final VoidCallback onRetry;
  final VoidCallback onOpen;
  final VoidCallback onClose;
  final VoidCallback onDeposit;
  final VoidCallback onWithdraw;
  final VoidCallback onExpense;
  final VoidCallback onCorrection;
  final VoidCallback? onShiftCard;

  @override
  Widget build(BuildContext context) {
    final a = availability;
    final t = cashHeaderText(
      a,
      now: DateTime.now(),
      reach: reach,
      cashierName: cashierName,
    );
    final (Color fg, Color bg, IconData icon) = switch (a.status) {
      CashStatus.open => (
        AppColors.green,
        AppColors.greenBg,
        Icons.lock_open_rounded,
      ),
      CashStatus.closed || CashStatus.closedWithOverride => (
        AppColors.red,
        AppColors.redBg,
        Icons.lock_outline_rounded,
      ),
      CashStatus.unknown => (
        AppColors.amber,
        AppColors.amberBg,
        Icons.help_outline_rounded,
      ),
      CashStatus.notUsed => (
        AppColors.sub,
        AppColors.line2,
        Icons.info_outline,
      ),
    };

    final actions = <Widget>[
      if (a.isOpen && canCreate) ...[
        FilledButton.icon(
          onPressed: onClose,
          icon: const Icon(Icons.stop_circle_outlined, size: 18),
          label: const Text('Закрыть смену'),
        ),
        OutlinedButton.icon(
          onPressed: onDeposit,
          icon: const Icon(Icons.south_west, size: 18),
          label: const Text('Внесение'),
        ),
        OutlinedButton.icon(
          onPressed: onWithdraw,
          icon: const Icon(Icons.north_east, size: 18),
          label: const Text('Изъять'),
        ),
        OutlinedButton.icon(
          onPressed: onExpense,
          icon: const Icon(Icons.shopping_cart_checkout, size: 18),
          label: const Text('Расход'),
        ),
      ],
      if (a.isOpen && canAdjust)
        OutlinedButton.icon(
          onPressed: onCorrection,
          icon: const Icon(Icons.edit_note, size: 18),
          label: const Text('Корректировка'),
        ),
      if (a.isOpen && onShiftCard != null)
        TextButton.icon(
          onPressed: onShiftCard,
          icon: const Icon(Icons.article_outlined, size: 18),
          label: const Text('Карточка смены'),
        ),
      if ((a.status == CashStatus.closed ||
              a.status == CashStatus.closedWithOverride) &&
          canCreate)
        blockedBy == null
            ? FilledButton.icon(
                onPressed: onOpen,
                icon: const Icon(Icons.play_arrow, size: 18),
                label: const Text('Открыть смену'),
              )
            : Tooltip(
                message: 'Сначала закройте смену за ${_dmy(blockedBy!.day)}',
                child: const FilledButton(
                  onPressed: null,
                  child: Text('Открыть смену'),
                ),
              ),
      // Исключение «без смены» — только у того, у кого есть cash.override
      // И право проводить деньги (payments.create): каждая такая операция с
      // причиной.
      if (a.status == CashStatus.closedWithOverride && reach.money) ...[
        OutlinedButton.icon(
          onPressed: onWithdraw,
          icon: const Icon(Icons.north_east, size: 18),
          label: const Text('Изъятие без смены'),
        ),
        OutlinedButton.icon(
          onPressed: onExpense,
          icon: const Icon(Icons.shopping_cart_checkout, size: 18),
          label: const Text('Расход без смены'),
        ),
      ],
      if (a.status == CashStatus.unknown)
        TextButton.icon(
          onPressed: onRetry,
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Повторить'),
        ),
    ];

    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: fg),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.title,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: fg,
                      ),
                    ),
                    if (t.subtitle != null && t.subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        t.subtitle!,
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.ink,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    for (final l in t.lines) ...[
                      const SizedBox(height: 4),
                      Text(
                        l,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.sub,
                        ),
                      ),
                    ],
                    if (blockedBy != null && !a.isOpen) ...[
                      const SizedBox(height: 4),
                      // «Откроете» — только тому, у кого есть кнопка смены:
                      // главному бухгалтеру обещание было бы пустым.
                      Text(
                        canCreate
                            ? 'Новую смену откроете после закрытия смены за '
                                  '${_dmy(blockedBy!.day)} — она выше.'
                            : 'Новую смену откроют после закрытия смены за '
                                  '${_dmy(blockedBy!.day)} — она выше.',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.red,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (t.warning != null) ...[
            const SizedBox(height: 10),
            CashNote(text: t.warning!, tone: CashTone.warning),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ],
      ),
    );
  }
}

/// Незакрытая смена вне замка кассы («сирота»).
///
/// Красная, потому что это не настройка, а несведённые деньги: пока смена
/// висит, ни недостачи, ни излишка за те дни никто не знает.
class _StaleShiftCard extends StatelessWidget {
  const _StaleShiftCard({
    required this.shift,
    required this.canManage,
    required this.onClose,
  });

  final CashShift shift;
  final bool canManage;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.redBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: AppColors.red),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Смена за ${_dmy(shift.day)} не закрыта',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: AppColors.red,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'открыта ${_fmtDateTime(shift.openedAt)} · на начало '
                  '${cashMoney(shift.openingAmount)}. Деньги этой смены не '
                  'сверены. '
                  '${canManage ? 'Пересчитайте кассу и закройте её — после этого можно открыть новую смену.' : 'Закрыть её и открыть новую может сотрудник кассы (право проводить оплату).'}',
                  style: const TextStyle(fontSize: 12.5, color: AppColors.red),
                ),
              ],
            ),
          ),
          if (canManage) ...[
            const SizedBox(width: 10),
            FilledButton(
              onPressed: onClose,
              style: FilledButton.styleFrom(backgroundColor: AppColors.red),
              child: const Text('Закрыть'),
            ),
          ],
        ],
      ),
    ),
  );
}

/// Ошибка части экрана — на месте этой части, а не вместо всего экрана.
class _InlineError extends StatelessWidget {
  const _InlineError({required this.text, required this.onRetry});

  final String text;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: AppColors.redBg,
      borderRadius: BorderRadius.circular(AppColors.rField),
    ),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: const TextStyle(fontSize: 12.5, color: AppColors.red),
          ),
        ),
        TextButton(onPressed: onRetry, child: const Text('Повторить')),
      ],
    ),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Сводка, платежи, операции
// ─────────────────────────────────────────────────────────────────────────────

class _CashBody extends StatelessWidget {
  const _CashBody({
    required this.view,
    required this.availability,
    required this.names,
    required this.wide,
    required this.canRefund,
    required this.kkmOn,
    required this.canFiscalize,
    required this.canAdjust,
    required this.onRefund,
    required this.onAttachFiscal,
    required this.onVoid,
  });

  final CashSummaryView view;
  final CashAvailability availability;
  final Map<String, String> names;
  final bool wide;
  final bool canRefund;

  /// Модуль «ККМ» у клиники.
  final bool kkmOn;
  final bool canFiscalize;
  final bool canAdjust;
  final void Function(Payment p, RefundAccess access) onRefund;
  final void Function(Payment p) onAttachFiscal;
  final void Function(LedgerOperation op) onVoid;

  /// Кнопка «Сторно» — как в правилах (voidShiftOk): только в ОТКРЫТОЙ
  /// смене самой записи; запись «без смены» — только исключением
  /// cash.override, не выключенным у клиники. Смена берётся из САМОГО
  /// документа: у операции ленты [LedgerOperation.shiftId] бывает выведен по
  /// времени, а правила смотрят поле shift_id записи.
  bool _voidable(LedgerOperation op, CashShift? shift) {
    final String? docShift;
    if (op.collection == 'cash_expenses') {
      final e = view.docs.expenses.where((x) => x.id == op.docId).firstOrNull;
      if (e == null) return false;
      docShift = e.shiftId;
    } else {
      final w = view.docs.withdrawals
          .where((x) => x.id == op.docId)
          .firstOrNull;
      if (w == null) return false;
      docShift = w.shiftId;
    }
    if (docShift == null || docShift.isEmpty) return availability.canOverride;
    return shift != null && shift.isOpen && docShift == shift.id;
  }

  @override
  Widget build(BuildContext context) {
    final s = view.summary;
    final r = view.report;
    final shift = view.shift;
    final c = view.completeness;
    bool known(String section) => !c.isFailed(section);
    final drawerKnown =
        known(kSecPayments) &&
        known(kSecRefunds) &&
        known(kSecExpenses) &&
        known(kSecWithdrawals) &&
        known(kSecAdjustments);
    String money(num v, bool k) => k ? cashMoney(v) : '—';

    final ops = cashScreenOperations(shift: shift, docs: view.docs);
    final cashOps = <LedgerOperation>[
      for (final op in ops.current)
        if (!op.isIncome) op,
    ];
    final outsideOps = <LedgerOperation>[
      for (final op in ops.outside)
        if (!op.isIncome) op,
    ];

    // Платежи: открытой смены — и отдельно сегодняшние вне смены, чтобы
    // ничего не пропадало молча.
    final payments = List<Payment>.of(view.docs.payments)
      ..sort((a, b) {
        final x = a.createdAt, y = b.createdAt;
        if (x == null && y == null) return 0;
        if (x == null) return -1;
        if (y == null) return 1;
        return y.compareTo(x);
      });
    final inShift = <Payment>[];
    final outside = <Payment>[];
    for (final p in payments) {
      if (shift == null ||
          belongsToShift(shift, shiftId: p.shiftId, at: p.createdAt)) {
        inShift.add(p);
      } else if (p.day == PaymentsRepository.todayIso()) {
        outside.add(p);
      }
    }
    // Возврат — по одному правилу с карточкой смены и историей
    // (`refundAccess`). Здесь неактивную кнопку не показываем вовсе: шапка
    // кассы уже говорит, что при закрытой кассе возвраты недоступны.
    RefundAccess refundOf(Payment p) =>
        refundAccess(payment: p, canRefund: canRefund, cash: availability);

    final kpis = LayoutBuilder(
      builder: (context, box) {
        final drawer = KpiCard(
          icon: Icons.account_balance_wallet_outlined,
          value: money(r.expectedCash, drawerKnown),
          label: shift != null
              ? 'В кассе (наличные, ожидается)'
              : 'Наличные за день (без остатка)',
          accent: true,
        );
        final rest = <Widget>[
          KpiCard(
            icon: Icons.payments_outlined,
            value: money(r.income.total, known(kSecPayments)),
            label: shift != null ? 'Поступило за смену' : 'Поступило сегодня',
          ),
          KpiCard(
            icon: Icons.undo_outlined,
            value: money(r.refunds.total, known(kSecRefunds)),
            label: 'Возвраты',
          ),
          KpiCard(
            icon: Icons.shopping_cart_checkout,
            value: money(r.expenses.total, known(kSecExpenses)),
            label: 'Расходы',
          ),
          KpiCard(
            icon: Icons.north_east,
            value: money(r.withdrawals.total, known(kSecWithdrawals)),
            label: 'Изъято',
          ),
        ];
        return KpiGrid(cards: [drawer, ...rest]);
      },
    );

    final pills = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        Pill(
          label:
              'Чеков: '
              '${cashCountText(r.income.count, c, const <String>[kSecPayments]) ?? '—'}',
        ),
        for (final m in kPayMethods)
          Pill(
            label:
                '${kPayMethodLabels[m]}: ${money(r.income.amounts.of(m), known(kSecPayments))}',
            color: AppColors.tealDark,
            bg: AppColors.tealBg,
          ),
        if (r.income.other.abs() > 0.005)
          Pill(
            label: '$kPayUnknownLabel: ${cashMoney(r.income.other)}',
            color: AppColors.amber,
            bg: AppColors.amberBg,
          ),
        if (r.refunds.total > 0)
          Pill(
            label:
                'Возвраты наличными: ${cashMoney(r.refunds.cash)} · '
                'безналичными: ${cashMoney(r.refunds.card + r.refunds.transfer)}',
            color: AppColors.red,
            bg: AppColors.redBg,
          ),
        if (r.deposits.total > 0)
          Pill(label: 'Внесено: ${cashMoney(r.deposits.total)}'),
        if (r.adjustmentsIn > 0 || r.adjustmentsOut > 0)
          Pill(
            label:
                'Корректировки: +${cashMoney(r.adjustmentsIn)} / '
                '−${cashMoney(r.adjustmentsOut)}',
            color: AppColors.blue,
            bg: AppColors.blueBg,
          ),
        if (r.debtIssued > 0)
          Pill(label: 'Выдано в долг: ${cashMoney(r.debtIssued)}'),
        if (r.debtCollected > 0)
          Pill(label: 'Погашено долгов: ${cashMoney(r.debtCollected)}'),
        if (s.expenses > 0)
          for (final e in s.expensesByCategory.entries)
            Pill(
              label: '${e.key}: ${cashMoney(e.value)}',
              color: AppColors.red,
              bg: AppColors.redBg,
            ),
      ],
    );

    final notes = <Widget>[
      if (!view.isComplete)
        CashNote(
          tone: CashTone.error,
          text:
              'Данные кассы неполные: '
              '${completenessProblems(view.completeness).join('; ')}. '
              'Суммы по незагрузившимся разделам, в том числе «В кассе», '
              'показаны прочерком — это НЕ ноль; списки ниже могут быть '
              'неполными.',
        ),
      if (view.fromCache)
        const CashNote(
          tone: CashTone.warning,
          text:
              'Нет связи с сервером — показано то, что сохранено на этом '
              'устройстве. Операции коллег могут быть не видны.',
        ),
      if (shift == null)
        const CashNote(
          text:
              'Смена не открыта: «Наличные за день» — только движение денег '
              'за сегодня, а не остаток в ящике.',
        ),
      if (kkmOn && shift != null && fiscalGapNote(r.fiscalGapCount) != null)
        CashNote(
          text: fiscalGapNote(r.fiscalGapCount)!,
          icon: Icons.receipt_long_outlined,
        ),
      if (shift != null && s.unassignedCount > 0)
        CashNote(
          tone: CashTone.warning,
          text:
              '${s.unassignedCount} ${ruPlural(s.unassignedCount, 'операция', 'операции', 'операций')} '
              'за сегодня не относятся к открытой смене (проведены до её '
              'открытия или как исключение «без смены»); наличными '
              '${cashMoney(s.unassignedCash)}. В «В кассе» они не входят.',
        ),
    ];

    final paymentsBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionTitle(
          cashListTitle(
            shift != null ? 'Платежи смены' : 'Платежи за сегодня',
            inShift.length,
            c,
            const <String>[kSecPayments],
          ),
        ),
        const SizedBox(height: 8),
        if (inShift.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: Text(
                !known(kSecPayments)
                    ? 'Платежи не загрузились — есть ли они, неизвестно'
                    : c.isPartial(kSecPayments)
                    ? 'Среди загруженных платежей нет — но загружено не всё'
                    : (shift != null
                          ? 'В этой смене платежей ещё не было'
                          : 'Сегодня платежей ещё не было'),
                style: const TextStyle(color: AppColors.sub),
              ),
            ),
          )
        else
          for (final p in inShift)
            _PaymentTile(
              payment: p,
              canRefund: refundOf(p).enabled,
              onRefund: () => onRefund(p, refundOf(p)),
              kkmOn: kkmOn,
              canFiscalize: canFiscalize,
              onAttachFiscal: () => onAttachFiscal(p),
            ),
        if (outside.isNotEmpty) ...[
          const SizedBox(height: 8),
          _SectionTitle(
            cashListTitle(
              'Сегодня вне смены',
              outside.length,
              c,
              const <String>[kSecPayments],
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Проведены до открытия смены или как исключение — в «В кассе» не '
            'входят.',
            style: TextStyle(fontSize: 12, color: AppColors.sub),
          ),
          const SizedBox(height: 8),
          for (final p in outside)
            _PaymentTile(
              payment: p,
              canRefund: refundOf(p).enabled,
              onRefund: () => onRefund(p, refundOf(p)),
              kkmOn: kkmOn,
              canFiscalize: canFiscalize,
              onAttachFiscal: () => onAttachFiscal(p),
            ),
        ],
      ],
    );

    final opsBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionTitle(
          cashListTitle('Операции кассы', cashOps.length, c, kCashOpsSections),
        ),
        const SizedBox(height: 4),
        const Text(
          'Возвраты, расходы, изъятия, внесения, корректировки и счета в '
          'долг. Погашенное — перечёркнуто и в суммы не входит.',
          style: TextStyle(fontSize: 12, color: AppColors.sub),
        ),
        const SizedBox(height: 8),
        if (cashOps.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              // «Не было» — только если все разделы операций загружены:
              // при сбое расходов или изъятий это не факт, а незнание.
              cashOpsEmptyText(c, kCashOpsSections),
              style: const TextStyle(color: AppColors.sub),
            ),
          )
        else
          for (final op in cashOps)
            CashOperationTile(
              op: op,
              names: names,
              action:
                  canAdjust &&
                      !op.voided &&
                      (op.collection == 'cash_expenses' ||
                          op.collection == 'cash_withdrawals') &&
                      // Как в правилах (voidShiftOk): сторно — только в
                      // открытой смене самой записи; запись «без смены» —
                      // только исключением cash.override.
                      _voidable(op, shift)
                  ? TextButton(
                      onPressed: () => onVoid(op),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.red,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                      ),
                      child: const Text('Сторно'),
                    )
                  : null,
            ),
        // Платежи вне смены показаны в своём списке; здесь — остальные
        // операции вне смены, чтобы и они не пропадали молча.
        if (outsideOps.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => showCashOperationsSheet(
                context,
                title: 'Операции кассы сегодня вне смены',
                operations: outsideOps,
                names: names,
              ),
              icon: const Icon(Icons.list_alt, size: 18),
              label: Text(
                'Вне смены сегодня: '
                '${cashCountText(outsideOps.length, c, kCashOpsSections) ?? outsideOps.length} — '
                'показать',
              ),
            ),
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        kpis,
        const SizedBox(height: 10),
        pills,
        for (final n in notes) ...[const SizedBox(height: 10), n],
        const SizedBox(height: 18),
        if (wide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 6, child: paymentsBlock),
              const SizedBox(width: 16),
              Expanded(flex: 5, child: opsBlock),
            ],
          )
        else ...[
          paymentsBlock,
          const SizedBox(height: 16),
          opsBlock,
        ],
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(
      fontWeight: FontWeight.w700,
      fontSize: 15,
      color: AppColors.ink,
    ),
  );
}

class _PaymentTile extends StatelessWidget {
  const _PaymentTile({
    required this.payment,
    required this.canRefund,
    required this.onRefund,
    required this.kkmOn,
    required this.canFiscalize,
    required this.onAttachFiscal,
  });

  final Payment payment;
  final bool canRefund;
  final VoidCallback onRefund;

  /// Модуль «ККМ» у клиники: без него ни пометок о чеке ККМ, ни привязки.
  final bool kkmOn;

  /// Может привязать номер чека ККМ (`payments.create` или `kkm.manage`) и
  /// модуль «ККМ» включён.
  final bool canFiscalize;
  final VoidCallback onAttachFiscal;

  /// Платежу нужен чек ККМ, но номера нет.
  bool get _needsFiscal =>
      kkmOn &&
      paymentNeedsFiscal(payment) &&
      (payment.fiscalNumber == null || payment.fiscalNumber!.trim().isEmpty);

  /// «Печать чека» — платёж перечитывается с сервера, чтобы на бумагу
  /// попали и возвраты, оформленные минуту назад на другом месте.
  Widget _printButton() => ReceiptPrintButton(
    key: Key('cash-payment-receipt-${payment.id}'),
    label: 'Печать чека',
    onPrint: (c) => printPaymentReceiptById(c, payment.id),
  );

  /// Детальный просмотр платежа со ВСЕМИ полями (список → деталь).
  void _showDetail(BuildContext context) {
    final p = payment;
    showDetailSheet(
      context,
      title: 'Платёж',
      extra: <Widget>[_printButton()],
      rows: <DetailRow>[
        DetailRow('Пациент', p.patientName, strong: true),
        if (p.mrn != null) DetailRow('Карта №', p.mrn!),
        const DetailRow.section('Услуги'),
        for (final it in p.items)
          DetailRow(
            it.service,
            '${_som(it.price)} × ${it.qty}'
            // Скидку показываем прямо в строке услуги: иначе в карточке
            // платежа видно только «взяли меньше», без объяснения почему.
            '${it.hasDiscount ? ' − ${_som(it.discount)}' : ''}'
            ' = ${_som(it.subtotal)}',
          ),
        const DetailRow.section('Оплата'),
        if (p.hasDiscount) ...[
          DetailRow('По прайсу', _som(p.grossTotal)),
          DetailRow('Скидка', '− ${_som(p.discountTotal)}'),
          DetailRow('Основание скидки', p.discountReason ?? '—', strong: true),
        ],
        DetailRow('Итого', _som(p.total), strong: true),
        DetailRow('Способ оплаты', p.methodLabel),
        DetailRow('Статус', p.statusLabel),
        if (p.refundedTotal > 0)
          DetailRow(
            'Возвращено',
            '${_som(p.refundedTotal)} из ${_som(p.total)}',
            strong: true,
          ),
        // Отсутствие чека — явной строкой, а не пустотой: пустое поле
        // читается как «неважно», а это разрыв, который увидит проверка.
        // Только у клиники с модулем «ККМ»: без аппарата строка «Чек ККМ:
        // не привязан» у каждого платежа — ложная тревога.
        if (kkmOn && paymentNeedsFiscal(p))
          DetailRow(
            'Чек ККМ',
            p.fiscalNumber ?? 'не привязан',
            strong: p.fiscalNumber == null,
          )
        else if (kkmOn)
          const DetailRow('Чек ККМ', 'не требуется (не через кассу)'),
        if (kkmOn && p.isLegacyRefund)
          DetailRow('Чек возврата', p.fiscalRefundNumber ?? 'не привязан'),
        if (p.isOverride)
          DetailRow('Без смены (исключение)', p.overrideReason!, strong: true),
        if (p.note != null) DetailRow('Комментарий', p.note!),
        DetailRow('День', _dmy(p.day)),
        if (p.isLegacyRefund) ...[
          const DetailRow.section('Возврат (старая схема)'),
          if (p.refundReason != null) DetailRow('Причина', p.refundReason!),
          if (p.refundedAt != null)
            DetailRow('Оформлен', _fmtDateTime(p.refundedAt)),
        ],
        const DetailRow.section('Служебное'),
        if (p.createdAt != null) DetailRow('Создан', _fmtDateTime(p.createdAt)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = payment;
    final refundLabel = refundProgressLabel(p);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        onTap: () => _showDetail(context),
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
                          p.patientName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      if (p.mrn != null) ...[
                        const SizedBox(width: 8),
                        Pill(label: '№ ${p.mrn}'),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    p.itemsSummary,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.sub,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      StatusBadge(
                        p.isFullyRefunded
                            ? 'Возвращён'
                            : p.isPartiallyRefunded
                            ? 'Частичный возврат'
                            : p.statusLabel,
                        kind: p.isFullyRefunded
                            ? BadgeKind.danger
                            : p.isPartiallyRefunded
                            ? BadgeKind.warning
                            : BadgeKind.success,
                      ),
                      Pill(label: p.methodLabel),
                      if (p.isDebtPayment) const Pill(label: 'оплата долга'),
                      if (p.isOverride)
                        const Pill(
                          label: 'без смены',
                          color: AppColors.amber,
                          bg: AppColors.amberBg,
                        ),
                      if (_needsFiscal)
                        const StatusBadge(
                          'без чека ККМ',
                          kind: BadgeKind.warning,
                        )
                      else if (kkmOn && p.fiscalNumber != null)
                        Pill(label: 'чек ${p.fiscalNumber}'),
                    ],
                  ),
                  if (refundLabel != null && !p.isFullyRefunded) ...[
                    const SizedBox(height: 4),
                    Text(
                      refundLabel,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.amber,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  _som(p.total),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: p.isFullyRefunded ? AppColors.muted : AppColors.ink,
                    // Полностью возвращённый — перечёркнут: виден, но
                    // деньгами смены не является.
                    decoration: p.isFullyRefunded
                        ? TextDecoration.lineThrough
                        : null,
                  ),
                ),
                if (p.isPartiallyRefunded)
                  Text(
                    'осталось ${_som(p.retainedAmount)}',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.sub,
                    ),
                  ),
                _printButton(),
                if (canFiscalize && _needsFiscal)
                  TextButton(
                    onPressed: onAttachFiscal,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('Чек ККМ'),
                  ),
                if (canRefund)
                  TextButton(
                    onPressed: onRefund,
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.red,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('Возврат'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Подписи чипов «весь итог одним способом» в окне «Новый платёж».
const Map<String, String> _kPayAllLabels = <String, String>{
  kPayCash: 'Всё наличными',
  kPayCard: 'Всё картой',
  kPayTransfer: 'Всё переводом',
};

/// Сумма в том виде, в каком её ждёт поле ввода: целые — без хвоста «.0».
String _moneyText(num v) =>
    v == v.truncateToDouble() ? v.toInt().toString() : v.toString();

/// Скидка на строку чека.
///
/// Ввод — процентом или суммой: кассир думает «минус 10%», а бухгалтерия
/// считает деньгами. Возвращается всегда СУММА: восстановленная из процента
/// она разошлась бы с пробитым чеком на копейки.
class _DiscountDialog extends StatefulWidget {
  const _DiscountDialog({required this.item});

  final PaymentItem item;

  @override
  State<_DiscountDialog> createState() => _DiscountDialogState();
}

class _DiscountDialogState extends State<_DiscountDialog> {
  late final _amount = TextEditingController(
    text: widget.item.discount > 0 ? _moneyText(widget.item.discount) : '',
  );

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  num get _value => num.tryParse(_amount.text.trim().replaceAll(',', '.')) ?? 0;

  void _setPercent(int percent) {
    // Округляем до сома: тыйыны в чеке всё равно не пробиваются.
    final v = (widget.item.gross * percent / 100).roundToDouble();
    setState(() => _amount.text = _moneyText(v));
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final over = _value > it.gross;
    return AlertDialog(
      title: const Text('Скидка'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${it.service} · ${_som(it.gross)}',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                for (final p in const <int>[5, 10, 15, 20, 50])
                  ActionChip(
                    label: Text('−$p%'),
                    onPressed: () => _setPercent(p),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amount,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: money(),
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Скидка, сом',
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              over
                  ? 'Скидка больше стоимости услуги — чек ушёл бы в минус.'
                  : 'К оплате: ${_som(it.gross - _value)}',
              style: TextStyle(
                fontSize: 12,
                color: over ? AppColors.red : AppColors.sub,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        if (it.discount > 0)
          TextButton(
            onPressed: () => Navigator.pop(context, 0),
            child: const Text('Убрать'),
          ),
        FilledButton(
          onPressed: over ? null : () => Navigator.pop(context, _value),
          child: const Text('Применить'),
        ),
      ],
    );
  }
}

/// Ввод номера чека облачной ККМ.
///
/// Формат номера у разных ОФД свой (номер, серия, ФПД), поэтому маской не
/// проверяем: отказать кассиру в верном номере из-за нашей догадки о формате
/// хуже, чем принять любой непустой.
class _FiscalNumberDialog extends StatefulWidget {
  const _FiscalNumberDialog({required this.payment});

  final Payment payment;

  @override
  State<_FiscalNumberDialog> createState() => _FiscalNumberDialogState();
}

class _FiscalNumberDialogState extends State<_FiscalNumberDialog> {
  final _formKey = GlobalKey<FormState>();
  final _number = TextEditingController();

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  // Одна точка отправки для кнопки и Enter.
  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(context, _number.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.payment;
    return AlertDialog(
      title: const Text('Чек ККМ'),
      content: SizedBox(
        width: 380,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${p.patientName} · ${_som(p.total)} · ${p.methodLabel}',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _number,
                autofocus: true,
                maxLength: kFiscalNumberMaxLength,
                textInputAction: TextInputAction.done,
                onEditingComplete: () {},
                onFieldSubmitted: (_) => _submit(),
                decoration: const InputDecoration(
                  labelText: 'Номер чека',
                  hintText: 'как напечатан на чеке ККМ',
                  isDense: true,
                  counterText: '',
                ),
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Введите номер чека' : null,
              ),
              const SizedBox(height: 4),
              const Text(
                'Привязать можно один раз. Ошибочный номер исправляется '
                'возвратом и новой продажей — как и на самой ККМ.',
                style: TextStyle(fontSize: 11.5, color: AppColors.sub),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Привязать')),
      ],
    );
  }
}

/// Диалог проведения платежа. Возвращает созданный [Payment] (или null).
class _NewPaymentDialog extends ConsumerStatefulWidget {
  const _NewPaymentDialog({this.overrideMode = false});

  /// Касса закрыта, у сотрудника есть `cash.override`: платёж (и счёт в
  /// долг) пройдёт только как исключение «без смены» с причиной от 10
  /// символов — она попадёт в документ, отчёты и журнал.
  final bool overrideMode;

  @override
  ConsumerState<_NewPaymentDialog> createState() => _NewPaymentDialogState();
}

class _NewPaymentDialogState extends ConsumerState<_NewPaymentDialog> {
  final _name = TextEditingController();
  final List<PaymentItem> _items = <PaymentItem>[];
  final _discountReason = TextEditingController();
  final _note = TextEditingController();
  String? _patientId;
  String? _mrn;
  bool _saving = false;

  /// Кто оказал услуги этого чека.
  ///
  /// Один исполнитель на весь чек, а не на каждую позицию: модель поддерживает
  /// и построчно, но в центре такого размера один специалист на квитанцию —
  /// обычный случай, и спрашивать по строке значило бы тормозить кассу ради
  /// редкого.
  ///
  /// Необязательно: касса не останавливается из-за невыбранного специалиста.
  /// Но выручка без исполнителя видна отдельной строкой на экране
  /// «Выработка» — она не растворяется в нуле.
  String? _performerId;

  /// Платёж ушёл в офлайн-очередь и сервером не подтверждён.
  ///
  /// Дальше кнопки проведения не включаются: документ уже создан и уйдёт сам,
  /// а повторное нажатие спишет с пациента дважды. Это единственная надёжная
  /// защита — идемпотентности у платежа нет, ключа для неё тоже.
  bool _queuedOffline = false;

  /// Идентификатор ПОПЫТКИ платежа — один на окно. Повтор после сбоя связи
  /// (или двойное нажатие, проскочившее мимо `_saving`) уходит с тем же id:
  /// слой данных вернёт уже проведённый платёж, а правила не пустят второй
  /// документ с этим id. Раньше ключа идемпотентности не было вовсе.
  late final String _paymentId = ref
      .read(paymentsRepositoryProvider)
      .newPaymentId();

  /// Причина исключения «без смены» (только в [_NewPaymentDialog.overrideMode]).
  final _overrideReason = TextEditingController();

  String? get _overrideError =>
      widget.overrideMode ? overrideReasonError(_overrideReason.text) : null;

  // ── Инлайн-поиск карты по мере ввода ФИО ──────────────────────────────────
  Timer? _searchDebounce;
  List<Patient> _suggestions = const <Patient>[];
  bool _searching = false;
  bool _showSuggestions = false;

  /// Поиск упал (нет связи, отказ сервера). Пустой список при этом — НЕ
  /// «карты нет»: раньше сбой показывался как «Карта не найдена — оплата без
  /// карты», и кассир проводил платёж мимо существующей карты.
  bool _searchFailed = false;

  /// Совпадений больше показанных восьми.
  bool _searchTruncated = false;

  /// Проверены не все однофамильцы — пустой список не значит «карты нет».
  bool _searchScanIncomplete = false;

  /// Запрос короче минимума — поиск не выполнялся.
  bool _searchTooShort = false;

  /// Номер последнего запущенного поиска. Ответ на устаревший запрос (кассир
  /// успел допечатать) отбрасывается, иначе медленный ответ на «Ив» затирал
  /// бы уже показанный ответ на «Иванов».
  int _searchSeq = 0;

  /// Запрос (обрезанный), ответ на который сейчас лежит в [_suggestions].
  ///
  /// Номер поиска отсекает устаревший ответ, но не устаревший СПИСОК: когда
  /// ответ на Enter отброшен (кассир нажал Enter второй раз), в списке
  /// остаётся выдача прошлого запроса — например, единственная «Жунусова» на
  /// «Жу» при набранном «Жумабаев». Enter выбирал её автоматически, и платёж,
  /// который нельзя удалить, уходил на чужую карту. Автовыбор теперь только
  /// при совпадении этого поля с отправленным запросом.
  String? _suggestionsFor;

  // ── Разбивка оплаты (наличные / карта / перевод) ──────────────────────────
  final _cash = TextEditingController();
  final _card = TextEditingController();
  final _transfer = TextEditingController();
  // Кассир правил суммы вручную — не переустанавливаем дефолт при смене итога.
  bool _splitTouched = false;

  /// Каким способом по умолчанию платится весь итог, пока суммы не правили
  /// руками. Начальное значение — последний способ этой сессии: раньше вся
  /// сумма всегда стояла в «Наличных», и для оплаты картой её стирали руками.
  String _defaultMethod = kPayCash;

  num get _total => _items.fold<num>(0, (s, i) => s + i.subtotal);
  num get _discountTotal => _items.fold<num>(0, (s, i) => s + i.discount);

  /// Право давать скидку — отдельное от права проводить платежи: скидка это
  /// единственный способ легально взять меньше, чем стоит услуга.
  bool get _canDiscount =>
      ref.read(authControllerProvider).user?.can('payments.discount') ?? false;

  /// Скидка на строку. Вводится процентом (так о ней думают), но хранится
  /// суммой: из процента сумма восстанавливается с расхождением в копейках,
  /// а они потом не сходятся в кассе.
  Future<void> _setDiscount(int i) async {
    final it = _items[i];
    final result = await showDialog<num>(
      context: context,
      builder: (_) => _DiscountDialog(item: it),
    );
    if (result == null) return;
    setState(() => _items[i] = it.copyWith(discount: result));
    _syncDefaultSplit();
  }

  num _amt(TextEditingController c) =>
      num.tryParse(c.text.trim().replaceAll(',', '.')) ?? 0;
  num get _cashAmt => _amt(_cash);
  num get _cardAmt => _amt(_card);
  num get _transferAmt => _amt(_transfer);
  num get _distributed => _cashAmt + _cardAmt + _transferAmt;

  /// Ненулевые способы оплаты (ключи [kPayCash]/[kPayCard]/[kPayTransfer]).
  Map<String, num> get _splitEntries => <String, num>{
    if (_cashAmt > 0) kPayCash: _cashAmt,
    if (_cardAmt > 0) kPayCard: _cardAmt,
    if (_transferAmt > 0) kPayTransfer: _transferAmt,
  };

  /// Можно проводить: есть услуги и ненулевые способы точно покрывают итог.
  /// Ошибка по скидкам, мешающая провести чек (`null` — всё в порядке).
  String? get _discountError =>
      validateDiscounts(items: _items, reason: _discountReason.text);

  bool get _balanced =>
      _items.isNotEmpty &&
      _total > 0 &&
      _discountError == null &&
      _overrideError == null &&
      _splitEntries.isNotEmpty &&
      sameMoney(_distributed, _total);

  /// Денежное значение для префилла поля (без лишних нулей дробной части).
  String _moneyInput(num v) => _moneyText(v);

  @override
  void initState() {
    super.initState();
    final last = ref.read(lastPayMethodProvider);
    _defaultMethod = kPayMethods.contains(last) ? last : kPayCash;
    _syncDefaultSplit();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _name.dispose();
    _note.dispose();
    _overrideReason.dispose();
    _cash.dispose();
    _card.dispose();
    _transfer.dispose();
    _discountReason.dispose();
    super.dispose();
  }

  // ── Пациент ────────────────────────────────────────────────────────────────

  /// Правка ФИО в поле: отвязывает выбранную карту и запускает дебаунс-поиск.
  void _onNameChanged(String v) {
    if (_patientId != null) {
      _patientId = null;
      _mrn = null;
    }
    _showSuggestions = true;
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: 300),
      () => _runSearch(v),
    );
  }

  /// Ищет карты по ФИО / № карты / телефону (до 8 совпадений) серверным поиском.
  ///
  /// Раньше здесь стоял `list()`: он скачивал последние 2000 карт при каждой
  /// паузе в наборе (на телефоне — секунды) и не видел карт старше них.
  /// `search()` идёт по индексу всей картотеки и честно говорит, когда показал
  /// не всё или проверил не всех.
  Future<void> _runSearch(String q) async {
    final seq = ++_searchSeq;
    final needle = q.trim();
    if (needle.isEmpty) {
      if (mounted) {
        setState(() {
          _suggestions = const <Patient>[];
          _suggestionsFor = needle;
          _searching = false;
          _searchFailed = false;
          _searchTruncated = false;
          _searchScanIncomplete = false;
          _searchTooShort = false;
        });
      }
      return;
    }
    setState(() => _searching = true);
    try {
      final res = await ref
          .read(patientsRepositoryProvider)
          .search(query: needle, limit: 8);
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _suggestions = res.items;
        _suggestionsFor = needle;
        _searchFailed = false;
        _searchTruncated = res.truncated;
        _searchScanIncomplete = res.scanIncomplete;
        _searchTooShort = res.tooShort;
      });
    } catch (_) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _suggestions = const <Patient>[];
        _suggestionsFor = needle;
        _searchFailed = true;
        _searchTruncated = false;
        _searchScanIncomplete = false;
        _searchTooShort = false;
      });
    } finally {
      if (mounted && seq == _searchSeq) setState(() => _searching = false);
    }
  }

  /// Enter в поле пациента: единственное совпадение выбирается сразу.
  ///
  /// Только когда совпадение действительно единственное: при усечённом списке
  /// или неполной проверке «одна строка» не значит «один такой пациент», и
  /// Enter привязал бы платёж к однофамильцу.
  Future<void> _onNameSubmitted(String v) async {
    if (_patientId != null) return;
    _searchDebounce?.cancel();
    await _runSearch(v);
    // Пока шёл поиск, кассир мог допечатать: список уже не про этот запрос.
    if (!mounted || _patientId != null || _name.text != v) return;
    // Текст тот же, но список может быть выдачей ДРУГОГО запроса: ответ на
    // этот Enter отброшен (кассир нажал Enter ещё раз), а на экране осталась
    // прошлая выдача. Выбирать из неё нельзя — см. [_suggestionsFor].
    if (_suggestionsFor != v.trim()) return;
    // Пока часть карт вне поискового индекса (или это не удалось проверить),
    // единственная строка — не обязательно единственный такой пациент:
    // однофамилец без индекса в выдачу не попал. Платёж не удаляется, поэтому
    // тогда карту выбирают тапом, глядя на номер и дату рождения.
    final allIndexed = ref.read(unindexedCountProvider).valueOrNull == 0;
    if (_suggestions.length == 1 &&
        allIndexed &&
        !_searchFailed &&
        !_searchTruncated &&
        !_searchScanIncomplete) {
      _selectPatient(_suggestions.first);
    }
  }

  /// Сколько карт картотеки ещё вне поискового индекса.
  ///
  /// Такие карты поиск по ФИО и телефону не находит, а по № карты находит
  /// (номер ищется точным запросом, мимо индекса). Касса единственная из окон
  /// поиска не читала этот счётчик и на пустой ответ писала «Карта не
  /// найдена — оплата без карты». Индекс после смены его версии достраивает
  /// только сотрудник с правом править карты, у кассира такого права нет, —
  /// и платёж, который нельзя удалить, уходил мимо существующей карты.
  ///
  /// Читается в build, чтобы подсчёт жил всё время, пока открыто окно, а не
  /// запускался заново на каждое появление панели.
  AsyncValue<int?> get _unindexed => ref.watch(unindexedCountProvider);

  /// Привязывает выбранную карту: patientId + № карты + подставляет ФИО.
  void _selectPatient(Patient p) {
    _searchDebounce?.cancel();
    setState(() {
      _patientId = p.id;
      _mrn = p.mrn;
      _name.text = p.fullName;
      _suggestions = const <Patient>[];
      _suggestionsFor = null;
      _showSuggestions = false;
      _searching = false;
    });
  }

  /// Резервный путь: полноэкранный диалог поиска карты.
  Future<void> _pickPatient() async {
    // Общее окно поиска (core/widgets/patient_search.dart): оно отличает сбой
    // связи от «не найдено» и ищет и по номеру карты. Своё окно Кассы было
    // его копией и расходилось с ним при каждой правке.
    final patient = await pickPatient(context);
    if (!mounted || patient == null) return;
    _selectPatient(patient);
  }

  void _clearPatient() => setState(() {
    _patientId = null;
    _mrn = null;
  });

  // ── Услуги ──────────────────────────────────────────────────────────────────

  Future<void> _addFromCatalog() async {
    // Несколько позиций за одно открытие: пациенту с пятью анализами окно
    // раньше открывали и листали пять раз.
    final chosen = await showDialog<List<ServiceItem>>(
      context: context,
      // Общий выбор услуг: тот же список стоит в Регистратуре (посещение из
      // нескольких услуг), см. service_picker.dart.
      builder: (_) => const ServicePickerDialog(),
    );
    if (!mounted || chosen == null || chosen.isEmpty) return;
    setState(() {
      // service_id обязателен для позиции ИЗ ПРАЙСА: по нему считается выручка
      // по услугам, и он переживает переименование позиции. Услуга без цены
      // в окне не отмечается; проверка здесь — чтобы «цены нет» не стало
      // строкой чека на 0 сом, если окно когда-нибудь её пропустит.
      for (final c in chosen) {
        final price = c.price;
        if (price == null) continue;
        _items.add(PaymentItem(serviceId: c.id, service: c.name, price: price));
      }
      _syncDefaultSplit();
    });
  }

  Future<void> _addCustom() async {
    final item = await showDialog<PaymentItem>(
      context: context,
      builder: (_) => const _CustomLineDialog(),
    );
    if (!mounted || item == null) return;
    setState(() {
      _items.add(item);
      _syncDefaultSplit();
    });
  }

  void _setQty(int index, int delta) {
    final it = _items[index];
    final q = (it.qty + delta).clamp(1, 999);
    setState(() {
      _items[index] = it.copyWith(qty: q);
      _syncDefaultSplit();
    });
  }

  void _removeItem(int i) => setState(() {
    _items.removeAt(i);
    _syncDefaultSplit();
  });

  // ── Разбивка оплаты ─────────────────────────────────────────────────────────

  /// Пока кассир не трогал разбивку — весь итог в способе по умолчанию
  /// ([_defaultMethod]), остальные поля пустые. Единый метод после любых
  /// изменений списка услуг.
  void _syncDefaultSplit() {
    if (_splitTouched) return;
    final all = _total > 0 ? _moneyInput(_total) : '';
    _cash.text = _defaultMethod == kPayCash ? all : '';
    _card.text = _defaultMethod == kPayCard ? all : '';
    _transfer.text = _defaultMethod == kPayTransfer ? all : '';
  }

  /// Чип «Всё картой» и т.п.: весь итог одним способом.
  ///
  /// Сбрасывает «правили руками» и делает способ умолчанием: если после чипа
  /// добавят ещё услугу, сумма пойдёт за итогом в тот же способ, а не
  /// останется прежней с красным «Остаток».
  void _payAllBy(String method) => setState(() {
    _defaultMethod = method;
    _splitTouched = false;
    _syncDefaultSplit();
  });

  /// Весь итог сейчас лежит в одном способе [method].
  bool _isAllBy(String method) {
    if (!_splitTouched) return _defaultMethod == method;
    final e = _splitEntries;
    return e.length == 1 &&
        e.containsKey(method) &&
        sameMoney(_distributed, _total);
  }

  /// Первая ручная правка любого из трёх полей ([edited] — какое правят):
  /// нетронутый дефолт стоит в ДРУГОМ поле — убираем его.
  ///
  /// Способ по умолчанию берётся из последней оплаты (его выставляют и
  /// Регистратура, и Долги), и при дефолте «перевод» весь итог лежал в
  /// «Переводе». Кассир по подсказке вводил 500 наличными — и вместо
  /// «остаток на карту» получал «Перебор!» (1500 / 1000) и выключенную
  /// «Провести», пока сам не находил и не стирал «Перевод».
  ///
  /// Общий метод для всех трёх полей, а не код в одном обработчике: сначала
  /// исправление стояло только у «Наличных» и «Перевода». Ввод 600 в «Карту»
  /// при дефолте «перевод» давал тот же «Перебор!» (1600 / 1000), а следующий
  /// ввод 400 наличными уже не трогал дефолт и пересчитывал «Карту» в ноль —
  /// введённые 600 пропадали, а «Перебор» оставался.
  ///
  /// Программная установка .text не вызывает onChanged — рекурсии нет.
  void _dropUntouchedDefault(TextEditingController edited) {
    if (_splitTouched) return;
    final holder = switch (_defaultMethod) {
      kPayCash => _cash,
      kPayCard => _card,
      kPayTransfer => _transfer,
      _ => null,
    };
    if (holder != null && !identical(holder, edited)) holder.text = '';
  }

  /// Правка «Наличные»/«Перевод» ([edited] — какое из полей правят): остаток
  /// от итога автоматически идёт на «Карту».
  void _onCashOrTransferChanged(TextEditingController edited) {
    _dropUntouchedDefault(edited);
    _splitTouched = true;
    final rest = _total - _cashAmt - _transferAmt;
    // Программная установка .text не вызывает onChanged «Карты» — рекурсии нет.
    _card.text = rest > 0 ? _moneyInput(rest) : '';
    setState(() {});
  }

  /// Правка «Карты» вручную: уважаем ввод, только пересчёт индикаторов (и
  /// снятие нетронутого дефолта из другого поля — см. [_dropUntouchedDefault]).
  void _onCardChanged(String _) {
    _dropUntouchedDefault(_card);
    _splitTouched = true;
    setState(() {});
  }

  /// Строки чека или счёта с выбранным «Кто оказал услуги».
  ///
  /// Исполнитель проставляется всем позициям: это вход расчёта выработки, и
  /// без него услуга попадает в «выручку без исполнителя». Общая для
  /// «Провести» и «В долг»: раньше её делал только [_save], и выбор
  /// специалиста перед «В долг» молча отбрасывался.
  List<PaymentItem> _itemsWithPerformer() {
    final specialists =
        ref.read(specialistsProvider).valueOrNull ?? const <StaffMember>[];
    final performerName = _performerId == null
        ? null
        : specialists
              .where((sp) => sp.uid == _performerId)
              .map((sp) => sp.fullName)
              .firstOrNull;
    return withPerformer(
      _items,
      performerId: _performerId,
      performerName: performerName,
    );
  }

  /// Выставить счёт вместо оплаты — услуга оказана, деньги придут позже.
  ///
  /// В кассу при этом НЕ попадает ничего: счёт не выручка, пока по нему не
  /// заплатили. Иначе сверка смены показала бы деньги, которых в ящике нет.
  Future<void> _invoice() async {
    if (_items.isEmpty) return;
    final ok = await confirmDialog(
      context,
      title: 'Выставить счёт?',
      message:
          'Услуги на ${_som(_total)} будут записаны как долг пациента. '
          'В кассу сейчас ничего не поступает — оплату примете в разделе '
          '«Долги», целиком или частями.',
      confirmLabel: 'Выставить',
      danger: false,
    );
    if (!ok || !mounted) return;

    setState(() => _saving = true);
    try {
      final invoice = await ref
          .read(invoicesRepositoryProvider)
          .create(
            patientId: _patientId,
            patientName: _name.text,
            mrn: _mrn,
            // Исполнитель — в строки счёта, как и в строки чека. Раньше здесь
            // стоял комментарий «исполнитель попадёт в учёт при оплате
            // счёта», но окно оплаты долга исполнителя не спрашивает и
            // взять его было неоткуда: выбранный в «Кто оказал услуги»
            // специалист молча терялся, и все оплаты долга уходили в «Без
            // исполнителя» — врачу не начислялся процент. Выработкой счёт
            // по-прежнему не считается: она — по ПРОВЕДЁННЫМ платежам, а
            // платёж по счёту раскладывается по его строкам вместе с их
            // исполнителями (invoicePaymentItems).
            items: _itemsWithPerformer(),
            discountReason: _discountReason.text,
            note: _note.text,
            overrideReason: widget.overrideMode
                ? _overrideReason.text.trim()
                : null,
          );
      ref.invalidate(debtsProvider);
      if (mounted) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Счёт на ${_som(invoice.total)} выставлен — долг в разделе «Долги»',
            ),
          ),
        );
      }
    } on WriteNotConfirmed catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _queuedOffline = true;
      });
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('Счёт не подтверждён'),
          content: Text(e.toString()),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Понятно'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: AppColors.red,
          ),
        );
      }
    }
  }

  Future<void> _save() async {
    if (_items.isEmpty || !_balanced) return;
    final entries = _splitEntries;
    final String method;
    final Map<String, num>? splits;
    if (entries.length > 1) {
      method = kPayMixed;
      splits = entries;
    } else {
      method = entries.keys.first;
      splits = null;
    }
    setState(() => _saving = true);
    // Повтор ПОСЛЕ ПЕРЕЗАГРУЗКИ (сверка 09.12.2026): id попытки жил только в
    // этом окне, и продажа, ушедшая без ответа сервера, после перезагрузки
    // проводилась заново с новым id — второй платёж. Теперь id отправленной
    // попытки записан в хранилище рабочего места под ключом содержимого
    // продажи; та же продажа уходит с тем же id, и сервер второй не пишет.
    final store = ref.read(pendingPaymentAttemptsStoreProvider);
    final clinic = ClinicScope.current;
    String? saleKey;
    var paymentId = _paymentId;
    try {
      final items = _itemsWithPerformer();
      if (clinic != null) {
        final today = clinicTodayIso();
        saleKey = freeSaleKey(
          day: today,
          patientId: _patientId,
          patientName: _name.text,
          items: [
            for (final i in items)
              (service: i.service, price: i.price, qty: i.qty),
          ],
          total: _total,
        );
        final saved = await store.find(clinic, saleKey);
        if (saved != null && saved.attemptId != _paymentId) {
          // Такая же продажа уже отправлялась с этого места сегодня. Это
          // может быть повтор ТОЙ ЖЕ продажи после перезагрузки — или
          // НОВАЯ такая же (два анонимных пациента с одной услугой). Молча
          // решать нельзя ни так, ни так: повтор с новым id — второй
          // платёж, новая продажа со старым id — продажа без документа.
          // Спрашиваем сервер и кассира.
          final repo = ref.read(paymentsRepositoryProvider);
          final check = await checkPendingVisitPayment(
            saved,
            (id) => repo.byId(id, fromServer: true),
          );
          if (!mounted) return;
          final choice = await showDialog<_RepeatChoice>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _RepeatSaleDialog(saved: saved, check: check),
          );
          if (!mounted) return;
          switch (choice) {
            case _RepeatChoice.sameLanded:
              await store.remove(clinic, saleKey);
              if (mounted) Navigator.pop(context, check.payment);
              return;
            case _RepeatChoice.sameRetry:
              paymentId = saved.attemptId;
            case _RepeatChoice.newSale:
              await store.put(
                PendingVisitPayment(
                  clinicId: clinic,
                  visitId: saleKey,
                  attemptId: paymentId,
                  amount: _total,
                  patientName: _name.text.trim(),
                  queueNumber: 0,
                  day: today,
                  startedAt: DateTime.now(),
                ),
              );
            case null:
              setState(() => _saving = false);
              return;
          }
        } else if (saved == null) {
          await store.put(
            PendingVisitPayment(
              clinicId: clinic,
              visitId: saleKey,
              attemptId: paymentId,
              amount: _total,
              patientName: _name.text.trim(),
              queueNumber: 0,
              day: today,
              startedAt: DateTime.now(),
            ),
          );
        }
      }

      // Контроллер способа — до ожидания: окно могут закрыть, пока идёт
      // проведение, и ref после этого читать уже нельзя.
      final lastMethod = ref.read(lastPayMethodProvider.notifier);
      final payment = await ref
          .read(paymentsRepositoryProvider)
          .create(
            patientId: _patientId,
            patientName: _name.text,
            mrn: _mrn,
            items: items,
            discountReason: _discountReason.text,
            method: method,
            splits: splits,
            note: _note.text,
            paymentId: paymentId,
            overrideReason: widget.overrideMode
                ? _overrideReason.text.trim()
                : null,
          );
      // Сервер подтвердил — попытка завершена.
      if (clinic != null && saleKey != null) {
        await store.remove(clinic, saleKey);
      }
      // Запоминаем способ только для оплаты одним способом и только после
      // проведения: смешанная разбивка — частный случай, а не привычка кассы.
      if (method != kPayMixed) lastMethod.state = method;
      if (mounted) Navigator.pop(context, payment);
    } on WriteNotConfirmed catch (e) {
      // Диалог, а не всплывающая подсказка: сообщение длинное, важное и
      // требует прочтения. Всплывашка уедет раньше, чем кассир поднимет глаза.
      // Попытка остаётся в хранилище: платёж в очереди и может дойти.
      if (!mounted) return;
      // Кнопка «Провести» больше не включится. Платёж уже в очереди, и
      // повторное нажатие спишет с пациента дважды — единственный способ это
      // исключить надёжно — не давать нажать.
      setState(() {
        _saving = false;
        _queuedOffline = true;
      });
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('Платёж не подтверждён'),
          content: Text(e.toString()),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Понятно'),
            ),
          ],
        ),
      );
    } catch (e) {
      // Сервер ОТКАЗАЛ (не «нет связи» — то WriteNotConfirmed выше): платежа
      // нет, и попытка не должна потом выдавать себя за проведённую.
      if (clinic != null && saleKey != null) {
        await store.remove(clinic, saleKey);
      }
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: AppColors.red,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final unindexed = _unindexed;
    // «В долг» — модуль «Долги». Без него коллекция счетов закрыта правилами,
    // и кнопка отказала бы уже после того, как кассир собрал чек.
    final debtsOn = ref.watch(moduleOnProvider(kModDebts));
    return AlertDialog(
      title: Text(
        widget.overrideMode ? 'Платёж без смены (исключение)' : 'Новый платёж',
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Пациент (опционально) — инлайн-поиск карты по мере ввода.
              // Ручная правка ФИО отвязывает карту (иначе платёж ушёл бы с
              // patient_id одной карты и именем другой).
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _name,
                      // Окно открывается ради пациента: раньше курсор был
                      // нигде, и кассир сначала тянулся к мышке.
                      autofocus: true,
                      textCapitalization: TextCapitalization.words,
                      textInputAction: TextInputAction.search,
                      onChanged: _onNameChanged,
                      onEditingComplete: () {},
                      onSubmitted: _onNameSubmitted,
                      decoration: InputDecoration(
                        labelText: 'Пациент (ФИО / № карты / телефон)',
                        isDense: true,
                        prefixIcon: const Icon(Icons.person_search, size: 20),
                        helperText: _patientId != null
                            ? 'Карта № $_mrn'
                            : 'Начните вводить — найдём карту, либо без карты',
                        suffixIcon: _patientId != null
                            ? IconButton(
                                tooltip: 'Отвязать карту',
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: _clearPatient,
                              )
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Найти карту',
                    icon: const Icon(Icons.person_search),
                    onPressed: _pickPatient,
                  ),
                ],
              ),
              _buildSuggestions(unindexed),
              const SizedBox(height: 14),
              // Строки услуг.
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Услуги',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _addFromCatalog,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Из прайса'),
                  ),
                  TextButton.icon(
                    onPressed: _addCustom,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Своя'),
                  ),
                ],
              ),
              if (_items.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'Добавьте хотя бы одну услугу.',
                    style: TextStyle(color: AppColors.sub, fontSize: 12.5),
                  ),
                )
              else
                for (var i = 0; i < _items.length; i++) _itemRow(i),
              const Divider(height: 24),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Итого',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  Text(
                    _som(_total),
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                      color: AppColors.ink,
                    ),
                  ),
                ],
              ),
              if (_discountTotal > 0) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Скидка',
                        style: TextStyle(color: AppColors.sub),
                      ),
                    ),
                    Text(
                      '− ${_som(_discountTotal)}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.accent,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _discountReason,
                  maxLength: 120,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Основание скидки',
                    hintText: 'пенсионеру, сотруднику, акция…',
                    isDense: true,
                    counterText: '',
                  ),
                ),
                const Text(
                  'Обязательно: основание попадёт в чек и в журнал. Без него '
                  'скидка — это просто меньше денег в кассе без объяснения.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.sub),
                ),
              ],
              const SizedBox(height: 16),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Оплата (сом)',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Введите наличные — остаток от итога уйдёт на карту. '
                'Можно смешивать способы.',
                style: TextStyle(color: AppColors.sub, fontSize: 12),
              ),
              const SizedBox(height: 10),
              // Одним нажатием — весь итог одним способом. Раньше для оплаты
              // картой сумму стирали из «Наличных» и вписывали в «Карту», а
              // для перевода — ещё и набирали заново.
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final m in kPayMethods)
                    ChoiceChip(
                      label: Text(_kPayAllLabels[m] ?? m),
                      selected: _isAllBy(m),
                      onSelected: (_) => _payAllBy(m),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, c) {
                  final fields = <Widget>[
                    _amountField(
                      _cash,
                      'Наличные',
                      (_) => _onCashOrTransferChanged(_cash),
                    ),
                    _amountField(_card, 'Карта', _onCardChanged),
                    _amountField(
                      _transfer,
                      'Перевод',
                      (_) => _onCashOrTransferChanged(_transfer),
                    ),
                  ];
                  // На телефоне три поля в ряд — по ~70 px, сумма в них не
                  // читается. Узко — ставим столбиком.
                  if (c.maxWidth < 360) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < fields.length; i++) ...[
                          if (i > 0) const SizedBox(height: 8),
                          fields[i],
                        ],
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < fields.length; i++) ...[
                        if (i > 0) const SizedBox(width: 8),
                        Expanded(child: fields[i]),
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(height: 10),
              _distributionLine(),
              const SizedBox(height: 12),
              Consumer(
                builder: (_, cRef, _) {
                  final specialists =
                      cRef.watch(specialistsProvider).valueOrNull ??
                      const <StaffMember>[];
                  // Сбой загрузки — не «специалистов нет». Молча убрать поле
                  // значило бы записать чек без исполнителя, и выручка врача
                  // ушла бы в «без исполнителя» без единого слова.
                  if (cRef.watch(specialistsProvider).hasError) {
                    return const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Список специалистов не загрузился — исполнитель в '
                        'этом чеке записан не будет. Обновите экран кассы.',
                        style: TextStyle(fontSize: 12, color: AppColors.red),
                      ),
                    );
                  }
                  if (specialists.isEmpty) return const SizedBox.shrink();
                  // Исполнитель — данные самого платежа (их читают и отчёты),
                  // поэтому поле остаётся и без «Выработки». Подсказка про
                  // процент — только при ней: иначе она отсылала бы к
                  // разделу, которого у клиники нет.
                  final payrollOn = cRef.watch(moduleOnProvider(kModPayroll));
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: DropdownButtonFormField<String?>(
                      initialValue: _performerId,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: 'Кто оказал услуги',
                        helperText: payrollOn
                            ? 'Нужно для выработки и процента специалиста'
                            : null,
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('не указан'),
                        ),
                        for (final sp in specialists)
                          DropdownMenuItem<String?>(
                            value: sp.uid,
                            child: Text('${sp.fullName} · ${sp.role}'),
                          ),
                      ],
                      onChanged: (x) => setState(() => _performerId = x),
                    ),
                  );
                },
              ),
              TextField(
                controller: _note,
                decoration: const InputDecoration(
                  labelText: 'Комментарий (необязательно)',
                  isDense: true,
                ),
              ),
              if (widget.overrideMode) ...[
                const SizedBox(height: 14),
                CashOverrideField(
                  controller: _overrideReason,
                  onChanged: () => setState(() {}),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        // Счёт вместо оплаты: услугу оказали, деньги придут потом. Кнопка тут
        // же, а не в отдельном разделе, — решение «платит сейчас или в долг»
        // принимается ровно в этот момент, с уже собранным составом услуг.
        if (_items.isNotEmpty && debtsOn)
          OutlinedButton(
            onPressed:
                (_saving ||
                    _queuedOffline ||
                    _discountError != null ||
                    _overrideError != null)
                ? null
                : _invoice,
            child: const Text('В долг'),
          ),
        FilledButton(
          onPressed: (_saving || _queuedOffline || !_balanced) ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  _queuedOffline
                      ? 'Ожидает связи'
                      : 'Провести · ${_som(_total)}',
                ),
        ),
      ],
    );
  }

  Widget _itemRow(int i) {
    final it = _items[i];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(it.service, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  _som(it.price),
                  style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
                ),
              ],
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.remove_circle_outline, size: 20),
            onPressed: () => _setQty(i, -1),
          ),
          Text(
            '${it.qty}',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.add_circle_outline, size: 20),
            onPressed: () => _setQty(i, 1),
          ),
          SizedBox(
            width: 88,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  _som(it.subtotal),
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                // Прайсовую цену показываем зачёркнутой рядом со скидочной:
                // иначе в чеке не видно, что скидка вообще была.
                if (it.hasDiscount)
                  Text(
                    _som(it.gross),
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.muted,
                      decoration: TextDecoration.lineThrough,
                    ),
                  ),
              ],
            ),
          ),
          if (_canDiscount)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Скидка',
              icon: Icon(
                Icons.percent,
                size: 18,
                color: it.hasDiscount ? AppColors.accent : null,
              ),
              onPressed: () => _setDiscount(i),
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.delete_outline, size: 20),
            color: AppColors.red,
            onPressed: () => _removeItem(i),
          ),
        ],
      ),
    );
  }

  /// Поле ввода суммы одного способа оплаты (KGS «сом»).
  Widget _amountField(
    TextEditingController c,
    String label,
    ValueChanged<String> onChanged,
  ) {
    return TextField(
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: money(),
      onChanged: onChanged,
      decoration: InputDecoration(labelText: label, isDense: true),
    );
  }

  /// Живая строка «Распределено: X / ИТОГО» + остаток/перебор красным.
  Widget _distributionLine() {
    final over = _distributed > _total;
    final balanced = _balanced;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Распределено',
                style: TextStyle(color: AppColors.sub),
              ),
            ),
            Text(
              '${_som(_distributed)} / ${_som(_total)}',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: balanced ? AppColors.green : AppColors.ink,
              ),
            ),
          ],
        ),
        if (!sameMoney(_distributed, _total)) ...[
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              over ? 'Перебор!' : 'Остаток: ${_som(_total - _distributed)}',
              style: const TextStyle(
                color: AppColors.red,
                fontWeight: FontWeight.w600,
                fontSize: 12.5,
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// Панель совпадений под полем ФИО: карты из картотеки по мере ввода. Скрыта,
  /// когда карта уже выбрана или строка поиска пуста.
  ///
  /// [unindexed] — сколько карт вне поискового индекса (см. [_unindexed]).
  Widget _buildSuggestions(AsyncValue<int?> unindexed) {
    if (_patientId != null || !_showSuggestions) return const SizedBox.shrink();
    if (_name.text.trim().isEmpty) return const SizedBox.shrink();

    final missing = unindexed.valueOrNull;
    // Подсчёт ещё идёт — выводов о полноте не делаем ни в какую сторону.
    final indexCheckPending =
        missing == null && unindexed.isLoading && !unindexed.hasError;
    // Подсчёт не удался: без связи агрегатный count() не работает, хотя сам
    // поиск из кэша отвечает «пусто» без ошибки. Незнание — не ноль.
    final indexCheckFailed = missing == null && !indexCheckPending;
    // Ответ в списке относится к другому тексту: кассир допечатал, а дебаунс
    // ещё не отработал. Раньше в эти 300 мс висело «Карта не найдена» от
    // прошлого запроса — утверждение о том, что ещё не искали.
    final stale = _suggestionsFor != _name.text.trim();

    final Widget body;
    if ((_searching || stale) && _suggestions.isEmpty) {
      body = const Padding(
        padding: EdgeInsets.all(12),
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    } else if (_suggestions.isEmpty) {
      // «Карта не найдена» — утверждение о картотеке, и право его сделать есть
      // только после поиска, который действительно прошёл везде. Сбой связи и
      // неполная проверка раньше показывались этой же строкой, и платёж
      // проводили без карты, которая на самом деле была.
      //
      // Неиндексированные карты — вторая такая дыра: поиск по ФИО их не
      // видит вовсе, и пустой ответ при них ничего не говорит о картотеке.
      // Поэтому «Карта не найдена» — только когда известно, что ВСЕ карты в
      // индексе (`== 0`, а не «не больше нуля»: `null` — это незнание).
      final String text;
      final Color color;
      var offerRecheck = false;
      if (_searchFailed) {
        text =
            'Поиск не удался — проверьте связь. Карта могла не найтись '
            'из-за сбоя: повторите или нажмите «Найти карту».';
        color = AppColors.red;
      } else if (_searchTooShort) {
        text = 'Введите не менее двух символов.';
        color = AppColors.sub;
      } else if (_searchScanIncomplete) {
        // Не только «много однофамильцев»: ответ из кэша без связи тоже
        // помечается неполным, поэтому совет — общий.
        text =
            'Среди проверенных совпадений нет — но проверены не все. '
            'Уточните запрос: имя, цифры телефона или № карты.';
        color = AppColors.amber;
      } else if (missing != null && missing > 0) {
        text =
            'Среди проверенных совпадений нет — но ещё $missing карт не '
            'видны поиску по ФИО и телефону. Уточните № карты: по номеру '
            'находятся все.';
        color = AppColors.amber;
      } else if (indexCheckPending) {
        text = 'Совпадений нет — проверяем, все ли карты видны поиску…';
        color = AppColors.sub;
      } else if (indexCheckFailed) {
        text =
            'Среди проверенных совпадений нет — но проверить, все ли карты '
            'видны поиску, не удалось. Уточните № карты: по номеру находятся '
            'все.';
        color = AppColors.amber;
        offerRecheck = true;
      } else {
        text = 'Карта не найдена — оплата без карты';
        color = AppColors.sub;
      }
      body = Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text, style: TextStyle(color: color, fontSize: 12.5)),
            // Без повтора панель застревала бы на «проверить не удалось» до
            // закрытия окна, даже когда связь уже вернулась.
            if (offerRecheck)
              TextButton.icon(
                onPressed: () => ref.invalidate(unindexedCountProvider),
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Проверить снова'),
              ),
          ],
        ),
      );
    } else {
      body = ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 176),
        child: ListView.separated(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          itemCount: _suggestions.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final p = _suggestions[i];
            final birth = p.birthDisplay;
            return ListTile(
              dense: true,
              leading: InitialsAvatar(p.initials, size: 32),
              title: Text(
                p.fullName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '№ ${p.mrn}'
                '${p.phone != null ? ' · ${p.phone}' : ''}'
                '${birth.isNotEmpty ? ' · $birth' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => _selectPatient(p),
            );
          },
        ),
      );
    }

    // Пояснение под непустым списком: показали не всё или проверили не всех.
    // «Искали не везде» важнее, поэтому идёт первым.
    final String? notice;
    var noticeColor = AppColors.amber;
    if (_suggestions.isEmpty) {
      notice = null;
    } else if (_searchScanIncomplete) {
      notice =
          'Проверены не все карты — нужной может не быть в списке. Уточните '
          'запрос: имя, цифры телефона или № карты.';
      noticeColor = AppColors.red;
    } else if (missing != null && missing > 0) {
      notice =
          'Ещё $missing карт не видны поиску по ФИО и телефону — нужной может '
          'не быть в списке. По № карты находятся все.';
      noticeColor = AppColors.red;
    } else if (_searchTruncated) {
      notice = 'Показаны первые 8 — совпадений больше. Уточните запрос.';
    } else if (indexCheckFailed) {
      notice =
          'Не удалось проверить, все ли карты видны поиску, — список может '
          'быть неполным.';
    } else {
      notice = null;
    }

    return Container(
      margin: const EdgeInsets.only(top: 6),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: AppColors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: notice == null
          ? body
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                body,
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Text(
                    notice,
                    style: TextStyle(fontSize: 12, color: noticeColor),
                  ),
                ),
              ],
            ),
    );
  }
}

/// Диалог ввода произвольной строки (услуга не из прайса).
class _CustomLineDialog extends StatefulWidget {
  const _CustomLineDialog();

  @override
  State<_CustomLineDialog> createState() => _CustomLineDialogState();
}

class _CustomLineDialogState extends State<_CustomLineDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _price = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Своя услуга'),
      content: SizedBox(
        width: 320,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _name,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Название',
                  isDense: true,
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Обязательное поле'
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _price,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                ],
                decoration: const InputDecoration(
                  labelText: 'Цена, сом',
                  isDense: true,
                ),
                validator: (v) {
                  final n = num.tryParse((v ?? '').trim().replaceAll(',', '.'));
                  if (n == null || n <= 0) return 'Введите цену';
                  return null;
                },
              ),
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
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            final price = num.parse(_price.text.trim().replaceAll(',', '.'));
            Navigator.pop(
              context,
              PaymentItem(service: _name.text.trim(), price: price),
            );
          },
          child: const Text('Добавить'),
        ),
      ],
    );
  }
}

/// Ответ кассира на «такая же продажа уже отправлялась».
enum _RepeatChoice {
  /// Та же продажа, и сервер её уже получил — второй раз не проводить.
  sameLanded,

  /// Та же продажа, сервер её не подтвердил — провести тем же номером
  /// попытки (второго платежа не будет).
  sameRetry,

  /// Новая продажа с тем же составом — провести отдельным платежом.
  newSale,
}

/// «Такая же продажа уже отправлялась с этого места сегодня» — с ответом
/// сервера. Решает кассир: только он знает, тот же это пациент или другой.
class _RepeatSaleDialog extends StatelessWidget {
  const _RepeatSaleDialog({required this.saved, required this.check});

  final PendingVisitPayment saved;
  final PendingCheck check;

  @override
  Widget build(BuildContext context) {
    final t = saved.startedAt;
    final at =
        '${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}';
    final landed = check.status == PendingCheckStatus.landed;
    final String state = switch (check.status) {
      PendingCheckStatus.landed => 'Сервер её ПОЛУЧИЛ — она проведена.',
      PendingCheckStatus.notLanded => 'Сервер её НЕ получил.',
      PendingCheckStatus.offline =>
        'Проверить сейчас нельзя: нет связи с сервером.',
      PendingCheckStatus.failed => 'Проверить не удалось.',
    };
    return AlertDialog(
      title: const Text('Такая продажа уже отправлялась'),
      content: Text(
        '${saved.label} — отправлена с этого рабочего места в $at. $state\n\n'
        'Если это ТА ЖЕ продажа (страницу перезагрузили, пациент тот же) — '
        '${landed ? 'второй раз её не проводите.' : 'проведите тем же номером попытки: второго платежа не будет.'}\n'
        'Если это ДРУГОЙ пациент с таким же набором услуг — «Новая продажа».',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.pop(context, _RepeatChoice.newSale),
          child: const Text('Новая продажа'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            landed ? _RepeatChoice.sameLanded : _RepeatChoice.sameRetry,
          ),
          child: Text(
            landed
                ? 'Та же — уже проведена'
                : 'Та же — провести тем же номером',
          ),
        ),
      ],
    );
  }
}
