import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../payments/domain/service_item.dart';
import '../domain/referral_kind.dart';
import '../domain/service_lab_link.dart';
import 'analysis_types_picker.dart';
import 'directions_logic.dart';

/// Что ввели в диалоге направления.
class DirectionDraft {
  const DirectionDraft({required this.name, this.targetModule});

  final String name;

  /// Раздел, куда ведёт направление (`kMod*`), или `null`.
  final String? targetModule;
}

/// Что ввели в диалоге услуги.
class ServiceDraft {
  const ServiceDraft({
    required this.name,
    required this.price,
    this.category,
    this.referral,
    this.kind,
    this.analysisTypeIds,
    this.priceFixed = true,
  });

  final String name;

  /// Цена, сом; всегда > 0 — диалог иначе не сохраняет. У услуги с
  /// нефиксированной ценой ([priceFixed] = false) — подсказка, которую
  /// Регистратура подставляет в поле суммы.
  final num price;

  /// Выключатель «Фиксированная цена» ([ServiceItem.priceFixed]).
  final bool priceFixed;
  final String? category;

  /// Ключ направления; `null` — только у старой услуги, которую оставили
  /// «без направления».
  final String? referral;

  /// Вид услуги ([kServiceKinds]); `null` — не выбран (поле не пишется и
  /// у существующей услуги не трогается).
  final String? kind;

  /// Виды анализов услуги (фаза 3 «Ибн Сина»): `null` — связь НЕ трогается
  /// (клиника без «Лабораторного процесса», справочник не загрузился,
  /// связь не меняли); список — записать как есть, пустой — снять связь.
  final List<String>? analysisTypeIds;
}

/// Диалог «Новое направление» / «Направление». Сохраняет через [onSave] и
/// закрывается с `true`; при ошибке остаётся открытым и пишет её словами —
/// набранное не теряется.
Future<bool?> showDirectionDialog(
  BuildContext context, {
  ReferralKind? existing,
  required Iterable<ReferralKind> all,
  required Future<void> Function(DirectionDraft draft) onSave,
}) => showDialog<bool>(
  context: context,
  builder: (_) =>
      _DirectionDialog(existing: existing, all: all.toList(), onSave: onSave),
);

class _DirectionDialog extends StatefulWidget {
  const _DirectionDialog({
    required this.existing,
    required this.all,
    required this.onSave,
  });

  final ReferralKind? existing;
  final List<ReferralKind> all;
  final Future<void> Function(DirectionDraft draft) onSave;

  @override
  State<_DirectionDialog> createState() => _DirectionDialogState();
}

class _DirectionDialogState extends State<_DirectionDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late String? _target = widget.existing?.targetModule;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  String? _validateName(String? v) {
    final base = validateReferralName(v);
    if (base != null) return base;
    final clean = v!.trim().toLowerCase();
    // Два направления с одним названием в выпадашке Регистратуры неотличимы.
    // Скрытые тоже считаются: вернуть скрытое — «Показать», а не дубль.
    final dup = widget.all.any(
      (k) =>
          k.key != widget.existing?.key && k.name.trim().toLowerCase() == clean,
    );
    return dup ? 'Такое направление уже есть' : null;
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(
        DirectionDraft(name: _name.text.trim(), targetModule: _target),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Только «Фиброскан» (решение владельца). Раздел, уже записанный у
    // направления другим путём, остаётся в списке — иначе правка названия
    // молча сняла бы его.
    final targets = <String, String>{
      ...kDirectionTargetChoices,
      if (_target != null && !kDirectionTargetChoices.containsKey(_target))
        _target!: directionTargetLabel(_target!),
    };
    return AlertDialog(
      title: Text(
        widget.existing == null ? 'Новое направление' : 'Направление',
      ),
      content: SizedBox(
        width: 380,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _name,
                  autofocus: true,
                  textCapitalization: TextCapitalization.sentences,
                  maxLength: kReferralNameMax,
                  decoration: const InputDecoration(
                    labelText: 'Название',
                    isDense: true,
                    counterText: '',
                  ),
                  validator: _validateName,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: _target,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Ведёт в раздел (необязательно)',
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('— нет своего раздела —'),
                    ),
                    for (final e in targets.entries)
                      DropdownMenuItem<String?>(
                        value: e.key,
                        child: Text(e.value),
                      ),
                  ],
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _target = v),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Раздел — экран, куда после оплаты можно сразу перейти с '
                  'пациентом. Пока модуль раздела у клиники выключен, '
                  'направление в Регистратуре не предлагается.',
                  style: TextStyle(fontSize: 12, color: AppColors.sub),
                ),
                if (widget.existing != null) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'Новое название появится в новых записях. Уже '
                    'записанные приёмы хранят название на день записи.',
                    style: TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _error!,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.red,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: _actions(context, _saving, _save),
    );
  }
}

