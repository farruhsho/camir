import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/search/patient_search_index.dart' show normalizeForSearch;
import '../../../core/export/xlsx_export.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/detail_sheet.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/patient_search.dart';
import '../../../core/widgets/pay_method_selector.dart';
import '../../auth/application/auth_controller.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../data/cash_repository.dart';
import '../data/expenses_repository.dart';
import '../data/invoices_repository.dart';
import '../data/payments_repository.dart';
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/staff_member.dart';
import '../data/services_repository.dart';
import '../domain/cash_expense.dart';
import '../domain/cash_shift.dart';
import '../domain/cash_summary.dart';
import '../domain/fiscal.dart';
import '../domain/cash_withdrawal.dart';
import '../domain/expense_category.dart';
import '../domain/payment.dart';
import '../domain/service_item.dart';
import 'cash_report_pdf.dart';
import 'payment_receipt_dialog.dart';
import 'price_list_screen.dart';
import '../data/cash_history_repository.dart';
import '../../../core/utils/date_range.dart';

String _som(num v) => formatMoney(v.toString());

/// Источник кассы прочитан и сейчас не в ошибке.
///
/// Одного `hasValue` мало: после сбоя потока Riverpod держит ПРЕЖНЮЮ выдачу
/// (`hasValue` и `hasError` истинны одновременно), а слушатель Firestore после
/// ошибки больше ничего не пришлёт. Такой снимок застыл — платёж или возврат,
/// проведённый коллегой после сбоя, в нём уже не появится.
bool _loaded(AsyncValue<Object?> v) => v.hasValue && !v.hasError;

/// Дата+время для детального просмотра, локальное время `dd.MM.yyyy HH:mm`.
String _fmtDateTime(DateTime? d) {
  if (d == null) return '';
  final l = d.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(l.day)}.${two(l.month)}.${l.year} ${two(l.hour)}:${two(l.minute)}';
}

/// Только время `HH:mm` (для строки статуса смены).
String _fmtTime(DateTime? d) {
  if (d == null) return '—';
  final l = d.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(l.hour)}:${two(l.minute)}';
}

/// ISO `YYYY-MM-DD` → `ДД.ММ.ГГГГ` (для заголовков отчёта); иначе как есть.
String _dmyIso(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}

/// SnackBar-хелпер экрана кассы.
void _snack(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(msg), backgroundColor: error ? AppColors.red : null),
  );
}

