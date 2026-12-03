import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/utils/date_range.dart';
import '../../../../core/utils/error_messages.dart';
import '../../../../core/utils/period_presets.dart';
import '../../../auth/application/auth_controller.dart';
import '../../../clinics/data/clinics_repository.dart';
import '../../application/finance_providers.dart';
import '../../application/kkm_providers.dart';
import '../../data/kkm_repository.dart';
import '../../domain/kkm_shift.dart';
import '../finance_states.dart';
import '../overview/overview_palette.dart';
import '../overview/overview_widgets.dart';
import 'kkm_widgets.dart';

/// Сколько закрытых смен показывать в истории за раз (кнопка «Показать
/// ещё» добавляет столько же).
const int kKkmHistoryPage = 30;

/// Смена ККМ открыта дольше — подсвечивается: Z-отчёт снимают ежедневно, и
/// смена «на трое суток» почти всегда забытая.
const Duration kKkmLongOpen = Duration(hours: 24);

/// ККМ — фискальные смены основной кассы: текущая смена (открыть, живая
/// сверка, закрыть с Z-отчётом), история смен со сверкой «система — Z» и
/// чеки без номера ККМ с привязкой номера.
///
/// [embedded] — вкладка «ККМ» внутри «Финансов»: без своего Scaffold и
/// AppBar, история — за период [financePeriodProvider] (выбор периода — тут
/// же: общая полоса периода на этой вкладке скрыта). Иначе — самостоятельный
/// экран маршрута `/kkm` для кассира: история — последние смены страницами.
///
/// Права: действия (открыть, закрыть) — `kkm.manage`; просмотр —
/// `kkm.manage`, `payments.read` или `finance.view`; привязка номера чека —
/// `kkm.manage` или `payments.create` (так проверяют и правила).
class KkmScreen extends ConsumerWidget {
  const KkmScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final body = _KkmBody(embedded: embedded);
    if (embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: const Text('ККМ — фискальные смены'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () {
              ref.invalidate(kkmShiftsProvider);
              ref.invalidate(kkmCheckProvider);
            },
          ),
        ],
      ),
      body: SafeArea(child: body),
    );
  }
}

class _KkmBody extends ConsumerStatefulWidget {
  const _KkmBody({required this.embedded});

  final bool embedded;

  @override
  ConsumerState<_KkmBody> createState() => _KkmBodyState();
}

class _KkmBodyState extends ConsumerState<_KkmBody> {
  int _shown = kKkmHistoryPage;

