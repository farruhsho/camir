import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../payments/domain/service_item.dart';
import '../domain/referral_kind.dart';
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
  });

  final String name;

  /// Цена, сом; всегда > 0 — диалог иначе не сохраняет.
  final num price;
  final String? category;

  /// Ключ направления; `null` — только у старой услуги, которую оставили
  /// «без направления».
  final String? referral;

  /// Вид услуги ([kServiceKinds]); `null` — не выбран (поле не пишется и
  /// у существующей услуги не трогается).
  final String? kind;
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

/// Диалог услуги: название, фиксированная цена, категория, направление.
///
/// [presetReferral] — направление новой услуги (кнопка «Добавить услугу» в
/// карточке направления). [requireDirection] — режим «Перенести в
/// направление» для услуги без направления: пункта «Без направления» нет.
Future<bool?> showServiceDialog(
  BuildContext context, {
  ServiceItem? existing,
  String? presetReferral,
  bool requireDirection = false,
  required List<ReferralKind> kinds,
  required Future<void> Function(ServiceDraft draft) onSave,
}) => showDialog<bool>(
  context: context,
  builder: (_) => _ServiceDialog(
    existing: existing,
    presetReferral: presetReferral,
    requireDirection: requireDirection,
    kinds: kinds,
    onSave: onSave,
  ),
);

class _ServiceDialog extends StatefulWidget {
  const _ServiceDialog({
    required this.existing,
    required this.presetReferral,
    required this.requireDirection,
    required this.kinds,
    required this.onSave,
  });

  final ServiceItem? existing;
  final String? presetReferral;
  final bool requireDirection;
  final List<ReferralKind> kinds;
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
        : _trimZeros(widget.existing!.price!),
  );
  late final TextEditingController _category = TextEditingController(
    text: widget.existing?.category ?? '',
  );
  late String? _referral = _initialReferral();
  late String? _kind = widget.existing?.kind;
  bool _saving = false;
  String? _error;

  static String _trimZeros(num v) {
    final s = v.toString();
    return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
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
                  decoration: const InputDecoration(
                    labelText: 'Цена, сом',
                    helperText: 'Фиксированная: в Регистратуре её не правят',
                    isDense: true,
                  ),
                  validator: validateServicePrice,
                ),
                // «Перенести в направление» — про направление: вид услуги
                // правят обычной правкой, а не переносом.
                if (!widget.requireDirection) ...[
                  const SizedBox(height: 12),
                  _kindField(),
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