/// Касса «Цадмир»: дневной отчёт (собрано / платежей / возвраты) + список
/// платежей за день + проведение нового платежа и возврат. Валюта — KGS «сом».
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
    final payments = ref.watch(todayPaymentsProvider);
    // Возвраты, смена, изъятия и расходы держим как AsyncValue, а не сразу
    // `valueOrNull ?? const []`. Раньше сбой любого из этих потоков (или ещё
    // не пришедшая первая выдача) был неотличим от «движений не было»: плитки
    // показывали «Возвраты 0 сом», «Изъято 0 сом», а «В кассе» — сумму,
    // завышенную на непрочитанное. Дашборд в той же ситуации уже ставил
    // прочерк, и директор видел «—», а кассир — уверенное число.
    final refundsAsync = ref.watch(todayRefundsProvider);
    // Смена и изъятия за день — нужны для строки статуса и расчёта «В кассе».
    final shiftAsync = ref.watch(currentShiftProvider);
    final withdrawalsAsync = ref.watch(todayWithdrawalsProvider);
    // Расходы (cash_expenses) за день — уменьшают остаток «В кассе».
    final expensesAsync = ref.watch(todayExpensesProvider);
    final shift = shiftAsync.valueOrNull;
    // Непрочитанный источник в расчёт не идёт вовсе — ни пустым, ни старым
    // снимком: зависящие от него плитки ниже показываются прочерком.
    final refundsToday = _loaded(refundsAsync)
        ? refundsAsync.requireValue
        : const <Payment>[];
    final withdrawals = _loaded(withdrawalsAsync)
        ? withdrawalsAsync.requireValue
        : const <CashWithdrawal>[];
    final expenses = _loaded(expensesAsync)
        ? expensesAsync.requireValue
        : const <CashExpense>[];
    // Какие источники кассы упали, а какие ещё не пришли — для пояснения под
    // плитками. Смена тоже здесь: без неё неизвестен остаток на начало.
    final sources = <String, AsyncValue<Object?>>{
      'смена': shiftAsync,
      'возвраты': refundsAsync,
      'изъятия': withdrawalsAsync,
      'расходы': expensesAsync,
    };
    final failedSources = [
      for (final e in sources.entries)
        if (e.value.hasError) e.key,
    ];
    final pendingSources = [
      for (final e in sources.entries)
        if (!e.value.hasError && !e.value.hasValue) e.key,
    ];
    final firstSourceError = [
      for (final v in sources.values)
        if (v.hasError) v.error,
    ].firstOrNull;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Касса'),
        actions: [
          if (canManageServices)
            IconButton(
              tooltip: 'Прайс-лист',
              icon: const Icon(Icons.sell_outlined, size: 20),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const PriceListScreen(),
                ),
              ),
            ),
          IconButton(
            tooltip: 'История кассы за период',
            icon: const Icon(Icons.history, size: 20),
            // Экран кассы показывает только сегодняшний день. Вопрос «что было
            // во вторник» и «почему в той смене недостача» задают постоянно, а
            // посмотреть это было негде — ни здесь, ни в отчётах.
            onPressed: () => context.push('/cash-history'),
          ),
          IconButton(
            tooltip: 'Отчёт кассы',
            icon: const Icon(Icons.summarize_outlined, size: 20),
            onPressed: () => _exportCashReport(context, ref),
          ),
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () {
              ref.invalidate(todayPaymentsProvider);
              ref.invalidate(todayRefundsProvider);
              ref.invalidate(currentShiftProvider);
              ref.invalidate(todayWithdrawalsProvider);
              ref.invalidate(todayExpensesProvider);
              ref.invalidate(expenseCategoriesProvider);
            },
          ),
        ],
      ),
      floatingActionButton: canCreate
          ? FloatingActionButton.extended(
              onPressed: () => _newPayment(context, ref),
              icon: const Icon(Icons.add_card),
              label: const Text('Новый платёж'),
            )
          : null,
      // Тело кассы НЕ заворачивается целиком в загрузку списка платежей.
      //
      // Раньше заворачивалось, и сбой одного запроса — хоть транзиентный, пока
      // строится индекс, — превращал ВЕСЬ экран в «Операция невозможна…» с
      // кнопкой «Повторить»: исчезали и смена, и кнопки открытия/закрытия, и
      // незакрытые смены прошлых дней. Теперь смена управляется всегда, а
      // ошибка списка показывается на месте списка.
      body: SafeArea(
        child: Builder(
          builder: (context) {
            final items = payments.valueOrNull ?? const <Payment>[];
            final stale =
                ref.watch(staleOpenShiftsProvider).valueOrNull ??
                const <CashShift>[];
            // ЕДИНЫЙ расчёт кассы (см. CashSummary): экран, дневной отчёт,
            // сверка смены и дашборд считают по одной и той же формуле, а в
            // денежный ящик попадают только наличные операции.
            final summary = CashSummary.of(
              shift: shift,
              payments: items,
              refunds: refundsToday,
              withdrawals: withdrawals,
              expenses: expenses,
            );

            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Незакрытые смены прошлых дней — ПЕРВЫМИ: пока они
                        // висят, деньги тех дней не сверены, а открыть новую
                        // смену поверх них система не даст.
                        for (final st in stale)
                          _StaleShiftCard(
                            shift: st,
                            canManage: canCreate,
                            onClose: () => _closeStaleShift(context, ref, st),
                          ),
                        _ShiftBar(
                          shift: shift,
                          shiftKnown: _loaded(shiftAsync),
                          shiftFailed: shiftAsync.hasError,
                          onRetryShift: () =>
                              ref.invalidate(currentShiftProvider),
                          canManage: canCreate,
                          blockedBy: stale.isEmpty ? null : stale.first,
                          onOpen: () => _openShift(context, ref),
                          onWithdraw: () => _withdraw(context, ref),
                          onExpense: () => _addExpense(context, ref),
                          onClose: () => _closeShift(
                            context,
                            ref,
                            shift!,
                            summary.inDrawer,
                          ),
                        ),
                        const SizedBox(height: 16),
                        if (payments.hasError)
                          _InlineError(
                            text:
                                'Платежи за сегодня не загрузились: '
                                '${friendlyError(payments.error!)}',
                            onRetry: () =>
                                ref.invalidate(todayPaymentsProvider),
                          )
                        else if (!payments.hasValue)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 24),
                            child: Center(child: CircularProgressIndicator()),
                          )
                        else ...[
                          _Report(
                            summary: summary,
                            expenses: expenses,
                            payments: items,
                            shiftKnown: _loaded(shiftAsync),
                            refundsKnown: _loaded(refundsAsync),
                            withdrawalsKnown: _loaded(withdrawalsAsync),
                            expensesKnown: _loaded(expensesAsync),
                          ),
                          // Прочерк без слов принимают за поломку экрана —
                          // говорим, чего ждём.
                          if (failedSources.isEmpty &&
                              pendingSources.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text(
                              'Ещё загружаются: '
                              '${pendingSources.join(', ')}. Зависящие от '
                              'них суммы пока показаны прочерком.',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.sub,
                              ),
                            ),
                          ],
                        ],
                        // Сбой возвратов, изъятий, расходов или смены — своей
                        // строкой с «Повторить», как у платежей: прочерки на
                        // плитках сами по себе не объясняют, что не так и что
                        // делать. Показывается и при упавших платежах — это
                        // другие запросы.
                        if (failedSources.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          _InlineError(
                            text:
                                'Не загрузились данные кассы: '
                                '${failedSources.join(', ')}. Зависящие от '
                                'них суммы, в том числе «В кассе», показаны '
                                'прочерком — это НЕ ноль; список операций '
                                'кассы ниже может быть неполным. '
                                '${friendlyError(firstSourceError)}',
                            onRetry: () {
                              if (shiftAsync.hasError) {
                                ref.invalidate(currentShiftProvider);
                              }
                              if (refundsAsync.hasError) {
                                ref.invalidate(todayRefundsProvider);
                              }
                              if (withdrawalsAsync.hasError) {
                                ref.invalidate(todayWithdrawalsProvider);
                              }
                              if (expensesAsync.hasError) {
                                ref.invalidate(todayExpensesProvider);
                              }
                            },
                          ),
                        ],
                        const SizedBox(height: 16),
                        const _SectionTitle('Платежи за сегодня'),
                        const SizedBox(height: 8),
                        // «Платежей не было» — только когда список
                        // действительно загружен. Пустота при сбое — не ноль:
                        // при ошибке поверх прежней пустой выдачи `hasValue`
                        // остаётся истинным, и строка противоречила ошибке
                        // над ней.
                        if (_loaded(payments) && items.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 28),
                            child: Center(
                              child: Text(
                                'Сегодня платежей ещё не было',
                                style: TextStyle(color: AppColors.sub),
                              ),
                            ),
                          )
                        else
                          for (final p in items)
                            _PaymentTile(
                              payment: p,
                              canRefund: user?.can('payments.refund') ?? false,
                              onRefund: () => _refund(context, ref, p),
                              canFiscalize:
                                  user?.can('payments.create') ?? false,
                              onAttachFiscal: () =>
                                  _attachFiscal(context, ref, p),
                            ),
                        _CashOperations(
                          withdrawals: withdrawals,
                          expenses: expenses,
                        ),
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

  Future<void> _newPayment(BuildContext context, WidgetRef ref) async {
    final created = await showDialog<Payment>(
      context: context,
      builder: (_) => const _NewPaymentDialog(),
    );
    if (created != null && context.mounted) {
      ref.invalidate(todayPaymentsProvider);
      await _showReceipt(context, created);
    }
  }

  /// Открыть смену: спросить остаток на начало, создать смену.
  ///
  /// Начальный остаток предзаполняется фактом последней ЗАКРЫТОЙ смены за
  /// сегодня — так наличные не «рвутся» между сменами. Кассир может исправить
  /// значение, если деньги инкассировали между сменами.
  Future<void> _openShift(BuildContext context, WidgetRef ref) async {
    final stale =
        ref.read(staleOpenShiftsProvider).valueOrNull ?? const <CashShift>[];
    if (stale.isNotEmpty) {
      // Кнопка в этом состоянии и так ведёт к закрытию, но защищаемся: смену
      // поверх незакрытой открывать нельзя — сверка обеих развалится.
      await _closeStaleShift(context, ref, stale.first);
      return;
    }
    num? carriedOver;
    try {
      carriedOver = await ref
          .read(cashRepositoryProvider)
          .lastClosedCountedAmount();
    } catch (_) {
      // Подсказка необязательна: не смогли прочитать — просто не подставляем.
      carriedOver = null;
    }
    if (!context.mounted) return;
    final amount = await showDialog<num>(
      context: context,
      builder: (_) => _OpenShiftDialog(carriedOver: carriedOver),
    );
    if (amount == null) return;
    try {
      await ref.read(cashRepositoryProvider).openShift(amount);
      if (context.mounted) {
        ref.invalidate(currentShiftProvider);
        _snack(context, 'Смена открыта');
      }
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  /// Текущая сводка кассы плюс перечень источников, которые НЕ ЗАГРУЗИЛИСЬ.
  ///
  /// Один вход для закрытия смены и для дневного отчёта — чтобы обе операции
  /// считали ровно то же, что показано на экране.
  ///
  /// ЗАЧЕМ ВТОРОЕ ЗНАЧЕНИЕ. Раньше каждый источник брался как
  /// `valueOrNull ?? const []`, то есть ошибка потока и ещё не доставленная
  /// первая выдача были НЕОТЛИЧИМЫ от «движений не было». Это число уходило в
  /// `expected_amount` и `difference` закрываемой смены — то есть ложная
  /// недостача, записанная в базу навсегда и предъявленная кассиру. Теперь
  /// недостающие источники названы, и закрытие смены на них отказывает.
  static ({CashSummary summary, List<String> missing}) _currentSummary(
    WidgetRef ref,
  ) {
    final payments = ref.read(todayPaymentsProvider);
    final refunds = ref.read(todayRefundsProvider);
    final withdrawals = ref.read(todayWithdrawalsProvider);
    final expenses = ref.read(todayExpensesProvider);
    final shift = ref.read(currentShiftProvider);

    // `_loaded`, а не `hasValue`: упавший поток держит застывший прежний
    // снимок, и закрытие смены считало бы по нему — при том что экран по
    // этому же источнику показывает ошибку и прочерк.
    final missing = <String>[
      if (!_loaded(shift)) 'смена',
      if (!_loaded(payments)) 'платежи',
      if (!_loaded(refunds)) 'возвраты',
      if (!_loaded(withdrawals)) 'изъятия',
      if (!_loaded(expenses)) 'расходы',
    ];

    // Непрочитанное в сумму не идёт — так же, как на экране: отчёт и экран
    // показывают одни и те же числа, а неполнота названа в [missing].
    return (
      summary: CashSummary.of(
        shift: shift.valueOrNull,
        payments: _loaded(payments) ? payments.requireValue : const <Payment>[],
        refunds: _loaded(refunds) ? refunds.requireValue : const <Payment>[],
        withdrawals: _loaded(withdrawals)
            ? withdrawals.requireValue
            : const <CashWithdrawal>[],
        expenses: _loaded(expenses)
            ? expenses.requireValue
            : const <CashExpense>[],
      ),
      missing: missing,
    );
  }

  /// Отказ закрыть смену по неполным данным — один текст до диалога и после.
  static void _refuseIncompleteClose(
    BuildContext context,
    List<String> missing,
  ) => _snack(
    context,
    'Не загрузились данные кассы: ${missing.join(', ')}. '
    'Закрывать смену нельзя — ожидаемая сумма вышла бы неполной, а '
    'разница записалась бы как недостача. Обновите экран.',
    error: true,
  );

  /// Закрывает смену ПРОШЛОГО дня.
  ///
  /// Ожидаемая сумма считается по движениям ИМЕННО ЭТОЙ смены — строго по
  /// `shift_id`, за дни от её открытия до сегодня, — а не по сегодняшним
  /// данным экрана: те о ней не знают ничего. Порядок для кассира обычный:
  /// пересчитать деньги в ящике (ночью они никуда не делись) и ввести факт.
  /// Пересчитанная сумма станет подсказкой остатка на начало новой смены.
  Future<void> _closeStaleShift(
    BuildContext context,
    WidgetRef ref,
    CashShift shift,
  ) async {
    final today = DateTime.now();
    final from = DateTime.tryParse(shift.day) ?? today;
    final CashHistory history;
    try {
      history = await ref.read(
        cashHistoryProvider(DateRange(from, today)).future,
      );
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
      return;
    }
    // Отказ при неполных данных: разница пишется в документ смены навсегда,
    // и недостача по неполной выборке стала бы претензией к кассиру.
    if (!history.isComplete) {
      if (context.mounted) {
        _snack(
          context,
          'Прочитано не всё (${history.truncated.join(', ')}) — ожидаемую '
          'сумму смены посчитать нельзя. Обратитесь к администратору.',
          error: true,
        );
      }
      return;
    }
    final summary = CashSummary.forShift(
      shift: shift,
      payments: history.payments,
      refunds: history.refunds,
      withdrawals: history.withdrawals,
      expenses: history.expenses,
    );
    final gap = findFiscalGaps(history.payments, shiftId: shift.id);
    if (!context.mounted) return;
    final result = await showDialog<({num counted, String? reason})>(
      context: context,
      builder: (_) => _CloseShiftDialog(
        expected: summary.inDrawer,
        gap: gap,
        title: 'Закрыть смену за ${_dmyIso(shift.day)}',
      ),
    );
    if (result == null) return;
    try {
      await ref
          .read(cashRepositoryProvider)
          .closeShift(
            shift.id,
            result.counted,
            expectedAmount: summary.inDrawer,
            fiscalGapCount: gap.missingCount,
            fiscalGapReason: result.reason,
          );
      if (context.mounted) {
        final diff = result.counted - summary.inDrawer;
        _snack(
          context,
          diff == 0
              ? 'Смена за ${_dmyIso(shift.day)} закрыта. Касса сходится.'
              : 'Смена за ${_dmyIso(shift.day)} закрыта. '
                    '${diff > 0 ? 'Излишек' : 'Недостача'} '
                    '${_som(diff.abs())}.',
        );
      }
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  /// Закрыть смену: показать ожидаемую сумму, ввести факт, показать разницу.
  ///
  /// Ожидаемая сумма ПЕРЕСЧИТЫВАЕТСЯ непосредственно перед записью, а не берётся
  /// снимком из момента открытия диалога: источники кассы теперь живые
  /// (`.snapshots()`), и пока кассир пересчитывает деньги, коллега на другом
  /// рабочем месте может провести платёж. Иначе в `expected_amount` и
  /// `difference` попало бы устаревшее число — то есть ложная недостача,
  /// сохранённая в базу навсегда.
  Future<void> _closeShift(
    BuildContext context,
    WidgetRef ref,
    CashShift shift,
    num expected,
  ) async {
    // Отказ ещё ДО диалога: в окне закрытия «ожидается» стоит как точная
    // сумма, и кассир пересчитывал бы ящик под число без непрочитанных
    // возвратов или расходов — чтобы после пересчёта услышать отказ.
    final before = _currentSummary(ref);
    if (before.missing.isNotEmpty) {
      _refuseIncompleteClose(context, before.missing);
      return;
    }
    // Разрыв фискализации считаем ДО диалога, чтобы кассир увидел его прежде,
    // чем начнёт пересчитывать деньги: привязать чеки ещё можно, а после
    // закрытия смены разрыв останется в её документе навсегда.
    final gap = findFiscalGaps(
      ref.read(todayPaymentsProvider).valueOrNull ?? const <Payment>[],
      shiftId: shift.id,
    );
    final result = await showDialog<({num counted, String? reason})>(
      context: context,
      builder: (_) => _CloseShiftDialog(expected: expected, gap: gap),
    );
    if (result == null) return;
    final counted = result.counted;
    final current = _currentSummary(ref);
    // Отказ, а не предупреждение. Ожидаемая сумма и разница пишутся в документ
    // смены необратимо, и недостача, посчитанная по неполным данным, станет
    // претензией к кассиру, которую нечем будет оспорить.
    if (current.missing.isNotEmpty) {
      if (context.mounted) _refuseIncompleteClose(context, current.missing);
      return;
    }
    final fresh = current.summary;
    // Смену могли закрыть на другом рабочем месте, пока был открыт диалог.
    if (!fresh.hasOpenShift) {
      if (context.mounted) {
        _snack(context, 'Смена уже закрыта', error: true);
      }
      return;
    }
    expected = fresh.inDrawer;
    try {
      await ref
          .read(cashRepositoryProvider)
          .closeShift(
            shift.id,
            counted,
            expectedAmount: expected,
            fiscalGapCount: gap.missingCount,
            fiscalGapReason: result.reason,
          );
      if (context.mounted) {
        ref.invalidate(currentShiftProvider);
        final diff = counted - expected;
        final msg = diff == 0
            ? 'Смена закрыта. Касса сходится.'
            : diff > 0
            ? 'Смена закрыта. Излишек ${_som(diff)}.'
            : 'Смена закрыта. Недостача ${_som(diff.abs())}.';
        _snack(context, msg);
      }
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  /// Изъятие из кассы: сумма + причина.
  Future<void> _withdraw(BuildContext context, WidgetRef ref) async {
    final result = await showDialog<({num amount, String reason})>(
      context: context,
      builder: (_) => const _WithdrawDialog(),
    );
    if (result == null) return;
    try {
      await ref
          .read(cashRepositoryProvider)
          .withdraw(result.amount, result.reason);
      if (context.mounted) {
        ref.invalidate(todayWithdrawalsProvider);
        _snack(context, 'Изъятие оформлено · ${_som(result.amount)}');
      }
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  /// Расход из кассы: сумма + категория (+ новая категория) + описание +
  /// способ. Новая категория (если введена) сначала сохраняется в справочник.
  Future<void> _addExpense(BuildContext context, WidgetRef ref) async {
    final result =
        await showDialog<
          ({num amount, String category, String? description, String method})
        >(context: context, builder: (_) => const _ExpenseDialog());
    if (result == null) return;
    try {
      final repo = ref.read(expensesRepositoryProvider);
      // Новая категория = отсутствует в объединении дефолтных и сохранённых
      // (сравнение без учёта регистра). addCategory всё равно дедуплицирует,
      // но лишнюю запись/аудит так не создаём.
      final stored =
          ref.read(expenseCategoriesProvider).valueOrNull ??
          const <ExpenseCategory>[];
      final known = <String>{
        for (final n in kDefaultExpenseCategories) n.toLowerCase(),
        for (final c in stored) c.name.toLowerCase(),
      };
      if (!known.contains(result.category.toLowerCase())) {
        await repo.addCategory(result.category);
        if (context.mounted) ref.invalidate(expenseCategoriesProvider);
      }
      await repo.addExpense(
        amount: result.amount,
        category: result.category,
        description: result.description,
        method: result.method,
      );
      if (context.mounted) {
        ref.invalidate(todayExpensesProvider);
        _snack(
          context,
          'Расход проведён · ${_som(result.amount)} · ${result.category}',
        );
      }
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  /// Дневной отчёт кассы: выбор формата (Печать PDF / Excel) и выгрузка.
  /// Данные берутся из уже загруженных провайдеров экрана (за сегодня).
  Future<void> _exportCashReport(BuildContext context, WidgetRef ref) async {
    // Платежи нужны только для разрыва фискализации — он считается по
    // ОТКРЫТОЙ смене и сужается внутри findFiscalGaps. Денежные разбивки
    // отчёта приходят из сводки, чтобы охват был один.
    final payments =
        ref.read(todayPaymentsProvider).valueOrNull ?? const <Payment>[];

    // Тот же CashSummary, что и на экране — отчёт не может разойтись с тем,
    // что кассир видит перед собой.
    final current = _currentSummary(ref);
    final summary = current.summary;

    // Разбивки берутся ИЗ СВОДКИ, а не считаются здесь заново. Раньше они
    // собирались по ВСЕМ платежам дня, а итоги рядом приходили из сводки,
    // сужённой до открытой смены: строки отчёта не складывались в показанный
    // остаток, и сверить кассу по такой бумаге было нельзя.
    final incomeByMethod = <String, num>{
      for (final m in kPayMethods) m: summary.incomeByMethod[m] ?? 0,
    };
    // Разрыв фискализации по ОТКРЫТОЙ смене. Если смены нет, разрыв не
    // считаем: приписать платежи несуществующей смене нельзя, а показать
    // «0 без чека» там, где проверка не проводилась, — значит соврать.
    final openShift = ref.read(currentShiftProvider).valueOrNull;
    final fiscalGap = openShift == null
        ? const FiscalGap(missing: [], missingRefunds: [], checkedCount: 0)
        : findFiscalGaps(payments, shiftId: openShift.id);

    final expensesByCategory = summary.expensesByCategory;

    final iso = PaymentsRepository.todayIso();
    final dateLabel = _dmyIso(iso);

    final format = await pickExportFormat(context);
    if (format == null || !context.mounted) return;
    try {
      if (format == ExportFormat.printPdf) {
        await printCashDayReport(
          dateLabel: dateLabel,
          incomeByMethod: incomeByMethod,
          refunds: summary.refunds,
          withdrawals: summary.withdrawals,
          expensesByCategory: expensesByCategory,
          inDrawer: summary.inDrawer,
          grossIncome: summary.grossIncome,
          opening: summary.opening,
          cashIncome: summary.cashIncome,
          cashRefunds: summary.cashRefunds,
          cashExpenses: summary.cashExpenses,
          hasOpenShift: summary.hasOpenShift,
          // Неполнота едет В БУМАГУ: отчёт уходит из системы и сверяется уже
          // без экрана с предупреждением.
          missingSources: current.missing,
          brand: ref.read(pdfBrandProvider),
        );
      } else {
        // Excel: одна вкладка «Касса», две колонки (Показатель · Сумма).
        // Числа передаём как num — в файле это числовые ячейки.
        const headers = <String>['Показатель', 'Сумма, сом'];
        final drawerLabel = summary.hasOpenShift
            ? 'В кассе (наличные)'
            : 'Наличные за день';
        final rows = <List<Object?>>[
          <Object?>['Приход (всего)', summary.grossIncome],
          for (final m in kPayMethods)
            <Object?>['  ${kPayMethodLabels[m]}', incomeByMethod[m] ?? 0],
          <Object?>['Возвраты', summary.refunds],
          <Object?>['Изъятия', summary.withdrawals],
          <Object?>['Расходы (всего)', summary.expenses],
          for (final e in expensesByCategory.entries)
            <Object?>['  ${e.key}', e.value],
          <Object?>['  в т.ч. наличными', summary.cashExpenses],
          <Object?>['Остаток на начало смены', summary.opening],
          <Object?>[drawerLabel, summary.inDrawer],
          // Разрыв фискализации — в отчёт отдельной строкой: это то, что
          // увидит проверка, и молчать о нём в дневном отчёте нельзя.
          if (!fiscalGap.isClean) ...[
            <Object?>['Без чека ККМ, шт', fiscalGap.missingCount],
            <Object?>['Без чека ККМ, сумма', fiscalGap.missingAmount],
          ],
        ];
        await exportRowsToXlsx(
          fileName: 'Отчёт_кассы_$iso',
          sheetName: 'Касса',
          // Неполнота — В ЗАГОЛОВОК файла. Печатный бланк об этом
          // предупреждает красным, а выгрузка молчала: таблицу откроют в
          // Excel без экрана с плашкой и сверят кассу по заниженным числам.
          title: current.missing.isEmpty
              ? 'Отчёт кассы за $dateLabel'
              : 'Отчёт кассы за $dateLabel — ДАННЫЕ НЕПОЛНЫЕ '
                    '(не загрузились: ${current.missing.join(', ')}); '
                    'сверять кассу по этому файлу нельзя',
          headers: headers,
          rows: rows,
        );
      }
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  /// Привязать номер чека облачной ККМ к уже проведённому платежу.
  ///
  /// Отдельным действием, а не полем в форме оплаты: ККМ ломается, и требовать
  /// номер В МОМЕНТ платежа значит останавливать кассу вместе с кассовым
  /// аппаратом. Привязать можно ровно один раз — переписать номер не даст ни
  /// репозиторий, ни правила Firestore.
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
      await ref
          .read(paymentsRepositoryProvider)
          .attachFiscalNumber(p.id, number);
      if (context.mounted) _snack(context, 'Чек № $number привязан');
    } catch (e) {
      if (context.mounted) _snack(context, friendlyError(e), error: true);
    }
  }

  Future<void> _refund(BuildContext context, WidgetRef ref, Payment p) async {
    final reasonCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Оформить возврат?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${p.patientName} · ${_som(p.total)} · ${p.methodLabel}',
              style: const TextStyle(color: AppColors.sub),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reasonCtrl,
              decoration: const InputDecoration(
                labelText: 'Причина (необязательно)',
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Возврат'),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text;
    reasonCtrl.dispose();
    if (ok != true) return;
    try {
      await ref.read(paymentsRepositoryProvider).refund(p.id, reason: reason);
      if (context.mounted) {
        ref.invalidate(todayPaymentsProvider);
        ref.invalidate(todayRefundsProvider);
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: AppColors.red,
          ),
        );
      }
    }
  }

  Future<void> _showReceipt(BuildContext context, Payment p) =>
      showPaymentReceipt(context, p);
}

class _Report extends StatelessWidget {
  const _Report({
    required this.summary,
    required this.expenses,
    required this.payments,
    required this.shiftKnown,
    required this.refundsKnown,
    required this.withdrawalsKnown,
    required this.expensesKnown,
  });

  /// Единый расчёт кассы (приход, возвраты, изъятия, расходы, остаток в ящике).
  final CashSummary summary;

  /// Прочитан ли каждый источник сводки. Непрочитанный вошёл в [summary]
  /// пустым, поэтому его плитка — прочерк, а не «0 сом».
  final bool shiftKnown;
  final bool refundsKnown;
  final bool withdrawalsKnown;
  final bool expensesKnown;

  /// Расходы за период — списком, для разбивки по статьям.
  final List<CashExpense> expenses;

  /// Платежи за период — для разбивки прихода по способам оплаты.
  final List<Payment> payments;

  /// Расходы по категориям (Σ по каждой), в порядке убывания суммы.
  List<MapEntry<String, num>> _byCategory() {
    // Из СВОДКИ, а не из всех расходов дня: при открытой смене итоги рядом
    // сужены до неё, и разбивка по дню давала числа, не сходящиеся с итогом.
    // Печатный отчёт так уже считал, экран — нет.
    final entries = summary.expensesByCategory.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    // Разбивка по способам через methodBreakdown(): смешанный платёж отдаёт
    // наличную часть в «Наличные», карточную — в «Карту» и т.д.
    // Из той же сводки, что и «Собрано»: охват один (смена, если открыта).
    num byMethod(String m) => summary.incomeByMethod[m] ?? 0;

    // Сумма по источнику, который не прочитан, — прочерк. Раньше здесь стоял
    // «0 сом», а «В кассе» выходила завышенной на непрочитанные возвраты,
    // изъятия и расходы — и выглядела точной суммой, по которой изымают.
    String money(num v, bool known) => known ? _som(v) : '—';
    // Остаток в ящике зависит от всего сразу: от смены (остаток на начало) и
    // от каждого вычитаемого движения наличных.
    final drawerKnown =
        shiftKnown && refundsKnown && withdrawalsKnown && expensesKnown;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Сетка вместо ряда из пяти: на телефоне ряд сжимал карточки до ~64 px,
        // и главную цифру смены было не прочесть.
        LayoutBuilder(
          builder: (context, c) {
            final drawer = KpiCard(
              icon: Icons.account_balance_wallet_outlined,
              value: money(summary.inDrawer, drawerKnown),
              // Без открытой смены остаток на начало неизвестен, поэтому это
              // не «в кассе», а движение наличных за день — подписываем
              // честно, чтобы цифру не читали как содержимое ящика. Смена не
              // прочитана — открыта ли она, неизвестно; значение и так
              // прочерк, а подпись — та, ради которой кассир сюда смотрит.
              label: summary.hasOpenShift || !shiftKnown
                  ? 'В кассе (наличные)'
                  : 'Наличные за день',
            );
            final rest = <Widget>[
              KpiCard(
                icon: Icons.payments_outlined,
                value: _som(summary.grossIncome),
                label: 'Собрано сегодня',
                accent: true,
              ),
              KpiCard(
                icon: Icons.undo_outlined,
                value: money(summary.refunds, refundsKnown),
                label: 'Возвраты',
              ),
              KpiCard(
                icon: Icons.north_east,
                value: money(summary.withdrawals, withdrawalsKnown),
                label: 'Изъято',
              ),
              KpiCard(
                icon: Icons.shopping_cart_checkout,
                value: money(summary.expenses, expensesKnown),
                label: 'Расходы',
              ),
            ];
            // На узком экране плитки идут в три ряда, и последняя оказывается
            // ниже края экрана. «В кассе» — то, ради чего кассир смотрит на
            // этот блок перед изъятием и закрытием смены, поэтому она первой.
            final narrow = c.maxWidth < 600;
            return KpiGrid(
              cards: narrow ? [drawer, ...rest] : [...rest, drawer],
            );
          },
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Pill(label: 'Платежей: ${summary.paymentsCount}'),
            for (final m in kPayMethods)
              Pill(
                label: '${kPayMethodLabels[m]}: ${_som(byMethod(m))}',
                color: AppColors.tealDark,
                bg: AppColors.tealBg,
              ),
          ],
        ),
        // Разбивка расходов по категориям (только когда расходы были).
        if (summary.expenses > 0) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final e in _byCategory())
                Pill(
                  label: '${e.key}: ${_som(e.value)}',
                  color: AppColors.red,
                  bg: AppColors.redBg,
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _PaymentTile extends StatelessWidget {
  const _PaymentTile({
    required this.payment,
    required this.canRefund,
    required this.onRefund,
    required this.canFiscalize,
    required this.onAttachFiscal,
  });

  final Payment payment;
  final bool canRefund;
  final VoidCallback onRefund;

  /// Кассир может привязать номер чека ККМ (право `payments.create`).
  final bool canFiscalize;
  final VoidCallback onAttachFiscal;

  /// Платежу нужен чек ККМ, но номера нет.
  bool get _needsFiscal =>
      paymentNeedsFiscal(payment) &&
      (payment.fiscalNumber == null || payment.fiscalNumber!.trim().isEmpty);

  /// Детальный просмотр платежа со ВСЕМИ полями (список → деталь).
  void _showDetail(BuildContext context) {
    final p = payment;
    showDetailSheet(
      context,
      title: 'Платёж',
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
        // Отсутствие чека показываем явной строкой, а не пустотой: пустое поле
        // читается как «неважно», а это разрыв, который увидит проверка.
        if (paymentNeedsFiscal(p))
          DetailRow(
            'Чек ККМ',
            p.fiscalNumber ?? 'не привязан',
            strong: p.fiscalNumber == null,
          )
        else
          const DetailRow('Чек ККМ', 'не требуется (не через кассу)'),
        if (p.isRefunded)
          DetailRow('Чек возврата', p.fiscalRefundNumber ?? 'не привязан'),
        if (p.note != null) DetailRow('Комментарий', p.note!),
        DetailRow('День', p.day),
        if (p.isRefunded) ...[
          const DetailRow.section('Возврат'),
          if (p.refundReason != null) DetailRow('Причина', p.refundReason!),
          if (p.refundedAt != null)
            DetailRow('Оформлен', _fmtDateTime(p.refundedAt)),
        ],
        const DetailRow.section('Служебное'),
        if (p.createdBy != null) DetailRow('Кем проведён', p.createdBy!),
        if (p.createdAt != null) DetailRow('Создан', _fmtDateTime(p.createdAt)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = payment;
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
                  Row(
                    children: [
                      StatusBadge(
                        p.statusLabel,
                        kind: p.isRefunded
                            ? BadgeKind.danger
                            : BadgeKind.success,
                      ),
                      const SizedBox(width: 6),
                      Pill(label: p.methodLabel),
                      if (_needsFiscal) ...[
                        const SizedBox(width: 6),
                        const StatusBadge(
                          'без чека ККМ',
                          kind: BadgeKind.warning,
                        ),
                      ] else if (p.fiscalNumber != null) ...[
                        const SizedBox(width: 6),
                        Pill(label: 'чек ${p.fiscalNumber}'),
                      ],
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
                  _som(p.total),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: p.isRefunded ? AppColors.muted : AppColors.ink,
                    decoration: p.isRefunded
                        ? TextDecoration.lineThrough
                        : null,
                  ),
                ),
                if (canFiscalize && _needsFiscal)
                  TextButton(
                    onPressed: onAttachFiscal,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('Чек ККМ'),
                  ),
                if (canRefund && !p.isRefunded)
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

/// Сумма в том виде, в каком её ждёт поле ввода: целые — без хвоста «.0».
/// Подписи чипов «весь итог одним способом» в окне «Новый платёж».
const Map<String, String> _kPayAllLabels = <String, String>{
  kPayCash: 'Всё наличными',
  kPayCard: 'Всё картой',
  kPayTransfer: 'Всё переводом',
};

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

  // Одна точка отправки для кнопки и Enter. Раньше Enter в поле не делал
  // ничего, и кассир после набора номера тянулся к мышке за «Привязать».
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

/// Строка статуса смены + управление кассой (открыть / изъять / закрыть).
/// Действия видны только при праве `payments.create` ([canManage]).
/// Незакрытая смена прошлого дня.
///
/// Красная, потому что это не настройка, а несведённые деньги: пока смена
/// висит, ни недостачи, ни излишка за тот день никто не знает.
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
                  'Смена за ${_dmyShort(shift.day)} не закрыта',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: AppColors.red,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'открыта ${_fmtTime(shift.openedAt)} · старт '
                  '${_som(shift.openingAmount)}. Деньги этой смены не '
                  'сверены. Пересчитайте кассу и закройте её — после этого '
                  'можно открыть смену на сегодня.',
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

/// `2026-11-16` → `16.11`.
String _dmyShort(String iso) {
  final p = iso.split('-');
  return p.length == 3 ? '${p[2]}.${p[1]}' : iso;
}

class _ShiftBar extends StatelessWidget {
  const _ShiftBar({
    required this.shift,
    required this.shiftKnown,
    required this.shiftFailed,
    required this.onRetryShift,
    required this.canManage,
    required this.onOpen,
    required this.onWithdraw,
    required this.onExpense,
    required this.onClose,
    this.blockedBy,
  });

  final CashShift? shift;

  /// Смена прочитана и поток не в ошибке. Без этого `shift == null` значит
  /// не «смена не открыта», а «неизвестно».
  final bool shiftKnown;

  /// Поток смены упал (иначе — ещё не пришла первая выдача).
  final bool shiftFailed;
  final VoidCallback onRetryShift;
  final bool canManage;

  /// Незакрытая смена прошлого дня, из-за которой новую открыть нельзя.
  final CashShift? blockedBy;
  final VoidCallback onOpen;
  final VoidCallback onWithdraw;
  final VoidCallback onExpense;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final s = shift;
    if (s == null && !shiftKnown) {
      // Смена не прочитана. Раньше сбой потока (и первые мгновения загрузки)
      // выглядел как «Смена не открыта» с кнопкой «Открыть смену» — при
      // открытой смене это неправда, и кассир шёл открывать её заново.
      // Кнопку открытия здесь не даём: открыта ли смена, неизвестно.
      return AppCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(
              shiftFailed ? Icons.cloud_off_outlined : Icons.hourglass_empty,
              color: shiftFailed ? AppColors.red : AppColors.muted,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                shiftFailed
                    ? 'Смена не загрузилась — открыта ли она, неизвестно.'
                    : 'Загружаем смену…',
                style: TextStyle(
                  fontSize: 12.5,
                  color: shiftFailed ? AppColors.red : AppColors.sub,
                ),
              ),
            ),
            if (shiftFailed)
              TextButton(
                onPressed: onRetryShift,
                child: const Text('Повторить'),
              ),
          ],
        ),
      );
    }
    if (s == null) {
      // Смена не открыта.
      return AppCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            const Icon(Icons.lock_clock_outlined, color: AppColors.muted),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (blockedBy != null) ...[
                    const Text(
                      'Смена на сегодня не открыта',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Сначала закройте смену за '
                      '${_dmyShort(blockedBy!.day)} — она выше.',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.red,
                      ),
                    ),
                  ] else ...const [
                    Text(
                      'Смена не открыта',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Откройте смену, чтобы вести кассу за день.',
                      style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                    ),
                  ],
                ],
              ),
            ),
            if (canManage) ...[
              const SizedBox(width: 10),
              // Пока висит незакрытая смена прошлого дня, «Открыть смену»
              // недоступна, и причина написана на кнопке — неактивная кнопка
              // без объяснения выглядит поломкой.
              if (blockedBy == null)
                FilledButton.icon(
                  onPressed: onOpen,
                  icon: const Icon(Icons.play_arrow, size: 18),
                  label: const Text('Открыть смену'),
                )
              else
                Tooltip(
                  message:
                      'Сначала закройте смену за ${_dmyShort(blockedBy!.day)}',
                  child: const FilledButton(
                    onPressed: null,
                    child: Text('Открыть смену'),
                  ),
                ),
            ],
          ],
        ),
      );
    }
    // Смена открыта.
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const StatusBadge('Смена открыта', kind: BadgeKind.success),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'с ${_fmtTime(s.openedAt)} · старт ${_som(s.openingAmount)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
              ),
            ],
          ),
          if (canManage) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onWithdraw,
                    icon: const Icon(Icons.north_east, size: 18),
                    label: const Text('Изъять'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onExpense,
                    icon: const Icon(Icons.shopping_cart_checkout, size: 18),
                    label: const Text('Расход'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: onClose,
                    icon: const Icon(Icons.stop, size: 18),
                    label: const Text('Закрыть смену'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Диалог открытия смены: остаток на начало (KGS «сом»). Возвращает [num].
class _OpenShiftDialog extends StatefulWidget {
  const _OpenShiftDialog({this.carriedOver});

  /// Фактический остаток последней закрытой смены за сегодня — подставляется в
  /// поле как начальный остаток (null, если закрытых смен ещё не было).
  final num? carriedOver;

  @override
  State<_OpenShiftDialog> createState() => _OpenShiftDialogState();
}

class _OpenShiftDialogState extends State<_OpenShiftDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amount = TextEditingController(
    text: widget.carriedOver == null ? '' : '${widget.carriedOver}',
  );

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final carried = widget.carriedOver;
    return AlertDialog(
      title: const Text('Открыть смену'),
      content: SizedBox(
        width: 320,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _amount,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: money(),
                decoration: const InputDecoration(
                  labelText: 'Сумма на начало, сом',
                  isDense: true,
                ),
                validator: (v) {
                  final n = num.tryParse((v ?? '').trim().replaceAll(',', '.'));
                  if (n == null || n < 0) return 'Введите сумму';
                  return null;
                },
              ),
              if (carried != null) ...[
                const SizedBox(height: 8),
                Text(
                  'Перенесено из прошлой смены: ${_som(carried)}',
                  style: const TextStyle(fontSize: 12, color: AppColors.sub),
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
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            final n = num.parse(_amount.text.trim().replaceAll(',', '.'));
            Navigator.pop(context, n);
          },
          child: const Text('Открыть'),
        ),
      ],
    );
  }
}

