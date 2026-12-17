import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/input_formatters.dart';
import '../../analysis_types/domain/analysis_component.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../analysis_types/domain/ref_rule.dart';
import '../../patients/domain/patient.dart' show kSexLabels;
import '../domain/analysis_result_view.dart' show kNormsNotApprovedText;
import '../domain/analysis_value.dart';
import '../domain/fibrosis_index.dart';
import '../domain/lab_values.dart';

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
///
/// КЛИНИКА С «ЛАБОРАТОРНЫМ ПРОЦЕССОМ» ([norms] не [LabNorms.legacy]). Строка
/// бланка вводится по своему виду значения: число (с квалификатором «<»/«>»
/// для результата прибора «<0,10» и словом вместо числа, если оно задано),
/// текст, выбор из списка, «+/−», шкала «+/++/+++», вычисляемое по формуле.
/// Норма и флаг — ТОЛЬКО из утверждённой версии норм; без неё экран пишет
/// «референсные значения не утверждены», и ни одной нормы на нём нет. Норма,
/// напечатанная на бумажном бланке (`paper_label`), не показывается никогда.
/// Без модуля — прежний ввод чисел с нормами справочника, байт в байт.
class PanelResultField extends StatefulWidget {
  const PanelResultField({
    super.key,
    required this.type,
    required this.onChanged,
    required this.showFibrosisIndexes,
    this.patientSex,
    this.age,
    this.initial = const <AnalysisValue>[],
    this.onSubmitLast,
    this.norms = const LabNorms.legacy(),
  });

  /// Бланк для ввода. В клинике с модулем — уже из утверждённой версии или
  /// из черновика без норм ([labEntryType]).
  final AnalysisType type;

  /// Откуда нормы. По умолчанию — справочник (клиника без модуля).
  final LabNorms norms;

  /// Показывать ли FIB-4/APRI (модуль «Индексы фиброза»). Обязательный, а не
  /// со значением по умолчанию: пороги заданы для вирусных гепатитов, и новый
  /// вызов, забывший про модуль, не должен молча показать их глазной клинике.
  final bool showFibrosisIndexes;

  /// Пол пациента ([kSexMale]/[kSexFemale]) или `null` — «не указан».
  final String? patientSex;

  /// Возраст полных лет — нужен для возрастных референсов и для FIB-4.
  final int? age;

  /// Уже внесённые значения (режим правки черновика). Поле ими
  /// заполняется; наружу ничего не уходит, пока сотрудник не изменит строку
  /// — правка без изменений не переоценивает сохранённое.
  final List<AnalysisValue> initial;

  final ValueChanged<List<AnalysisValue>> onChanged;

  /// Enter в ПОСЛЕДНЕМ показателе — сохранить запись. Лаборант вводит панель
  /// с бланка подряд, и тянуться к кнопке мышью после двадцатого числа незачем.
  /// `null` — Enter в последнем поле просто закрывает ввод.
  final VoidCallback? onSubmitLast;

  @override
  State<PanelResultField> createState() => _PanelResultFieldState();
}

class _PanelResultFieldState extends State<PanelResultField> {
  /// Число или текст строки (по коду показателя).
  final _controllers = <String, TextEditingController>{};

  /// Квалификатор числа «<»/«>» (клиника с модулем).
  final _qualifiers = <String, String?>{};

  /// Выбранный ответ (выбор, «+/−», шкала) или слово вместо числа.
  final _answers = <String, String?>{};

  bool get _lab => widget.norms.isLab;

