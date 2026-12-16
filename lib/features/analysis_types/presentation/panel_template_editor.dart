import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../patients/domain/patient.dart' show kSexFemale, kSexMale;
import '../data/analysis_types_repository.dart';
import '../domain/analysis_component.dart';
import '../domain/analysis_type.dart';
import '../domain/lab_formula.dart';
import '../domain/ref_rule.dart';
import '../domain/template_validation.dart';

/// Подпись поля «как на бумаге» — одна на редактор и тесты: сотрудник должен
/// понимать, что это НЕ норма и на бланк пациента не попадает.
const String kPaperLabelFieldLabel =
    'Как на бумаге (подсказка утверждающему, не печатается)';

/// Подпись пустой единицы в черновике лабораторного бланка.
const String kUnitNotApproved = 'единица не утверждена';

/// Предупреждение при переименовании вида.
///
/// Записи, внесённые до появления `analysis_type_id`, находят свой вид ТОЛЬКО
/// по названию (`findAnalysisType`). Переименование их не меняет — значение
/// хранится в записи, — но у одиночных результатов единица, норма и флаг
/// берутся из вида, найденного по названию, и после переименования
/// пропадут с экрана и из журнала. Сказать до сохранения честнее, чем
/// молча оторвать.
const String kRenameWarning =
    'Старые записи без привязки к виду находят его по названию: после '
    'переименования у их одиночных результатов пропадут единица, норма и '
    'флаг (сами записи не меняются). Новые записи находят вид и после '
    'переименования.';

/// Нужно ли предупреждение [kRenameWarning]: правится существующий вид, и
/// название меняется не только регистром и пробелами по краям.
bool renameChangesLegacyLookup(AnalysisType? existing, String newName) =>
    existing != null &&
    newName.trim().isNotEmpty &&
    existing.name.trim().toLowerCase() != newName.trim().toLowerCase();

/// Открывает редактор шаблона бланка (вида-панели). `true` — сохранено.
///
/// [lab] — у клиники модуль «Лабораторный процесс»: только тогда видны поля
/// бланка (код, заголовок с бумаги, разделы, шапка, подписи, вид значения,
/// варианты, формула, «как на бумаге», текст нормы для печати, строгие
/// границы, норма словами). Без модуля редактор показывает то, чем
/// пользуются панели «Цадмир» сегодня (название, код, единица, знаки, нормы
/// по полу и возрасту, критические границы); скрытые поля, если они есть в
/// документе, сохраняются как были.
///
/// [allTypes] — весь справочник клиники: чтобы не завести второй вид с тем
/// же названием или кодом бланка.
Future<bool> openPanelTemplateEditor(
  BuildContext context, {
  AnalysisType? existing,
  String? initialName,
  required bool lab,
  required List<AnalysisType> allTypes,
  bool normsNote = true,
}) async {
  final saved = await Navigator.of(context).push<bool>(
    MaterialPageRoute<bool>(
      fullscreenDialog: true,
      builder: (_) => PanelTemplateEditor(
        existing: existing,
        initialName: initialName,
        lab: lab,
        allTypes: allTypes,
        normsNote: normsNote,
      ),
    ),
  );
  return saved ?? false;
}

/// Редактор шаблона бланка: разделы, шапка, подписи и строки-показатели.
///
/// ЗАЧЕМ. Раньше «Панель показателей» в выпадашке справочника создавала
/// ПУСТУЮ панель: показатели завести было негде, а правка панели открывала
/// окно единицы и нормы одиночного вида и при сохранении стирала их. Бланк
/// мочи из двадцати строк, где шестнадцать — не числа, завести было нельзя
/// вовсе.
class PanelTemplateEditor extends ConsumerStatefulWidget {
  const PanelTemplateEditor({
    super.key,
    this.existing,
    this.initialName,
    required this.lab,
    required this.allTypes,
    this.normsNote = true,
  });

  final AnalysisType? existing;
  final String? initialName;
  final bool lab;
  final List<AnalysisType> allTypes;

  /// Плашка «нормы не утверждены / действует версия N». В простом режиме
  /// (модуль «Бланк без утверждения») поля бланка видны, а утверждения норм
  /// нет вовсе — плашка была бы неправдой.
  final bool normsNote;

  @override
  ConsumerState<PanelTemplateEditor> createState() =>
      _PanelTemplateEditorState();
}

class _PanelTemplateEditorState extends ConsumerState<PanelTemplateEditor> {
  late final TextEditingController _name;
  late final TextEditingController _code;
  late final TextEditingController _paperTitle;
  late final TextEditingController _material;
  late List<String> _sections;
  late List<String> _headerFields;
  late List<TextEditingController> _signers;
  late List<AnalysisComponent> _components;

  /// Коды показателей, сохранённых в документе: их не меняют — по коду
  /// значение результата связано со справочником, графиком динамики и
  /// формулами (FIB-4 ищет `AST`, `ALT`, `PLT`).
  late final Set<String> _lockedCodes;

  bool _saving = false;
  List<String> _errors = const <String>[];