/// Диалог закрытия смены: показывает ожидаемую сумму, принимает факт и
/// показывает разницу «вживую». Возвращает пересчитанную сумму ([num]).
class _CloseShiftDialog extends StatefulWidget {
  const _CloseShiftDialog({
    required this.expected,
    required this.gap,
    this.title = 'Закрыть смену',
  });

  final num expected;

  /// «Закрыть смену за 16.11» — у смены прошлого дня день назван, чтобы
  /// кассир понимал, ЧЬИ деньги он сейчас пересчитывает.
  final String title;

  /// Платежи смены без номера чека ККМ. Пустой разрыв — обычное закрытие.
  final FiscalGap gap;

  @override
  State<_CloseShiftDialog> createState() => _CloseShiftDialogState();
}

class _CloseShiftDialogState extends State<_CloseShiftDialog> {
  final _formKey = GlobalKey<FormState>();
  final _counted = TextEditingController();
  final _gapReason = TextEditingController();
  num? _countedVal;

  @override
  void initState() {
    super.initState();
    _counted.addListener(() {
      setState(() {
        _countedVal = num.tryParse(_counted.text.trim().replaceAll(',', '.'));
      });
    });
  }

  @override
  void dispose() {
    _counted.dispose();
    _gapReason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final counted = _countedVal;
    final diff = counted == null ? null : counted - widget.expected;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 340,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Ожидается в кассе',
                      style: TextStyle(color: AppColors.sub),
                    ),
                  ),
                  Text(
                    _som(widget.expected),
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _counted,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: money(),
                decoration: const InputDecoration(
                  labelText: 'Пересчитано по факту, сом',
                  isDense: true,
                ),
                validator: (v) {
                  final n = num.tryParse((v ?? '').trim().replaceAll(',', '.'));
                  if (n == null || n < 0) return 'Введите сумму';
                  return null;
                },
              ),
              if (!widget.gap.isClean) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.amberBg,
                    borderRadius: BorderRadius.circular(AppColors.rField),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Без чека ККМ: ${widget.gap.missingCount} '
                        'на ${_som(widget.gap.missingAmount)}',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.amber,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Смену можно закрыть, но причина останется в её '
                        'журнале. Если чеки пробиты — закройте диалог и '
                        'привяжите номера к платежам.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.amber,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextFormField(
                        controller: _gapReason,
                        maxLength: 160,
                        decoration: const InputDecoration(
                          labelText: 'Причина',
                          hintText: 'ККМ не работала с 14:00',
                          isDense: true,
                          counterText: '',
                        ),
                        validator: (v) => isValidFiscalGapReason(v)
                            ? null
                            : 'Опишите причину подробнее',
                      ),
                    ],
                  ),
                ),
              ],
              if (diff != null) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Разница',
                        style: TextStyle(color: AppColors.sub),
                      ),
                    ),
                    Text(
                      diff == 0
                          ? _som(0)
                          : diff > 0
                          ? '+${_som(diff)}'
                          : '−${_som(diff.abs())}',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: diff == 0 ? AppColors.green : AppColors.red,
                      ),
                    ),
                  ],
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
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            final n = num.parse(_counted.text.trim().replaceAll(',', '.'));
            Navigator.pop(context, (
              counted: n,
              reason: widget.gap.isClean ? null : _gapReason.text.trim(),
            ));
          },
          child: const Text('Закрыть смену'),
        ),
      ],
    );
  }
}

