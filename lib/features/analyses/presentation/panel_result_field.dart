import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/input_formatters.dart';
import '../../analysis_types/domain/analysis_component.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../analysis_types/domain/ref_rule.dart';
import '../../patients/domain/patient.dart' show kSexLabels;
import '../domain/analysis_value.dart';
import '../domain/fibrosis_index.dart';

/// Ввод результата ПАНЕЛИ: сетка показателей с живой оценкой отклонений.
///
/// Заменяет одно поле «Результат» для видов анализа с [AnalysisType.isPanel]:
/// ОАК — это 18 чисел, а не строка. По каждому показателю сразу показывается
/// применённый референс и флаг, чтобы лаборант видел отклонение в момент ввода,
/// а не после печати бланка.
///
/// Референс выбирается по ПОЛУ И ВОЗРАСТУ пациента. Если пол не указан, поле
/// честно сообщает об этом: нормы гемоглобина, гематокрита, эритроцитов и СОЭ
/// у мужчин и женщин разные, и подставлять «общую» норму — значит выдать
/// заведомо неверную оценку.
class PanelResultField extends StatefulWidget {
  const PanelResultField({
    super.key,
    required this.type,
    required this.onChanged,
    this.patientSex,
    this.age,
    this.initial = const <AnalysisValue>[],
  });

  final AnalysisType type;

  /// Пол пациента ([kSexMale]/[kSexFemale]) или `null` — «не указан».
  final String? patientSex;

  /// Возраст полных лет — нужен для возрастных референсов и для FIB-4.
  final int? age;

  /// Уже внесённые значения (режим правки).
  final List<AnalysisValue> initial;

  final ValueChanged<List<AnalysisValue>> onChanged;

  @override
  State<PanelResultField> createState() => _PanelResultFieldState();
}

class _PanelResultFieldState extends State<PanelResultField> {
  final _controllers = <String, TextEditingController>{};

