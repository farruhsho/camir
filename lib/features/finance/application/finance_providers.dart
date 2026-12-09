import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/platform_med_access.dart';
import '../../../core/utils/period_presets.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../clinics/domain/clinic.dart';
import '../data/finance_load.dart';
import '../data/finance_repository.dart';
import '../domain/finance_ledger.dart';
import 'kkm_providers.dart';

/// Выбранный период «Финансов». По умолчанию — «Этот месяц».
///
/// Один на весь модуль: обзор, смены и отчёты берут период отсюда, поэтому
/// смена периода обновляет все вкладки синхронно. Раньше у каждого экрана
/// был свой период в состоянии виджета, и «Отчёты» за ноябрь лежали рядом с
/// «Историей кассы» за неделю — сверять их было нельзя.
///
/// keep-alive (в `kClinicScopedProviders`): переживает переход между
/// разделами, но сбрасывается при выходе, смене клиники и в полночь — тогда
/// пресет заново считается от нового «сегодня».
final financePeriodProvider = StateProvider<PeriodSelection>(
  (ref) => PeriodSelection.of(PeriodPreset.thisMonth),
);

/// Сравнивать ли с предыдущим аналогичным периодом. Включено по умолчанию:
/// цифра без «было» почти ничего не говорит. Выключенное сравнение не
/// грузит прошлый период вовсе (минус половина чтений).
final financeCompareProvider = StateProvider<bool>((ref) => true);

/// Владелец платформы: `true` — сводка по ВСЕМ клиникам, `false` — по
/// текущей. У остальных не действует: им доступна только своя клиника.
final financeAllClinicsProvider = StateProvider<bool>((ref) => false);

/// Клиники, по которым строятся «Финансы», с модулями каждой.
///
/// Для текущей клиники ждём её документ: пока модули неизвестны, загрузчик
/// запросил бы коллекции выключенного модуля, а правила ответили бы отказом —
/// человек увидел бы «не загрузилось» вместо «у вас этого нет».
///
/// Ошибки: нет сессии или права `payments.read` — [FinanceUnavailable];
/// не прочитался реестр клиник (владелец, «все клиники») — его ошибка.
final financeClinicsProvider = FutureProvider.autoDispose<List<FinanceSources>>(
  (ref) async {
    final user = ref.watch(authControllerProvider).user;
    final all = ref.watch(financeAllClinicsProvider);
    final current = ClinicScope.current;
    if (user == null || current == null || current.isEmpty) {
      throw const FinanceUnavailable(
        'Клиника сессии не определена — войдите заново.',
      );
    }
    if (!user.can('payments.read')) {
      throw const FinanceUnavailable(
        'Нет права на просмотр кассы — финансовые показатели недоступны.',
      );
    }
    final visitsRead = user.can('visits.read');
    // Справочник имён — только тем, кому его откроют правила (K7): иначе
    // запрос получил бы отказ, а отказ ушёл бы в журнал ошибок как сбой.
    final staffNames = canReadStaffNames(user.can);
    // Приёмы и счета клиники, закрытые для владельца платформы без её
    // разрешения на медданные (фаза 5ж), не запрашиваются: суммы платежей,
    // возвратов и смен — как обычно. Сотрудникам клиник — всегда `true`.
    Future<bool> medOpen(String id) =>
        ref.watch(platformMedReadableProvider(id).future);
    FinanceSources of(Clinic c, bool medReadable) => FinanceSources(
      clinicId: c.id,
      clinicName: c.name,
      payments: c.has(kModPayments),
      debts: c.has(kModDebts),
      reception: c.has(kModReception),
      visitsRead: visitsRead,
      staffNames: staffNames,
      medClosed: !medReadable,
    );
    if (user.isPlatformAdmin && all) {
      final clinics = await ref.watch(clinicsProvider.future);
      final open = await Future.wait([for (final c in clinics) medOpen(c.id)]);
      final list = <FinanceSources>[
        for (var i = 0; i < clinics.length; i++) of(clinics[i], open[i]),
      ]..sort((a, b) => (a.clinicName ?? '').compareTo(b.clinicName ?? ''));
      if (list.isNotEmpty) return list;
    }
    final currentOpen = await medOpen(current);
    Clinic? clinic;
    try {
      clinic = await ref.watch(currentClinicProvider.future);
    } catch (_) {
      // Документ клиники не прочитался — модули неизвестны. Как и меню, ведём
      // себя «без фильтра»: граница всё равно в правилах, а отказ по
      // выключенному модулю загрузчик покажет как сбой раздела.
      clinic = null;
    }
    if (clinic != null && clinic.id == current) {
      return <FinanceSources>[of(clinic, currentOpen)];
    }
    return <FinanceSources>[
      FinanceSources(
        clinicId: current,
        visitsRead: visitsRead,
        staffNames: staffNames,
        medClosed: !currentOpen,
      ),
    ];
  },
);