/// Диалог изъятия из кассы: сумма (обязательно) + причина (обязательно).
/// Возвращает запись `(amount, reason)`.
class _WithdrawDialog extends StatefulWidget {
  const _WithdrawDialog();

  @override
  State<_WithdrawDialog> createState() => _WithdrawDialogState();
}

class _WithdrawDialogState extends State<_WithdrawDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _reason = TextEditingController();

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Изъятие из кассы'),
      content: SizedBox(
        width: 340,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _amount,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: money(),
                decoration: const InputDecoration(
                  labelText: 'Сумма, сом',
                  isDense: true,
                ),
                validator: (v) {
                  final n = num.tryParse((v ?? '').trim().replaceAll(',', '.'));
                  if (n == null || n <= 0) return 'Введите сумму';
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _reason,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Причина',
                  isDense: true,
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Укажите причину' : null,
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
          style: FilledButton.styleFrom(backgroundColor: AppColors.red),
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            final n = num.parse(_amount.text.trim().replaceAll(',', '.'));
            Navigator.pop(context, (amount: n, reason: _reason.text.trim()));
          },
          child: const Text('Изъять'),
        ),
      ],
    );
  }
}

/// Сентинел выпадашки категорий: «+ Новая категория» (раскрывает поле ввода).
const String _kNewCategory = '__new_category__';