/// Ошибка названия услуги или `null`. Предел — тот же, что в правилах
/// ([kServiceNameMax]): сверх него сервер ответил бы «недостаточно прав».
String? validateServiceName(String? v) {
  final n = v?.trim() ?? '';
  if (n.isEmpty) return 'Обязательное поле';
  if (n.length > kServiceNameMax) return 'Не длиннее $kServiceNameMax символов';
  return null;
}

/// Подсказка выключенной «Фиксированной цены» — одна на диалог и тесты.
const String kServicePriceVariableHint =
    'Цена меняется — регистратор вводит сумму при записи (например, '
    'фиброскан). Цена в прайсе подставляется как подсказка.';

/// Ошибка цены услуги или `null`: число > 0 и меньше [kServicePriceLimit]
/// (как в правилах). Запятая — как точка.
String? validateServicePrice(String? v) {
  final n = num.tryParse((v ?? '').trim().replaceAll(',', '.'));
  if (n == null || !n.isFinite || n <= 0) return 'Введите цену больше нуля';
  if (n >= kServicePriceLimit) {
    return 'Цена должна быть меньше ${formatMoney(kServicePriceLimit.toString())}';
  }
  return null;
}

/// Диалог услуги: название, цена и выключатель «Фиксированная цена»,
/// категория, направление.
///
/// [presetReferral] — направление новой услуги (кнопка «Добавить услугу» в
/// карточке направления). [requireDirection] — режим «Перенести в
/// направление» для услуги без направления: пункта «Без направления» нет.
///
/// [labLink] — связь с видами анализов (только клиника с «Лабораторным
/// процессом», фаза 3 «Ибн Сина»); `null` — поля нет вовсе, и связь услуги
/// не трогается: у «Цадмир» диалог ровно прежний.
Future<bool?> showServiceDialog(
  BuildContext context, {
  ServiceItem? existing,
  String? presetReferral,
  bool requireDirection = false,
  required List<ReferralKind> kinds,
  ServiceLabLinkSource? labLink,
  required Future<void> Function(ServiceDraft draft) onSave,
}) => showDialog<bool>(
  context: context,
  builder: (_) => _ServiceDialog(
    existing: existing,
    presetReferral: presetReferral,
    requireDirection: requireDirection,
    kinds: kinds,
    labLink: labLink,
    onSave: onSave,
  ),
);

/// Справочник видов анализов для связи услуги: загруженный список ИЛИ
/// причина, по которой его нет («не загрузился»). Без списка связь не
/// меняется — и диалог говорит почему, а не прячет поле.
class ServiceLabLinkSource {
  const ServiceLabLinkSource.loaded(List<AnalysisType> this.types)
    : problem = null;
  const ServiceLabLinkSource.unavailable(String this.problem) : types = null;

  final List<AnalysisType>? types;
  final String? problem;
}

class _ServiceDialog extends StatefulWidget {
  const _ServiceDialog({
    required this.existing,
    required this.presetReferral,
    required this.requireDirection,
    required this.kinds,
    required this.labLink,
    required this.onSave,
  });

  final ServiceItem? existing;
  final String? presetReferral;
  final bool requireDirection;
  final List<ReferralKind> kinds;
  final ServiceLabLinkSource? labLink;
  final Future<void> Function(ServiceDraft draft) onSave;

  @override
  State<_ServiceDialog> createState() => _ServiceDialogState();
}

