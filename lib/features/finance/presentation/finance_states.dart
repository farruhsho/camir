import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import 'finance_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/period_presets.dart';
import '../application/finance_providers.dart';
import '../data/finance_load.dart';
import '../domain/finance_ledger.dart';

/// Общие состояния «Финансов»: загрузка, ошибка раздела, пусто, неполнота.
///
/// ЗАЧЕМ ОДНО МЕСТО. Каждая вкладка, нарисовав свой «пусто», рано или поздно
/// сказала бы «За период операций нет» там, где раздел просто не загрузился
/// или упёрся в потолок, — и бухгалтер сделал бы вывод о деле, а не о сбое.
/// Здесь эта развилка решена один раз: «пусто» говорится только про
/// полностью загруженный раздел.

/// Сумма, округлённая для ЭКРАНА: до тыйына (два знака), с [whole] — до
/// целого сома.
///
/// ЗАЧЕМ. Деньги печатались как `formatMoney(v.toString())`, а формат
/// показывает до трёх знаков после запятой: средний чек 1 065 800 ÷ 368
/// выходил «2 896,196 сом», его изменение — «+73,843 сом». Тысячных долей
/// сома не бывает, а средний чек точнее сома не читают. Округляется только
/// ПОДПИСЬ: расчёт, суммы таблиц и выгрузки (Excel, PDF, печать) берут
/// значение расчёта как есть.
///
/// Ноль после округления — без знака: «−0 сом» читался бы как возврат.
num financeDisplayAmount(num v, {bool whole = false}) {
  if (whole) return v.round();
  // Поправка на представление: 1234,565 хранится как 1234,56499…, и без неё
  // половина тыйына уходила бы вниз.
  final cents = (v.abs() * 100 + 1e-7).round();
  if (cents == 0) return 0;
  return (v < 0 ? -cents : cents) / 100;
}

/// Деньги для экрана: «12 500 сом», «1 234,57 сом»; [whole] — целым сомом
/// (средние: «Средний чек»). `null` — «—»: значение не посчитано, и это не
/// ноль.
String financeMoney(num? v, {String empty = '—', bool whole = false}) =>
    v == null
    ? empty
    : formatMoney(financeDisplayAmount(v, whole: whole).toString());

/// Деньги со знаком: «+1 200 сом», «−300 сом» (знак минус, а не дефис).
/// Знак — по ОКРУГЛЁННОЙ сумме: «−0,004» — это «0 сом», а не «−0 сом».
String financeMoneySigned(num v, {bool whole = false}) {
  final r = financeDisplayAmount(v, whole: whole);
  final abs = formatMoney(r.abs().toString());
  if (r > 0) return '+$abs';
  if (r < 0) return '−$abs';
  return abs;
}

/// Скелет загрузки: плитки показателей, полоса графика и строки.
///
/// Не крутилка посреди пустого экрана: скелет повторяет раскладку, и
/// пришедшие цифры не «прыгают».
class FinanceSkeleton extends StatelessWidget {
  const FinanceSkeleton({
    super.key,
    this.tiles = 4,
    this.chart = true,
    this.rows = 4,
  });

  final int tiles;
  final bool chart;
  final int rows;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Загрузка данных',
      child: _Pulse(
        child: LayoutBuilder(
          builder: (context, c) {
            final perRow = c.maxWidth >= 900 ? 4 : (c.maxWidth >= 560 ? 2 : 1);
            final tileW = (c.maxWidth - (perRow - 1) * 12) / perRow;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (var i = 0; i < tiles; i++)
                      _Bone(width: tileW, height: 92),
                  ],
                ),
                if (chart) ...[
                  const SizedBox(height: 16),
                  const _Bone(height: 220),
                ],
                for (var i = 0; i < rows; i++) ...[
                  const SizedBox(height: 10),
                  const _Bone(height: 44),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Bone extends StatelessWidget {
  const _Bone({this.width, required this.height});

  final double? width;
  final double height;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: context.fc.line,
      borderRadius: BorderRadius.circular(AppColors.rField),
    ),
  );
}

class _Pulse extends StatefulWidget {
  const _Pulse({required this.child});

  final Widget child;

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    lowerBound: 0.45,
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _c, child: widget.child);
}

/// Ошибка раздела с «Повторить». Только этот раздел, а не весь экран.
class FinanceSectionError extends StatelessWidget {
  const FinanceSectionError({
    super.key,
    required this.error,
    this.title,
    this.onRetry,
  });

