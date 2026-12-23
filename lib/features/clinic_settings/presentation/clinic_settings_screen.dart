import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/navigation/leave_guard.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/facsimile_picker.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../clinics/domain/clinic.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../data/clinic_settings_repository.dart';
import '../domain/clinic_settings.dart';
import 'platform_med_access_card.dart';

/// Кто может открыть «Настройки клиники»: супер-админ клиники (своей —
/// другой у него в сессии не бывает), владелец платформы (для клиники, в
/// которой он сейчас) и с фазы 5д — держатель права на настройки клиники
/// (`settings.manage`, своя клиника). Те же, кого
/// пускают правила (`clinicSettingsWriter` и ветка `settings.manage`).
/// Для супера `can` истинно всегда.
bool clinicSettingsAllowed(AuthUser? user) =>
    user != null &&
    (user.isSuperuser || user.isPlatformAdmin || user.can('settings.manage'));

/// «Двойную проверку» меняют только супер-админ и владелец платформы:
/// ветка `settings.manage` в правилах `four_eyes` не пишет (ТЗ 4.5, 5д).
bool fourEyesEditable(AuthUser? user) =>
    user != null && (user.isSuperuser || user.isPlatformAdmin);

/// Честная подпись под закрытым переключателем у держателя settings.manage.
const String kFourEyesSuperOnlyNote =
    'Меняет только супер-админ клиники или владелец платформы.';

/// Подпись «двойной проверки» — одна на экран и тесты.
const String kFourEyesLabel =
    'Двойная проверка результатов (утверждает не тот, кто вносил)';

/// Пояснение у клиники БЕЗ «Лабораторного процесса»: статусов результата у
/// неё нет, утверждать нечего — настройка только хранится.
const String kFourEyesNote =
    'Действует только с модулем «Лабораторный процесс» (проверка и '
    'утверждение результатов). У этой клиники его нет — на работу не '
    'влияет.';

/// Пояснение у клиники С «Лабораторным процессом» (фаза 3, контракт P3):
/// настройка действует, и её держат правила базы, а не только экран.
const String kFourEyesNoteLab =
    'Действует: результат утверждает не тот, кто его вносил. Проверяют это '
    'и правила базы — свой результат не утвердить и в обход экрана.';

/// У лаборатории значение не сохранено — действует умолчание «включено»
/// (решение владельца 2). Сказано словами: выключенный переключатель на
/// месте включённой проверки был бы неправдой о том, как работает клиника.
const String kFourEyesDefaultOnNote =
    'Не задано — у клиники с «Лабораторным процессом» по умолчанию '
    'ВКЛЮЧЕНО. Запишется, только если переключить.';

/// Что показывает переключатель «четырёх глаз»: сохранённое или тронутое
/// значение — как есть ([explicitValue]); не задано — умолчание: у клиники
/// с «Лабораторным процессом» ([labWorkflow]) — включено (так и решают
/// правила: `four_eyes ?? true`), у остальных — выключено (статусов нет).
bool fourEyesShown({required bool labWorkflow, required bool? explicitValue}) =>
    explicitValue ?? labWorkflow;

/// Пока грузятся настройки именно этой клиники.
const String kClinicSettingsLoadingText = 'Загружаются настройки этой клиники…';

/// Подсказка под пустым полем, у которого на бланке есть запасное значение
/// из реестра клиник, — или пустая, когда запасного нет.
///
/// ЗАЧЕМ. Бланк печатает поле настроек, а если его нет — то же поле
/// документа клиники (`pdfBrandFor`). Стёртый в настройках адрес поэтому
/// не исчезает с бланка, если он заведён в «Клиниках», — и супер-админ,
/// не зная этого, думал бы, что стёр его. Подсказка говорит, что именно
/// напечатается.
String clinicSettingsFallbackHint(String? fallback) {
  final f = fallback?.trim() ?? '';
  return f.isEmpty
      ? 'Пусто — на бланке не печатается'
      : 'Пусто — на бланке будет «$f» из реестра клиник';
}