  bool get _lab => widget.lab;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: e?.name ?? widget.initialName ?? '');
    _code = TextEditingController(text: e?.code ?? '');
    _paperTitle = TextEditingController(text: e?.paperTitle ?? '');
    _material = TextEditingController(text: e?.material ?? '');
    _sections = List<String>.of(e?.sections ?? const <String>[]);
    _headerFields = List<String>.of(e?.headerFields ?? const <String>[]);
    _signers = [
      for (final s in e?.signers ?? const <String>[])
        TextEditingController(text: s),
    ];
    _components = List<AnalysisComponent>.of(
      e?.components ?? const <AnalysisComponent>[],
    );
    _lockedCodes = {for (final c in _components) c.code};
    if (_lab) _components = _grouped(_components);
  }

  @override
  void dispose() {
    _name.dispose();
    _code.dispose();
    _paperTitle.dispose();
    _material.dispose();
    for (final c in _signers) {
      c.dispose();
    }
    super.dispose();
  }

  /// Строки по разделам: сначала без раздела, затем в порядке [_sections];
  /// внутри раздела — прежний порядок (сортировка устойчивая).
  List<AnalysisComponent> _grouped(List<AnalysisComponent> list) {
    int rank(AnalysisComponent c) {
      final i = c.section == null ? -1 : _sections.indexOf(c.section!);
      return i < 0 ? -1 : i;
    }

    final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
    indexed.sort((a, b) {
      final r = rank(a.$2).compareTo(rank(b.$2));
      return r != 0 ? r : a.$1.compareTo(b.$1);
    });
    return [for (final p in indexed) p.$2];
  }

  /// Черновик из состояния формы.
  AnalysisType _draft() {
    final base =
        widget.existing ??
        const AnalysisType(id: '', name: '', resultType: kResultPanel);
    String? opt(TextEditingController c) =>
        c.text.trim().isEmpty ? null : c.text.trim();
    final comps = _lab
        ? [
            for (var i = 0; i < _components.length; i++)
              _components[i].copyWith(order: i + 1),
          ]
        : _components;
    final t = base.copyWith(
      name: _name.text.trim(),
      resultType: kResultPanel,
      // Панели варианты и единица одиночного вида не нужны: у старых
      // панелей, правленных окном одиночного вида, они могли остаться.
      options: const <String>[],
      clearUnit: true,
      clearRefLow: true,
      clearRefHigh: true,
      components: comps,
    );
    if (!_lab) return t;
    return t.copyWith(
      code: opt(_code),
      clearCode: opt(_code) == null,
      paperTitle: opt(_paperTitle),
      clearPaperTitle: opt(_paperTitle) == null,
      material: opt(_material),
      clearMaterial: opt(_material) == null,
      sections: List<String>.of(_sections),
      // Порядок — как в документе (напечатанный: у мочи и почечных тестов
      // «Дата регистрации» перед «Учреждением»), новые — в конец. Первая
      // версия пересобирала список в порядке kLabHeaderFields: сохранение
      // без единой правки меняло header_fields, и утверждённый бланк
      // становился «черновик изменён после версии N».
      headerFields: List<String>.of(_headerFields),
      signers: [
        for (final c in _signers)
          if (c.text.trim().isNotEmpty) c.text.trim(),
      ],
    );
  }

  /// Ошибки, которых не видно из одного документа: дубли названия и кода
  /// бланка среди других видов клиники.
  List<String> _crossErrors(AnalysisType draft) {
    final out = <String>[];
    final selfId = widget.existing?.id;
    final others = widget.allTypes.where((t) => t.id != selfId);
    final name = draft.name.trim().toLowerCase();
    final nameChanged =
        widget.existing == null ||
        widget.existing!.name.trim().toLowerCase() != name;
    if (nameChanged && name.isNotEmpty) {
      for (final t in others) {
        if (t.name.trim().toLowerCase() == name) {
          out.add(
            'Вид «${t.name}» уже есть в справочнике'
            '${t.archived ? ' (в архиве)' : ''} — два вида с одним названием '
            'путают выбор при вводе результата',
          );
          break;
        }
      }
    }
    final code = draft.code?.trim().toLowerCase() ?? '';
    if (code.isNotEmpty) {
      for (final t in others) {
        if ((t.code ?? '').trim().toLowerCase() == code) {
          out.add('Код бланка ${draft.code} уже у вида «${t.name}»');
          break;
        }
      }
    }
    return out;
  }

  Future<void> _save() async {
    final draft = _draft();
    final errors = [...validateTemplate(draft), ..._crossErrors(draft)];
    if (errors.isNotEmpty) {
      setState(() => _errors = errors);
      return;
    }
    setState(() {
      _saving = true;
      _errors = const <String>[];
    });
    final repo = ref.read(analysisTypesRepositoryProvider);
    try {
      if (widget.existing == null) {
        await repo.createTemplate(draft);
      } else {
        await repo.saveTemplate(widget.existing!, draft);
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _errors = [friendlyError(e)];
        });
      }
    }
  }

  // ── Разделы ────────────────────────────────────────────────────────────────

  Future<String?> _askSectionName({String? initial}) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _SectionNameDialog(initial: initial),
    );
    if (result == null || result.isEmpty) return null;
    return result;
  }

  Future<void> _addSection() async {
    if (_sections.length >= kSectionsMax) return;
    final name = await _askSectionName();
    if (name == null) return;
    if (_sections.any((s) => s.toLowerCase() == name.toLowerCase())) {
      _snack('Раздел «$name» уже есть');
      return;
    }
    setState(() => _sections.add(name));
  }

  Future<void> _renameSection(int i) async {
    final old = _sections[i];
    final name = await _askSectionName(initial: old);
    if (name == null || name == old) return;
    if (_sections.any(
      (s) => s != old && s.toLowerCase() == name.toLowerCase(),
    )) {
      _snack('Раздел «$name» уже есть');
      return;
    }
    setState(() {
      _sections[i] = name;
      _components = [
        for (final c in _components)
          c.section == old ? c.copyWith(section: name) : c,
      ];
    });
  }

  void _moveSection(int i, int delta) {
    final j = i + delta;
    if (j < 0 || j >= _sections.length) return;
    setState(() {
      final s = _sections.removeAt(i);
      _sections.insert(j, s);
      _components = _grouped(_components);
    });
  }

  Future<void> _removeSection(int i) async {
    final name = _sections[i];
    final n = _components.where((c) => c.section == name).length;
    final ok = await confirmDialog(
      context,
      title: 'Убрать раздел «$name»?',
      message: n == 0
          ? 'В разделе нет показателей.'
          : 'Показатели раздела ($n) останутся в бланке без раздела.',
      confirmLabel: 'Убрать',
    );
    if (!ok) return;
    setState(() {
      _sections.removeAt(i);
      _components = _grouped([
        for (final c in _components)
          c.section == name ? c.copyWith(clearSection: true) : c,
      ]);
    });
  }

  // ── Показатели ─────────────────────────────────────────────────────────────

  Set<String> _codesExcept(int? index) => {
    for (var i = 0; i < _components.length; i++)
      if (i != index) _components[i].code,
  };

  Future<void> _editComponent(int? index, {String? section}) async {
    final initial = index == null ? null : _components[index];
    final result = await showDialog<AnalysisComponent>(
      context: context,
      builder: (_) => ComponentDialog(
        initial: initial,
        lab: _lab,
        sections: _sections,
        defaultSection: section,
        codeLocked: initial != null && _lockedCodes.contains(initial.code),
        otherCodes: _codesExcept(index),
        numberCodes: {
          for (var i = 0; i < _components.length; i++)
            if (i != index && _components[i].valueType == kValueNumber)
              _components[i].code,
        },
      ),
    );
    if (result == null) return;
    setState(() {
      if (index == null) {
        _components.add(result);
      } else if (_lab && result.section != initial!.section) {
        // Переезд в другой раздел — в его конец.
        _components
          ..removeAt(index)
          ..add(result);
      } else {
        _components[index] = result;
      }
      if (_lab) _components = _grouped(_components);
      _errors = const <String>[];
    });
  }

  /// Сдвиг строки на одну позицию в пределах её раздела.
  void _moveComponent(int index, int delta) {
    final section = _components[index].section;
    var j = index + delta;
    while (j >= 0 && j < _components.length) {
      if (!_lab || _components[j].section == section) break;
      j += delta;
    }
    if (j < 0 || j >= _components.length) return;
    setState(() {
      final c = _components[index];
      _components[index] = _components[j];
      _components[j] = c;
    });
  }

  Future<void> _removeComponent(int index) async {
    final c = _components[index];
    final ok = await confirmDialog(
      context,
      title: 'Убрать «${c.name}» из бланка?',
      message: componentRemovalMessage(c.code),
      confirmLabel: 'Убрать',
    );
    if (!ok) return;
    setState(() => _components.removeAt(index));
  }

  void _snack(String msg) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  @override
  Widget build(BuildContext context) {
    final e = widget.existing;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: Text(e == null ? 'Новая панель (бланк)' : 'Бланк «${e.name}»'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined, size: 18),
              label: const Text('Сохранить'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 860),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_lab && widget.normsNote) _normsNote(e),
                    if (_errors.isNotEmpty) _errorBox(),
                    _headerCard(),
                    if (_lab) ...[
                      const SizedBox(height: 12),
                      _headerFieldsCard(),
                      const SizedBox(height: 12),
                      _signersCard(),
                      const SizedBox(height: 12),
                      _sectionsCard(),
                    ],
                    const SizedBox(height: 12),
                    _componentsCard(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Что значит правка черновика для пациентов — словами, сверху.
  Widget _normsNote(AnalysisType? e) {
    final n = e?.currentVersion;
    final text = n == null
        ? 'Черновик: нормы не утверждены. Флаг «вне нормы» и норма на бланке '
              'пациента появятся только после того, как версию утвердит '
              'заведующий лабораторией с источником нормы.'
        : 'Действует утверждённая версия $n. Правка меняет только черновик: '
              'результаты оцениваются по версии $n, пока новую версию не '
              'утвердит заведующий лабораторией.';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.amberBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: AppColors.amber.withValues(alpha: 0.4)),
      ),
      child: Text(
        text,
        style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
      ),
    );
  }

  Widget _errorBox() => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.redBg,
      borderRadius: BorderRadius.circular(AppColors.rField),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Не сохранено — исправьте:',
          style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.red),
        ),
        const SizedBox(height: 4),
        for (final e in _errors)
          Text('• $e', style: const TextStyle(color: AppColors.ink)),
      ],
    ),
  );

  Widget _title(String t, {String? hint}) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t,
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            color: AppColors.ink,
          ),
        ),
        if (hint != null)
          Text(
            hint,
            style: const TextStyle(fontSize: 12, color: AppColors.sub),
          ),
      ],
    ),
  );

  Widget _headerCard() => AppCard(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('Бланк'),
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            labelText: 'Название вида',
            isDense: true,
          ),
        ),
        if (renameChangesLegacyLookup(widget.existing, _name.text)) ...[
          const SizedBox(height: 6),
          const Text(
            kRenameWarning,
            style: TextStyle(fontSize: 11.5, color: AppColors.amber),
          ),
        ],
        if (_lab) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              SizedBox(
                width: 200,
                child: TextField(
                  controller: _code,
                  maxLength: kTypeCodeMax,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_-]')),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Код бланка',
                    hintText: 'URINE',
                    isDense: true,
                    counterText: '',
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _material,
                  maxLength: kMaterialMax,
                  decoration: const InputDecoration(
                    labelText: 'Биоматериал',
                    hintText: 'не указан',
                    isDense: true,
                    counterText: '',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _paperTitle,
            maxLength: kPaperTitleMax,
            decoration: const InputDecoration(
              labelText: 'Заголовок как на бланке',
              helperText: 'Как напечатано на бумаге, с её опечатками',
              isDense: true,
              counterText: '',
            ),
          ),
        ],
      ],
    ),
  );

  Widget _headerFieldsCard() => AppCard(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title(
          'Шапка бланка',
          hint:
              'Поля, которые лаборатория заполняет при внесении результата. '
              'ФИО, дата рождения и пол берутся из карты пациента.',
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final k in kLabHeaderFields)
              FilterChip(
                label: Text(kLabHeaderFieldLabels[k] ?? k),
                selected: _headerFields.contains(k),
                onSelected: (on) => setState(() {
                  if (on) {
                    if (!_headerFields.contains(k)) _headerFields.add(k);
                  } else {
                    _headerFields.remove(k);
                  }
                }),
              ),
          ],
        ),
        if (_headerFields.length > 1) ...[
          const SizedBox(height: 6),
          Text(
            'Порядок на бланке: '
            '${_headerFields.map((k) => kLabHeaderFieldLabels[k] ?? k).join(' → ')}'
            ' (новое поле встаёт в конец).',
            style: const TextStyle(fontSize: 12, color: AppColors.muted),
          ),
        ],
      ],
    ),
  );

  Widget _signersCard() => AppCard(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title(
          'Подписи в подвале',
          hint: 'Должность, без ФИО: «Исполнитель», «Утвердил».',
        ),
        for (var i = 0; i < _signers.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _signers[i],
                    maxLength: kSignerMax,
                    decoration: InputDecoration(
                      labelText: 'Подпись ${i + 1}',
                      isDense: true,
                      counterText: '',
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Убрать подпись',
                  icon: const Icon(Icons.remove_circle_outline, size: 20),
                  color: AppColors.red,
                  onPressed: () =>
                      setState(() => _signers.removeAt(i).dispose()),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _signers.length >= kSignersMax
                ? null
                : () => setState(() => _signers.add(TextEditingController())),
            icon: const Icon(Icons.add, size: 18),
            label: Text(
              _signers.length >= kSignersMax
                  ? 'Подписей не больше $kSignersMax'
                  : 'Добавить подпись',
            ),
          ),
        ),
      ],
    ),
  );

  Widget _sectionsCard() => AppCard(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title(
          'Разделы',
          hint: _sections.isEmpty
              ? 'Бланк без разделов — строки идут одним списком.'
              : 'Порядок разделов — порядок на бланке.',
        ),
        for (var i = 0; i < _sections.length; i++)
          Row(
            children: [
              Expanded(
                child: Text(
                  '${i + 1}. ${_sections[i]}',
                  style: const TextStyle(color: AppColors.ink),
                ),
              ),
              IconButton(
                tooltip: 'Выше',
                icon: const Icon(Icons.arrow_upward, size: 18),
                onPressed: i == 0 ? null : () => _moveSection(i, -1),
              ),
              IconButton(
                tooltip: 'Ниже',
                icon: const Icon(Icons.arrow_downward, size: 18),
                onPressed: i == _sections.length - 1
                    ? null
                    : () => _moveSection(i, 1),
              ),
              IconButton(
                tooltip: 'Переименовать раздел',
                icon: const Icon(Icons.edit_outlined, size: 18),
                onPressed: () => _renameSection(i),
              ),
              IconButton(
                tooltip: 'Убрать раздел',
                icon: const Icon(Icons.remove_circle_outline, size: 18),
                color: AppColors.red,
                onPressed: () => _removeSection(i),
              ),
            ],
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _sections.length >= kSectionsMax ? null : _addSection,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Добавить раздел'),
          ),
        ),
      ],
    ),
  );

  Widget _componentsCard() {
    final groups = <String?>[null, if (_lab) ..._sections];
    final rows = <Widget>[];
    for (final g in groups) {
      final idx = [
        for (var i = 0; i < _components.length; i++)
          if (_inGroup(_components[i], g)) i,
      ];
      if (_lab && g != null) {
        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 12, 0, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    g,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      color: AppColors.tealDark,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: _components.length >= kComponentsMax
                      ? null
                      : () => _editComponent(null, section: g),
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Строка в раздел'),
                ),
              ],
            ),
          ),
        );
        if (idx.isEmpty) {
          rows.add(
            const Text(
              'В разделе нет строк',
              style: TextStyle(fontSize: 12, color: AppColors.muted),
            ),
          );
        }
      }
      for (final i in idx) {
        rows.add(_componentRow(i));
      }
    }
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title(
            'Показатели · ${_components.length}',
            hint: _components.isEmpty
                ? 'Добавьте строки бланка в том порядке, как они напечатаны.'
                : null,
          ),
          ...rows,
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _components.length >= kComponentsMax
                  ? null
                  : () => _editComponent(null),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Добавить показатель'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _componentRow(int i) {
    final c = _components[i];
    final unit = (c.unit ?? '').trim();
    final parts = <String>[
      c.code,
      if (_lab) kValueTypeLabels[c.valueType] ?? c.valueType,
      if (unit.isNotEmpty)
        unit
      else if (_lab && !c.isOptionType)
        kUnitNotApproved,
      c.refs.isEmpty ? 'норм нет' : 'норм: ${c.refs.length}',
    ];
    final warnings = _lab ? componentWarnings(c) : const <String>[];
    final hasPrev = _hasNeighbour(i, -1);
    final hasNext = _hasNeighbour(i, 1);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.line),
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 28,
            child: Text(
              '${i + 1}',
              style: const TextStyle(color: AppColors.muted),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  c.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
                Text(
                  parts.join('  ·  '),
                  style: const TextStyle(fontSize: 12, color: AppColors.sub),
                ),
                if (_lab && (c.paperLabel ?? '').isNotEmpty)
                  Text(
                    'бумага: ${c.paperLabel}',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.muted,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                for (final w in warnings)
                  Text(
                    w,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.amber,
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Выше',
            icon: const Icon(Icons.arrow_upward, size: 18),
            onPressed: hasPrev ? () => _moveComponent(i, -1) : null,
          ),
          IconButton(
            tooltip: 'Ниже',
            icon: const Icon(Icons.arrow_downward, size: 18),
            onPressed: hasNext ? () => _moveComponent(i, 1) : null,
          ),
          IconButton(
            tooltip: 'Изменить строку',
            icon: const Icon(Icons.edit_outlined, size: 18),
            onPressed: () => _editComponent(i),
          ),
          IconButton(
            tooltip: 'Убрать строку',
            icon: const Icon(Icons.remove_circle_outline, size: 18),
            color: AppColors.red,
            onPressed: () => _removeComponent(i),
          ),
        ],
      ),
    );
  }

  /// Строка в группе [g] списка: без модуля группа одна; «без раздела»
  /// собирает и строки с разделом, которого в бланке больше нет.
  bool _inGroup(AnalysisComponent c, String? g) {
    if (!_lab) return true;
    if (g == null) return c.section == null || !_sections.contains(c.section);
    return c.section == g;
  }

  bool _hasNeighbour(int i, int delta) {
    final section = _components[i].section;
    for (var j = i + delta; j >= 0 && j < _components.length; j += delta) {
      if (!_lab || _components[j].section == section) return true;
    }
    return false;
  }
}