/// Диалог расхода из кассы: сумма + категория (с возможностью создать новую) +
/// описание + способ. Нужен `ref` для справочника категорий, поэтому
/// [ConsumerStatefulWidget]. Возвращает запись
/// `(amount, category, description?, method)` (или null при отмене).
class _ExpenseDialog extends ConsumerStatefulWidget {
  const _ExpenseDialog();

  @override
  ConsumerState<_ExpenseDialog> createState() => _ExpenseDialogState();
}

class _ExpenseDialogState extends ConsumerState<_ExpenseDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _newCategory = TextEditingController();
  final _description = TextEditingController();
  String? _category;
  String _method = kPayCash;

  @override
  void dispose() {
    _amount.dispose();
    _newCategory.dispose();
    _description.dispose();
    super.dispose();
  }

  /// Объединение дефолтных и сохранённых категорий: дефолтные в исходном
  /// порядке, затем сохранённые, которых ещё нет (без учёта регистра).
  List<String> _categoryOptions(List<ExpenseCategory> stored) {
    final options = <String>[...kDefaultExpenseCategories];
    final lower = {for (final o in options) o.toLowerCase()};
    for (final c in stored) {
      final name = c.name.trim();
      if (name.isEmpty) continue;
      if (lower.add(name.toLowerCase())) options.add(name);
    }
    return options;
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final amount = num.parse(_amount.text.trim().replaceAll(',', '.'));
    final category = _category == _kNewCategory
        ? _newCategory.text.trim()
        : _category!;
    final desc = _description.text.trim();
    Navigator.pop(context, (
      amount: amount,
      category: category,
      description: desc.isEmpty ? null : desc,
      method: _method,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final stored =
        ref.watch(expenseCategoriesProvider).valueOrNull ??
        const <ExpenseCategory>[];
    final options = _categoryOptions(stored);
    final isNew = _category == _kNewCategory;

    return AlertDialog(
      title: const Text('Расход из кассы'),
      content: SizedBox(
        width: 360,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _amount,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: money(),
                decoration: const InputDecoration(
                  labelText: 'Сумма, сом',
                  isDense: true,
                ),
                validator: validatePositiveNum,
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _category,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Категория',
                  isDense: true,
                ),
                items: [
                  for (final c in options)
                    DropdownMenuItem<String>(value: c, child: Text(c)),
                  const DropdownMenuItem<String>(
                    value: _kNewCategory,
                    child: Text('+ Новая категория'),
                  ),
                ],
                onChanged: (v) => setState(() => _category = v),
                validator: (v) => v == null ? 'Выберите категорию' : null,
              ),
              if (isNew) ...[
                const SizedBox(height: 12),
                TextFormField(
                  controller: _newCategory,
                  autofocus: true,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Название категории',
                    isDense: true,
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty)
                      ? 'Введите название'
                      : null,
                ),
              ],
              const SizedBox(height: 12),
              TextFormField(
                controller: _description,
                textCapitalization: TextCapitalization.sentences,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Описание (необязательно)',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _method,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Способ',
                  isDense: true,
                ),
                items: [
                  for (final m in kPayMethods)
                    DropdownMenuItem<String>(
                      value: m,
                      child: Text(kPayMethodLabels[m] ?? m),
                    ),
                ],
                onChanged: (v) => setState(() => _method = v ?? kPayCash),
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
          style: FilledButton.styleFrom(backgroundColor: AppColors.red),
          onPressed: _submit,
          child: const Text('Провести расход'),
        ),
      ],
    );
  }
}