/// Загрузка документов «Финансов» по ключу [FinanceQuery] (период + клиники).
///
/// Ошибка провайдера — только «не показать вообще» ([FinanceUnavailable]).
/// Сбой отдельного раздела — не ошибка, а `LedgerCompleteness` внутри.
final financeLoadProvider = FutureProvider.autoDispose
    .family<FinanceLoad, FinanceQuery>(
      (ref, q) => ref.watch(financeRepositoryProvider).load(q),
    );

/// Единый расчёт (FinanceLedger.compute) по ключу [FinanceQuery].
final financeLedgerProvider = FutureProvider.autoDispose
    .family<FinanceLedger, FinanceQuery>((ref, q) async {
      final load = await ref.watch(financeLoadProvider(q).future);
      return load.compute();
    });

/// Ключ текущего периода по выбранным клиникам.
final currentFinanceQueryProvider = FutureProvider.autoDispose<FinanceQuery>((
  ref,
) async {
  final period = ref.watch(financePeriodProvider);
  final clinics = await ref.watch(financeClinicsProvider.future);
  return FinanceQuery(period.range, clinics);
});

/// Ключ предыдущего аналогичного периода; `null` — сравнение выключено.
final previousFinanceQueryProvider = FutureProvider.autoDispose<FinanceQuery?>((
  ref,
) async {
  final period = ref.watch(financePeriodProvider);
  if (!ref.watch(financeCompareProvider)) return null;
  final clinics = await ref.watch(financeClinicsProvider.future);
  return FinanceQuery(period.previous, clinics);
});

/// Загрузка текущего периода — с пояснениями загрузчика
/// ([FinanceLoad.allNotes], [FinanceLoad.info]) и разбивкой по клиникам.
final currentFinanceLoadProvider = FutureProvider.autoDispose<FinanceLoad>((
  ref,
) async {
  final q = await ref.watch(currentFinanceQueryProvider.future);
  return ref.watch(financeLoadProvider(q).future);
});

/// Расчёт выбранного периода.
final currentLedgerProvider = FutureProvider.autoDispose<FinanceLedger>((
  ref,
) async {
  final q = await ref.watch(currentFinanceQueryProvider.future);
  return ref.watch(financeLedgerProvider(q).future);
});

/// Расчёт предыдущего аналогичного периода; `null` — сравнение выключено.
/// Грузится, только когда сравнение включено.
final previousLedgerProvider = FutureProvider.autoDispose<FinanceLedger?>((
  ref,
) async {
  final q = await ref.watch(previousFinanceQueryProvider.future);
  if (q == null) return null;
  return ref.watch(financeLedgerProvider(q).future);
});

/// Обновить всё в «Финансах»: перечитать данные и пересчитать пресет от
/// нынешнего «сегодня» (экран могли оставить открытым со вчера — «Сегодня»
/// иначе показывало бы вчерашний день).
///
/// Принимает функции чтения и сброса, а не `ref`: звать нужно и из виджета
/// (`WidgetRef`), и из провайдера (`Ref`), а общего супертипа у них нет.
void refreshFinance({
  required T Function<T>(ProviderListenable<T>) read,
  required void Function(ProviderOrFamily) invalidate,
  DateTime? now,
}) {
  final period = read(financePeriodProvider);
  // Пересчёт и у произвольного периода: его даты не меняются, но если он
  // идёт, «те же прошедшие дни» прошлого периода сдвигаются вместе с
  // «сегодня» (D-4).
  final fresh = period.preset == PeriodPreset.custom
      ? PeriodSelection.custom(period.range, now: now)
      : PeriodSelection.of(period.preset, now: now);
  if (fresh != period) {
    read(financePeriodProvider.notifier).state = fresh;
  }
  invalidate(financeLoadProvider);
  invalidate(financeLedgerProvider);
  invalidate(financeClinicsProvider);
  invalidate(kkmShiftsProvider);
  invalidate(kkmCheckProvider);
  if (read(financeAllClinicsProvider)) invalidate(clinicsProvider);
}