/// Окно названия раздела. Своё состояние, а не контроллер в вызывающем
/// методе: поле живёт и во время анимации закрытия окна, и контроллер,
/// уничтоженный сразу после `showDialog`, ронял сборку («used after being
/// disposed») — это нашёл тест редактора.
class _SectionNameDialog extends StatefulWidget {
  const _SectionNameDialog({this.initial});

  final String? initial;

  @override
  State<_SectionNameDialog> createState() => _SectionNameDialogState();
}

class _SectionNameDialogState extends State<_SectionNameDialog> {
  late final TextEditingController _c = TextEditingController(
    text: widget.initial ?? '',
  );

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.initial == null ? 'Новый раздел' : 'Переименовать раздел',
    ),
    content: TextField(
      controller: _c,
      autofocus: true,
      maxLength: kSectionNameMax,
      decoration: const InputDecoration(labelText: 'Название раздела'),
      onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_c.text.trim()),
        child: const Text('Готово'),
      ),
    ],
  );
}

// ── Строка бланка ────────────────────────────────────────────────────────────

/// Окно строки бланка (показателя панели). Возвращает показатель или `null`.
///
/// Поля, которых не видно без модуля «Лабораторный процесс», берутся из
/// [initial] как есть: правка панели «Цадмир» не стирает их.
class ComponentDialog extends StatefulWidget {
  const ComponentDialog({
    super.key,
    this.initial,
    required this.lab,
    required this.sections,
    required this.codeLocked,
    required this.otherCodes,
    this.numberCodes,
    this.defaultSection,
  });