  // Открытие и закрытие живут здесь, а не в карточке смены: после закрытия
  // карточка открытой смены исчезает вместе со своим `ref`, а подсказка
  // «Сверка» в уведомлении должна работать и после этого.
  Future<void> _open() async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => const KkmOpenDialog(),
    );
    if (!mounted) return;
    ref.invalidate(kkmShiftsProvider);
    if (ok == true) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Фискальная смена открыта')),
      );
    }
  }

  Future<void> _close(KkmShift shift) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => KkmCloseDialog(shift: shift),
    );
    if (ok != true || !mounted) return;
    ref.invalidate(kkmShiftsProvider);
    ref.invalidate(kkmCheckProvider(shift.id));
    messenger.showSnackBar(
      SnackBar(
        content: const Text('Фискальная смена закрыта. Проверьте сверку.'),
        action: SnackBarAction(
          label: 'Сверка',
          onPressed: () async {
            if (!mounted) return;
            // Смена в списке уже закрыта и несёт Z-отчёт: берём её оттуда.
            final list = await ref.read(kkmShiftsProvider.future);
            final fresh = list.items.where((s) => s.id == shift.id).firstOrNull;
            if (!mounted) return;
            await showKkmCheckSheet(context, fresh ?? shift);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final user = ref.watch(authControllerProvider).user;
    final canManage = user?.can('kkm.manage') ?? false;
    final canView =
        canManage ||
        (user?.can('payments.read') ?? false) ||
        (user?.can('finance.view') ?? false);
    final content = <Widget>[
      // «Все клиники» (владелец платформы) на ККМ не действует: смены и
      // сверка читаются по клинике сессии. Раньше вкладка молча показывала
      // одну клинику, пока обзор и отчёты рядом считали по всем.
      if (ref.watch(financeAllClinicsProvider)) ...[
        KkmOneClinicNote(
          clinicName: ref.watch(currentClinicProvider).valueOrNull?.name,
        ),
        const SizedBox(height: 10),
      ],
      const _Explain(),
      const SizedBox(height: 14),
    ];
    if (!canView) {
      content.add(
        const ChartMessage(
          'Фискальные смены доступны сотрудникам с правом на кассу, ККМ или '
          'финансы.',
        ),
      );
    } else {
      final async = ref.watch(kkmShiftsProvider);
      content.add(
        async.when(
          loading: () => const FinanceSkeleton(tiles: 0, chart: false, rows: 5),
          error: (e, _) => e is KkmException
              // «Касса» выключена или нет права — это устройство, а не сбой:
              // «Повторить» ничего не изменит.
              ? ChartMessage(e.message)
              : FinanceSectionError(
                  error: e,
                  title: 'Фискальные смены',
                  onRetry: () => ref.invalidate(kkmShiftsProvider),
                ),
          data: (list) => _content(context, list, canManage, p),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: content,
            ),
          ),
        ),
      ],
    );
  }

  Widget _content(
    BuildContext context,
    KkmShiftList list,
    bool canManage,
    FinancePalette p,
  ) {
    final open = list.open;
    final closed = <KkmShift>[
      for (final s in list.items)
        if (!s.isOpen) s,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (list.unreadable > 0 || list.fromCache)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: PartialNote(
              <String>[
                if (list.unreadable > 0)
                  'Не удалось прочитать смен: ${list.unreadable} — в список '
                      'они не вошли.',
                if (list.fromCache)
                  'Нет связи — список из памяти устройства и может быть '
                      'устаревшим.',
              ].join(' '),
            ),
          ),
        _Title('Текущая фискальная смена'),
        if (open.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.badBg,
                borderRadius: BorderRadius.circular(AppColors.rField),
              ),
              child: Text(
                'Открыто фискальных смен: ${open.length}. Закройте лишние '
                'Z-отчётом — иначе одна продажа попадает в окна двух смен и '
                'сверка не сходится.',
                style: TextStyle(color: p.ink, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        if (open.isEmpty)
          _NoOpenShift(canManage: canManage, onOpen: _open)
        else
          for (final s in open) ...[
            _CurrentShift(
              shift: s,
              onClose: canManage ? () => _close(s) : null,
            ),
            const SizedBox(height: 10),
          ],
        const SizedBox(height: 18),
        _History(
          list: list,
          closed: closed,
          embedded: widget.embedded,
          shown: _shown,
          onMore: () => setState(() => _shown += kKkmHistoryPage),
        ),
      ],
    );
  }
}

/// Текст плашки «ККМ — только одна клиника» для режима «Все клиники».
/// [clinicName] `null` — название клиники не загрузилось: говорим «текущая
/// клиника», а не выдумываем.
String kkmOneClinicText(String? clinicName) {
  final name = clinicName?.trim() ?? '';
  final who = name.isEmpty ? 'текущая клиника сессии' : 'клиника «$name»';
  return 'ККМ — только $who: фискальные смены ведутся по каждой клинике '
      'отдельно, режим «Все клиники» на этой вкладке не действует. Чтобы '
      'посмотреть другую клинику, переключитесь на неё.';
}

/// Плашка режима «Все клиники» на вкладке ККМ.
class KkmOneClinicNote extends StatelessWidget {
  const KkmOneClinicNote({super.key, required this.clinicName});

  final String? clinicName;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: p.warnBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.store_outlined, size: 16, color: p.warn),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              kkmOneClinicText(clinicName),
              style: TextStyle(
                fontSize: 12.5,
                color: p.ink,
                height: 1.3,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Explain extends StatelessWidget {
  const _Explain();

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: p.infoBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.info_outline, size: 16, color: p.info),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Фискальная смена ККМ отдельна от смены кассы. Смену кассы '
              'закрывают по деньгам в ящике, фискальную — по Z-отчёту '
              'аппарата, каждую в своё время: незакрытая фискальная смена не '
              'мешает закрыть кассу, и наоборот. Интеграции с аппаратом нет — '
              'итоги Z-отчёта вводятся вручную и сверяются с системой.',
              style: TextStyle(fontSize: 12.5, color: p.ink, height: 1.3),
            ),
          ),
        ],
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w800,
        color: FinancePalette.of(context).ink,
      ),
    ),
  );
}

class _NoOpenShift extends StatelessWidget {
  const _NoOpenShift({required this.canManage, required this.onOpen});