  final Object error;

  /// Что не загрузилось: «Обзор», «Сверка смены ККМ».
  final String? title;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    // FinanceUnavailable — не сбой, а устройство («Кассы» нет, права нет):
    // «Повторить» тут ничего не изменит, и кнопка была бы заглушкой.
    final retryable = error is! FinanceUnavailable;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: retryable ? context.fc.redBg : context.fc.blueBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            retryable ? Icons.error_outline : Icons.info_outline,
            color: retryable ? AppColors.red : AppColors.blue,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  retryable
                      ? '${title ?? 'Данные'} не загрузились'
                      : (title ?? 'Недоступно'),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: context.fc.ink,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  friendlyError(error),
                  style: TextStyle(color: context.fc.ink, height: 1.3),
                ),
                if (retryable) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Показатели этого раздела не посчитаны — это НЕ ноль.',
                    style: TextStyle(fontSize: 12.5, color: context.fc.sub),
                  ),
                ],
                if (retryable && onRetry != null) ...[
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Повторить'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Что сказать вместо пустого списка.
///
/// «За период операций нет» — только если ВСЕ разделы [sections] загружены
/// целиком. Иначе — правда о том, почему пусто: не загрузилось или
/// загружено не всё. Пустой [sections] — все разделы расчёта.
String financeEmptyText(
  LedgerCompleteness completeness, {
  Set<String> sections = const <String>{},
  String complete = 'За период операций нет',
}) {
  final keys = sections.isEmpty ? kLedgerSectionLabels.keys.toSet() : sections;
  final failed = keys.where(completeness.isFailed).toList();
  if (failed.isNotEmpty) {
    final names = failed.map((s) => kLedgerSectionLabels[s] ?? s).join(', ');
    return 'Не загрузились: $names. Пустой список здесь не значит, что '
        'операций не было.';
  }
  if (keys.any(completeness.isPartial)) {
    return 'Среди загруженных операций таких нет — но загружено не всё.';
  }
  return complete;
}

/// Пустое состояние с честной причиной (см. [financeEmptyText]).
class FinanceEmpty extends StatelessWidget {
  const FinanceEmpty({
    super.key,
    required this.completeness,
    this.sections = const <String>{},
    this.text = 'За период операций нет',
    this.icon = Icons.inbox_outlined,
  });

  final LedgerCompleteness completeness;
  final Set<String> sections;
  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final msg = financeEmptyText(
      completeness,
      sections: sections,
      complete: text,
    );
    final honest = msg == text;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            honest ? icon : Icons.report_problem_outlined,
            size: 36,
            color: honest ? context.fc.muted : AppColors.amber,
          ),
          const SizedBox(height: 10),
          Text(
            msg,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: honest ? context.fc.sub : context.fc.ink,
              fontWeight: honest ? FontWeight.w500 : FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Полоса неполноты: предупреждения расчёта (`ledger.warnings`, в них уже
/// сказано про несчитанные, усечённые и нечитаемые разделы) и загрузчика
/// ([FinanceLoad.allNotes]) — словами, ДО цифр. Пояснения без неполноты
/// ([info]) — отдельной спокойной строкой.
///
/// Ничего нет — полоса не рисуется: молчание здесь означает «данные полны».
class FinanceIncompleteBanner extends StatefulWidget {
  const FinanceIncompleteBanner({
    super.key,
    required this.ledger,
    this.notes = const <String>[],
    this.info = const <String>[],
  });

  final FinanceLedger ledger;
  final List<String> notes;
  final List<String> info;

  @override
  State<FinanceIncompleteBanner> createState() =>
      _FinanceIncompleteBannerState();
}

class _FinanceIncompleteBannerState extends State<FinanceIncompleteBanner> {
  static const int _collapsed = 3;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final warnings = <String>[...widget.ledger.warnings, ...widget.notes];
    final info = widget.info;
    if (warnings.isEmpty && info.isEmpty) return const SizedBox.shrink();
    final severe = widget.ledger.completeness.failed.isNotEmpty;
    final shown = _expanded || warnings.length <= _collapsed
        ? warnings
        : warnings.take(_collapsed).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (warnings.isNotEmpty)
          Semantics(
            container: true,
            liveRegion: true,
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              decoration: BoxDecoration(
                color: severe ? context.fc.redBg : context.fc.amberBg,
                borderRadius: BorderRadius.circular(AppColors.rField),
                border: Border(
                  left: BorderSide(
                    color: severe ? AppColors.red : AppColors.amber,
                    width: 4,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        severe ? Icons.error_outline : Icons.report_outlined,
                        size: 18,
                        color: severe ? AppColors.red : AppColors.amber,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          severe
                              ? 'Часть данных не загрузилась — не все '
                                    'показатели посчитаны'
                              : 'Данные неполные — проверьте пометки',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            color: context.fc.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  for (final w in shown)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        '• $w',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.3,
                          color: context.fc.ink,
                        ),
                      ),
                    ),
                  if (warnings.length > _collapsed)
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => setState(() => _expanded = !_expanded),
                      child: Text(
                        _expanded
                            ? 'Свернуть'
                            : 'Ещё ${warnings.length - _collapsed}',
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (warnings.isNotEmpty && info.isNotEmpty) const SizedBox(height: 8),
        if (info.isNotEmpty)
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            decoration: BoxDecoration(
              color: context.fc.blueBg,
              borderRadius: BorderRadius.circular(AppColors.rField),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final i in info)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 1),
                          child: Icon(
                            Icons.info_outline,
                            size: 15,
                            color: AppColors.blue,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            i,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.3,
                              color: context.fc.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Данные вкладки «Финансов» за выбранный период — всё, что нужно для
/// показа: расчёт периода, расчёт прошлого (если включено сравнение),
/// загрузка (пояснения, разбивка по клиникам) и сам период.
class FinanceView {
  const FinanceView({
    required this.period,
    required this.current,
    required this.load,
    required this.previous,
    this.kkm = true,
  });

  final PeriodSelection period;

  /// У клиники сессии есть модуль «ККМ» (`kkmEnabledProvider`). Без него
  /// вкладки не показывают ничего о чеках ККМ: ни пометок «без чека ККМ» у
  /// смен, ни колонки «Без чека ККМ» в отчёте «Смены». У владельца в режиме
  /// «все клиники» — тоже по клинике сессии.
  final bool kkm;
  final FinanceLedger current;
  final FinanceLoad load;

  /// Расчёт прошлого периода: данные, загрузка или ошибка; `data(null)` —
  /// сравнение выключено.
  final AsyncValue<FinanceLedger?> previous;

  /// Прошлый период загружен.
  FinanceLedger? get previousLedger => previous.valueOrNull;

  /// Сравнение включено, но прошлый период не загрузился.
  bool get previousFailed => previous.hasError && !previous.isLoading;
}

/// Общая обёртка вкладок: загрузка — скелет, ошибка — [FinanceSectionError]
/// с «Повторить», данные — [builder].
///
/// Обновление (смена периода) показывает скелет поверх прежних цифр не
/// мгновенно, а только если загрузка без прежних данных: при смене периода
/// старые цифры за ДРУГОЙ период остаться на экране не должны.
class FinanceLedgerScope extends ConsumerWidget {
  const FinanceLedgerScope({
    super.key,
    required this.builder,
    this.skeleton = const FinanceSkeleton(),
    this.errorTitle = 'Финансовые данные',
  });

  final Widget Function(BuildContext context, FinanceView view) builder;
  final Widget skeleton;
  final String errorTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(financePeriodProvider);
    final ledger = ref.watch(currentLedgerProvider);
    final load = ref.watch(currentFinanceLoadProvider);
    final previous = ref.watch(previousLedgerProvider);
    final kkm = ref.watch(kkmEnabledProvider);
    void retry() => refreshFinance(read: ref.read, invalidate: ref.invalidate);

    final error = ledger.error ?? load.error;
    if (error != null && !ledger.isLoading && !load.isLoading) {
      return FinanceSectionError(
        error: error,
        title: errorTitle,
        onRetry: retry,
      );
    }
    final l = ledger.valueOrNull;
    final ld = load.valueOrNull;
    // Данные другого периода (провайдер перезагружается) не показываем.
    if (ledger.isLoading ||
        load.isLoading ||
        l == null ||
        ld == null ||
        l.range != period.range.normalized()) {
      // Скелет — в прокрутке без жеста: на телефоне раскладка плиток выше
      // экрана, и без неё вместо скелета была бы полоса переполнения.
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        physics: const NeverScrollableScrollPhysics(),
        children: [skeleton],
      );
    }
    return builder(
      context,
      FinanceView(
        period: period,
        current: l,
        load: ld,
        previous: previous,
        kkm: kkm,
      ),
    );
  }
}