class _ServiceDialogState extends State<_ServiceDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  // Цены нет — поле пустое, а не «0»: ноль выглядел бы заданной ценой.
  late final TextEditingController _price = TextEditingController(
    text: widget.existing?.price == null
        ? ''
        : servicePriceInput(widget.existing!.price!),
  );
  late final TextEditingController _category = TextEditingController(
    text: widget.existing?.category ?? '',
  );
  late String? _referral = _initialReferral();
  late String? _kind = widget.existing?.kind;

  /// «Фиксированная цена»: у новой услуги — да (как у всех до выключателя).
  late bool _priceFixed = widget.existing?.priceFixed ?? true;
  bool _saving = false;
  String? _error;

  /// Виды анализов услуги в диалоге и были ли они изменены.
  late List<String> _types = [...?widget.existing?.analysisTypeIds];
  bool _typesTouched = false;

  /// Что уйдёт в [ServiceDraft.analysisTypeIds] (см. там же).
  ///
  /// Связь бывает только у услуги вида «Анализ»: услугу, переведённую в
  /// другой вид, связь бы не отпускала — регистрация консультации создавала
  /// бы назначения в лабораторию. Поэтому смена вида снимает связь (диалог
  /// говорит об этом заранее).
  ///
  /// Снятие связи при смене вида справочника видов не требует: раньше при
  /// непрочитанном справочнике связь оставалась, и «консультация» после
  /// смены вида создавала назначения в лабораторию (интеграция фазы 3).
  List<String>? _draftTypes() {
    final link = widget.labLink;
    if (link == null) return null;
    final saved = widget.existing?.analysisTypeIds ?? const <String>[];
    if (_kind != kServiceKindAnalysis) {
      return saved.isEmpty ? null : const <String>[];
    }
    if (link.types == null) return null;
    if (!_typesTouched) return null;
    return List<String>.of(_types);
  }

  bool get _isNew => widget.existing == null;

  /// «Вид услуги»: анализ, консультация, процедура, другое.
  ///
  /// Необязательный: услуги «Цадмир» заведены без вида и продаются как
  /// раньше. «Не указан» предлагается, только пока вид не выбран, — снять
  /// записанный вид этим диалогом нельзя (репозиторий не стирает `kind`),
  /// и пункт, который ничего не сделает, хуже его отсутствия. Вид, которого
  /// эта сборка не знает, показан как записан — правка цены его не сменит.
  Widget _kindField() {
    final saved = widget.existing?.kind;
    final unknown = saved != null && !kServiceKinds.containsKey(saved);
    return DropdownButtonFormField<String?>(
      initialValue: _kind,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Вид услуги',
        helperText: 'Анализ — услуга лаборатории',
        isDense: true,
      ),
      items: [
        if (saved == null)
          const DropdownMenuItem<String?>(
            value: null,
            child: Text('— не указан —'),
          ),
        for (final e in kServiceKinds.entries)
          DropdownMenuItem<String?>(value: e.key, child: Text(e.value)),
        if (unknown)
          DropdownMenuItem<String?>(
            value: saved,
            child: Text(serviceKindLabel(saved)),
          ),
      ],
      onChanged: _saving ? null : (v) => setState(() => _kind = v),
    );
  }

  /// Связь с видами анализов (только клиника с «Лабораторным процессом»).
  Widget _labLinkField(ServiceLabLinkSource link) {
    const style = TextStyle(fontSize: 12, color: AppColors.sub);
    final types = link.types;
    final saved = widget.existing?.analysisTypeIds ?? const <String>[];
    // Смена вида снимает связь и без справочника — см. [_draftTypes],
    // поэтому пометка о виде — раньше пометки о справочнике.
    if (_kind != kServiceKindAnalysis) {
      return Text(
        saved.isEmpty
            ? 'Назначения в лабораторию создаёт только услуга вида «Анализ».'
            : 'Связь с видами анализов (${saved.length}) будет снята: она '
                  'бывает только у услуги вида «Анализ».',
        key: const Key('service-lab-link-kind-note'),
        style: saved.isEmpty
            ? style
            : const TextStyle(fontSize: 12, color: AppColors.amber),
      );
    }
    if (types == null) {
      return Text(
        'Виды анализов: ${link.problem} Связь услуги с видами анализов '
        'сейчас не меняется${saved.isEmpty ? '' : ' (связано видов: ${saved.length})'}.',
        key: const Key('service-lab-link-unavailable'),
        style: const TextStyle(fontSize: 12, color: AppColors.amber),
      );
    }
    final byId = {for (final t in types) t.id: t};
    return Column(
      key: const Key('service-lab-link'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Виды анализов (назначения в лабораторию)',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        if (_types.isEmpty)
          const Text(
            'Не выбраны: $kServiceNoLabLinkNote.',
            style: TextStyle(fontSize: 12, color: AppColors.amber),
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final id in _types)
                InputChip(
                  label: Text(linkedTypeLabel(id, byId)),
                  onDeleted: _saving
                      ? null
                      : () => setState(() {
                          _types = [..._types]..remove(id);
                          _typesTouched = true;
                        }),
                ),
            ],
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('service-lab-link-pick'),
            onPressed: _saving
                ? null
                : () async {
                    final picked = await pickServiceAnalysisTypes(
                      context,
                      all: types,
                      selected: _types,
                    );
                    if (picked == null || !mounted) return;
                    setState(() {
                      _types = picked;
                      _typesTouched = true;
                    });
                  },
            icon: const Icon(Icons.science_outlined, size: 18),
            label: const Text('Выбрать виды анализов'),
          ),
        ),
        Text(
          'По одному назначению на вид и на единицу количества — при '
          'регистрации посещения.',
          style: style,
        ),
      ],
    );
  }

  bool _known(String? key) => widget.kinds.any((k) => k.key == key);

  /// Перенос услуги, чей ключ в справочнике не найден, начинается с пустого
  /// выбора: «перенести» в несуществующее направление нельзя.
  String? _initialReferral() {
    final r = widget.presetReferral ?? widget.existing?.referral;
    if (widget.requireDirection && !_known(r)) return null;
    return r;
  }

  /// «Без направления» предлагается только старой услуге при обычной
  /// правке: новая услуга обязана принадлежать направлению. Снять привязку
  /// у услуги с направлением нельзя (репозиторий не стирает `referral`):
  /// Регистратура показала бы её группой «Без направления» при ЛЮБОМ
  /// направлении, то есть услуга фиброскана всплыла бы у вакцинации.
  bool get _offerNone =>
      !_isNew && !widget.requireDirection && widget.existing!.referral == null;

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    _category.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final cat = _category.text.trim();
      await widget.onSave(
        ServiceDraft(
          name: _name.text.trim(),
          price: num.parse(_price.text.trim().replaceAll(',', '.')),
          category: cat.isEmpty ? null : cat,
          referral: _referral,
          kind: _kind,
          analysisTypeIds: _draftTypes(),
          priceFixed: _priceFixed,
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = _referral;
    final title = _isNew
        ? 'Новая услуга'
        : widget.requireDirection
        ? 'Перенести в направление'
        : 'Услуга';
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 380,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String?>(
                  initialValue: current,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Направление',
                    isDense: true,
                  ),
                  items: [
                    if (_offerNone)
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Без направления'),
                      ),
                    for (final k in widget.kinds)
                      DropdownMenuItem<String?>(
                        value: k.key,
                        child: Text(
                          k.active ? k.name : '${k.name} (скрыто)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    // Ключ, которого в справочнике нет: показываем как есть
                    // (подписью, не слагом), чтобы правка цены не сменила
                    // направление молча.
                    if (current != null &&
                        !_known(current) &&
                        !widget.requireDirection)
                      DropdownMenuItem<String?>(
                        value: current,
                        child: Text(referralLabel(current, widget.kinds)),
                      ),
                  ],
                  validator: (v) {
                    if (v == null && !_offerNone) return 'Выберите направление';
                    if (widget.requireDirection && !_known(v)) {
                      return 'Выберите направление';
                    }
                    return null;
                  },
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _referral = v),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _name,
                  autofocus: _isNew,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Название',
                    isDense: true,
                  ),
                  validator: validateServiceName,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _price,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                  ],
                  decoration: InputDecoration(
                    labelText: _priceFixed
                        ? 'Цена, сом'
                        : 'Цена в прайсе (подсказка), сом',
                    helperText: _priceFixed
                        ? 'Фиксированная: в Регистратуре её не правят'
                        : null,
                    isDense: true,
                  ),
                  validator: validateServicePrice,
                ),
                // Рядом с ценой: выключатель о ней же. Цена в прайсе
                // обязательна и при свободной цене — правила требуют её у
                // каждой услуги, а регистратору она нужна как подсказка.
                SwitchListTile(
                  key: const Key('service-price-fixed'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Фиксированная цена'),
                  subtitle: Text(
                    _priceFixed
                        ? 'Регистратура берёт цену из прайса.'
                        : kServicePriceVariableHint,
                    key: const Key('service-price-fixed-hint'),
                    style: TextStyle(
                      fontSize: 12,
                      color: _priceFixed ? AppColors.sub : AppColors.amber,
                    ),
                  ),
                  value: _priceFixed,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _priceFixed = v),
                ),
                // «Перенести в направление» — про направление: вид услуги
                // правят обычной правкой, а не переносом.
                if (!widget.requireDirection) ...[
                  const SizedBox(height: 12),
                  _kindField(),
                  if (widget.labLink != null) ...[
                    const SizedBox(height: 12),
                    _labLinkField(widget.labLink!),
                  ],
                ],
                const SizedBox(height: 12),
                TextFormField(
                  controller: _category,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Категория (необязательно)',
                    isDense: true,
                  ),
                ),
                if (!_isNew) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'Новая цена — для новых записей. Оплаченные и уже '
                    'записанные приёмы хранят цену на день записи.',
                    style: TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _error!,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.red,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: _actions(context, _saving, _save),
    );
  }
}

List<Widget> _actions(
  BuildContext context,
  bool saving,
  Future<void> Function() save,
) => [
  TextButton(
    onPressed: saving ? null : () => Navigator.pop(context, false),
    child: const Text('Отмена'),
  ),
  FilledButton(
    onPressed: saving ? null : save,
    child: saving
        ? const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Text('Сохранить'),
  ),
];