/// «Настройки клиники» — реквизиты, логотип и параметры бланков ЭТОЙ
/// клиники (docs/ibn_sina/PLAN.md §2.3).
///
/// Всё, что здесь сохранено, печатается на чеках и бланках клиники (через
/// `PdfBrand`). Пределы полей — те же, что в правилах: длинный адрес или
/// большой логотип форма отклоняет словами, а не сервер — «Недостаточно
/// прав».
class ClinicSettingsScreen extends ConsumerWidget {
  const ClinicSettingsScreen({super.key});

  static const String _title = 'Настройки клиники';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    if (!clinicSettingsAllowed(user)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text(_title)),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Настройки клиники ведут супер-админ клиники, сотрудник с '
              'правом на настройки клиники (его выдаёт супер-админ) или '
              'владелец платформы.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }
    final clinicId = ClinicScope.current;
    if (clinicId == null || clinicId.isEmpty) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text(_title)),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Клиника не выбрана — выберите её в «Клиники».',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }
    final settings = ref.watch(clinicSettingsProvider);
    final clinic = ref.watch(currentClinicProvider).valueOrNull;
    // Пока настройки ЭТОЙ клиники не пришли — крутилка, не форма. После
    // входа или смены клиники подписка пересоздаётся, и `when` отдаёт
    // прежнее значение (прежней клиники) как данные: форма на нём открылась
    // бы пустой, сказала бы «ещё не сохранялись», а сохранение пустых полей
    // стёрло бы настоящие реквизиты.
    final saved = settings.valueOrNull;
    final stale =
        settings.isLoading || (saved != null && saved.clinicId != clinicId);
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(title: const Text(_title)),
      body: SafeArea(
        child: settings.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          // Не загрузились — это не «настроек нет»: форма с пустыми полями
          // предложила бы сохранить пустое поверх настоящего.
          error: (e, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Настройки не загрузились: ${friendlyError(e)} Это не '
                    'значит, что их нет.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () => ref.invalidate(clinicSettingsProvider),
                    child: const Text('Повторить'),
                  ),
                ],
              ),
            ),
          ),
          data: (_) => stale
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 12),
                      Text(
                        kClinicSettingsLoadingText,
                        style: TextStyle(color: AppColors.sub),
                      ),
                    ],
                  ),
                )
              : _SettingsForm(
                  // Новая форма на смену клиники: иначе поля держали бы
                  // прежнюю.
                  key: ValueKey<String>('settings-$clinicId'),
                  clinicId: clinicId,
                  saved: saved,
                  clinic: (clinic != null && clinic.id == clinicId)
                      ? clinic
                      : null,
                ),
        ),
      ),
    );
  }
}

class _SettingsForm extends ConsumerStatefulWidget {
  const _SettingsForm({
    super.key,
    required this.clinicId,
    required this.saved,
    required this.clinic,
  });

  final String clinicId;

  /// Сохранённые настройки; `null` — ещё не сохранялись.
  final ClinicSettings? saved;

  /// Документ клиники — запасные значения бланка; `null` — не загружен.
  final Clinic? clinic;

  @override
  ConsumerState<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends ConsumerState<_SettingsForm> {
  final _formKey = GlobalKey<FormState>();
  late final Map<String, TextEditingController> _text = {
    for (final key in <String>[
      'legal_name',
      'inn',
      'license_no',
      'address',
      'email',
      'head_name',
      'director_name',
      'lab_name',
      'short_code',
      'receipt_footer',
    ])
      key: TextEditingController(
        text: (widget.saved?.fields[key] as String?) ?? '',
      ),
  };
  late final List<TextEditingController> _phones = [
    for (final p in widget.saved?.phones ?? const <String>[])
      TextEditingController(text: p),
  ];
  late String? _logo = widget.saved?.logoPng;

  /// Настройки, с которых начата правка: с ними сравнивается черновик и
  /// их же репозиторий сверяет с сервером перед записью
  /// ([ClinicSettingsStaleException]).
  ClinicSettings? _base;

  /// «Четыре глаза» без сохранённого значения показаны выключенными и НЕ
  /// пишутся, пока переключатель не тронут. Иначе первое же сохранение
  /// реквизитов любой клиники (и «Цадмир») записало бы решение, которое
  /// владелец принял только для «Ибн Сина» (PLAN, решение 2), — у неё
  /// администратор включает его сам.
  late bool _fourEyes = widget.saved?.fourEyes ?? false;

  /// Переключатель трогали.
  bool _fourEyesTouched = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Явно здесь, не `late`: первое чтение могло бы случиться уже в
    // didUpdateWidget — и «начало правки» взялось бы из НОВЫХ настроек.
    _base = widget.saved;
    if (_phones.isEmpty) _phones.add(TextEditingController());
    LeaveGuards.add(_canLeave);
  }

