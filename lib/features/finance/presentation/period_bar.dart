import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/theme/app_typography.dart';
import 'finance_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/period_presets.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../application/finance_providers.dart';

/// Ширина, ниже которой чипы периода идут одной прокручиваемой строкой.
const double kPeriodBarNarrow = 720;

/// Полоса периода «Финансов»: пресеты, произвольный период с календарём,
/// подпись периода и того, с чем сравниваем, переключатель сравнения,
/// «Обновить» и — владельцу платформы — выбор «эта клиника / все».
///
/// Пишет в [financePeriodProvider], [financeCompareProvider] и
/// [financeAllClinicsProvider]; вкладки читают их сами, поэтому смена
/// периода обновляет все вкладки разом.
class FinancePeriodBar extends ConsumerWidget {
  const FinancePeriodBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(financePeriodProvider);
    final compare = ref.watch(financeCompareProvider);
    final user = ref.watch(authControllerProvider).user;
    final owner = user?.isPlatformAdmin ?? false;
    final narrow = MediaQuery.sizeOf(context).width < kPeriodBarNarrow;

    void choose(PeriodPreset p) {
      if (p == PeriodPreset.custom) {
        _pickCustom(context, ref, period);
        return;
      }
      ref.read(financePeriodProvider.notifier).state = PeriodSelection.of(p);
    }

    final chips = <Widget>[
      for (final p in kPeriodPresets)
        ChoiceChip(
          label: Text(
            p == PeriodPreset.custom && period.preset == PeriodPreset.custom
                ? periodLabel(period.range, bare: true)
                : kPeriodPresetLabels[p]!,
          ),
          avatar: p == PeriodPreset.custom
              ? const Icon(Icons.date_range, size: 16)
              : null,
          selected: period.preset == p,
          onSelected: (_) => choose(p),
        ),
    ];

    final today = DateTime.now();
    final running = period.endsAfter(today);
    final caption = <String>[
      '${period.presetLabel}: ${periodLabel(period.range, bare: true)}',
      if (running) 'период идёт — данные по ${DateRange.dmy(today)}',
    ].join(' · ');

    return Material(
      color: context.fc.surface,
      child: Container(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: context.fc.line)),
        ),
        padding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1200),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (narrow)
                  _ChipStrip(
                    chips: chips,
                    selected: kPeriodPresets.indexOf(period.preset),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Wrap(spacing: 6, runSpacing: 6, children: chips),
                  ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 6,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            caption,
                            // Ось wght вместе с весом (Golos Text —
                            // переменный шрифт, см. AppTypography).
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontVariations: AppTypography.weight(
                                FontWeight.w700,
                              ),
                              color: context.fc.ink,
                              fontSize: 13.5,
                            ),
                          ),
                          if (compare)
                            Text(
                              'сравнение с: ${period.previousLabel}',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: context.fc.sub,
                              ),
                            ),
                        ],
                      ),
                      FilterChip(
                        label: const Text('Сравнивать с прошлым периодом'),
                        selected: compare,
                        onSelected: (v) =>
                            ref.read(financeCompareProvider.notifier).state = v,
                      ),
                      if (owner) const _ClinicScopeSelector(),
                      IconButton.filledTonal(
                        tooltip: 'Обновить данные',
                        icon: const Icon(Icons.refresh, size: 20),
                        onPressed: () => refreshFinance(
                          read: ref.read,
                          invalidate: ref.invalidate,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Календарь произвольного периода. Будущих дней в нём нет: операций за
  /// них ещё не было, и «период до конца года» показал бы нули за дни,
  /// которые не наступили.
  static Future<void> _pickCustom(
    BuildContext context,
    WidgetRef ref,
    PeriodSelection current,
  ) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime clamp(DateTime d) => d.isAfter(today) ? today : d;
    final start = clamp(current.range.normalized().from);
    final end = clamp(current.range.normalized().to);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: today,
      initialDateRange: DateTimeRange(
        start: start.isAfter(end) ? end : start,
        end: end,
      ),
      helpText: 'Период «Финансов»',
      saveText: 'Выбрать',
      cancelText: 'Отмена',
      fieldStartLabelText: 'С',
      fieldEndLabelText: 'По',
    );
    if (picked == null) return;
    ref.read(financePeriodProvider.notifier).state = PeriodSelection.custom(
      DateRange(picked.start, picked.end),
    );
  }
}

/// Чипы периода одной прокручиваемой строкой (телефон). Выбранный чип
/// прокручивается в видимую часть: «Этот месяц» — седьмой по счёту, и без
/// этого на телефоне выбранный период оказывался за краем экрана, а человек
/// не видел, какой период перед ним.
class _ChipStrip extends StatefulWidget {
  const _ChipStrip({required this.chips, required this.selected});

  final List<Widget> chips;
  final int selected;

  @override
  State<_ChipStrip> createState() => _ChipStripState();
}

class _ChipStripState extends State<_ChipStrip> {
  late List<GlobalKey> _keys = _makeKeys();

  List<GlobalKey> _makeKeys() =>
      List<GlobalKey>.generate(widget.chips.length, (_) => GlobalKey());

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(_ChipStrip old) {
    super.didUpdateWidget(old);
    if (old.chips.length != widget.chips.length) _keys = _makeKeys();
    if (old.selected != widget.selected) _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final i = widget.selected;
      if (!mounted || i < 0 || i >= _keys.length) return;
      final ctx = _keys[i].currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.5,
        duration: const Duration(milliseconds: 200),
      );
    });
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(
      children: [
        for (var i = 0; i < widget.chips.length; i++)
          Padding(
            key: _keys[i],
            padding: const EdgeInsets.only(right: 6),
            child: widget.chips[i],
          ),
      ],
    ),
  );
}

/// Владелец платформы: сводка по текущей клинике или по всем клиникам.
class _ClinicScopeSelector extends ConsumerWidget {
  const _ClinicScopeSelector();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(financeAllClinicsProvider);
    final clinic = ref.watch(currentClinicProvider).valueOrNull;
    final name = (clinic != null && clinic.id == ClinicScope.current)
        ? clinic.name
        : 'Текущая клиника';
    return SegmentedButton<bool>(
      showSelectedIcon: false,
      segments: <ButtonSegment<bool>>[
        ButtonSegment<bool>(
          value: false,
          icon: const Icon(Icons.store_outlined, size: 16),
          label: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(name, overflow: TextOverflow.ellipsis, maxLines: 1),
          ),
        ),
        const ButtonSegment<bool>(
          value: true,
          icon: Icon(Icons.apartment_outlined, size: 16),
          label: Text('Все клиники'),
        ),
      ],
      selected: <bool>{all},
      onSelectionChanged: (s) =>
          ref.read(financeAllClinicsProvider.notifier).state = s.first,
    );
  }
}
