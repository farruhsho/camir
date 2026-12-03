import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../payments/domain/service_item.dart';
import '../domain/lab_price_list.dart';
import '../domain/referral_kind.dart';

/// Что сказать о направлении «Лабораторные анализы» до записи.
String labDirectionNote(ReferralKind? direction) {
  if (direction == null) {
    return 'Будет создано направление «$kLabDirectionName», услуги лягут в '
        'него.';
  }
  if (!direction.active) {
    return 'Услуги лягут в направление «${direction.name}». Оно СКРЫТО: в '
        'Регистратуре эти услуги не будут предлагаться, пока направление не '
        'покажут.';
  }
  return 'Услуги лягут в направление «${direction.name}».';
}

/// «Заполнить из прайса лаборатории»: все 37 позиций прайса «Зелёного
/// Мира» по разделам, с галочками и ценой, которую можно поправить.
///
/// Ничего не пишет сам: возвращает выбранное ([LabPriceChoice]) — или
/// `null`, если закрыли. Уже заведённые в клинике услуги (то же название)
/// показаны, но не выбираются: дубль в прайсе — две одинаковые строки в
/// «Кассе» и в Регистратуре.
Future<List<LabPriceChoice>?> showLabPriceSeedDialog(
  BuildContext context, {
  required List<ServiceItem> clinicServices,
  required ReferralKind? direction,
}) => showDialog<List<LabPriceChoice>>(
  context: context,
  builder: (_) => _LabPriceSeedDialog(
    rows: labPriceRows(clinicServices),
    direction: direction,
  ),
);

class _LabPriceSeedDialog extends StatefulWidget {
  const _LabPriceSeedDialog({required this.rows, required this.direction});

  final List<LabPriceRow> rows;
  final ReferralKind? direction;

  @override
  State<_LabPriceSeedDialog> createState() => _LabPriceSeedDialogState();
}

class _LabPriceSeedDialogState extends State<_LabPriceSeedDialog> {
  late final Map<String, TextEditingController> _price = {
    for (final r in widget.rows)
      r.item.code: TextEditingController(text: _plain(r.item.price)),
  };

  /// Ничего не отмечено заранее: цены чужого прайса без даты, и согласие
  /// с каждой строкой — галочка администратора, а не умолчание программы.
  final Set<String> _checked = <String>{};

  static String _plain(num v) {
    final s = v.toString();
    return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
  }

  @override
  void dispose() {
    for (final c in _price.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<LabPriceRow> get _available =>
      widget.rows.where((r) => !r.alreadyThere).toList();

  bool get _hasErrors =>
      _checked.any((code) => labPriceError(_price[code]!.text) != null);

  void _toggleAll(bool on) => setState(() {
    _checked
      ..clear()
      ..addAll(on ? _available.map((r) => r.item.code) : const <String>[]);
  });

  void _submit() {
    if (_checked.isEmpty || _hasErrors) return;
    final out = <LabPriceChoice>[
      for (final r in widget.rows)
        if (_checked.contains(r.item.code) && !r.alreadyThere)
          LabPriceChoice(
            r.item,
            num.parse(_price[r.item.code]!.text.trim().replaceAll(',', '.')),
          ),
    ];
    Navigator.pop(context, out);
  }

  @override
  Widget build(BuildContext context) {
    final available = _available;
    final there = widget.rows.length - available.length;
    final allOn = available.isNotEmpty && _checked.length == available.length;
    return AlertDialog(
      title: const Text('Заполнить из прайса лаборатории'),
      content: SizedBox(
        width: 560,
        height: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.amberBg,
                borderRadius: BorderRadius.circular(AppColors.rField),
                border: Border.all(
                  color: AppColors.amber.withValues(alpha: 0.4),
                ),
              ),
              child: const Text(
                kLabPriceWarning,
                style: TextStyle(fontSize: 12.5, color: AppColors.ink),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${labDirectionNote(widget.direction)} Вид услуги — «Анализ», '
              'категория — раздел прайса. Норм в прайсе нет и здесь не '
              'заводятся.',
              style: const TextStyle(fontSize: 12, color: AppColors.sub),
            ),
            if (there > 0) ...[
              const SizedBox(height: 4),
              Text(
                'Уже в прайсе клиники: $there из ${widget.rows.length} — они '
                'не добавляются повторно.',
                style: const TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            ],
            CheckboxListTile(
              value: allOn,
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              onChanged: available.isEmpty
                  ? null
                  : (v) => _toggleAll(v ?? false),
              title: Text(
                available.isEmpty
                    ? 'Все позиции прайса уже есть у клиники'
                    : 'Отметить все, которых нет в прайсе (${available.length})',
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                children: [for (final g in kLabPriceGroups) ..._group(g)],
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
        FilledButton(
          onPressed: _checked.isEmpty || _hasErrors ? null : _submit,
          child: Text(
            _checked.isEmpty ? 'Добавить' : 'Добавить (${_checked.length})',
          ),
        ),
      ],
    );
  }

  List<Widget> _group(String group) {
    final rows = widget.rows.where((r) => r.item.group == group).toList();
    if (rows.isEmpty) return const <Widget>[];
    return <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(0, 12, 0, 4),
        child: Text(
          group,
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            color: AppColors.ink,
          ),
        ),
      ),
      for (final r in rows) _row(r),
    ];
  }

  Widget _row(LabPriceRow r) {
    final code = r.item.code;
    final checked = _checked.contains(code);
    final controller = _price[code]!;
    final error = checked ? labPriceError(controller.text) : null;
    final printedDiffers = r.item.printed != r.item.name;
    final sub = <String>[
      if (printedDiffers) 'в прайсе: «${r.item.printed}»',
      if (r.alreadyThere)
        'уже есть: «${r.existing!.name}»'
            '${r.existing!.hasPrice ? ' · ${formatMoney(r.existing!.price.toString())}' : ' · $kServiceNoPriceLabel'}'
            '${r.existing!.active ? '' : ' (скрыта)'}',
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Checkbox(
          value: r.alreadyThere ? false : checked,
          onChanged: r.alreadyThere
              ? null
              : (v) => setState(() {
                  if (v ?? false) {
                    _checked.add(code);
                  } else {
                    _checked.remove(code);
                  }
                }),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${r.item.code}. ${r.item.name}',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: r.alreadyThere ? AppColors.muted : AppColors.ink,
                  ),
                ),
                if (sub.isNotEmpty)
                  Text(
                    sub.join(' · '),
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.sub,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 110,
          child: TextField(
            controller: controller,
            enabled: !r.alreadyThere,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
            ],
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              isDense: true,
              suffixText: 'сом',
              errorText: error,
              errorMaxLines: 2,
            ),
          ),
        ),
      ],
    );
  }
}