/// Секция «Операции кассы»: изъятия и расходы за день единым списком, свежие
/// сверху. Скрывается целиком, если за день не было ни изъятий, ни расходов.
class _CashOperations extends StatelessWidget {
  const _CashOperations({required this.withdrawals, required this.expenses});

  final List<CashWithdrawal> withdrawals;
  final List<CashExpense> expenses;

  @override
  Widget build(BuildContext context) {
    if (withdrawals.isEmpty && expenses.isEmpty) {
      return const SizedBox.shrink();
    }
    // Единый список операций: изъятия + расходы, сортировка по времени (свежие
    // сверху); записи без времени — в конец.
    final ops =
        <({DateTime? at, bool isExpense, String? subtitle, num amount})>[
          for (final w in withdrawals)
            (
              at: w.createdAt,
              isExpense: false,
              subtitle: w.reason,
              amount: w.amount,
            ),
          for (final e in expenses)
            (
              at: e.createdAt,
              isExpense: true,
              subtitle: [
                e.category,
                if (e.description != null && e.description!.isNotEmpty)
                  e.description!,
              ].join(' · '),
              amount: e.amount,
            ),
        ]..sort((a, b) {
          final ax = a.at;
          final bx = b.at;
          if (ax == null && bx == null) return 0;
          if (ax == null) return 1;
          if (bx == null) return -1;
          return bx.compareTo(ax);
        });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        const _SectionTitle('Операции кассы'),
        const SizedBox(height: 8),
        for (final op in ops)
          _CashOpTile(
            time: _fmtTime(op.at),
            isExpense: op.isExpense,
            subtitle: op.subtitle,
            amount: op.amount,
          ),
      ],
    );
  }
}