  final bool canManage;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: p.card(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Фискальная смена не открыта',
            style: TextStyle(fontWeight: FontWeight.w800, color: p.ink),
          ),
          const SizedBox(height: 4),
          Text(
            canManage
                ? 'Откройте её, когда открыли смену на аппарате ККМ, — тогда '
                      'продажи будут сверяться с Z-отчётом.'
                : 'Открыть смену ККМ может сотрудник с правом «ККМ: '
                      'фискальные смены и Z-отчёты».',
            style: TextStyle(fontSize: 12.5, color: p.sub, height: 1.3),
          ),
          if (canManage) ...[
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: onOpen,
              icon: const Icon(Icons.play_arrow, size: 18),
              label: const Text('Открыть фискальную смену'),
            ),
          ],
        ],
      ),
    );
  }
}

/// Открытая фискальная смена: с какого момента, сколько идёт, живая сверка
/// с системой (Z ещё не введён) и чеки без номера, закрытие Z-отчётом.
class _CurrentShift extends ConsumerWidget {
  const _CurrentShift({required this.shift, this.onClose});

  final KkmShift shift;

  /// Закрыть Z-отчётом; `null` — нет права `kkm.manage`, кнопки нет.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = FinancePalette.of(context);
    final opened = shift.openedAt;
    final age = opened == null ? null : DateTime.now().difference(opened);
    final long = age != null && age > kKkmLongOpen;
    final check = ref.watch(kkmCheckProvider(shift.id));
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: p.card(border: long ? p.warn : null),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Открыта ${kkmWhen(opened)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: p.ink,
                    fontSize: 15,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: p.goodBg,
                  borderRadius: BorderRadius.circular(AppColors.rPill),
                ),
                child: Text(
                  shift.statusLabel,
                  style: TextStyle(
                    color: p.good,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          if (age != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'идёт ${kkmDuration(age)}',
                style: TextStyle(fontSize: 12.5, color: p.sub),
              ),
            ),
          if (long)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: PartialNote(
                'Смена открыта больше суток. Z-отчёт обычно снимают '
                'ежедневно — проверьте аппарат и закройте смену Z-отчётом.',
              ),
            ),
          if ((shift.note ?? '').trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Примечание: ${shift.note!.trim()}',
                style: TextStyle(fontSize: 12.5, color: p.sub),
              ),
            ),
          const SizedBox(height: 12),
          Text(
            'По системе с открытия смены',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: p.ink,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 6),
          check.when(
            // Без бесконечной анимации: живая сверка — подсказка, а не
            // главное содержимое, и крутилка над ней только отвлекала бы.
            loading: () => Text(
              'Считаю операции смены…',
              style: TextStyle(fontSize: 12.5, color: p.sub),
            ),
            error: (e, _) => Row(
              children: [
                Icon(Icons.error_outline, size: 16, color: p.bad),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Сверка не загрузилась. '
                    '${e is KkmException ? e.message : friendlyError(e)} '
                    'Суммы «по системе» не посчитаны — это не ноль.',
                    style: TextStyle(fontSize: 12.5, color: p.ink),
                  ),
                ),
                TextButton(
                  onPressed: () => ref.invalidate(kkmCheckProvider(shift.id)),
                  child: const Text('Повторить'),
                ),
              ],
            ),
            data: (c) => KkmCheckView(check: c),
          ),
          if (onClose != null) ...[
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: onClose,
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('Закрыть с Z-отчётом'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// История закрытых фискальных смен.
class _History extends ConsumerWidget {
  const _History({
    required this.list,
    required this.closed,
    required this.embedded,
    required this.shown,
    required this.onMore,
  });

  final KkmShiftList list;
  final List<KkmShift> closed;
  final bool embedded;
  final int shown;
  final VoidCallback onMore;

  /// Смена пересекается с периодом: открыта не позже его конца и закрыта не
  /// раньше начала. Время неизвестно — показываем: гадать, куда её отнести,
  /// хуже, чем показать лишнюю.
  static bool overlaps(KkmShift s, DateRange range) {
    final r = range.normalized();
    final from = s.openedAt == null ? null : DateRange.iso(s.openedAt!);
    final to = s.closedAt == null ? null : DateRange.iso(s.closedAt!);
    if (from != null && from.compareTo(r.toIso) > 0) return false;
    if (to != null && to.compareTo(r.fromIso) < 0) return false;
    return true;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = FinancePalette.of(context);
    final period = embedded ? ref.watch(financePeriodProvider) : null;
    final items = period == null
        ? closed
        : <KkmShift>[
            for (final s in closed)
              if (overlaps(s, period.range)) s,
          ];
    final visible = period == null ? items.take(shown).toList() : items;

    // Список усечён: самые старые смены не загружены. За период, который
    // начинается раньше самой старой загруженной, «смен нет» было бы враньём.
    String? cutNote;
    if (list.truncated) {
      final oldest = list.items.isEmpty ? null : list.items.last.openedAt;
      final since = oldest == null ? null : DateRange.dmy(oldest);
      final reaches =
          period == null ||
          oldest == null ||
          DateRange.iso(oldest).compareTo(period.range.normalized().fromIso) >
              0;
      if (reaches) {
        cutNote =
            'Загружены последние $kKkmListLimit смен'
            '${since == null ? '' : ' (с $since)'} — более старые здесь не '
            'показаны.';
      }
    }

    final header = Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: [
        Text(
          'История фискальных смен',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            color: p.ink,
          ),
        ),
        if (period != null) _PeriodMenu(period: period),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        const SizedBox(height: 8),
        if (cutNote != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: PartialNote(cutNote),
          ),
        if (items.isEmpty)
          ChartMessage(
            period == null
                ? 'Закрытых фискальных смен ещё нет.'
                : (cutNote == null
                      ? 'За период закрытых фискальных смен нет.'
                      : 'Среди загруженных смен за период закрытых нет — но '
                            'загружены не все.'),
          )
        else ...[
          for (final s in visible) ...[
            _HistoryRow(shift: s),
            const SizedBox(height: 8),
          ],
          if (visible.length < items.length)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: onMore,
                child: Text('Показать ещё (${items.length - visible.length})'),
              ),
            ),
        ],
      ],
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.shift});

  final KkmShift shift;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final z = shift.zTotals;
    final complete = z?.isComplete ?? false;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppColors.rCard),
        onTap: () => showKkmCheckSheet(context, shift),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          decoration: p.card(),
          child: KkmAdaptiveRow(
            info: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${kkmWhen(shift.openedAt)} – ${kkmWhen(shift.closedAt)}',
                  style: TextStyle(fontWeight: FontWeight.w700, color: p.ink),
                ),
                const SizedBox(height: 2),
                Text(
                  'Z-отчёт № ${shift.zNumber ?? 'не указан'}',
                  style: TextStyle(fontSize: 12.5, color: p.sub),
                ),
                Text(
                  complete
                      ? 'наличные ${financeMoney(z!.cash)} · карта '
                            '${financeMoney(z.card)} · возвраты '
                            '${financeMoney(z.refunds)}'
                      : 'итоги Z-отчёта не введены полностью',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: complete ? p.ink : p.warn,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            action: TextButton.icon(
              onPressed: () => showKkmCheckSheet(context, shift),
              icon: const Icon(Icons.fact_check_outlined, size: 18),
              label: const Text('Сверка'),
            ),
          ),
        ),
      ),
    );
  }
}

