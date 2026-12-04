import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../domain/service_lab_link.dart';

/// Окно выбора видов анализов для услуги (фаза 3 «Ибн Сина», P1).
///
/// Предлагаются только виды для выбора — включённые и не в архиве. Уже
/// связанный вид, который с тех пор ушёл в архив или пропал из справочника,
/// остаётся в выбранных со словами и снимается галочкой: молча выкинуть его
/// значило бы поменять услугу без ведома администратора.
///
/// Возвращает новый список id или `null`, если окно закрыли без «Готово».
Future<List<String>?> pickServiceAnalysisTypes(
  BuildContext context, {
  required List<AnalysisType> all,
  required List<String> selected,
}) => showDialog<List<String>>(
  context: context,
  builder: (_) => _PickerDialog(all: all, selected: selected),
);

class _PickerDialog extends StatefulWidget {
  const _PickerDialog({required this.all, required this.selected});

  final List<AnalysisType> all;
  final List<String> selected;

  @override
  State<_PickerDialog> createState() => _PickerDialogState();
}

class _PickerDialogState extends State<_PickerDialog> {
  late final List<String> _ids = [...widget.selected];
  final _query = TextEditingController();

  late final Map<String, AnalysisType> _byId = {
    for (final t in widget.all) t.id: t,
  };

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _toggle(String id, bool on) => setState(() {
    if (on) {
      // Больше предела правил не отмечается: иначе «Сохранить» отказал
      // бы «Недостаточно прав» вместо слов о пределе.
      if (!_ids.contains(id) && !serviceAnalysisTypesFull(_ids)) _ids.add(id);
    } else {
      _ids.remove(id);
    }
  });

  @override
  Widget build(BuildContext context) {
    final shown = pickerAnalysisTypes(widget.all, _query.text);
    // Выбранные, которых в выборе нет (архив, выключен, нет в справочнике):
    // их можно только снять.
    final stale = [
      for (final id in _ids)
        if (!(_byId[id]?.pickable ?? false)) id,
    ];
    final pickableCount = widget.all.where((t) => t.pickable).length;
    return AlertDialog(
      title: const Text('Виды анализов услуги'),
      content: SizedBox(
        width: 420,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'По каждому отмеченному виду регистрация создаёт назначение в '
              'лабораторию (на каждую единицу количества).',
              style: TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('analysis-types-picker-search'),
              controller: _query,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Поиск по названию или коду бланка',
                prefixIcon: Icon(Icons.search, size: 20),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            if (stale.isNotEmpty) ...[
              for (final id in stale)
                CheckboxListTile(
                  dense: true,
                  value: true,
                  onChanged: (v) => _toggle(id, v ?? false),
                  title: Text(
                    linkedTypeLabel(id, _byId),
                    style: const TextStyle(color: AppColors.amber),
                  ),
                  subtitle: const Text(
                    'уже связан, но в выборе его нет — снимите или верните '
                    'вид в справочнике',
                  ),
                ),
              const Divider(height: 8),
            ],
            Expanded(
              child: shown.isEmpty
                  ? Center(
                      child: Text(
                        pickableCount == 0
                            ? 'В справочнике анализов нет видов для выбора — '
                                  'сначала заведите их в «Справочнике '
                                  'анализов».'
                            : 'По запросу «${_query.text.trim()}» видов нет '
                                  '(искали среди $pickableCount видов для '
                                  'выбора; архивные не предлагаются).',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: AppColors.sub),
                      ),
                    )
                  : ListView(
                      children: [
                        for (final t in shown)
                          CheckboxListTile(
                            dense: true,
                            value: _ids.contains(t.id),
                            onChanged:
                                !_ids.contains(t.id) &&
                                    serviceAnalysisTypesFull(_ids)
                                ? null
                                : (v) => _toggle(t.id, v ?? false),
                            title: Text(t.name),
                            subtitle: t.code == null ? null : Text(t.code!),
                          ),
                      ],
                    ),
            ),
            const SizedBox(height: 4),
            Text(
              serviceAnalysisTypesFull(_ids)
                  ? 'Отмечено: ${_ids.length} — это предел: с одной услугой '
                        'связывается не больше $kServiceAnalysisTypesMax '
                        'видов. Чтобы отметить другой, снимите один из '
                        'отмеченных.'
                  : 'Отмечено: ${_ids.length} из $kServiceAnalysisTypesMax '
                        'возможных',
              key: const Key('analysis-types-picker-count'),
              style: TextStyle(
                fontSize: 12.5,
                color: serviceAnalysisTypesFull(_ids)
                    ? AppColors.amber
                    : AppColors.sub,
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
          onPressed: () => Navigator.pop(context, List<String>.of(_ids)),
          child: const Text('Готово'),
        ),
      ],
    );
  }
}
