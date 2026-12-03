/// Провайдеры кассы — контракт для экранов: касса, регистратура, долги,
/// выработка, «Финансы».
///
/// ЗАЧЕМ ОДНО МЕСТО. Раньше каждый экран собирал «открыта ли смена» и
/// «что в кассе» сам, по своим выборкам «за сегодня», и цифры расходились
/// (средний чек трижды, по способам дважды, возврат к смене — двумя
/// правилами). Теперь смену определяет замок кассы, сводку — одна функция
/// домена (`CashSummary.of` поверх `ShiftReport`), а экраны только
/// показывают.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../finance/domain/cash_adjustment.dart';
import '../../finance/domain/finance_ledger.dart';
import '../../finance/domain/payment_refund.dart';
import '../../finance/domain/shift_report.dart';
import '../data/cash_adjustments_repository.dart';
import '../data/cash_docs.dart' show localTodayIso;
import '../data/cash_register_repository.dart';
import '../data/cash_repository.dart' show todayWithdrawalsProvider;
import '../data/expenses_repository.dart';
import '../data/invoices_repository.dart';
import '../data/payments_repository.dart';
import '../data/refunds_repository.dart';
import '../domain/cash_expense.dart';
import '../domain/cash_shift.dart';
import '../domain/cash_summary.dart';
import '../domain/cash_withdrawal.dart';
import '../domain/invoice.dart';
import '../domain/payment.dart';
import 'cash_availability.dart';

export 'cash_availability.dart';

/// Видит ли вошедший кассу: модуль «Касса» включён и есть `payments.read`.
///
/// Без этой проверки подписки на кассу у регистратора (права кассы нет) или
/// в клинике без «Кассы» получали бы отказ правил, и экран показывал бы
/// ошибку вместо «этой функции у вас нет» (модуль выключен — интерфейс не
/// только прячет, но и не запрашивает).
bool _cashVisible(Ref ref) {
  if (!ref.watch(moduleOnProvider(kModPayments))) return false;
  final user = ref.watch(authControllerProvider.select((s) => s.user));
  return user != null && user.can('payments.read');
}

/// Документ основной кассы клиники — живая подписка.
///
/// `RegisterSnapshot.exists == false` — кассы ещё нет (до миграции; первая
/// денежная операция заведёт её) ИЛИ касса не видна этому сотруднику (см.
/// [cashAvailabilityProvider], он различает эти случаи).
final cashRegisterProvider = StreamProvider<RegisterSnapshot>((ref) {
  final visible = _cashVisible(ref);
  final repo = ref.watch(cashRegisterRepositoryProvider);
  if (!visible) return Stream.value(const RegisterSnapshot());
  return repo.watchRegister();
});

/// Открытая смена кассы (или `null`) — живая подписка.
///
/// Смену определяет ЗАМОК кассы (`cash_registers.open_shift_id`), а не
/// «смена за сегодня»: смена живёт, пока её не закрыли, и после полуночи
/// остаётся той же. Раньше в полночь открытая смена «пропадала» для кассы и
/// превращалась в незакрытую смену прошлого дня. Пока кассы нет (выкатка без
/// миграции) — открытая смена старой схемы за сегодня, как раньше.
///
/// Замок, указывающий на уже закрытую смену, — это «касса закрыта»
/// (`shift == null`).
///
/// Значение несёт и признак «из кэша» подписки старой схемы: без связи
/// «смены нет» — это лишь данные устройства, и экран обязан это сказать
/// (см. `kCashClosedFromCache`). У кассы с замком тот же признак даёт сама
/// подписка на кассу ([cashRegisterProvider]).
final currentShiftProvider = StreamProvider<OpenShiftSnapshot>((ref) {
  final visible = _cashVisible(ref);
  final repo = ref.watch(cashRegisterRepositoryProvider);
  final register = ref.watch(cashRegisterProvider.future);
  if (!visible) return Stream.value(const OpenShiftSnapshot());
  return Stream.fromFuture(register).asyncExpand((reg) {
    final r = reg.register;
    if (r == null) return repo.watchLegacyOpenShift();
    final sid = r.openShiftId;
    if (sid == null) return Stream.value(const OpenShiftSnapshot());
    return repo
        .watchShift(sid)
        .map(
          (s) => OpenShiftSnapshot(shift: (s != null && s.isOpen) ? s : null),
        );
  });
});

