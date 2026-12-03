import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../operations_sheet.dart' show kOperationsDialogBreakpoint;
import 'overview_palette.dart';

/// Общие детали «Обзора»: рамка карточки графика, сообщение вместо графика,
/// легенда, показ листа/диалога.

/// Карточка графика: заголовок, пояснение, действия справа и содержимое.
class OverviewCard extends StatelessWidget {
  const OverviewCard({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
    this.actions = const <Widget>[],
    this.footer,
  });

  final String title;
  final String? subtitle;

  /// Переключатели карточки (шаг времени, «таблицей»). На узком экране
  /// переносятся под заголовок, а не сжимают его.
  final List<Widget> actions;
  final Widget child;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return Container(
      decoration: p.card(),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: p.ink,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        subtitle!,
                        style: TextStyle(fontSize: 12, color: p.sub),
                      ),
                    ),
                ],
              ),
              if (actions.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
            ],
          ),
          const SizedBox(height: 12),
          child,
          if (footer != null) ...[const SizedBox(height: 10), footer!],
        ],
      ),
    );
  }
}

/// Сообщение на месте графика: «за период нет данных» или «не загрузилось».
///
/// Пустые оси были бы хуже: человек видит «ноль» там, где данных нет или
/// они не пришли. [problem] — это сбой/неполнота, а не честная пустота.
class ChartMessage extends StatelessWidget {
  const ChartMessage(this.text, {super.key, this.problem = false});

  final String text;
  final bool problem;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 120),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      decoration: BoxDecoration(
        color: problem ? p.warnBg : Colors.transparent,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: problem ? null : Border.all(color: p.line),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            problem ? Icons.report_problem_outlined : Icons.bar_chart_outlined,
            color: problem ? p.warn : p.muted,
            size: 28,
          ),
          const SizedBox(height: 8),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: problem ? p.ink : p.sub,
              fontWeight: problem ? FontWeight.w600 : FontWeight.w500,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}

/// Пометка «данные неполные» под графиком.
class PartialNote extends StatelessWidget {
  const PartialNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.report_outlined, size: 15, color: p.warn),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 12, color: p.ink, height: 1.3),
          ),
        ),
      ],
    );
  }
}

/// Элемент легенды: метка цвета + подпись (подпись — цветом текста, а не
/// цветом ряда: опознаёт ряд метка, читается — текст).
class LegendItem extends StatelessWidget {
  const LegendItem({
    super.key,
    required this.color,
    required this.label,
    this.line = false,
  });

  final Color color;
  final String label;

  /// Метка-линия (ряд линейного графика), иначе — квадрат.
  final bool line;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: line ? 16 : 10,
          height: line ? 3 : 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(line ? 2 : 3),
          ),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: TextStyle(fontSize: 12, color: p.sub),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// Переключатель «таблицей / графиком». Таблица — та же расшифровка по
/// нажатию, но строками: на телефоне в строку попасть легче, чем в столбец
/// шириной в шесть точек, а для чтения с экрана таблица — единственный путь.
class TableToggle extends StatelessWidget {
  const TableToggle({super.key, required this.table, required this.onChanged});

  final bool table;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: table ? 'Показать графиком' : 'Показать таблицей',
    visualDensity: VisualDensity.compact,
    icon: Icon(table ? Icons.bar_chart : Icons.table_rows_outlined, size: 20),
    onPressed: () => onChanged(!table),
  );
}

/// Лист снизу на телефоне, диалог на широком экране — как расшифровка
/// операций, чтобы все «подробности» открывались одинаково.
Future<void> showOverviewSheet(
  BuildContext context, {
  required WidgetBuilder builder,
}) {
  final size = MediaQuery.sizeOf(context);
  if (size.width >= kOperationsDialogBreakpoint) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(24),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppColors.rCard),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 760,
            maxHeight: size.height * 0.88,
          ),
          child: builder(ctx),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) =>
        FractionallySizedBox(heightFactor: 0.9, child: builder(ctx)),
  );
}

/// Шапка листа подробностей: заголовок, подзаголовок, «Закрыть».
class SheetHeader extends StatelessWidget {
  const SheetHeader({super.key, required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: p.ink,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Text(subtitle!, style: TextStyle(fontSize: 13, color: p.sub)),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Закрыть',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    );
  }
}