  /// Фокус первого показателя. Обычный `autofocus` здесь не срабатывает:
  /// панель появляется сразу после выбора вида в выпадашке, а выпадашка при
  /// открытии забирает фокус себе, — Flutter же применяет `autofocus`, только
  /// если в области фокуса ещё никто не сфокусирован. Поэтому курсор ставим
  /// явно, после первого кадра.
  final _firstFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    for (final c in widget.type.components) {
      final existing = valueByCode(widget.initial, c.code);
      // Число — как сохранено, без округления по `decimals`: правка
      // черновика иначе молча меняла бы 0,125 на 0,1 при сохранении.
      final text = _freeText(c)
          ? (existing?.text ?? '')
          : (existing?.value != null ? _plain(existing!.value!) : '');
      _controllers[c.code] = TextEditingController(text: text);
      _qualifiers[c.code] = existing?.qualifier;
      final t = existing?.text?.trim();
      if (t != null && t.isNotEmpty) {
        // Ответ из списка; у числа — только слово из его вариантов
        // («отсутствует»): постороннее слово в числовой строке не ответ.
        if (c.isOptionType ||
            (c.isNumber &&
                existing?.value == null &&
                c.options.any((o) => o.toLowerCase() == t.toLowerCase()))) {
          _answers[c.code] = t;
        }
      }
    }
    // Раньше после выбора панели курсор никуда не вставал, и к первому из
    // двадцати полей лаборант шёл мышью.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.type.components.isNotEmpty) {
        _firstFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _firstFocus.dispose();
    super.dispose();
  }

  /// Пересобирает значения и отдаёт наружу. Флаг считается ЗДЕСЬ — один раз, по
  /// референсу пациента — и дальше только хранится (см. [AnalysisValue]).
  ///
  /// Без модуля числовой показатель идёт ровно прежним путём
  /// ([AnalysisValue.measure] внутри [measureLabValue]).
  List<AnalysisValue> _collect() => measureLabValues(
    widget.type.components,
    _inputs(),
    norms: widget.norms,
    patientSex: widget.patientSex,
    age: widget.age,
  );

  Map<String, LabInput> _inputs() => <String, LabInput>{
    for (final c in widget.type.components)
      c.code: _freeText(c)
          ? LabInput(text: _controllers[c.code]?.text)
          : LabInput(
              number: _parse(_controllers[c.code]?.text),
              qualifier: _qualifiers[c.code],
              text: _answers[c.code],
            ),
  };

  /// Строка вводится свободным текстом (см. [labInputKindOf]).
  static bool _freeText(AnalysisComponent c) =>
      labInputKindOf(c) == LabInputKind.text;

  static num? _parse(String? raw) {
    final t = raw?.trim().replaceAll(',', '.');
    if (t == null || t.isEmpty) return null;
    return num.tryParse(t);
  }

  /// Число без хвоста «.0» у целых (40.0 → «40»), остальное как есть.
  static String _plain(num v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  void _emit() {
    setState(() {});
    widget.onChanged(_collect());
  }

  /// Пол или возраст пациента сменились, когда значения уже введены (ввод
  /// вручную: дату рождения и пол вписали после чисел) — флаги и норма по
  /// полу пересчитываются и уходят наружу. Иначе в запись ушли бы значения,
  /// оценённые без пола. Наружу — после кадра: родитель сейчас строится.
  @override
  void didUpdateWidget(covariant PanelResultField old) {
    super.didUpdateWidget(old);
    if (old.patientSex == widget.patientSex && old.age == widget.age) return;
    if (old.type.id != widget.type.id) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onChanged(_collect());
    });
  }

  @override
  Widget build(BuildContext context) {
    final values = _collect();
    final filled = values.where((v) => v.hasValue).toList();
    final abnormal = filled.where((v) => v.isAbnormal).toList();
    final critical = filled.where((v) => v.isCritical).toList();
    // Без модуля «Индексы фиброза» нет ни индекса, ни подписи «чего не
    // хватает»: функция не подключена, и объяснять её отсутствие незачем.
    final fibOn = widget.showFibrosisIndexes;
    // В клинике с модулем верхняя граница АСТ для APRI — только число
    // утверждённого правила, подпись нормы не разбирается.
    final indexes = fibOn
        ? calcFibrosisIndexes(
            values: filled,
            age: widget.age,
            approvedBoundsOnly: _lab,
          )
        : const <FibrosisIndex>[];
    // Почему индекса нет — говорим словами. Раньше блок просто исчезал, и
    // врач не мог отличить «не посчитан» от «у пациента всё хорошо».
    final gaps = fibOn && indexes.isEmpty
        ? fibrosisIndexGaps(
            values: filled,
            age: widget.age,
            approvedBoundsOnly: _lab,
          )
        : const <String>[];

    final comps = widget.type.components;
    final inputs = _inputs();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.norms.isNotApproved)
          _notApprovedBanner()
        else if (!_lab && widget.patientSex == null)
          _sexWarning()
        else if (_lab && widget.patientSex == null && labNeedsSex(comps))
          _labSexWarning(),
        // Сводка — НАД списком: раньше «Вне нормы: 5» стояла под двадцатой
        // строкой, и на ноутбуке её было не видно, пока не прокрутишь.
        _summary(filled.length, abnormal.length, critical.isNotEmpty),
        const SizedBox(height: 12),
        // Своя группа обхода фокуса: в широкой раскладке справа от формы
        // стоит журнал, и обход «по порядку чтения» уводил бы Enter из
        // показателя в карточку журнала, оказавшуюся на той же высоте.
        FocusTraversalGroup(
          policy: WidgetOrderTraversalPolicy(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < comps.length; i++) ...[
                // Раздел бланка — заголовком, когда он сменился (моча:
                // «Физические свойства», «Микроскопия осадка»).
                if (_lab &&
                    (comps[i].section ?? '').isNotEmpty &&
                    (i == 0 || comps[i - 1].section != comps[i].section))
                  _sectionHeader(comps[i].section!),
                if (!_lab && comps[i].isNumber)
                  _row(comps[i], values, i, i == comps.length - 1)
                else
                  _labRow(comps[i], values, inputs, i, i == comps.length - 1),
              ],
            ],
          ),
        ),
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

  /// Нормы не утверждены — словами, над бланком. Не красным: это не ошибка
  /// ввода, а состояние шаблона, и вносить результат можно.
  Widget _notApprovedBanner() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.amberBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 18, color: AppColors.amber),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Референсные значения не утверждены: нормы не показываются, '
              'отклонения не отмечаются, единицы — черновые. Результат '
              'сохраняется, но печатается только черновиком без номера. '
              'Нормы утверждает заведующий лабораторией с указанием '
              'источника.',
              style: TextStyle(fontSize: 12, color: AppColors.ink),
            ),
          ),
        ],
      ),
    ),
  );

  /// Пол не указан, а утверждённые нормы есть по полу.
  Widget _labSexWarning() => Padding(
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
              'У пациента не указан пол — показатели с разными нормами у '
              'мужчин и женщин останутся без оценки («$kFlagNoteSexUnknown»). '
              'Заполните пол в карте.',
              style: TextStyle(fontSize: 12, color: AppColors.red),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _sectionHeader(String title) => Padding(
    padding: const EdgeInsets.only(top: 4, bottom: 8),
    child: Text(
      title,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: AppColors.tealDark,
      ),
    ),
  );

  /// Строка бланка в клинике с модулем — по виду значения.
  ///
  /// Норма в правой колонке — только снимок из утверждённой версии
  /// ([AnalysisValue.refLabel], поставленный [measureLabValue]); правила
  /// показателя здесь не читаются вовсе.
  Widget _labRow(
    AnalysisComponent c,
    List<AnalysisValue> values,
    Map<String, LabInput> inputs,
    int index,
    bool isLast,
  ) {
    final v = valueByCode(values, c.code);
    final (Color fg, Color bg) = _flagColors(v?.flag);
    final abnormal = v?.isAbnormal ?? false;
    final ref = v?.refLabel;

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
            flex: 4,
            child: _labInput(c, v, inputs, index, isLast, abnormal, fg, bg),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: Text(
              (ref == null || ref.isEmpty) ? '' : 'норма $ref',
              style: const TextStyle(fontSize: 11, color: AppColors.sub),
            ),
          ),
          SizedBox(
            width: 120,
            child: abnormal
                ? Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      v!.flagLabel,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: fg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  )
                : Text(
                    v?.flagNote ?? '',
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.sub,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// Поле ввода по виду значения.
  Widget _labInput(
    AnalysisComponent c,
    AnalysisValue? v,
    Map<String, LabInput> inputs,
    int index,
    bool isLast,
    bool abnormal,
    Color fg,
    Color bg,
  ) {
    InputDecoration deco({String? hint, String? suffix}) => InputDecoration(
      isDense: true,
      hintText: hint ?? '—',
      suffixText: suffix,
      suffixStyle: const TextStyle(fontSize: 11),
      fillColor: abnormal ? bg : null,
      enabledBorder: abnormal
          ? OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppColors.rField),
              borderSide: BorderSide(color: fg, width: 1.4),
            )
          : null,
    );

    final kind = labInputKindOf(c);
    if (kind == LabInputKind.calculated) {
      // Только для чтения: значение пересчитывается при каждом вводе. Не
      // хватает входа — «не вычислено» и чего именно, а не ноль.
      final missing = missingFormulaInputs(c, inputs);
      return Text(
        v != null && v.hasValue
            ? v.display
            : '$kNotCalculatedText'
                  '${missing.isEmpty ? '' : ': нет ${missing.join(', ')}'}',
        key: ValueKey('calc_${c.code}'),
        style: TextStyle(
          fontSize: 13,
          color: v != null && v.hasValue ? AppColors.ink : AppColors.sub,
          fontWeight: abnormal ? FontWeight.w700 : FontWeight.normal,
        ),
      );
    }

    if (kind == LabInputKind.options) {
      final options = c.answerOptions;
      final current = _answers[c.code];
      return DropdownButtonFormField<String>(
        key: ValueKey('opt_${c.code}'),
        initialValue: options.contains(current) ? current : null,
        isExpanded: true,
        focusNode: index == 0 ? _firstFocus : null,
        decoration: deco(),
        items: [
          // Пустой пункт — снять ответ: «не исследовали» — это не ответ.
          const DropdownMenuItem<String>(value: null, child: Text('—')),
          for (final o in options)
            DropdownMenuItem<String>(value: o, child: Text(o)),
        ],
        onChanged: (a) {
          _answers[c.code] = a;
          _emit();
        },
      );
    }

    if (kind == LabInputKind.text) {
      return TextFormField(
        key: ValueKey('text_${c.code}'),
        controller: _controllers[c.code],
        focusNode: index == 0 ? _firstFocus : null,
        onChanged: (_) => _emit(),
        textInputAction: isLast ? TextInputAction.done : TextInputAction.next,
        onFieldSubmitted: isLast ? (_) => widget.onSubmitLast?.call() : null,
        decoration: deco(
          hint: c.valueType == kValueText
              ? 'текст'
              : 'словами (варианты не утверждены)',
        ),
      );
    }

    // Число: квалификатор прибора, само число и — если задано — слово
    // вместо числа («отсутствует»).
    final word = _answers[c.code];
    return Row(
      children: [
        SizedBox(
          width: 52,
          child: DropdownButton<String?>(
            key: ValueKey('qual_${c.code}'),
            value: _qualifiers[c.code],
            isDense: true,
            isExpanded: true,
            underline: const SizedBox(),
            items: const [
              DropdownMenuItem<String?>(value: null, child: Text('=')),
              DropdownMenuItem<String?>(
                value: kQualifierLess,
                child: Text(kQualifierLess),
              ),
              DropdownMenuItem<String?>(
                value: kQualifierGreater,
                child: Text(kQualifierGreater),
              ),
            ],
            onChanged: word != null
                ? null
                : (q) {
                    _qualifiers[c.code] = q;
                    _emit();
                  },
          ),
        ),
        Expanded(
          child: TextFormField(
            key: ValueKey('num_${c.code}'),
            controller: _controllers[c.code],
            focusNode: index == 0 ? _firstFocus : null,
            enabled: word == null,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: money(),
            onChanged: (_) => _emit(),
            textInputAction: isLast
                ? TextInputAction.done
                : TextInputAction.next,
            onFieldSubmitted: isLast
                ? (_) => widget.onSubmitLast?.call()
                : null,
            decoration: deco(
              hint: word ?? '—',
              suffix: (c.unit ?? '').isEmpty ? null : c.unit,
            ),
          ),
        ),
        if (c.options.isNotEmpty)
          PopupMenuButton<String>(
            key: ValueKey('word_${c.code}'),
            tooltip: 'Словом вместо числа',
            icon: Icon(
              Icons.short_text,
              size: 18,
              color: word != null ? AppColors.accent : AppColors.sub,
            ),
            onSelected: (w) {
              // «Числом» снимает слово; слово стирает число и квалификатор:
              // «отсутствует» и «0,03» в одной строке взаимоисключающи.
              if (w.isEmpty) {
                _answers[c.code] = null;
              } else {
                _answers[c.code] = w;
                _controllers[c.code]?.clear();
                _qualifiers[c.code] = null;
              }
              _emit();
            },
            itemBuilder: (_) => [
              const PopupMenuItem<String>(value: '', child: Text('Числом')),
              for (final o in c.options)
                PopupMenuItem<String>(value: o, child: Text(o)),
            ],
          ),
      ],
    );
  }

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

  Widget _row(
    AnalysisComponent c,
    List<AnalysisValue> values,
    int index,
    bool isLast,
  ) {
    final v = valueByCode(values, c.code);
    final rule = c.ruleFor(patientSex: widget.patientSex, age: widget.age);
    final (Color fg, Color bg) = _flagColors(v?.flag);
    // Отклонение красит само ПОЛЕ: глаз лаборанта смотрит туда, куда он
    // печатает, а не на плашку справа. Норма — оформление темы как есть.
    final abnormal = v?.isAbnormal ?? false;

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
              focusNode: index == 0 ? _firstFocus : null,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: money(),
              onChanged: (_) => _emit(),
              // Enter ведёт к следующему показателю (на телефоне раньше он
              // просто закрывал клавиатуру), в последнем — сохраняет запись.
              // Переход «дальше» Flutter делает САМ при TextInputAction.next;
              // звать nextFocus() ещё и в onFieldSubmitted нельзя — курсор
              // перепрыгнул бы через поле.
              textInputAction: isLast
                  ? TextInputAction.done
                  : TextInputAction.next,
              onFieldSubmitted: isLast
                  ? (_) => widget.onSubmitLast?.call()
                  : null,
              decoration: InputDecoration(
                isDense: true,
                hintText: '—',
                suffixText: c.unit,
                suffixStyle: const TextStyle(fontSize: 11),
                fillColor: abnormal ? bg : null,
                enabledBorder: abnormal
                    ? OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppColors.rField),
                        borderSide: BorderSide(color: fg, width: 1.4),
                      )
                    : null,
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
    kFlagLow ||
    kFlagHigh ||
    kFlagAbnormalOption => (AppColors.amber, AppColors.amberBg),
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
        if (widget.norms.isNotApproved)
          _chip(
            'Нормы: $kNormsNotApprovedText',
            AppColors.amber,
            AppColors.amberBg,
          ),
        if (widget.norms.isApproved)
          _chip(
            'Нормы: утверждённая версия ${widget.norms.version}',
            AppColors.tealDark,
            AppColors.tealBg,
          ),
        if (widget.patientSex != null && !widget.norms.isNotApproved)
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