/// Незакрытые смены ВНЕ замка кассы («сироты»), старые сверху.
///
/// ЗАЧЕМ. Смену, оставленную открытой до появления касс (или вторую
/// открытую из времени без замка), касса не держит: платежи в неё правила
/// больше не пустят, но её деньги так и не пересчитаны. Экран обязан
/// предложить её закрыть (`CashRegisterRepository.closeShift` закрывает её
/// без кассы), а новую смену поверх неё открыть нельзя.
///
/// Пока кассы нет — прежнее правило: открытые смены прошлых дней.
final staleOpenShiftsProvider = StreamProvider<List<CashShift>>((ref) {
  final visible = _cashVisible(ref);
  final repo = ref.watch(cashRegisterRepositoryProvider);
  final register = ref.watch(cashRegisterProvider.future);
  if (!visible) return Stream.value(const <CashShift>[]);
  return Stream.fromFuture(register).asyncExpand(
    (reg) => repo.watchOpenShifts().map((open) {
      final today = localTodayIso();
      final held = reg.register?.openShiftId;
      return <CashShift>[
        for (final s in open)
          if (reg.exists ? s.id != held : s.day.compareTo(today) < 0) s,
      ];
    }),
  );
});

/// Состояние кассы для вошедшего — ОДНА точка для кассы, регистратуры,
/// долгов и выработки (см. [CashAvailability]).
final cashAvailabilityProvider = Provider<CashAvailability>((ref) {
  final moduleOn = ref.watch(moduleOnProvider(kModPayments));
  final user = ref.watch(authControllerProvider.select((s) => s.user));
  final reg = ref.watch(cashRegisterProvider);
  final shift = ref.watch(currentShiftProvider);
  return resolveCashAvailability(
    moduleOn: moduleOn,
    signedIn: user != null,
    canRead: user?.can('payments.read') ?? false,
    canOverride: user?.can('cash.override') ?? false,
    // Флаг клиники (C6): нет поля или документ ещё не загружен — исключение
    // как было. Документ ЧУЖОЙ клиники (владелец платформы переключился, а
    // новая не догрузилась) не решает за текущую.
    clinicAllowsOverride: _clinicAllowsOverride(ref),
    registerLoaded: reg.hasValue,
    register: reg.valueOrNull?.register,
    registerFromCache: reg.valueOrNull?.fromCache ?? false,
    registerError: reg.hasValue ? null : reg.error,
    shiftLoaded: shift.hasValue,
    shift: shift.valueOrNull?.shift,
    shiftFromCache: shift.valueOrNull?.fromCache ?? false,
    shiftError: shift.hasValue ? null : shift.error,
  );
});

/// Разрешает ли клиника СЕССИИ исключение «без смены» (C6,
/// `Clinic.cashOverrideAllowed`). Неизвестно — `true`: прежнее поведение,
/// а граница всё равно правила (`overrideOk`).
bool _clinicAllowsOverride(Ref ref) {
  final clinic = ref.watch(currentClinicProvider).valueOrNull;
  if (clinic == null || clinic.id != ClinicScope.current) return true;
  return clinic.cashOverrideAllowed;
}

/// Счета, выставленные сегодня — «выдано в долг» в сводке смены. Пусто без
/// модуля «Долги» (и без запроса: правила его не пустили бы).
final todayInvoicesProvider = StreamProvider<List<Invoice>>((ref) {
  final on = ref.watch(moduleOnProvider(kModDebts));
  final repo = ref.watch(invoicesRepositoryProvider);
  if (!on) return Stream.value(const <Invoice>[]);
  return repo.watchToday();
});

/// Документы смены по ссылке на неё — живая подписка (см.
/// `CashRegisterRepository.watchLinkedShiftDocs`).
///
/// `autoDispose`: после закрытия смены и открытия новой подписки старой
/// смены (шесть-семь запросов) не должны жить до конца сессии — экземпляр
/// освобождается, как только сводка перестаёт на него смотреть.
final shiftLinkedDocsProvider = StreamProvider.autoDispose
    .family<ShiftDocsLoad, String>(
      (ref, shiftId) => ref
          .watch(cashRegisterRepositoryProvider)
          .watchLinkedShiftDocs(shiftId),
    );

/// Сводка кассы для экрана.
class CashSummaryView {
  const CashSummaryView({
    required this.shift,
    required this.summary,
    required this.docs,
    this.completeness = const LedgerCompleteness(),
    this.fromCache = false,
  });

  /// Открытая смена; `null` — смены нет, и [summary] — дневной срез (остаток
  /// на начало 0, «В кассе» — лишь движение наличных за день).
  final CashShift? shift;