  @override
  void dispose() {
    LeaveGuards.remove(_canLeave);
    for (final c in _text.values) {
      c.dispose();
    }
    for (final c in _phones) {
      c.dispose();
    }
    super.dispose();
  }

  /// Пришли другие настройки (сохранили в другой вкладке, или документ
  /// появился, пока форма была открыта на пустых): форма без правок
  /// показывает новые; с правками — держит их, а запись откажет словами.
  @override
  void didUpdateWidget(covariant _SettingsForm old) {
    super.didUpdateWidget(old);
    final now = widget.saved;
    final base = _base;
    final differs = now == null
        ? false
        : base == null
        ? clinicSettingsChanges(null, now).isNotEmpty
        : clinicSettingsChanges(base, now).isNotEmpty;
    if (!differs || _dirty || _saving) return;
    _load(now);
  }

  void _load(ClinicSettings s) {
    for (final e in _text.entries) {
      e.value.text = (s.fields[e.key] as String?) ?? '';
    }
    for (final c in _phones) {
      c.dispose();
    }
    _phones
      ..clear()
      ..addAll([for (final p in s.phones) TextEditingController(text: p)]);
    if (_phones.isEmpty) _phones.add(TextEditingController());
    _logo = s.logoPng;
    _fourEyes = s.fourEyes ?? false;
    _fourEyesTouched = false;
    _base = s;
  }

  /// Черновик формы.
  ClinicSettings _draft() {
    String? v(String key) {
      final s = _text[key]!.text.trim();
      return s.isEmpty ? null : s;
    }

    return ClinicSettings(
      clinicId: widget.clinicId,
      legalName: v('legal_name'),
      inn: v('inn'),
      licenseNo: v('license_no'),
      address: v('address'),
      phones: <String>[
        for (final c in _phones)
          if (c.text.trim().isNotEmpty) c.text.trim(),
      ],
      email: v('email'),
      logoPng: _logo,
      headName: v('head_name'),
      directorName: v('director_name'),
      labName: v('lab_name'),
      shortCode: v('short_code'),
      fourEyes: (_base?.fourEyes != null || _fourEyesTouched)
          ? _fourEyes
          : null,
      receiptFooter: v('receipt_footer'),
    );
  }

  bool get _dirty => clinicSettingsChanges(_base, _draft()).isNotEmpty;