  final AnalysisComponent? initial;
  final bool lab;
  final List<String> sections;
  final bool codeLocked;

  /// Коды ДРУГИХ строк этой панели: код не должен повторяться, а формула
  /// может ссылаться только на них.
  final Set<String> otherCodes;

  /// Коды других ЧИСЛОВЫХ строк — формула считается только по ним
  /// (`null` — не проверять).
  final Set<String>? numberCodes;
  final String? defaultSection;

  @override
  State<ComponentDialog> createState() => _ComponentDialogState();
}

class _ComponentDialogState extends State<ComponentDialog> {
  late final TextEditingController _name;
  late final TextEditingController _code;
  late final TextEditingController _unit;
  late final TextEditingController _options;
  late final TextEditingController _formula;
  late final TextEditingController _paper;
  late final TextEditingController _print;
  late int _decimals;
  late String _valueType;
  String? _section;
  late Set<String> _normal;
  late List<_RuleDraft> _rules;
  List<String> _errors = const <String>[];

  bool get _lab => widget.lab;

  @override
  void initState() {
    super.initState();
    final c = widget.initial;
    _name = TextEditingController(text: c?.name ?? '');
    _code = TextEditingController(text: c?.code ?? '');
    _unit = TextEditingController(text: c?.unit ?? '');
    _options = TextEditingController(
      text: (c?.options ?? const <String>[]).join('\n'),
    );
    _formula = TextEditingController(text: c?.formula ?? '');
    _paper = TextEditingController(text: c?.paperLabel ?? '');
    _print = TextEditingController(text: c?.printLabel ?? '');
    _decimals = c?.decimals ?? 1;
    _valueType = c?.valueType ?? kValueNumber;
    _section = c == null ? widget.defaultSection : c.section;
    if (_section != null && !widget.sections.contains(_section)) {
      _section = null;
    }
    _normal = {...?c?.normalOptions};
    _rules = [for (final r in c?.refs ?? const <RefRule>[]) _RuleDraft(r)];
  }