  @override
  void initState() {
    super.initState();
    for (final c in widget.type.components) {
      final existing = valueByCode(widget.initial, c.code);
      _controllers[c.code] = TextEditingController(
        text: existing?.value != null ? c.format(existing!.value!) : '',
      );
    }
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Пересобирает значения и отдаёт наружу. Флаг считается ЗДЕСЬ — один раз, по
  /// референсу пациента — и дальше только хранится (см. [AnalysisValue]).
  List<AnalysisValue> _collect() => [
    for (final c in widget.type.components)
      AnalysisValue.measure(
        c,
        value: _parse(_controllers[c.code]?.text),
        patientSex: widget.patientSex,
        age: widget.age,
      ),
  ];

  static num? _parse(String? raw) {
    final t = raw?.trim().replaceAll(',', '.');
    if (t == null || t.isEmpty) return null;
    return num.tryParse(t);
  }

  void _emit() {
    setState(() {});
    widget.onChanged(_collect());
  }

  @override
  Widget build(BuildContext context) {
    final values = _collect();
    final filled = values.where((v) => v.hasValue).toList();
    final abnormal = filled.where((v) => v.isAbnormal).toList();
    final critical = filled.where((v) => v.isCritical).toList();
    final indexes = calcFibrosisIndexes(values: filled, age: widget.age);
    // Почему индекса нет — говорим словами. Раньше блок просто исчезал, и
    // врач не мог отличить «не посчитан» от «у пациента всё хорошо».
    final gaps = indexes.isEmpty
        ? fibrosisIndexGaps(values: filled, age: widget.age)
        : const <String>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.patientSex == null) _sexWarning(),
        for (final c in widget.type.components) _row(c, values),
        const SizedBox(height: 12),
        _summary(filled.length, abnormal.length, critical.isNotEmpty),
        if (indexes.isNotEmpty) ...[
          const SizedBox(height: 12),
          _indexes(indexes),
        ] else if (gaps.isNotEmpty) ...[
          const SizedBox(height: 12),
          _gaps(gaps),
        ],
      ],
    );
  }

  /// Подпись «индексы не посчитаны и вот почему».
  ///
  /// Цвет не красный: это не ошибка ввода, а недостающие данные, и паниковать
  /// по этому поводу лаборанту незачем — ему нужно знать, чего донести.
  Widget _gaps(List<String> gaps) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.line2,
      borderRadius: BorderRadius.circular(AppColors.rField),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final g in gaps)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              g,
              style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
            ),
          ),
      ],
    ),
  );

  Widget _sexWarning() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.redBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, size: 18, color: AppColors.red),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'У пациента не указан пол — показатели с разными нормами у мужчин '
              'и женщин (гемоглобин, гематокрит, эритроциты, СОЭ) останутся без '
              'оценки. Заполните пол в карте.',
              style: TextStyle(fontSize: 12, color: AppColors.red),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _row(AnalysisComponent c, List<AnalysisValue> values) {
    final v = valueByCode(values, c.code);
    final rule = c.ruleFor(patientSex: widget.patientSex, age: widget.age);
    final (Color fg, Color bg) = _flagColors(v?.flag);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            flex: 4,
            child: Text(
              c.name,
              style: const TextStyle(fontSize: 13, color: AppColors.ink),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: TextFormField(
              controller: _controllers[c.code],
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: money(),
              onChanged: (_) => _emit(),
              decoration: InputDecoration(
                isDense: true,
                hintText: '—',
                suffixText: c.unit,
                suffixStyle: const TextStyle(fontSize: 11),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: Text(
              rule == null ? '' : 'норма ${rule.rangeLabel}',
              style: const TextStyle(fontSize: 11, color: AppColors.sub),
            ),
          ),
          SizedBox(
            width: 108,
            child: (v?.flag == null || v!.flag == kFlagNormal)
                ? const SizedBox()
                : Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      v.flagLabel,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: fg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// Критическое значение выделяется красным, обычное отклонение — жёлтым:
  /// лаборант должен различать «вне нормы» и «звонить врачу немедленно».
  (Color, Color) _flagColors(String? flag) => switch (flag) {
    kFlagCriticalLow || kFlagCriticalHigh => (AppColors.red, AppColors.redBg),
    kFlagLow || kFlagHigh => (AppColors.amber, AppColors.amberBg),
    _ => (AppColors.sub, AppColors.line2),
  };

  Widget _summary(int filled, int abnormal, bool hasCritical) {
    final total = widget.type.components.length;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _chip('Заполнено: $filled из $total', AppColors.sub, AppColors.line2),
        if (abnormal > 0)
          _chip('Вне нормы: $abnormal', AppColors.amber, AppColors.amberBg),
        if (hasCritical)
          _chip('Есть критические значения', AppColors.red, AppColors.redBg),
        if (widget.patientSex != null)
          _chip(
            'Нормы: ${kSexLabels[widget.patientSex] ?? ''}'
            '${widget.age != null ? ', ${widget.age} лет' : ''}',
            AppColors.tealDark,
            AppColors.tealBg,
          ),
      ],
    );
  }

  /// FIB-4 и APRI считаются прямо во время ввода — врач видит индекс до того,
  /// как бланк ушёл в печать.
  Widget _indexes(List<FibrosisIndex> indexes) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.tealBg,
      borderRadius: BorderRadius.circular(AppColors.rField),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Индексы фиброза',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.tealDark,
          ),
        ),
        const SizedBox(height: 6),
        for (final i in indexes) ...[
          Text(
            '${i.name}: ${i.display} — ${i.band.label}',
            style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
          ),
          Text(
            i.interpretation,
            style: const TextStyle(fontSize: 11, color: AppColors.sub),
          ),
          if (i.caveat != null)
            Text(
              i.caveat!,
              style: const TextStyle(fontSize: 11, color: AppColors.amber),
            ),
          const SizedBox(height: 6),
        ],
      ],
    ),
  );

  Widget _chip(String label, Color fg, Color bg) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 11.5, color: fg, fontWeight: FontWeight.w600),
    ),
  );
}