  /// Итоги — `CashSummary.of` с документами возврата, корректировками и
  /// счетами (без документов возврата частичные возвраты не видны).
  final CashSummary summary;

  /// Документы, из которых посчитана сводка (для списков и разбора).
  final ShiftDocs docs;

  /// Разделы, которые НЕ загрузились. Пустые списки на их месте — не «ничего
  /// не было», а «не знаем»: экран говорит это словами, а закрытие смены
  /// всё равно перечитывает всё с сервера.
  final LedgerCompleteness completeness;

  /// Часть данных — из памяти устройства (связи нет).
  final bool fromCache;

  bool get isComplete => completeness.isComplete;

  /// Незагрузившиеся разделы — по-русски.
  List<String> get missing => <String>[
    for (final s in completeness.failed) kLedgerSectionLabels[s] ?? s,
  ];

  /// Ожидаемый остаток: та же формула, что сохранится при закрытии.
  ShiftReport get report => summary.report;
}

/// Сводка кассы: открытая смена — по её операциям, иначе — за сегодня.
///
/// Источники: документы смены по ссылке (смена живёт и через полночь) плюс
/// дневные подписки (записи без ссылки — старые и «без смены» — сводка
/// относит к смене по времени и считает остальные в `unassigned*`).
/// Повторы по id отбрасываются; двойного учёта возвратов нет
/// (`refundEventsOf`).
///
/// Состояния: `AsyncLoading` — пока не пришло хоть что-то по смене и всем
/// разделам; `AsyncError` — только если неизвестна сама смена; сбой раздела
/// — в [CashSummaryView.completeness], а не ноль.
final currentCashSummaryProvider = Provider<AsyncValue<CashSummaryView>>((ref) {
  final shiftAsync = ref.watch(currentShiftProvider);
  if (!shiftAsync.hasValue) {
    return shiftAsync.hasError
        ? AsyncError<CashSummaryView>(
            shiftAsync.error!,
            shiftAsync.stackTrace ?? StackTrace.current,
          )
        : const AsyncLoading<CashSummaryView>();
  }
  final shift = shiftAsync.value?.shift;
  final debtsOn = ref.watch(moduleOnProvider(kModDebts));
  // Без модуля «ККМ» сводка не считает «чеков без номера ККМ», и касса о
  // них не пишет ни слова (у клиники нет кассового аппарата).
  final kkm = ref.watch(kkmEnabledProvider);
  final failed = <String>{};
  var loading = false;
  List<T> take<T>(AsyncValue<List<T>> v, String section) {
    if (v.hasValue) return v.value!;
    if (v.hasError) {
      failed.add(section);
    } else {
      loading = true;
    }
    return <T>[];
  }

  final payments = take(ref.watch(todayPaymentsProvider), kSecPayments);
  final legacy = take(ref.watch(todayRefundsProvider), kSecRefunds);
  final refundDocs = take(ref.watch(todayRefundDocsProvider), kSecRefunds);
  final expenses = take(ref.watch(todayExpensesProvider), kSecExpenses);
  final withdrawals = take(
    ref.watch(todayWithdrawalsProvider),
    kSecWithdrawals,
  );
  final adjustments = take(
    ref.watch(todayAdjustmentsProvider),
    kSecAdjustments,
  );
  final invoices = debtsOn
      ? take(ref.watch(todayInvoicesProvider), kSecInvoices)
      : const <Invoice>[];

  var fromCache = false;
  var linkedCompleteness = const LedgerCompleteness();
  ShiftDocs linked = const ShiftDocs();
  if (shift != null) {
    final l = ref.watch(shiftLinkedDocsProvider(shift.id));
    if (l.hasValue) {
      linked = l.value!.docs;
      linkedCompleteness = l.value!.completeness;
      fromCache = l.value!.fromCache;
    } else if (l.hasError) {
      failed.addAll(<String>[
        kSecPayments,
        kSecRefunds,
        kSecExpenses,
        kSecWithdrawals,
        kSecAdjustments,
        if (debtsOn) kSecInvoices,
      ]);
    } else {
      loading = true;
    }
  }
  if (loading) return const AsyncLoading<CashSummaryView>();

  List<T> merge<T>(List<T> a, List<T> b, String Function(T) id) {
    final seen = <String>{};
    return <T>[
      for (final x in <T>[...a, ...b])
        if (seen.add(id(x))) x,
    ];
  }

  final docs = ShiftDocs(
    payments: merge<Payment>(linked.payments, payments, (p) => p.id),
    refundedPayments: merge<Payment>(
      linked.refundedPayments,
      legacy,
      (p) => p.id,
    ),
    refunds: merge<PaymentRefund>(linked.refunds, refundDocs, (r) => r.id),
    expenses: merge<CashExpense>(linked.expenses, expenses, (e) => e.id),
    withdrawals: merge<CashWithdrawal>(
      linked.withdrawals,
      withdrawals,
      (w) => w.id,
    ),
    adjustments: merge<CashAdjustment>(
      linked.adjustments,
      adjustments,
      (a) => a.id,
    ),
    invoices: merge<Invoice>(linked.invoices, invoices, (i) => i.id),
  );
  final summary = CashSummary.of(
    shift: shift,
    payments: docs.payments,
    refunds: docs.refundedPayments,
    withdrawals: docs.withdrawals,
    expenses: docs.expenses,
    refundDocs: docs.refunds,
    adjustments: docs.adjustments,
    invoices: docs.invoices,
    kkm: kkm,
  );
  return AsyncData(
    CashSummaryView(
      shift: shift,
      summary: summary,
      docs: docs,
      completeness: LedgerCompleteness(
        failed: failed,
      ).merge(linkedCompleteness),
      fromCache: fromCache,
    ),
  );
});