  @override
  void dispose() {
    for (final c in [_name, _code, _unit, _options, _formula, _paper, _print]) {
      c.dispose();
    }
    for (final r in _rules) {
      r.dispose();
    }
    super.dispose();
  }

  bool get _isOption => kOptionValueTypes.contains(_valueType);
  bool get _numeric =>
      _valueType == kValueNumber || _valueType == kValueCalculated;

  List<String> get _optionList => _options.text
      .split('\n')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  /// Ответы, из которых выбирают «нормальные» (с умолчанием «+/−»).
  List<String> get _answers =>
      (_valueType == kValuePosNeg && _optionList.isEmpty)
      ? kPosNegOptions
      : _optionList;

  void _setType(String t) => setState(() {
    _valueType = t;
    if (t == kValuePosNeg && _options.text.trim().isEmpty) {
      _options.text = kPosNegOptions.join('\n');
    }
    if (!kOptionValueTypes.contains(t)) _normal.clear();
  });

  void _submit() {
    final errors = <String>[];
    final rules = <RefRule>[];
    for (var i = 0; i < _rules.length; i++) {
      final r = _rules[i].build(numeric: _numeric, lab: _lab);
      if (r.error != null) {
        errors.add('Норма ${i + 1}: ${r.error}');
      } else {
        rules.add(r.rule!);
      }
    }
    final base = widget.initial ?? const AnalysisComponent(code: '', name: '');
    final paper = _paper.text.trim();
    final printLabel = _print.text.trim();
    final formula = _formula.text.trim();
    final unit = _unit.text.trim();
    final answers = _answers.map((a) => a.toLowerCase()).toSet();
    var c = base.copyWith(
      name: _name.text.trim(),
      code: widget.codeLocked ? base.code : _code.text.trim(),
      unit: unit,
      clearUnit: unit.isEmpty || _isOption,
      decimals: _decimals,
      refs: rules,
    );
    if (_lab) {
      c = c.copyWith(
        section: _section,
        clearSection: _section == null,
        valueType: _valueType,
        options: (_isOption || _valueType == kValueNumber)
            ? _optionList
            : const <String>[],
        normalOptions: _isOption
            ? [
                for (final n in _normal)
                  if (answers.contains(n.toLowerCase())) n,
              ]
            : const <String>[],
        formula: formula,
        clearFormula: _valueType != kValueCalculated || formula.isEmpty,
        paperLabel: paper,
        clearPaperLabel: paper.isEmpty,
        printLabel: printLabel,
        clearPrintLabel: printLabel.isEmpty,
      );
    }
    if (widget.otherCodes.contains(c.code)) {
      errors.add('Код ${c.code} уже у другой строки этой панели');
    }
    errors.addAll(
      validateComponent(
        c,
        otherCodes: widget.otherCodes,
        numberCodes: widget.numberCodes,
        sections: widget.sections,
      ),
    );
    if (errors.isNotEmpty) {
      setState(() => _errors = errors);
      return;
    }
    Navigator.of(context).pop(c);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.initial == null ? 'Новая строка бланка' : 'Строка бланка',
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Название строки',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _code,
                enabled: !widget.codeLocked,
                maxLength: kComponentCodeMax,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_]')),
                ],
                decoration: InputDecoration(
                  labelText: 'Код показателя',
                  hintText: 'TBIL',
                  isDense: true,
                  counterText: '',
                  helperText: widget.codeLocked
                      ? 'Код связывает результаты, графики и формулы — не '
                            'меняется'
                      : 'Латиница: по коду строятся графики и формулы',
                  helperMaxLines: 2,
                ),
              ),
              if (_lab) ...[
                const SizedBox(height: 10),
                DropdownButtonFormField<String?>(
                  initialValue: _section,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Раздел',
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Без раздела'),
                    ),
                    for (final s in widget.sections)
                      DropdownMenuItem<String?>(value: s, child: Text(s)),
                  ],
                  onChanged: (v) => setState(() => _section = v),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: _valueType,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Вид значения',
                    isDense: true,
                  ),
                  items: [
                    for (final t in kValueTypes)
                      DropdownMenuItem(
                        value: t,
                        child: Text(kValueTypeLabels[t] ?? t),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) _setType(v);
                  },
                ),
              ],
              if (!_isOption) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _unit,
                        decoration: InputDecoration(
                          labelText: 'Единица',
                          isDense: true,
                          helperText: _lab
                              ? 'Пусто — «$kUnitNotApproved»'
                              : 'необязательно',
                        ),
                      ),
                    ),
                    if (_numeric) ...[
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 150,
                        child: DropdownButtonFormField<int>(
                          initialValue: _decimals.clamp(0, 6),
                          decoration: const InputDecoration(
                            labelText: 'Знаков после запятой',
                            isDense: true,
                          ),
                          items: [
                            for (var d = 0; d <= 6; d++)
                              DropdownMenuItem(value: d, child: Text('$d')),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _decimals = v);
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              if (_lab && (_isOption || _valueType == kValueNumber)) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _options,
                  minLines: 2,
                  maxLines: 6,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: _isOption
                        ? 'Варианты ответа (по одному в строке)'
                        : 'Слова вместо числа (по одному в строке)',
                    helperText: _isOption
                        ? 'Без вариантов строку не выбрать — их утверждает '
                              'специалист'
                        : 'Например «отсутствует»: такое значение не вносят '
                              'нулём',
                    helperMaxLines: 2,
                    isDense: true,
                  ),
                ),
              ],
              if (_lab && _isOption && _answers.isNotEmpty) ...[
                const SizedBox(height: 10),
                const Text(
                  'Нормальные ответы (это норма: действует только после '
                  'утверждения версии)',
                  style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final a in _answers)
                      FilterChip(
                        label: Text(a),
                        selected: _normal.contains(a),
                        onSelected: (on) => setState(() {
                          if (on) {
                            _normal.add(a);
                          } else {
                            _normal.remove(a);
                          }
                        }),
                      ),
                  ],
                ),
              ],
              if (_lab && _valueType == kValueCalculated) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _formula,
                  maxLength: kComponentFormulaMax,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'Формула',
                    hintText: 'TBIL - DBIL',
                    isDense: true,
                    helperText: widget.otherCodes.isEmpty
                        ? 'В панели нет других строк — считать не из чего'
                        : 'Коды строк панели: '
                              '${(widget.otherCodes.toList()..sort()).join(', ')}',
                    helperMaxLines: 3,
                    errorText: _formula.text.trim().isEmpty
                        ? null
                        : validateLabFormula(
                            _formula.text,
                            codes: widget.otherCodes,
                            selfCode: _code.text.trim().isEmpty
                                ? null
                                : _code.text.trim(),
                            maxLength: kComponentFormulaMax,
                          ),
                    errorMaxLines: 2,
                  ),
                ),
              ],
              if (_lab) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _paper,
                  minLines: 1,
                  maxLines: 4,
                  maxLength: kComponentPaperLabelMax,
                  decoration: const InputDecoration(
                    labelText: kPaperLabelFieldLabel,
                    helperText:
                        'Не норма: бумажный бланк источником нормы не является',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _print,
                  maxLength: kComponentPrintLabelMax,
                  decoration: const InputDecoration(
                    labelText: 'Норма для печати',
                    hintText: 'М 53–97 / Ж 44–80',
                    helperText: 'Печатается только из утверждённой версии',
                    isDense: true,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              _rulesEditor(),
              if (_errors.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final e in _errors)
                  Text(
                    e,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Готово')),
      ],
    );
  }

  Widget _rulesEditor() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _lab
              ? 'Нормы (действуют только после утверждения версии)'
              : 'Нормы по полу и возрасту',
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: AppColors.sub,
          ),
        ),
        if (_rules.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              'Норм нет — флаг «вне нормы» не ставится.',
              style: TextStyle(fontSize: 12, color: AppColors.muted),
            ),
          ),
        for (var i = 0; i < _rules.length; i++) _ruleRow(i),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => setState(() => _rules.add(_RuleDraft(null))),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Добавить норму'),
          ),
        ),
      ],
    );
  }

  Widget _ruleRow(int i) {
    final r = _rules[i];
    InputDecoration dec(String label) =>
        InputDecoration(labelText: label, isDense: true);
    final numFmt = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))];
    const numKb = TextInputType.numberWithOptions(decimal: true);
    final intFmt = [FilteringTextInputFormatter.digitsOnly];
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.line),
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 120,
                child: DropdownButtonFormField<String?>(
                  initialValue: r.sex,
                  decoration: dec('Пол'),
                  items: const [
                    DropdownMenuItem<String?>(
                      value: null,
                      child: Text('любой'),
                    ),
                    DropdownMenuItem<String?>(
                      value: kSexMale,
                      child: Text('М'),
                    ),
                    DropdownMenuItem<String?>(
                      value: kSexFemale,
                      child: Text('Ж'),
                    ),
                  ],
                  onChanged: (v) => setState(() => r.sex = v),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: r.ageFrom,
                  keyboardType: TextInputType.number,
                  inputFormatters: intFmt,
                  decoration: dec('Возраст от'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: r.ageTo,
                  keyboardType: TextInputType.number,
                  inputFormatters: intFmt,
                  decoration: dec('Возраст до'),
                ),
              ),
              IconButton(
                tooltip: 'Убрать норму',
                icon: const Icon(Icons.remove_circle_outline, size: 20),
                color: AppColors.red,
                onPressed: () => setState(() => _rules.removeAt(i).dispose()),
              ),
            ],
          ),
          if (_numeric) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: r.low,
                    keyboardType: numKb,
                    inputFormatters: numFmt,
                    decoration: dec('Норма от'),
                  ),
                ),
                if (_lab)
                  _strictBox(
                    'строго',
                    r.lowStrict,
                    (v) => setState(() => r.lowStrict = v),
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: r.high,
                    keyboardType: numKb,
                    inputFormatters: numFmt,
                    decoration: dec('Норма до'),
                  ),
                ),
                if (_lab)
                  _strictBox(
                    'строго',
                    r.highStrict,
                    (v) => setState(() => r.highStrict = v),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: r.critLow,
                    keyboardType: numKb,
                    inputFormatters: numFmt,
                    decoration: dec('Критически низко, ≤'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: r.critHigh,
                    keyboardType: numKb,
                    inputFormatters: numFmt,
                    decoration: dec('Критически высоко, ≥'),
                  ),
                ),
              ],
            ),
          ],
          if (_lab) ...[
            const SizedBox(height: 8),
            TextField(
              controller: r.text,
              maxLength: kRefTextMax,
              decoration: const InputDecoration(
                labelText: 'Норма словами',
                hintText: 'Отсутствует',
                isDense: true,
                counterText: '',
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _strictBox(String label, bool value, ValueChanged<bool> onChanged) =>
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Checkbox(value: value, onChanged: (v) => onChanged(v ?? false)),
          Text(label, style: const TextStyle(fontSize: 12)),
        ],
      );
}

