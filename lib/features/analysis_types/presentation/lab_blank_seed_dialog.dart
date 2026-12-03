import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../domain/analysis_type.dart';
import '../domain/lab_blank_templates.dart';

/// Подпись кнопки — одна на экран, диалог и тесты.
const String kLabBlankSeedLabel = 'Заполнить черновики бланков лаборатории';

/// Предупреждение над списком: что именно заводится и чего в черновике нет.
const String kLabBlankSeedWarning =
    'Черновики бланков переписаны с бумажных бланков построчно, БЕЗ НОРМ. '
    'Напечатанные нормы и единицы сохраняются только как подсказка '
    'утверждающему («как на бумаге») — на экране ввода и на бланке пациента '
    'их нет. Флаг «вне нормы» появится только после того, как версию '
    'утвердит заведующий лабораторией с источником нормы. Единицы, заведомо '
    'неверные на бумаге (HUMA FIA, мочевина, холестерин, плотность мочи), '
    'оставлены пустыми.';

/// «Заполнить черновики бланков лаборатории»: шесть бумажных бланков
/// (PLAN §4.1–4.6) с галочками.
///
/// Ничего не пишет сам: возвращает выбранные бланки — или `null`, если
/// закрыли. Бланки, чей код или название уже есть в справочнике (в том числе
/// в архиве), показаны, но не выбираются: второй одноимённый вид путает
/// выбор при вводе результата.
Future<List<LabBlankTemplate>?> showLabBlankSeedDialog(
  BuildContext context, {
  required List<AnalysisType> existing,
  String? clinicId,
}) => showDialog<List<LabBlankTemplate>>(
  context: context,
  builder: (_) =>
      LabBlankSeedDialog(rows: planLabBlankSeed(existing, clinicId: clinicId)),
);

class LabBlankSeedDialog extends StatefulWidget {
  const LabBlankSeedDialog({super.key, required this.rows});

  final List<LabBlankSeedRow> rows;

  @override
  State<LabBlankSeedDialog> createState() => _LabBlankSeedDialogState();
}

class _LabBlankSeedDialogState extends State<LabBlankSeedDialog> {
  /// Ничего не отмечено заранее: завести бланк — решение сотрудника, а не
  /// умолчание программы.
  final Set<String> _checked = <String>{};

  List<LabBlankSeedRow> get _available =>
      widget.rows.where((r) => !r.alreadyThere).toList();

  @override
  Widget build(BuildContext context) {
    final available = _available;
    final there = widget.rows.length - available.length;
    final allOn = available.isNotEmpty && _checked.length == available.length;
    return AlertDialog(
      title: const Text(kLabBlankSeedLabel),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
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
                  kLabBlankSeedWarning,
                  style: TextStyle(fontSize: 12.5, color: AppColors.ink),
                ),
              ),
              if (there > 0) ...[
                const SizedBox(height: 6),
                Text(
                  'Уже в справочнике: $there из ${widget.rows.length} — они '
                  'не заводятся повторно.',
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
                    : (v) => setState(() {
                        _checked
                          ..clear()
                          ..addAll(
                            (v ?? false)
                                ? available.map((r) => r.template.code)
                                : const <String>[],
                          );
                      }),
                title: Text(
                  available.isEmpty
                      ? 'Все бланки уже есть в справочнике'
                      : 'Отметить все, которых нет (${available.length})',
                ),
              ),
              const Divider(height: 1),
              for (final r in widget.rows) _row(r),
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
          onPressed: _checked.isEmpty
              ? null
              : () => Navigator.pop(context, <LabBlankTemplate>[
                  for (final r in widget.rows)
                    if (!r.alreadyThere && _checked.contains(r.template.code))
                      r.template,
                ]),
          child: Text(
            _checked.isEmpty ? 'Завести' : 'Завести (${_checked.length})',
          ),
        ),
      ],
    );
  }

  Widget _row(LabBlankSeedRow r) {
    final t = r.template;
    final sub = <String>[
      'на бумаге: «${t.paperTitle}»',
      'строк: ${t.rows.length}',
      if (r.alreadyThere)
        'уже есть: «${r.existing!.name}»'
            '${r.existing!.archived ? ' (в архиве)' : ''}',
    ];
    return CheckboxListTile(
      value: r.alreadyThere ? false : _checked.contains(t.code),
      dense: true,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      onChanged: r.alreadyThere
          ? null
          : (v) => setState(() {
              if (v ?? false) {
                _checked.add(t.code);
              } else {
                _checked.remove(t.code);
              }
            }),
      title: Text(
        t.name,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          color: r.alreadyThere ? AppColors.muted : AppColors.ink,
        ),
      ),
      subtitle: Text(
        sub.join(' · '),
        style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
      ),
    );
  }
}