/// Выбор периода истории — тот же общий период «Финансов»: на вкладке ККМ
/// общая полоса скрыта, и без выбора здесь фильтр был бы невидимым.
class _PeriodMenu extends ConsumerWidget {
  const _PeriodMenu({required this.period});

  final PeriodSelection period;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<PeriodPreset>(
      tooltip: 'Период — общий для всех вкладок «Финансов»',
      onSelected: (preset) async {
        if (preset != PeriodPreset.custom) {
          ref.read(financePeriodProvider.notifier).state = PeriodSelection.of(
            preset,
          );
          return;
        }
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final r = period.range.normalized();
        DateTime clamp(DateTime d) => d.isAfter(today) ? today : d;
        final start = clamp(r.from), end = clamp(r.to);
        final picked = await showDateRangePicker(
          context: context,
          firstDate: DateTime(2020),
          lastDate: today,
          initialDateRange: DateTimeRange(
            start: start.isAfter(end) ? end : start,
            end: end,
          ),
          helpText: 'Период истории ККМ',
          saveText: 'Выбрать',
          cancelText: 'Отмена',
          fieldStartLabelText: 'С',
          fieldEndLabelText: 'По',
        );
        if (picked == null) return;
        ref.read(financePeriodProvider.notifier).state = PeriodSelection.custom(
          DateRange(picked.start, picked.end),
        );
      },
      itemBuilder: (_) => <PopupMenuEntry<PeriodPreset>>[
        for (final pr in kPeriodPresets)
          CheckedPopupMenuItem<PeriodPreset>(
            value: pr,
            checked: pr == period.preset,
            child: Text(
              pr == PeriodPreset.custom
                  ? '${kPeriodPresetLabels[pr]!}…'
                  : kPeriodPresetLabels[pr]!,
            ),
          ),
      ],
      child: Chip(
        avatar: const Icon(Icons.date_range, size: 16),
        label: Text(
          '${period.presetLabel}: ${periodLabel(period.range, bare: true)}',
        ),
      ),
    );
  }
}