  Future<bool> _canLeave() async {
    if (!_dirty || _saving) return true;
    return confirmDialog(
      context,
      title: 'Уйти без сохранения?',
      message: 'Изменения настроек клиники не сохранены и пропадут.',
      confirmLabel: 'Уйти',
      danger: true,
    );
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final draft = _draft();
    final errors = validateClinicSettings(draft);
    if (errors.isNotEmpty) {
      setState(() => _error = errors.values.first);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final changes = await ref
          .read(clinicSettingsRepositoryProvider)
          .save(draft, base: _base);
      if (!mounted) return;
      // На сервере теперь ровно черновик: от него и считаются новые правки.
      _base = draft;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            changes.isEmpty
                ? 'Изменений нет — ничего не записано'
                : 'Настройки клиники сохранены: печать возьмёт их со '
                      'следующего бланка',
          ),
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = widget.saved;
    final clinic = widget.clinic;
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _intro(saved, clinic),
                  const SizedBox(height: 12),
                  // Фаза 5ж: разрешение владельцу платформы на медданные —
                  // своей записью с журналом, не через «Сохранить».
                  PlatformMedAccessCard(clinicId: widget.clinicId),
                  const SizedBox(height: 12),
                  _section('Реквизиты', [
                    _field('legal_name', 'Юридическое лицо', hint: 'ОсОО «…»'),
                    _field(
                      'inn',
                      'ИНН',
                      digitsOnly: true,
                      validator: validateClinicInn,
                    ),
                    _field(
                      'license_no',
                      'Номер лицензии',
                      fallback: clinic?.licenseNo,
                    ),
                    _field('address', 'Адрес', fallback: clinic?.address),
                  ]),
                  _section('Контакты', [
                    ..._phoneFields(clinic?.phone),
                    _field('email', 'E-mail клиники'),
                  ]),
                  _section('Логотип', [
                    FacsimilePicker(
                      label: 'Логотип на чеках и бланках',
                      hint:
                          'PNG или JPG, лучше квадратный, до '
                          '${kClinicLogoMaxBase64 * 3 ~/ 4 ~/ 1024} КБ. Пусто — '
                          'бланк печатается без логотипа.',
                      value: _logo,
                      previewHeight: 72,
                      maxBase64: kClinicLogoMaxBase64,
                      sizeAdvice: 'уменьшите картинку до ~400×400',
                      onChanged: _saving
                          ? (_) {}
                          : (v) => setState(() => _logo = v),
                    ),
                  ]),
                  _section('Подписи и бланки', [
                    _field('head_name', 'Руководитель клиники'),
                    _field('director_name', 'Директор (подвал бланка)'),
                    _field(
                      'lab_name',
                      'Лаборатория',
                      hint: 'строка «Лаборатория: …» на бланке анализа',
                    ),
                    _field(
                      'short_code',
                      'Короткий код клиники',
                      hint: 'для QR и кода пробирки, например ZMIR',
                      upper: true,
                      validator: validateClinicShortCode,
                    ),
                    _fourEyesSwitch(),
                  ]),
                  _section('Чек', [
                    _field(
                      'receipt_footer',
                      'Строка внизу чека',
                      hint: 'например «Спасибо, что выбрали нас»',
                      maxLines: 3,
                    ),
                  ]),
                  if (_error != null) ...[
                    const SizedBox(height: 4),
                    Text(_error!, style: const TextStyle(color: AppColors.red)),
                  ],
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.icon(
                      onPressed: _saving ? null : _save,
                      icon: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.check),
                      label: const Text('Сохранить'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// «Двойная проверка результатов».
  ///
  /// У клиники с «Лабораторным процессом» без сохранённого значения
  /// переключатель стоит ВКЛЮЧЁННЫМ — так работают правила (`four_eyes ??
  /// true`, решение владельца 2), и выключенный переключатель на месте
  /// действующей проверки был бы неправдой. Записывается значение только
  /// после того, как переключатель тронули (как и раньше): первое же
  /// сохранение реквизитов не должно записывать решение за администратора.
  /// У «Цадмир» (модуля нет) — всё как было: не задано — выключено.
  Widget _fourEyesSwitch() {
    final labOn = ref.watch(labWorkflowOnProvider);
    final explicit = _base?.fourEyes != null || _fourEyesTouched;
    final value = fourEyesShown(
      labWorkflow: labOn,
      explicitValue: explicit ? _fourEyes : null,
    );
    final note = labOn ? kFourEyesNoteLab : kFourEyesNote;
    final editable = fourEyesEditable(ref.watch(authControllerProvider).user);
    final shown = explicit
        ? note
        : labOn
        ? '$note $kFourEyesDefaultOnNote'
        : '$note Не задано — запишется, только если переключить.';
    return SwitchListTile(
      key: const ValueKey('four_eyes_switch'),
      value: value,
      contentPadding: EdgeInsets.zero,
      title: const Text(kFourEyesLabel),
      subtitle: Text(editable ? shown : '$shown $kFourEyesSuperOnlyNote'),
      onChanged: _saving || !editable
          ? null
          : (v) => setState(() {
              _fourEyes = v;
              _fourEyesTouched = true;
            }),
    );
  }

  Widget _intro(ClinicSettings? saved, Clinic? clinic) {
    final name = clinic?.name.trim() ?? '';
    final who = name.isEmpty ? 'этой клиники' : 'клиники «$name»';
    final updated = saved?.updatedAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Реквизиты и логотип $who печатаются на её чеках и бланках. '
          'Другие клиники их не видят и не печатают.',
          style: const TextStyle(fontSize: 13, color: AppColors.sub),
        ),
        const SizedBox(height: 6),
        if (saved == null)
          const StatusBadge(
            'Настройки ещё не сохранялись — бланки печатают то, что '
            'заведено в «Клиники»',
            kind: BadgeKind.warning,
          )
        else if (updated != null)
          Text(
            'Изменено: ${_dmyHm(updated)}',
            style: const TextStyle(fontSize: 12, color: AppColors.sub),
          ),
      ],
    );
  }

  Widget _section(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 8),
          for (final c in children)
            Padding(padding: const EdgeInsets.only(bottom: 10), child: c),
        ],
      ),
    ),
  );

  Widget _field(
    String key,
    String label, {
    String? hint,
    String? fallback,
    bool digitsOnly = false,
    bool upper = false,
    int maxLines = 1,
    String? Function(String?)? validator,
  }) {
    final max = switch (key) {
      'inn' => kClinicInnMax,
      'short_code' => 6,
      _ => kClinicSettingsTextMax[key],
    };
    final showFallback = <String>{'address', 'license_no'}.contains(key);
    return TextFormField(
      controller: _text[key],
      enabled: !_saving,
      maxLines: maxLines,
      maxLength: max,
      keyboardType: digitsOnly ? TextInputType.number : null,
      textCapitalization: upper
          ? TextCapitalization.characters
          : TextCapitalization.sentences,
      inputFormatters: [
        if (digitsOnly) FilteringTextInputFormatter.digitsOnly,
        if (upper) _UpperCaseFormatter(),
      ],
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: showFallback ? clinicSettingsFallbackHint(fallback) : null,
        isDense: true,
      ),
      validator: validator ?? (v) => validateClinicSettingsText(key, v),
    );
  }

  List<Widget> _phoneFields(String? fallback) => [
    for (var i = 0; i < _phones.length; i++)
      Row(
        children: [
          Expanded(
            child: TextFormField(
              controller: _phones[i],
              enabled: !_saving,
              maxLength: kClinicPhoneMax,
              keyboardType: TextInputType.phone,
              decoration: InputDecoration(
                labelText: 'Телефон ${i + 1}',
                hintText: '+996 …',
                helperText: i == 0
                    ? clinicSettingsFallbackHint(fallback)
                    : null,
                isDense: true,
              ),
              validator: validateClinicPhone,
            ),
          ),
          if (_phones.length > 1)
            IconButton(
              tooltip: 'Убрать телефон',
              icon: const Icon(Icons.remove_circle_outline, size: 20),
              onPressed: _saving
                  ? null
                  : () => setState(() => _phones.removeAt(i).dispose()),
            ),
        ],
      ),
    if (_phones.length < kClinicPhonesMax)
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _saving
              ? null
              : () => setState(() => _phones.add(TextEditingController())),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Ещё телефон'),
        ),
      )
    else
      const Text(
        'Телефонов — не больше $kClinicPhonesMax.',
        style: TextStyle(fontSize: 12, color: AppColors.sub),
      ),
  ];

  static String _dmyHm(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:'
        '${two(d.minute)}';
  }
}

class _UpperCaseFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) => newValue.copyWith(text: newValue.text.toUpperCase());
}
