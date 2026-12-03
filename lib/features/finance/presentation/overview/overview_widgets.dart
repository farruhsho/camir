import 'package:flutter/material.dart';

import '../../../../core/charts/charts.dart';
import '../../../../core/theme/app_colors.dart';
import '../operations_sheet.dart' show kOperationsDialogBreakpoint;
import 'overview_palette.dart';

/// Общие детали «Обзора»: рамка карточки графика, сообщение вместо графика,
/// легенда, показ листа/диалога.
///
/// Вид — общего набора графиков (`core/charts`): белая карточка r18 с мягкой
/// тенью, заголовок Manrope, пометки значком и словами, переключатели
/// пилюлями. Раньше «Обзор» был собран из своих рамок и кнопок Material, и
/// рядом с отчётами выглядел другим приложением.

/// Ширина, уже которой карточки «Обзора» — телефонные (меньше поля и
/// шрифты, графики ниже).
const double kOverviewPhone = 760;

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
    final p = ChartPalette.of(context);
    final compact = MediaQuery.sizeOf(context).width < kOverviewPhone;
    final head = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: ChartText.title(compact ? 16 : 18, color: p.ink)),
        if (subtitle != null && subtitle!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              subtitle!,
              style: ChartText.body(compact ? 12 : 12.5, color: p.sub),
            ),
          ),
      ],
    );
    return Container(
      decoration: p.cardDecoration(radius: compact ? 16 : 18),
      padding: compact
          ? const EdgeInsets.fromLTRB(14, 14, 14, 12)
          : const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (actions.isEmpty)
            head
          else
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.start,
              spacing: 12,
              runSpacing: 10,
              children: [
                head,
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ],
            ),
          SizedBox(height: compact ? 10 : 14),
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
  Widget build(BuildContext context) => ChartStateMessage(
    kind: problem ? ChartStateKind.failed : ChartStateKind.empty,
    title: text,
  );
}

/// Пометка «данные неполные» под графиком: значок и слова, цвет — только у
/// значка.
class PartialNote extends StatelessWidget {
  const PartialNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(Icons.error_outline, size: 15, color: p.warn),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: ChartText.body(12, color: p.ink, height: 1.35),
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
    final p = ChartPalette.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: line ? 16 : 10,
          height: line ? 2 : 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(line ? 1 : 3),
          ),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: ChartText.body(12.5, color: p.sub),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// Переключатель «График | Таблица». Таблица — та же расшифровка по
/// нажатию, но строками: на телефоне в строку попасть легче, чем в столбец
/// шириной в шесть точек, а для чтения с экрана таблица — единственный путь.
///
/// Раньше это была иконка без подписи: что за ней таблица, узнавали
/// случайно. Теперь — пилюли со словами, как в отчётах.
class TableToggle extends StatelessWidget {
  const TableToggle({super.key, required this.table, required this.onChanged});

  final bool table;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => ChartSegmented<bool>(
    semanticLabel: 'Вид: график или таблица',
    options: const <(bool, String)>[(false, 'График'), (true, 'Таблица')],
    value: table,
    onChanged: onChanged,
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