/// Смена со всеми документами — для истории, перепечатки и сверки.
class ShiftDetails {
  const ShiftDetails({
    required this.shift,
    required this.load,
    required this.recomputed,
    this.kkm = true,
  });

  final CashShift shift;

  /// У клиники есть модуль «ККМ» (`kkmEnabledProvider`). Без него снимок
  /// показывается и печатается без сведений о чеках ККМ — даже снимок,
  /// сохранённый, пока ККМ была частью «Кассы» (см. `ShiftReport.forKkm`),
  /// и без старой «причины разрыва ККМ».
  final bool kkm;

  /// Документы смены (с сервера, если есть связь) и признаки полноты.
  final ShiftDocsLoad load;

  /// Отчёт, пересчитанный из документов сейчас (с пересчитанной суммой
  /// смены, если она закрыта).
  final ShiftReport recomputed;

  /// Сохранённый при закрытии снимок; `null` — смена открыта или закрыта
  /// до появления снимка. Печать и Excel закрытой смены — из снимка.
  ShiftReport? get snapshot => shift.report?.forKkm(kkm);

  /// Что печатать: снимок, а без него — пересчёт (экран обязан сказать, что
  /// это пересчёт по текущим данным, а не снимок закрытия).
  ShiftReport get printable => snapshot ?? recomputed;
  bool get isSnapshot => snapshot != null;

  /// Поправки после закрытия (`target_shift_id`): «скорректировано после
  /// закрытия: ±N».
  ({num inAmount, num outAmount, int count}) get postClose =>
      postCloseCorrections(shift.id, load.postClose);

  /// Ожидаемый остаток снимка расходится с пересчётом — после закрытия в
  /// смену что-то попало или погашено. `null` — снимка нет.
  num? get drift {
    final s = snapshot;
    if (s == null) return null;
    final d = recomputed.expectedCash - s.expectedCash;
    return d.abs() < 0.005 ? 0 : d;
  }
}

/// Смена [shiftId] с документами и отчётом. `autoDispose`: смен много, и
/// держать каждую открытую когда-то в памяти незачем.
final shiftDetailsProvider = FutureProvider.autoDispose
    .family<ShiftDetails, String>((ref, shiftId) async {
      final repo = ref.watch(cashRegisterRepositoryProvider);
      // До первого await: подписка, оформленная после асинхронного разрыва,
      // ненадёжна, а модуль «ККМ» решает, что печатать в отчёте смены.
      final kkm = ref.watch(kkmEnabledProvider);
      final shift = await repo.shift(shiftId);
      if (shift == null) {
        throw const PaymentException('Смена не найдена.');
      }
      final load = await repo.loadShiftDocs(shift);
      return ShiftDetails(
        shift: shift,
        load: load,
        recomputed: load.reportFor(
          shift,
          counted: shift.countedAmount,
          kkm: kkm,
        ),
        kkm: kkm,
      );
    });

/// История смен кассы, свежие сверху: первые [limit] смен и честный
/// признак `hasMore`. «Показать ещё» — тот же провайдер с бо́льшим лимитом
/// (или `CashRegisterRepository.shiftHistory(after: cursor)`).
final shiftHistoryProvider = FutureProvider.autoDispose
    .family<ShiftHistoryPage, int>(
      (ref, limit) =>
          ref.watch(cashRegisterRepositoryProvider).shiftHistory(limit: limit),
    );