/// Правило нормы в форме: поля ввода плюс то, чего форма не показывает
/// (строгость и норма словами без модуля сохраняются из исходного правила).
class _RuleDraft {
  _RuleDraft(RefRule? r)
    : sex = r?.sex,
      lowStrict = r?.lowStrict ?? false,
      highStrict = r?.highStrict ?? false,
      _source = r,
      ageFrom = TextEditingController(text: r?.ageFrom?.toString() ?? ''),
      ageTo = TextEditingController(text: r?.ageTo?.toString() ?? ''),
      low = TextEditingController(text: _n(r?.low)),
      high = TextEditingController(text: _n(r?.high)),
      critLow = TextEditingController(text: _n(r?.criticalLow)),
      critHigh = TextEditingController(text: _n(r?.criticalHigh)),
      text = TextEditingController(text: r?.refText ?? '');

  final RefRule? _source;
  String? sex;
  bool lowStrict;
  bool highStrict;
  final TextEditingController ageFrom;
  final TextEditingController ageTo;
  final TextEditingController low;
  final TextEditingController high;
  final TextEditingController critLow;
  final TextEditingController critHigh;
  final TextEditingController text;

  static String _n(num? v) {
    if (v == null) return '';
    final s = v.toString();
    return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
  }

  void dispose() {
    for (final c in [ageFrom, ageTo, low, high, critLow, critHigh, text]) {
      c.dispose();
    }
  }