/// Компактная плитка одной операции кассы (изъятие / расход): время · тип ·
/// описание/категория · −сумма.
class _CashOpTile extends StatelessWidget {
  const _CashOpTile({
    required this.time,
    required this.isExpense,
    required this.subtitle,
    required this.amount,
  });

  final String time;
  final bool isExpense;
  final String? subtitle;
  final num amount;

  @override
  Widget build(BuildContext context) {
    final sub = subtitle;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Pill(
                        label: isExpense ? 'Расход' : 'Изъятие',
                        color: isExpense ? AppColors.red : AppColors.amber,
                        bg: isExpense ? AppColors.redBg : AppColors.amberBg,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        time,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.sub,
                        ),
                      ),
                    ],
                  ),
                  if (sub != null && sub.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      sub,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.sub,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(
              '−${_som(amount)}',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.red,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Диалог проведения платежа. Возвращает созданный [Payment] (или null).
class _NewPaymentDialog extends ConsumerStatefulWidget {
  const _NewPaymentDialog();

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
      builder: (_) => const _ServicePickerDialog(),
    );
    if (!mounted || chosen == null || chosen.isEmpty) return;
    setState(() {
      // service_id обязателен для позиции ИЗ ПРАЙСА: по нему считается выручка
      // по услугам, и он переживает переименование позиции.
      for (final c in chosen) {
        _items.add(
          PaymentItem(serviceId: c.id, service: c.name, price: c.price),
        );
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
            items: _items,
            discountReason: _discountReason.text,
            note: _note.text,
          );
      // Счёт исполнителя не несёт намеренно: выработка считается по
      // ПРОВЕДЁННЫМ платежам, а счёт — ещё не деньги. Исполнитель попадёт в
      // учёт при фактической оплате счёта.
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
    try {
      final specialists =
          ref.read(specialistsProvider).valueOrNull ?? const <StaffMember>[];
      final performerName = _performerId == null
          ? null
          : specialists
                .where((sp) => sp.uid == _performerId)
                .map((sp) => sp.fullName)
                .firstOrNull;
      // Исполнитель проставляется всем позициям чека: это вход расчёта
      // выработки, и без него услуга попадает в «выручку без исполнителя».
      final items = _performerId == null
          ? _items
          : _items
                .map(
                  (i) => i.copyWith(
                    performerId: _performerId,
                    performerName: performerName,
                  ),
                )
                .toList();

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
          );
      // Запоминаем способ только для оплаты одним способом и только после
      // проведения: смешанная разбивка — частный случай, а не привычка кассы.
      if (method != kPayMixed) lastMethod.state = method;
      if (mounted) Navigator.pop(context, payment);
    } on WriteNotConfirmed catch (e) {
      // Диалог, а не всплывающая подсказка: сообщение длинное, важное и
      // требует прочтения. Всплывашка уедет раньше, чем кассир поднимет глаза.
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
      title: const Text('Новый платёж'),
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
            onPressed: (_saving || _queuedOffline || _discountError != null)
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

/// Выбор услуг из активного прайса: поиск и несколько позиций за раз.
///
/// Раньше это был длинный список без поиска в окошке 380 px, и после выбора
/// окно закрывалось: пациенту с пятью анализами его открывали и листали пять
/// раз. Теперь тап отмечает строку, окно остаётся, «Добавить (N)» возвращает
/// все отмеченные. Возвращает `List<ServiceItem>` в порядке отметки.
class _ServicePickerDialog extends ConsumerStatefulWidget {
  const _ServicePickerDialog();

  @override
  ConsumerState<_ServicePickerDialog> createState() =>
      _ServicePickerDialogState();
}

class _ServicePickerDialogState extends ConsumerState<_ServicePickerDialog> {
  final _q = TextEditingController();

  /// Отмеченные услуги в порядке отметки — в этом порядке они встанут в чек.
  final List<ServiceItem> _picked = <ServiceItem>[];

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  bool _isPicked(ServiceItem s) => _picked.any((x) => x.id == s.id);

  void _toggle(ServiceItem s) => setState(() {
    if (_isPicked(s)) {
      _picked.removeWhere((x) => x.id == s.id);
    } else {
      _picked.add(s);
    }
  });

  /// Фильтр по названию и категории. Прайс загружен целиком, поэтому пустой
  /// результат здесь — честный ответ, но только при сравнении в одном виде.
  ///
  /// РАНЬШЕ сравнивали `toLowerCase().contains`: «печен» не находил
  /// «Печёночные пробы», и окно уверенно писало «в прайсе нет», хотя услуга
  /// там была. Теперь обе стороны проходят [normalizeForSearch] — ё и
  /// кыргызские буквы сводятся так же, как в поиске пациентов.
  List<ServiceItem> _filter(List<ServiceItem> all) {
    final q = normalizeForSearch(_q.text);
    if (q.isEmpty) return all;
    return all
        .where(
          (s) =>
              normalizeForSearch(s.name).contains(q) ||
              normalizeForSearch(s.category ?? '').contains(q),
        )
        .toList();
  }

  void _done() => Navigator.pop(context, List<ServiceItem>.of(_picked));

  /// Enter в поиске: единственное совпадение отмечается, поле очищается под
  /// следующую услугу. Пустое поле и уже отмеченные позиции — «Добавить».
  void _onSubmitted(List<ServiceItem> all) {
    final q = _q.text.trim();
    if (q.isEmpty) {
      if (_picked.isNotEmpty) _done();
      return;
    }
    final found = _filter(all);
    if (found.length == 1) {
      setState(() {
        if (!_isPicked(found.first)) _picked.add(found.first);
        _q.clear();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = ref.watch(activeServicesProvider);
    return AlertDialog(
      title: const Text('Выберите услуги'),
      content: SizedBox(
        width: 400,
        height: 460,
        child: AsyncValueWidget<List<ServiceItem>>(
          value: services,
          onRetry: () => ref.invalidate(activeServicesProvider),
          builder: (all) {
            if (all.isEmpty) {
              return const Center(
                child: Text(
                  'Прайс-лист пуст. Добавьте услуги в «Прайс-лист».',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.sub),
                ),
              );
            }
            final items = _filter(all);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _q,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  // Фокус остаётся в поле после Enter — сразу печатают
                  // следующую услугу.
                  onEditingComplete: () {},
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _onSubmitted(all),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: 'Название или категория',
                    isDense: true,
                    suffixIcon: _q.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Очистить',
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => setState(_q.clear),
                          ),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: items.isEmpty
                      ? Center(
                          // «Действующем»: снятые с прайса услуги сюда не
                          // загружаются, и сказать «в прайсе нет» про них
                          // было бы неправдой.
                          child: Text(
                            'В действующем прайсе нет услуг по запросу '
                            '«${_q.text.trim()}». Если её там и нет, закройте '
                            'окно и нажмите «Своя».',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: AppColors.sub),
                          ),
                        )
                      : ListView.separated(
                          itemCount: items.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final s = items[i];
                            final picked = _isPicked(s);
                            return ListTile(
                              dense: true,
                              selected: picked,
                              leading: Icon(
                                picked
                                    ? Icons.check_box
                                    : Icons.check_box_outline_blank,
                                color: picked ? AppColors.accent : null,
                              ),
                              title: Text(s.name),
                              subtitle: s.category != null
                                  ? Text(s.category!)
                                  : null,
                              trailing: Text(
                                _som(s.price),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              onTap: () => _toggle(s),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _picked.isEmpty ? null : _done,
          child: Text(
            _picked.isEmpty ? 'Добавить' : 'Добавить (${_picked.length})',
          ),
        ),
      ],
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