  /// Правило или ошибка словами. [numeric] — у строки числовое значение
  /// (иначе числовые границы не применяются и не пишутся); [lab] — видны
  /// строгость и норма словами (иначе берутся из исходного правила).
  ({RefRule? rule, String? error}) build({
    required bool numeric,
    required bool lab,
  }) {
    num? parse(TextEditingController c, String what, List<String> errs) {
      final t = c.text.trim().replaceAll(',', '.');
      if (t.isEmpty) return null;
      final v = num.tryParse(t);
      if (v == null) errs.add('«$what» — не число');
      return v;
    }

    final errs = <String>[];
    final ageFromV = parse(ageFrom, 'возраст от', errs)?.toInt();
    final ageToV = parse(ageTo, 'возраст до', errs)?.toInt();
    final lowV = numeric ? parse(low, 'норма от', errs) : null;
    final highV = numeric ? parse(high, 'норма до', errs) : null;
    final cLow = numeric ? parse(critLow, 'критически низко', errs) : null;
    final cHigh = numeric ? parse(critHigh, 'критически высоко', errs) : null;
    if (errs.isNotEmpty) return (rule: null, error: errs.join('; '));
    final refText = lab ? text.text.trim() : (_source?.refText ?? '');
    final rule = RefRule(
      sex: sex,
      ageFrom: ageFromV,
      ageTo: ageToV,
      low: lowV,
      high: highV,
      criticalLow: cLow,
      criticalHigh: cHigh,
      refText: refText.isEmpty ? null : refText,
      lowStrict:
          lowV != null && (lab ? lowStrict : (_source?.lowStrict ?? false)),
      highStrict:
          highV != null && (lab ? highStrict : (_source?.highStrict ?? false)),
    );
    final ruleErrors = validateRefRule(rule);
    if (ruleErrors.isNotEmpty) {
      return (rule: null, error: ruleErrors.join('; '));
    }
    return (rule: rule, error: null);
  }
}

/// Коды показателей, из которых считаются FIB-4 и APRI
/// (`fibrosis_index.dart`: АСТ, АЛТ, тромбоциты).
const Set<String> kFibrosisInputCodes = <String>{'AST', 'ALT', 'PLT'};

/// Текст подтверждения «убрать строку из бланка».
///
/// Для строк, из которых считаются индексы фиброза, — прямо об этом: без
/// такой строки новые записи придут без значения, и FIB-4/APRI для новых
/// пациентов перестанут считаться. Раньше подтверждение говорило только, что
/// старые результаты не изменятся, и регистратор с правом справочника мог
/// убрать «Тромбоциты» из ОАК, не узнав, что выключает индексы.
String componentRemovalMessage(String code) {
  const base =
      'Уже внесённые результаты не изменятся: значение, единица и норма '
      'хранятся в самом результате.';
  if (!kFibrosisInputCodes.contains(code.trim().toUpperCase())) return base;
  return '$base\n\nИз этого показателя считаются индексы фиброза FIB-4 и '
      'APRI: без него в новых записях их не будет — для новых пациентов '
      'индексы перестанут считаться.';
}
